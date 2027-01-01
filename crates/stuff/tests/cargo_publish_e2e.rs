#![forbid(unsafe_code)]

mod support;

use rustc_hash::FxHashMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::Duration;

use deser_value::Value;
use stuff::publish::restore::{self, Restore};
use stuff::publish::cargo::wirejson::json_string;
use stuff::publish::{
    CargoPublish, Environment, Options, PublishRequest, Registry, Request, Status,
};
use support::{FakeS3, ACCESS_KEY, SECRET_KEY};

const TOKEN: &str = "stuff-cargo-publish-token";
const PUBLIC_BASE_URL: &str = "https://crates.example.test";
const REGISTRY: &str = "stuff-e2e";
const PACKAGE: &str = "stuff-cargo-publish-fixture";

fn manifest_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn repo_root() -> PathBuf {
    manifest_dir().join("../..")
}

fn fixture_crate() -> PathBuf {
    manifest_dir().join("tests/fixtures/cargo-publish")
}

fn scratch_root() -> tempfile::TempDir {
    let base = repo_root().join(".work/tmp");
    fs::create_dir_all(&base).expect("create .work/tmp");
    tempfile::Builder::new()
        .prefix("stuff-cargo-publish-e2e.")
        .tempdir_in(&base)
        .expect("scratch directory under .work/tmp")
}

fn copy_tree(source: &Path, target: &Path) {
    fs::create_dir_all(target).expect("create copy target");
    for entry in fs::read_dir(source).expect("read source directory") {
        let entry = entry.expect("source entry");
        let path = entry.path();
        let destination = target.join(entry.file_name());
        if entry.file_type().expect("source type").is_dir() {
            copy_tree(&path, &destination);
        } else {
            fs::copy(&path, &destination).expect("copy fixture file");
        }
    }
}

fn write_config(work: &Path) {
    let config_root = work.join("config");
    fs::create_dir_all(&config_root).expect("create config root");
    fs::write(
        config_root.join("config.json"),
        format!(
            "{{\"cargo\":{{\"bucket\":\"stuff-mycrates\",\"public_base_url\":{}}}}}\n",
            json_string(PUBLIC_BASE_URL)
        ),
    )
    .expect("write stuff config");
}

fn environment(work: &Path, fake: &FakeS3) -> Environment {
    let mut pairs: Vec<(String, String)> = std::env::vars()
        .filter(|(name, _)| !name.starts_with("STUFF_") && !name.starts_with("R2_"))
        .collect();
    for (name, value) in [
        ("STUFF_CONFIG_HOME", work.join("config").display().to_string()),
        ("STUFF_CACHE_HOME", work.join("cache").display().to_string()),
        ("STUFF_STATE_HOME", work.join("state").display().to_string()),
        ("R2_S3_ENDPOINT", fake.base_url().to_string()),
        ("R2_S3_ACCESS_KEY_ID", ACCESS_KEY.to_string()),
        ("R2_S3_SECRET_ACCESS_KEY", SECRET_KEY.to_string()),
        ("R2_S3_REGION", "auto".to_string()),
        ("CARGO_HTTP_PROXY", "http://127.0.0.1:1".to_string()),
        ("NO_PROXY", "127.0.0.1,localhost".to_string()),
    ] {
        pairs.push((name.to_string(), value));
    }
    Environment::from_pairs(pairs)
}

fn publish_request(manifest: &Path) -> Request {
    Request::Publish {
        request: PublishRequest::Cargo(CargoPublish {
            packages: vec![PACKAGE.to_string()],
            manifest_path: Some(manifest.display().to_string()),
            registry: Some(REGISTRY.to_string()),
        }),
        options: Options::default(),
    }
}

fn dry_run_request(manifest: &Path) -> Request {
    match publish_request(manifest) {
        Request::Publish { request, mut options } => {
            options.dry_run = true;
            Request::Publish { request, options }
        }
        other => other,
    }
}

struct PythonServer {
    child: Child,
    port: u16,
}

impl PythonServer {
    fn start(work: &Path) -> Self {
        let state = work.join("python-state");
        let site = work.join("python-site");
        let config = state.join("config.json");
        fs::create_dir_all(&state).expect("create python state");
        fs::copy(
            repo_root().join("crates/stuff/tests/fixtures/cargo-golden/adopt-publish/config.json"),
            &config,
        )
        .expect("copy the python config");
        let script = repo_root().join("crates/mycrates/bin/mycrates");
        let mut command = Command::new("python3");
        command
            .arg(&script)
            .arg("serve-publish")
            .args(["--bind", "127.0.0.1:0"])
            .arg("--state-dir")
            .arg(&state)
            .arg("--site-dir")
            .arg(&site)
            .arg("--config")
            .arg(&config)
            .env("MYCRATES_TOKEN", TOKEN)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit());
        let mut child = command.spawn().expect("start the python oracle server");
        let stdout = child.stdout.take().expect("python stdout");
        let mut line = String::new();
        BufReader::new(stdout)
            .read_line(&mut line)
            .expect("read the python server address");
        let port = line
            .trim()
            .rsplit_once(':')
            .and_then(|(_, port)| port.parse().ok())
            .unwrap_or_else(|| panic!("unexpected python server output: {line:?}"));
        Self { child, port }
    }

    fn publish(&self, payload: &[u8]) {
        let mut stream =
            TcpStream::connect(("127.0.0.1", self.port)).expect("connect to the python server");
        let head = format!(
            "PUT /api/v1/crates/new HTTP/1.1\r\nHost: 127.0.0.1:{}\r\nAuthorization: Bearer {TOKEN}\r\nContent-Type: application/octet-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            self.port,
            payload.len()
        );
        stream.write_all(head.as_bytes()).expect("write head");
        stream.write_all(payload).expect("write payload");
        stream.flush().expect("flush payload");
        let mut response = Vec::new();
        stream.read_to_end(&mut response).expect("read response");
        let text = String::from_utf8_lossy(&response);
        assert!(
            text.starts_with("HTTP/1.1 200 "),
            "python publish failed: {text}"
        );
    }
}

impl Drop for PythonServer {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn python_publish(work: &Path) -> String {
    let output = Command::new("python3")
        .arg(repo_root().join("crates/mycrates/bin/mycrates"))
        .arg("publish")
        .arg("--state-dir")
        .arg(work.join("python-state"))
        .arg("--site-dir")
        .arg(work.join("python-site"))
        .arg("--config")
        .arg(work.join("python-state/config.json"))
        .output()
        .expect("run the python publisher");
    assert!(
        output.status.success(),
        "python publish failed:\n{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8_lossy(&output.stdout).trim().to_string()
}

fn single_native_record(state_dir: &Path) -> (String, String, String) {
    let native = state_dir.join("native");
    let crate_dir = fs::read_dir(&native)
        .expect("read native records")
        .map(|entry| entry.expect("native entry").path())
        .find(|path| path.is_dir())
        .expect("a native record directory");
    let record = fs::read_dir(&crate_dir)
        .expect("read crate records")
        .map(|entry| entry.expect("record entry").path())
        .find(|path| path.extension().is_some_and(|extension| extension == "json"))
        .expect("a native record");
    let value: Value = deser_json::from_str(&fs::read_to_string(&record).expect("read record"))
        .expect("native record json");
    let map = value.as_map().expect("native record object");
    let text = |name: &str| {
        map.get(name)
            .and_then(|value| value.as_str())
            .unwrap_or_else(|| panic!("native record has no {name}"))
            .to_string()
    };
    let entry = map
        .get("entry")
        .and_then(|value| value.as_map())
        .expect("native record entry");
    assert!(
        entry
            .get("deps")
            .and_then(|value| value.kind().as_seq())
            .is_some_and(|deps| deps.is_empty()),
        "the fixture must have no dependencies"
    );
    assert!(
        entry
            .get("features")
            .and_then(|value| value.kind().as_map())
            .is_some_and(|features| features.is_empty()),
        "the fixture must have no features"
    );
    (text("name"), text("vers"), text("checksum"))
}

fn publish_payload(state_dir: &Path, name: &str, vers: &str, checksum: &str) -> Vec<u8> {
    let archive = fs::read(state_dir.join("blobs").join(format!("{checksum}.crate")))
        .expect("read the ingested crate archive");
    let metadata = format!(
        "{{\"name\":{},\"vers\":{},\"deps\":[],\"features\":{{}},\"links\":null,\"rust_version\":null,\"checksum\":{},\"yanked\":false}}",
        json_string(name),
        json_string(vers),
        json_string(checksum)
    );
    let mut payload = Vec::new();
    payload.extend_from_slice(&(metadata.len() as u32).to_le_bytes());
    payload.extend_from_slice(metadata.as_bytes());
    payload.extend_from_slice(&(archive.len() as u32).to_le_bytes());
    payload.extend_from_slice(&archive);
    payload
}

fn generation_id(site: &Path) -> String {
    let target = fs::read_link(site.join("current")).expect("current symlink");
    target
        .to_str()
        .and_then(|text| text.strip_prefix("generations/"))
        .expect("current points into generations")
        .to_string()
}

fn generation_files(site: &Path, generation: &str) -> FxHashMap<PathBuf, Vec<u8>> {
    let mut files = FxHashMap::default();
    collect_files(
        &site.join("generations").join(generation),
        &site.join("generations").join(generation),
        &mut files,
    );
    files
}

fn collect_files(root: &Path, directory: &Path, files: &mut FxHashMap<PathBuf, Vec<u8>>) {
    for entry in fs::read_dir(directory).expect("read generation directory") {
        let entry = entry.expect("generation entry");
        let path = entry.path();
        if entry.file_type().expect("generation type").is_dir() {
            collect_files(root, &path, files);
        } else {
            files.insert(
                path.strip_prefix(root).expect("relative path").to_path_buf(),
                fs::read(&path).expect("read generation file"),
            );
        }
    }
}

fn put_paths(fake: &FakeS3, after: usize) -> Vec<String> {
    fake.requests()
        .into_iter()
        .skip(after)
        .filter(|request| request.method == "PUT")
        .map(|request| request.path)
        .collect()
}

fn tree(root: &Path) -> FxHashMap<PathBuf, Vec<u8>> {
    let mut files = FxHashMap::default();
    if root.exists() {
        collect_tree(root, root, &mut files);
    }
    files
}

fn collect_tree(root: &Path, directory: &Path, files: &mut FxHashMap<PathBuf, Vec<u8>>) {
    let mut entries: Vec<_> = fs::read_dir(directory)
        .expect("read tree directory")
        .map(|entry| entry.expect("tree entry"))
        .collect();
    entries.sort_by_key(|entry| entry.file_name());
    for entry in entries {
        let path = entry.path();
        let file_type = entry.file_type().expect("tree file type");
        if file_type.is_symlink() {
            continue;
        }
        if file_type.is_dir() {
            collect_tree(root, &path, files);
            continue;
        }
        if !file_type.is_file() {
            continue;
        }
        files.insert(
            path.strip_prefix(root).expect("relative tree path").to_path_buf(),
            fs::read(&path).expect("read tree file"),
        );
    }
}

fn remote_snapshot(fake: &FakeS3) -> Vec<(String, String, u64, String, Vec<u8>)> {
    let mut objects: Vec<_> = fake
        .state()
        .into_iter()
        .map(|object| (object.bucket, object.key, object.size, object.etag, object.body))
        .collect();
    objects.sort_by(|left, right| (&left.0, &left.1).cmp(&(&right.0, &right.1)));
    objects
}

fn mutation_count(fake: &FakeS3, after: usize) -> usize {
    fake.requests()[after..]
        .iter()
        .filter(|request| matches!(request.method.as_str(), "PUT" | "POST" | "DELETE"))
        .count()
}

#[test]
fn cargo_publish_round_trips_and_republishes_unchanged() {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());

    let crate_dir = work.path().join("crate");
    copy_tree(&fixture_crate(), &crate_dir);
    let manifest = crate_dir.join("Cargo.toml");

    let first =
        stuff::publish::run(publish_request(&manifest), &environment).expect("first cargo publish");
    assert_eq!(first.registry, Registry::Cargo);
    assert_eq!(first.status, Status::Published);

    let state_dir = work.path().join("state/cargo");
    let rust_site = work.path().join("cache/cargo/site");
    let rust_generation = generation_id(&rust_site);
    assert_eq!(rust_generation.len(), 24);
    let remote: Vec<_> = fake
        .state()
        .into_iter()
        .filter(|object| object.bucket == "stuff-mycrates")
        .collect();
    assert!(
        remote
            .iter()
            .any(|object| object.key == format!("manifests/{rust_generation}.json")),
        "the generation manifest was not uploaded"
    );
    let current = remote
        .iter()
        .find(|object| object.key == "current")
        .expect("the current marker was uploaded");
    assert_eq!(current.body, rust_generation.as_bytes());

    let (name, vers, checksum) = single_native_record(&state_dir);
    assert_eq!((name.as_str(), vers.as_str()), (PACKAGE, "0.1.0"));
    let python = PythonServer::start(work.path());
    python.publish(&publish_payload(&state_dir, &name, &vers, &checksum));
    let reported = python_publish(work.path());
    assert!(reported.contains("noop: true"), "{reported}");
    let python_site = work.path().join("python-site");
    let python_generation = generation_id(&python_site);
    assert_eq!(
        python_generation, rust_generation,
        "generation ids differ: {reported}"
    );
    let python_files = generation_files(&python_site, &python_generation);
    let rust_files = generation_files(&rust_site, &rust_generation);
    let mut rust_keys: Vec<_> = rust_files.keys().collect();
    rust_keys.sort();
    let mut python_keys: Vec<_> = python_files.keys().collect();
    python_keys.sort();
    assert_eq!(rust_keys, python_keys);
    for (relative, expected) in &python_files {
        assert_eq!(&rust_files[relative], expected, "{}", relative.display());
    }
    println!(
        "generation {rust_generation} matches the python oracle ({} files)",
        rust_files.len()
    );
    drop(python);

    // What a stopped publish leaves beside the archives.
    fs::write(rust_site.join("blobs/.tmp.install.1.2.3"), "half an archive").expect("leftover");
    let requests_before = fake.requests().len();
    let conditions_before = fake.put_conditions().len();
    let second =
        stuff::publish::run(publish_request(&manifest), &environment).expect("second cargo publish");
    assert_eq!(second.registry, Registry::Cargo);
    assert_eq!(second.status, Status::Unchanged);
    let puts = put_paths(&fake, requests_before);
    assert!(puts.is_empty(), "the no-op wrote remote objects: {puts:?}");
    assert_eq!(fake.put_conditions().len(), conditions_before);
    assert_eq!(generation_id(&rust_site), rust_generation);
    let blobs = fs::read_dir(state_dir.join("blobs"))
        .expect("read cargo blobs")
        .count();
    assert_eq!(blobs, 1, "a republish must not create another archive");
    println!(
        "second run returned unchanged with no PUT and {} promote conditions",
        conditions_before
    );
}

#[test]
fn a_cargo_dry_run_leaves_the_local_store_and_remote_unchanged() {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());

    let crate_dir = work.path().join("crate");
    copy_tree(&fixture_crate(), &crate_dir);
    let manifest = crate_dir.join("Cargo.toml");

    let first =
        stuff::publish::run(publish_request(&manifest), &environment).expect("first cargo publish");
    assert_eq!(first.status, Status::Published, "{first:?}");

    let state_dir = work.path().join("state/cargo");
    let rust_site = work.path().join("cache/cargo/site");
    let state_before = tree(&state_dir);
    let site_before = tree(&rust_site);
    let generation_before = generation_id(&rust_site);
    let remote_before = remote_snapshot(&fake);
    let requests_before = fake.requests().len();
    let conditions_before = fake.put_conditions().len();
    assert!(!state_before.is_empty(), "the first publish wrote no local state");
    assert!(!site_before.is_empty(), "the first publish wrote no local site");

    let dry = stuff::publish::run(dry_run_request(&manifest), &environment).expect("dry run");
    assert_eq!(dry.registry, Registry::Cargo);

    assert_eq!(tree(&state_dir), state_before, "the dry run changed local state");
    assert_eq!(tree(&rust_site), site_before, "the dry run changed the local site");
    assert_eq!(generation_id(&rust_site), generation_before);
    assert_eq!(remote_snapshot(&fake), remote_before, "the dry run changed the remote");
    assert_eq!(fake.put_conditions().len(), conditions_before);
    assert_eq!(mutation_count(&fake, requests_before), 0, "the dry run mutated the remote");
}

fn publish_base_and_a_registry_dependent(work: &Path, environment: &Environment) {
    let base_dir = work.join("base");
    copy_tree(&fixture_crate(), &base_dir);
    let base = stuff::publish::run(publish_request(&base_dir.join("Cargo.toml")), environment)
        .expect("publish the dependency");
    assert_eq!(base.status, Status::Published, "{base:?}");

    let dependent_dir = work.join("dependent");
    fs::create_dir_all(dependent_dir.join("src")).expect("create dependent source");
    fs::write(
        dependent_dir.join("Cargo.toml"),
        format!(
            "[package]\nname = \"stuff-cargo-publish-dependent\"\nversion = \"0.1.0\"\nedition = \"2021\"\ndescription = \"Depends on a native crate that is already published\"\nlicense = \"Apache-2.0\"\n\n[dependencies]\n{PACKAGE} = {{ version = \"0.1.0\", registry = \"{REGISTRY}\" }}\n\n[workspace]\n"
        ),
    )
    .expect("write dependent manifest");
    fs::write(dependent_dir.join("src/lib.rs"), "pub fn present() {}\n")
        .expect("write dependent source");

    let request = Request::Publish {
        request: PublishRequest::Cargo(CargoPublish {
            packages: vec!["stuff-cargo-publish-dependent".to_string()],
            manifest_path: Some(dependent_dir.join("Cargo.toml").display().to_string()),
            registry: Some(REGISTRY.to_string()),
        }),
        options: Options::default(),
    };
    let outcome = stuff::publish::run(request, environment).expect("publish the dependent");
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
}

#[test]
fn a_registry_dependency_packs_the_public_index_not_the_loopback_index() {
    let mut archives = Vec::new();
    for _ in 0..2 {
        let work = scratch_root();
        let fake = FakeS3::start_verified();
        let environment = environment(work.path(), &fake);
        write_config(work.path());
        publish_base_and_a_registry_dependent(work.path(), &environment);
        archives.push(native_archive(
            &work.path().join("state/cargo"),
            "stuff-cargo-publish-dependent",
            "0.1.0",
        ));
    }

    let public_index = format!("sparse+{PUBLIC_BASE_URL}/current/registry/");
    let manifest = packaged_file(&archives[0], "Cargo.toml");
    assert!(
        manifest.contains(&format!("registry-index = \"{public_index}\"\n")),
        "the packaged manifest must name the public index of the registry:\n{manifest}"
    );
    assert!(!manifest.contains("127.0.0.1"), "the packaged manifest names the loopback index:\n{manifest}");
    let lock = packaged_file(&archives[0], "Cargo.lock");
    assert!(
        lock.contains(&format!(
            "name = \"{PACKAGE}\"\nversion = \"0.1.0\"\nsource = \"{public_index}\"\n"
        )),
        "the packaged lock must name the public index of the registry:\n{lock}"
    );
    assert!(!lock.contains("127.0.0.1"), "the packaged lock names the loopback index:\n{lock}");
    assert!(
        archives[0] == archives[1],
        "packing the same crates against two fresh servers produced different archives"
    );
}

fn git(directory: &Path, arguments: &[&str]) {
    let output = Command::new("git")
        .arg("-C")
        .arg(directory)
        .args(["-c", "user.name=stuff", "-c", "user.email=stuff@example.test"])
        .args(arguments)
        .output()
        .expect("run git");
    assert!(output.status.success(), "git {arguments:?}: {output:?}");
}

#[test]
fn a_committed_lockfile_publishes_and_an_uncommitted_source_does_not() {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());
    publish_base_and_a_registry_dependent(work.path(), &environment);

    let dependent = work.path().join("dependent");
    let manifest = dependent.join("Cargo.toml");
    let released = fs::read_to_string(&manifest).expect("read dependent manifest");
    fs::write(&manifest, released.replacen("0.1.0", "0.2.0", 1)).expect("bump dependent");
    let lockfile = dependent.join("Cargo.lock");
    let committed = "version = 4\n";
    fs::write(&lockfile, committed).expect("write lockfile");
    fs::write(dependent.join(".gitignore"), "target\n").expect("write gitignore");
    git(&dependent, &["init", "--quiet"]);
    git(&dependent, &["add", ".gitignore", "Cargo.toml", "Cargo.lock", "src"]);
    git(&dependent, &["commit", "--quiet", "--message", "release"]);
    let publish = || {
        stuff::publish::run(
            Request::Publish {
                request: PublishRequest::Cargo(CargoPublish {
                    packages: vec!["stuff-cargo-publish-dependent".to_string()],
                    manifest_path: Some(manifest.display().to_string()),
                    registry: Some(REGISTRY.to_string()),
                }),
                options: Options::default(),
            },
            &environment,
        )
    };

    let source = dependent.join("src/lib.rs");
    let committed_source = fs::read(&source).expect("read dependent source");
    fs::write(&source, "pub fn uncommitted() {}\n").expect("change dependent source");
    let refused = publish().expect_err("an uncommitted source must be refused").to_string();
    assert!(refused.contains("src/lib.rs"), "{refused}");

    fs::write(&source, committed_source).expect("restore dependent source");
    let outcome = publish().expect("publish with a committed lockfile");
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert_eq!(fs::read_to_string(&lockfile).expect("read lockfile"), committed);
}

fn write_interdependent_workspace(root: &Path) -> PathBuf {
    for (name, dependency) in [
        ("stuff-interdependent-base", ""),
        (
            "stuff-interdependent-top",
            "stuff-interdependent-base = { version = \"0.1.0\", path = \"../stuff-interdependent-base\" }\n",
        ),
        (
            "stuff-interdependent-leaf",
            "stuff-interdependent-base = { version = \"0.1.0\", path = \"../stuff-interdependent-base\" }\n\
             stuff-interdependent-top = { version = \"0.1.0\", path = \"../stuff-interdependent-top\" }\n",
        ),
    ] {
        let dir = root.join(name);
        fs::create_dir_all(dir.join("src")).expect("create crate source");
        fs::write(
            dir.join("Cargo.toml"),
            format!(
                "[package]\nname = \"{name}\"\nversion = \"0.1.0\"\nedition = \"2021\"\ndescription = \"First-party crate released together with its dependents\"\nlicense = \"Apache-2.0\"\n\n[dependencies]\n{dependency}"
            ),
        )
        .expect("write crate manifest");
        fs::write(dir.join("src/lib.rs"), "pub fn present() {}\n").expect("write crate source");
    }
    fs::write(
        root.join("Cargo.toml"),
        "[workspace]\nmembers = [\"stuff-interdependent-base\", \"stuff-interdependent-top\", \"stuff-interdependent-leaf\"]\nresolver = \"2\"\n",
    )
    .expect("write workspace manifest");
    root.join("Cargo.toml")
}

fn write_empty_mirror_config(work: &Path, config_dir: &Path) {
    let mirror = work.join("empty-mirror");
    fs::create_dir_all(&mirror).expect("create empty mirror");
    fs::create_dir_all(config_dir).expect("create cargo config directory");
    fs::write(
        config_dir.join("config.toml"),
        format!(
            "[source.crates-io]\nreplace-with = \"empty-mirror\"\n\n[source.empty-mirror]\ndirectory = {}\n",
            json_string(&mirror.display().to_string())
        ),
    )
    .expect("write cargo config");
}

fn replace_crates_io_with_an_empty_mirror(work: &Path) {
    write_empty_mirror_config(work, &work.join("cache/cargo/cargo-home"));
}

fn interdependent_request(manifest: &Path) -> Request {
    Request::Publish {
        request: PublishRequest::Cargo(CargoPublish {
            packages: vec![
                "stuff-interdependent-base".to_string(),
                "stuff-interdependent-top".to_string(),
            ],
            manifest_path: Some(manifest.display().to_string()),
            registry: Some(REGISTRY.to_string()),
        }),
        options: Options::default(),
    }
}

fn dry_run_with_published_workspace_dependency(packages: &[&str], expected: &[&str]) {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());
    let workspace = work.path().join("workspace");
    let manifest = write_interdependent_workspace(&workspace);
    write_empty_mirror_config(work.path(), &workspace.join(".cargo"));
    let mut request = interdependent_request(&manifest);
    let Request::Publish { request: PublishRequest::Cargo(cargo), .. } = &mut request else {
        unreachable!();
    };
    cargo.packages.pop();
    stuff::publish::run(request, &environment).expect("seed the fake registry");
    fs::remove_dir_all(work.path().join("state/cargo/native"))
        .expect("resolve package metadata from the fake registry");

    let base_source = workspace.join("stuff-interdependent-base/src/lib.rs");
    fs::write(&base_source, "compile_error!(\"unreleased workspace source\");\n")
        .expect("break the local copy of the published dependency");
    let top_source = workspace.join("stuff-interdependent-top/src/lib.rs");
    fs::write(&top_source, "pub use stuff_interdependent_base::present;\n")
        .expect("use the published dependency");
    let before = fake.requests().len();
    let mut command = Command::new(env!("CARGO_BIN_EXE_stuff"));
    command
        .current_dir(workspace)
        .env_clear()
        .envs(environment.variables())
        .args(["publish", "cargo", "--registry", REGISTRY, "--dry-run", "--json"]);
    for package in packages {
        command.args(["-p", package]);
    }
    let output = command.output().expect("run the Cargo publication dry run");
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{stdout}\n{}", String::from_utf8_lossy(&output.stderr));
    let outcome: Value = deser_json::from_str(&stdout).expect("dry run JSON");
    let packages = outcome.as_map().unwrap().get("packages").unwrap().as_seq().unwrap();
    let ids: Vec<_> = packages.iter().map(|package| package.as_str().unwrap()).collect();
    assert_eq!(ids, expected);
    assert_eq!(mutation_count(&fake, before), 0);
}

#[test]
fn published_workspace_dependency_is_skipped_before_verification() {
    dry_run_with_published_workspace_dependency(
        &["stuff-interdependent-base", "stuff-interdependent-top", "stuff-interdependent-leaf"],
        &["stuff-interdependent-leaf@0.1.0", "stuff-interdependent-top@0.1.0"],
    );
}

#[test]
fn published_workspace_dependency_resolves_for_a_single_selected_crate() {
    dry_run_with_published_workspace_dependency(
        &["stuff-interdependent-top"],
        &["stuff-interdependent-top@0.1.0"],
    );
}

#[test]
fn crates_released_together_verify_against_each_other_instead_of_the_mirror() {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let workspace = work.path().join("workspace");
    let manifest = write_interdependent_workspace(&workspace);
    let base_manifest = workspace.join("stuff-interdependent-base/Cargo.toml");
    let released = fs::read_to_string(&base_manifest).expect("read base manifest");
    fs::write(&base_manifest, released.replace("0.1.0", "0.0.5")).expect("downgrade base");
    let earlier = stuff::publish::run(
        Request::Publish {
            request: PublishRequest::Cargo(CargoPublish {
                packages: vec!["stuff-interdependent-base".to_string()],
                manifest_path: Some(manifest.display().to_string()),
                registry: Some(REGISTRY.to_string()),
            }),
            options: Options::default(),
        },
        &environment,
    )
    .expect("publish an earlier version of the dependency");
    assert_eq!(earlier.status, Status::Published, "{earlier:?}");
    fs::write(&base_manifest, released).expect("restore base");

    let generated = Command::new("cargo")
        .args(["generate-lockfile", "--manifest-path"])
        .arg(&manifest)
        .output()
        .expect("run cargo generate-lockfile");
    assert!(generated.status.success(), "{generated:?}");
    let lockfile = manifest.with_file_name("Cargo.lock");
    let lock_before = fs::read(&lockfile).expect("read generated lockfile");

    let outcome = stuff::publish::run(interdependent_request(&manifest), &environment)
        .expect("publish interdependent crates");
    assert_eq!(
        fs::read(&lockfile).expect("read lockfile after publish"),
        lock_before,
        "publishing must leave the workspace lockfile as it was"
    );
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert_eq!(
        outcome.packages,
        vec![
            "stuff-interdependent-base@0.1.0".to_string(),
            "stuff-interdependent-top@0.1.0".to_string(),
        ]
    );
}

#[test]
fn a_rerun_completes_the_crates_a_failed_run_left_unpromoted() {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let workspace = work.path().join("workspace");
    let manifest = write_interdependent_workspace(&workspace);
    let top_source = workspace.join("stuff-interdependent-top/src/lib.rs");
    fs::write(&top_source, "pub fn present() { missing(); }\n").expect("break the dependent");

    let failed = stuff::publish::run(interdependent_request(&manifest), &environment);
    assert!(failed.is_err(), "the broken dependent must fail verification");
    assert!(
        !work.path().join("state/cargo/native/stuff-interdependent-base/0.1.0.json").exists(),
        "the failed run left a version that the next publish of any crate would promote"
    );

    fs::write(&top_source, "pub fn present() {}\n").expect("repair the dependent");
    fs::write(
        workspace.join("stuff-interdependent-base/src/lib.rs"),
        "pub fn present() {}\npub fn changed_since_the_failed_run() {}\n",
    )
    .expect("change the dependency");

    let outcome = stuff::publish::run(interdependent_request(&manifest), &environment)
        .expect("rerun after the partial publish");
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert_eq!(
        outcome.packages,
        vec![
            "stuff-interdependent-base@0.1.0".to_string(),
            "stuff-interdependent-top@0.1.0".to_string(),
        ]
    );
    let served = archived_source(&served_archive(&fake, "stuff-interdependent-base", "0.1.0"));
    assert!(served.contains("changed_since_the_failed_run"), "the store serves the source of the failed run:\n{served}");
}

/// The archive that the live index serves for a native crate.
fn served_archive(fake: &FakeS3, name: &str, vers: &str) -> Vec<u8> {
    let objects = fake.state();
    let body = |key: &str| {
        objects
            .iter()
            .find(|object| object.bucket == "stuff-mycrates" && object.key == key)
            .unwrap_or_else(|| panic!("{key} is not in the store"))
            .body
            .clone()
    };
    let generation = String::from_utf8(body("current")).expect("current marker");
    let shard = format!("{}/{}/{name}", &name[..2], &name[2..4]);
    let index = String::from_utf8(body(&format!("generations/{generation}/registry/{shard}"))).expect("index file");
    let checksum = index
        .lines()
        .map(|line| deser_json::from_str::<Value>(line).expect("index line"))
        .find_map(|line| {
            let line = line.as_map()?;
            (line.get("vers")?.as_str()? == vers).then(|| line.get("cksum")?.as_str().map(str::to_string))?
        })
        .unwrap_or_else(|| panic!("{name} {vers} is not in the live index"));
    body(&format!("blobs/{checksum}.crate"))
}

fn archived_source(archive: &[u8]) -> String {
    let mut entries = tar::Archive::new(flate2::read::GzDecoder::new(archive));
    for entry in entries.entries().expect("read archive entries") {
        let mut entry = entry.expect("archive entry");
        if entry.path().expect("entry path").ends_with("src/lib.rs") {
            let mut text = String::new();
            entry.read_to_string(&mut text).expect("read the packaged source");
            return text;
        }
    }
    panic!("the archive has no src/lib.rs");
}

#[test]
fn a_version_packed_but_never_promoted_is_packed_again_from_the_current_source() {
    let work = scratch_root();
    let stopped = FakeS3::start_verified();
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let workspace = work.path().join("workspace");
    let manifest = write_interdependent_workspace(&workspace);
    stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &stopped))
        .expect("pack both crates");

    // The local state now holds both versions, and this store holds neither: what a run leaves that
    // stops before it promotes.
    fs::remove_file(work.path().join("state/cargo/promoted-generation")).expect("forget the promotion");
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    fs::write(
        workspace.join("stuff-interdependent-base/src/lib.rs"),
        "pub fn present() {}\npub fn added() {}\n",
    )
    .expect("change the dependency");
    fs::write(
        workspace.join("stuff-interdependent-top/src/lib.rs"),
        "pub fn present() { stuff_interdependent_base::added(); }\n",
    )
    .expect("use the change");
    let state = work.path().join("state/cargo");
    let state_before = tree(&state);
    // A dry run has a Cargo home of its own, so the mirror is configured in the workspace it runs in.
    write_empty_mirror_config(work.path(), &workspace.join(".cargo"));
    let dry = Command::new(env!("CARGO_BIN_EXE_stuff"))
        .current_dir(&workspace)
        .env_clear()
        .envs(environment.variables())
        .args(["publish", "cargo", "--registry", REGISTRY, "--dry-run"])
        .args(["-p", "stuff-interdependent-base", "-p", "stuff-interdependent-top"])
        .output()
        .expect("run the dry run");
    assert!(dry.status.success(), "dry run with the changed dependency: {}", String::from_utf8_lossy(&dry.stderr));
    assert_eq!(tree(&state), state_before, "the dry run changed local state");

    let outcome = stuff::publish::run(interdependent_request(&manifest), &environment)
        .expect("publish with the changed dependency");
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    for (name, change) in [("stuff-interdependent-base", "fn added()"), ("stuff-interdependent-top", "added();")] {
        let served = archived_source(&served_archive(&fake, name, "0.1.0"));
        assert!(served.contains(change), "the store serves the earlier source of {name}:\n{served}");
    }
}

fn one_crate_request(manifest: &Path, name: &str) -> Request {
    Request::Publish {
        request: PublishRequest::Cargo(CargoPublish {
            packages: vec![name.to_string()],
            manifest_path: Some(manifest.display().to_string()),
            registry: Some(REGISTRY.to_string()),
        }),
        options: Options::default(),
    }
}

/// A version that was live once can be in lockfiles, so its bytes stay the same when it comes back.
#[test]
fn a_version_that_a_rollback_took_back_keeps_its_archive() {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let workspace = work.path().join("workspace");
    let manifest = write_interdependent_workspace(&workspace);
    let first = stuff::publish::run(one_crate_request(&manifest, "stuff-interdependent-base"), &environment)
        .expect("publish the first crate");
    stuff::publish::run(interdependent_request(&manifest), &environment).expect("publish both crates");
    let before = served_archive(&fake, "stuff-interdependent-top", "0.1.0");
    stuff::publish::run(
        Request::Rollback { registry: Registry::Cargo, generation: first.generation, options: Options::default() },
        &environment,
    )
    .expect("roll back to the first generation");

    let outcome = stuff::publish::run(one_crate_request(&manifest, "stuff-interdependent-base"), &environment)
        .expect("publish the crate that is still live");
    assert_eq!(outcome.status, Status::Unchanged, "the publish undid the rollback: {outcome:?}");

    fs::write(
        workspace.join("stuff-interdependent-top/src/lib.rs"),
        "pub fn present() {}\npub fn added() {}\n",
    )
    .expect("change the crate without a new version");
    let outcome = stuff::publish::run(interdependent_request(&manifest), &environment).expect("publish both again");
    assert_eq!(outcome.packages, ["stuff-interdependent-top@0.1.0"], "{outcome:?}");
    assert!(
        served_archive(&fake, "stuff-interdependent-top", "0.1.0") == before,
        "the version came back with other bytes"
    );
}

#[test]
fn a_publish_leaves_out_the_crates_that_a_stopped_run_left_behind() {
    let work = scratch_root();
    let stopped = FakeS3::start_verified();
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let manifest = write_interdependent_workspace(&work.path().join("workspace"));
    stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &stopped))
        .expect("pack both crates");

    // As after a run that stopped before it promoted: the local state holds both, and this store neither.
    fs::remove_file(work.path().join("state/cargo/promoted-generation")).expect("forget the promotion");
    let fake = FakeS3::start_verified();
    let outcome = stuff::publish::run(one_crate_request(&manifest, "stuff-interdependent-base"), &environment(work.path(), &fake))
        .expect("publish one crate");
    assert_eq!(outcome.packages, ["stuff-interdependent-base@0.1.0"], "{outcome:?}");
    let packed = native_checksum(&work.path().join("state/cargo"), "stuff-interdependent-top", "0.1.0");
    let leftover: Vec<String> = fake
        .state()
        .iter()
        .map(|object| object.key.clone())
        .filter(|key| key.ends_with("/stuff-interdependent-top") || key.contains(&packed))
        .collect();
    assert!(leftover.is_empty(), "the publish promoted a crate that nobody asked for: {leftover:?}");

    let lockfile = work.path().join("empty.lock");
    fs::write(&lockfile, "version = 4\n").expect("write a lockfile that needs nothing");
    let mirror = Request::Publish {
        request: PublishRequest::CargoLockfiles(vec![lockfile.display().to_string()]),
        options: Options::default(),
    };
    let outcome = stuff::publish::run(mirror, &environment(work.path(), &fake)).expect("mirror nothing new");
    assert_eq!(outcome.status, Status::Unchanged, "{outcome:?}");

    let error = stuff::publish::run(one_crate_request(&manifest, "stuff-interdependent-leaf"), &environment(work.path(), &fake))
        .expect_err("the leaf needs the crate that was left behind");
    assert!(error.to_string().contains("stuff-interdependent-top"), "{error}");

    let outcome = stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &fake))
        .expect("publish the crate that was left behind");
    assert_eq!(outcome.packages, ["stuff-interdependent-top@0.1.0"], "{outcome:?}");
}

#[test]
fn a_publish_refuses_to_replace_a_registry_that_lost_its_live_generation() {
    let work = scratch_root();
    let fake = FakeS3::start_verified();
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let workspace = work.path().join("workspace");
    let manifest = write_interdependent_workspace(&workspace);
    let first = stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &fake))
        .expect("the first publish of an empty registry");

    // Everything is still there but the marker that names the live generation.
    let store = FakeS3::start_verified();
    for object in fake.state().iter().filter(|object| object.key != "current") {
        store.seed(&object.bucket, &object.key, &object.body, &object.content_type);
    }
    let before = remote_snapshot(&store);
    let lockfile = work.path().join("empty.lock");
    fs::write(&lockfile, "version = 4\n").expect("write a lockfile that needs nothing");
    let mirror = Request::Publish {
        request: PublishRequest::CargoLockfiles(vec![lockfile.display().to_string()]),
        options: Options::default(),
    };
    for request in [one_crate_request(&manifest, "stuff-interdependent-base"), mirror] {
        let error = stuff::publish::run(request, &environment(work.path(), &store))
            .expect_err("the publish replaced the registry with less than it held");
        let text = error.to_string();
        assert!(text.contains(&first.generation) && text.contains("stuff rollback cargo"), "{text}");
    }
    assert!(remote_snapshot(&store) == before, "a refused publish changed the store");

    let rollback =
        Request::Rollback { registry: Registry::Cargo, generation: first.generation.clone(), options: Options::default() };
    stuff::publish::run(rollback, &environment(work.path(), &store)).expect("bring the generation back");
    let outcome = stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &store))
        .expect("publish after the repair");
    assert_eq!((outcome.status, outcome.generation), (Status::Unchanged, first.generation));
}

fn restore_plan() -> Restore {
    Restore::default()
}

fn restore_confirmed(generation: &str) -> Restore {
    Restore { confirm: Some(generation.to_string()), ..Restore::default() }
}

#[test]
fn a_registry_that_lost_every_object_comes_back_from_the_local_state() {
    let work = scratch_root();
    let lost = FakeS3::start_retry();
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let manifest = write_interdependent_workspace(&work.path().join("workspace"));
    let first = stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &lost))
        .expect("publish both crates");
    let before: Vec<_> = ["stuff-interdependent-base", "stuff-interdependent-top"]
        .iter()
        .map(|name| served_archive(&lost, name, "0.1.0"))
        .collect();
    // A run that packs a third crate and stops before it promotes. It also takes the place of the first
    // generation in the local site.
    lost.reject_current(4, None);
    stuff::publish::run(one_crate_request(&manifest, "stuff-interdependent-leaf"), &environment(work.path(), &lost))
        .expect_err("the promotion is refused");
    drop(lost);

    let store = FakeS3::start_verified();
    let environment = environment(work.path(), &store);
    let state = work.path().join("state/cargo");
    let state_before = tree(&state);
    let plan = restore::run(Registry::Cargo, &restore_plan(), &environment).expect("show the plan");
    assert!(!plan.published && plan.index_complete, "{plan:?}");
    assert_eq!((&plan.promoted, &plan.generation), (&first.generation, &first.generation));
    assert_eq!(plan.restored.native, ["stuff-interdependent-base@0.1.0", "stuff-interdependent-top@0.1.0"]);
    assert_eq!(plan.left_out.native, ["stuff-interdependent-leaf@0.1.0"]);
    assert!(plan.missing.is_empty(), "{plan:?}");

    let error = restore::run(Registry::Cargo, &restore_confirmed("0123456789abcdef01234567"), &environment)
        .expect_err("a generation that no plan named");
    assert_eq!(error.exit_code(), 3, "{error}");
    assert!(remote_snapshot(&store).is_empty(), "nothing may go out before the plan is confirmed");
    assert!(tree(&state) == state_before, "a plan or a refusal changed the local state");

    let outcome = restore::run(Registry::Cargo, &restore_confirmed(&plan.generation), &environment).expect("publish the plan");
    assert!(outcome.published, "{outcome:?}");
    for (name, archive) in ["stuff-interdependent-base", "stuff-interdependent-top"].iter().zip(&before) {
        assert!(&served_archive(&store, name, "0.1.0") == archive, "{name} came back with other bytes");
    }
    let leaf = native_checksum(&state, "stuff-interdependent-leaf", "0.1.0");
    let brought: Vec<_> = store
        .state()
        .into_iter()
        .map(|object| object.key)
        .filter(|key| key.contains("stuff-interdependent-leaf") || key.contains(&leaf))
        .collect();
    assert!(brought.is_empty(), "a version that was never served came back: {brought:?}");

    let live = remote_snapshot(&store);
    for request in [restore_plan(), restore_confirmed(&plan.generation)] {
        let error = restore::run(Registry::Cargo, &request, &environment).expect_err("the registry is live again");
        assert_eq!(error.exit_code(), 3, "{error}");
        assert!(error.to_string().contains(&first.generation), "{error}");
    }
    assert!(remote_snapshot(&store) == live, "a refused rebuild changed the store");
    let outcome = stuff::publish::run(interdependent_request(&manifest), &environment).expect("publish after the rebuild");
    assert_eq!((outcome.status, outcome.generation), (Status::Unchanged, first.generation));
}

/// A second loss right after a rebuild must not be worse than the first one.
#[test]
fn a_rebuilt_registry_names_what_is_missing_and_can_be_rebuilt_again() {
    let work = scratch_root();
    let lost = FakeS3::start_verified();
    write_config(work.path());
    replace_crates_io_with_an_empty_mirror(work.path());
    let manifest = write_interdependent_workspace(&work.path().join("workspace"));
    let first = stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &lost))
        .expect("publish both crates");
    drop(lost);
    let archive = format!("{}.crate", native_checksum(&work.path().join("state/cargo"), "stuff-interdependent-top", "0.1.0"));
    fs::remove_file(work.path().join("state/cargo/blobs").join(&archive)).expect("lose one copy of the archive");
    let copy = work.path().join("cache/cargo/site/blobs").join(&archive);
    let mut damaged = fs::read(&copy).expect("read the other copy");
    damaged[0] ^= 1;
    fs::remove_file(&copy).expect("replace the other copy");
    fs::write(&copy, damaged).expect("damage the other copy");

    let store = FakeS3::start_verified();
    // What the coordinator does to an emptied store: it writes the marker back, and nothing else.
    store.seed("stuff-mycrates", "current", first.generation.as_bytes(), "text/plain");
    let error = stuff::publish::run(interdependent_request(&manifest), &environment(work.path(), &store))
        .expect_err("the marker alone is no live generation");
    assert!(error.to_string().contains("stuff republish cargo --from-local-state"), "{error}");
    let run = |store: &FakeS3, extra: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_stuff"))
            .env_clear()
            .envs(environment(work.path(), store).variables())
            .args(["republish", "cargo", "--from-local-state"])
            .args(extra)
            .output()
            .expect("run stuff republish")
    };
    let output = run(&store, &[]);
    let text = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{text}{}", String::from_utf8_lossy(&output.stderr));
    let confirm = text.lines().last().expect("the command that publishes the plan").trim();
    let generation = confirm
        .strip_prefix("stuff republish cargo --from-local-state --confirm ")
        .unwrap_or_else(|| panic!("the plan doesn't end with the command that publishes it:\n{text}"));
    assert_ne!(generation, first.generation);
    let missing = text.split("Can't bring back 1 version").nth(1).expect("the plan names the missing version");
    assert!(missing.contains("\n  stuff-interdependent-top@0.1.0\n"), "{text}");
    assert_eq!(mutation_count(&store, 0), 0, "a plan wrote to the store");

    let output = run(&store, &["--confirm", generation, "--json"]);
    let text = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{text}{}", String::from_utf8_lossy(&output.stderr));
    let outcome: Value = deser_json::from_str(&text).expect("one JSON object");
    let field = |name: &str| outcome.as_map().unwrap().get(name).unwrap().clone();
    assert_eq!(field("status").as_str(), Some("published"));
    assert_eq!(field("generation").as_str(), Some(generation));
    assert!(!served_archive(&store, "stuff-interdependent-base", "0.1.0").is_empty());

    let again = restore::run(Registry::Cargo, &restore_plan(), &environment(work.path(), &FakeS3::start_verified()))
        .expect("plan another rebuild");
    assert_eq!((again.promoted.as_str(), again.generation.as_str()), (generation, generation));
    assert_eq!(again.restored.native, ["stuff-interdependent-base@0.1.0"]);
}

fn native_checksum(state_dir: &Path, name: &str, vers: &str) -> String {
    let record = state_dir.join("native").join(name).join(format!("{vers}.json"));
    let value: Value = deser_json::from_str(
        &fs::read_to_string(&record)
            .unwrap_or_else(|error| panic!("read {}: {error}", record.display())),
    )
    .expect("native record json");
    value
        .as_map()
        .and_then(|map| map.get("checksum"))
        .and_then(|value| value.as_str())
        .expect("native record checksum")
        .to_string()
}

fn native_archive(state_dir: &Path, name: &str, vers: &str) -> Vec<u8> {
    let checksum = native_checksum(state_dir, name, vers);
    fs::read(state_dir.join("blobs").join(format!("{checksum}.crate")))
        .expect("read the published archive")
}

fn packaged_file(archive: &[u8], name: &str) -> String {
    let mut entries = tar::Archive::new(flate2::read::GzDecoder::new(archive));
    for entry in entries.entries().expect("read archive entries") {
        let mut entry = entry.expect("archive entry");
        let path = entry.path().expect("entry path").into_owned();
        if path.file_name().is_some_and(|file| file == name) && path.components().count() == 2 {
            let mut text = String::new();
            entry.read_to_string(&mut text).expect("read the packaged file");
            return text;
        }
    }
    panic!("the archive has no {name}");
}

#[test]
fn crates_released_together_pack_a_lock_that_names_crates_io_not_the_loopback_index() {
    let mut archives = Vec::new();
    for _ in 0..2 {
        let work = scratch_root();
        let fake = FakeS3::start_verified();
        let environment = environment(work.path(), &fake);
        write_config(work.path());
        replace_crates_io_with_an_empty_mirror(work.path());
        let manifest = write_interdependent_workspace(&work.path().join("workspace"));
        let outcome = stuff::publish::run(interdependent_request(&manifest), &environment)
            .expect("publish interdependent crates");
        assert_eq!(outcome.status, Status::Published, "{outcome:?}");
        archives.push(native_archive(
            &work.path().join("state/cargo"),
            "stuff-interdependent-top",
            "0.1.0",
        ));
    }

    let lock = packaged_file(&archives[0], "Cargo.lock");
    assert!(
        lock.contains(
            "name = \"stuff-interdependent-base\"\nversion = \"0.1.0\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\n"
        ),
        "the packaged lock must name the source the manifest declares:\n{lock}"
    );
    assert!(!lock.contains("127.0.0.1"), "the packaged lock names the loopback index:\n{lock}");
    assert!(
        archives[0] == archives[1],
        "packing the same crates against two fresh servers produced different archives"
    );
}

/// Stops a publish of the dependent while its build script runs, as Ctrl-C (`group`) or `kill` does.
/// `ignored` signals are sent first, to a publish that was started with them ignored.
fn stopped_publish(ignored: &[(&str, rustix::process::Signal)], signals: &[rustix::process::Signal], group: bool) {
    use std::os::unix::process::{CommandExt, ExitStatusExt};

    let work = scratch_root();
    let fake = FakeS3::start_verified();
    let environment = environment(work.path(), &fake);
    write_config(work.path());
    publish_base_and_a_registry_dependent(work.path(), &environment);
    let dependent = work.path().join("dependent");
    let manifest = dependent.join("Cargo.toml");
    let released = fs::read_to_string(&manifest).expect("read dependent manifest");
    fs::write(&manifest, released.replacen("0.1.0", "0.2.0", 1)).expect("bump dependent");
    let running = work.path().join("running");
    fs::write(
        dependent.join("build.rs"),
        format!(
            "fn main() {{ std::fs::write({:?}, std::process::id().to_string()).unwrap(); std::thread::sleep(std::time::Duration::from_secs(60)); }}\n",
            running.display().to_string()
        ),
    )
    .expect("write a slow build script");
    let lockfile = dependent.join("Cargo.lock");
    let committed = "version = 4\n";
    fs::write(&lockfile, committed).expect("write lockfile");

    let traps: String = ignored.iter().map(|(name, _)| format!("trap '' {name}; ")).collect();
    let mut child = Command::new("/bin/sh")
        .env_clear()
        .envs(environment.variables())
        .args(["-c", &format!("{traps}exec \"$0\" \"$@\""), env!("CARGO_BIN_EXE_stuff")])
        .args(["publish", "cargo", "--registry", REGISTRY, "-p", "stuff-cargo-publish-dependent", "--manifest-path"])
        .arg(&manifest)
        .stdout(Stdio::null())
        .stderr(Stdio::piped())
        .process_group(0)
        .spawn()
        .expect("start the publish");
    let deadline = std::time::Instant::now() + Duration::from_secs(60);
    while !running.exists() {
        assert!(std::time::Instant::now() < deadline, "the build script did not start");
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_ne!(fs::read_to_string(&lockfile).expect("read lockfile"), committed, "cargo left the lockfile alone");
    let pid = rustix::process::Pid::from_child(&child);
    let send = |signal| {
        if group { rustix::process::kill_process_group(pid, signal) } else { rustix::process::kill_process(pid, signal) }
            .expect("signal the publish");
    };
    for (_, signal) in ignored {
        send(*signal);
        std::thread::sleep(Duration::from_millis(300));
        assert!(child.try_wait().expect("look at the publish").is_none(), "an ignored signal ended the publish");
    }
    for signal in signals {
        send(*signal);
    }
    let status = child.wait().expect("wait for the publish");
    assert_eq!(fs::read_to_string(&lockfile).expect("read lockfile"), committed);
    assert_eq!(status.signal(), Some(signals[0].as_raw()), "{status:?}");
    let script = fs::read_to_string(&running).expect("read the build script's pid");
    let gone = std::time::Instant::now() + Duration::from_secs(10);
    while Path::new("/proc").join(&script).join("stat").exists() {
        assert!(std::time::Instant::now() < gone, "the build script still runs");
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn ctrl_c_during_a_publish_puts_the_lockfile_back() {
    stopped_publish(&[], &[rustix::process::Signal::INT], true);
}

#[test]
fn a_terminated_publish_puts_the_lockfile_back_and_stops_cargo() {
    stopped_publish(&[], &[rustix::process::Signal::TERM], false);
}

#[test]
fn a_closed_terminal_puts_the_lockfile_back_even_when_it_hangs_up_twice() {
    use rustix::process::Signal;
    stopped_publish(&[], &[Signal::HUP, Signal::HUP], true);
}

#[test]
fn a_publish_under_nohup_outlives_its_terminal() {
    use rustix::process::Signal;
    stopped_publish(&[("HUP", Signal::HUP)], &[Signal::TERM], true);
}

#[test]
fn a_publish_in_the_background_of_a_script_keeps_ignoring_ctrl_c() {
    use rustix::process::Signal;
    stopped_publish(&[("INT", Signal::INT)], &[Signal::TERM], true);
}
