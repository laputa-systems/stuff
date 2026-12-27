#![forbid(unsafe_code)]

mod support;

use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::Engine;
use deser_value::Value;
use mynpm::acquire::{Exchange, FetchedResponse};
use mynpm::inventory::{
    validate_artifact_record, ArtifactRecord, Inventory, LockfileVersion, Manager, PackageFlags,
    PackageRecord, PlatformConstraints, ProjectRecord, SourceKind,
};
use mynpm::inventory_store::save_inventory;
use mynpm::publish::{publish_site, PublishOptions};
use sha2::{Digest, Sha512};
use stuff::publish::config::Config;
use stuff::publish::inventory;
use stuff::publish::npm;
use stuff::publish::r2::{Credentials, R2Client};
use stuff::publish::restore::{self, Restore};
use stuff::publish::snapshot::Snapshot;
use stuff::publish::{Environment, NpmPublish, Options, PublishRequest, Request, Registry, Status};
use support::{md5_etag, write_executable, lower_hex, FakeS3, ACCESS_KEY, SECRET_KEY};

const BUCKET: &str = "stuff-mynpm";
const STALE_BASE: &str = "http://127.0.0.1:9/mirror/";
const TARBALL_FIXTURE: &str =
    concat!(env!("CARGO_MANIFEST_DIR"), "/../../tests/fixtures/mynpm/tarballs/flatdemo-1.2.3.tgz");
const LOCK_FIXTURE: &str =
    concat!(env!("CARGO_MANIFEST_DIR"), "/../../tests/fixtures/mynpm/locks/pnpm-v9-local.yaml");

fn environment(work: &Path, fake: &FakeS3, path: &str) -> Environment {
    let mut pairs: Vec<(String, String)> = std::env::vars()
        .filter(|(name, _)| !name.starts_with("STUFF_") && !name.starts_with("R2_"))
        .collect();
    for (name, value) in [
        ("R2_S3_ENDPOINT", fake.base_url().to_string()),
        ("R2_S3_ACCESS_KEY_ID", ACCESS_KEY.to_string()),
        ("R2_S3_SECRET_ACCESS_KEY", SECRET_KEY.to_string()),
        ("STUFF_CACHE_HOME", work.join("stuff-cache").display().to_string()),
        ("STUFF_STATE_HOME", work.join("stuff-state").display().to_string()),
        ("STUFF_CONFIG_HOME", work.join("stuff-config").display().to_string()),
        ("PATH", path.to_string()),
    ] {
        pairs.push((name.to_string(), value));
    }
    Environment::from_pairs(pairs)
}

fn credentials(fake: &FakeS3) -> Credentials {
    Credentials {
        endpoint: fake.base_url().to_string(),
        access_key_id: ACCESS_KEY.to_string(),
        secret_access_key: SECRET_KEY.to_string(),
        region: "auto".to_string(),
        session_token: None,
    }
}

fn artifact(name: &str, version: &str, tarball: &[u8]) -> ArtifactRecord {
    let digest = lower_hex(Sha512::digest(tarball));
    let raw: Vec<u8> = (0..digest.len())
        .step_by(2)
        .map(|index| u8::from_str_radix(&digest[index..index + 2], 16).unwrap())
        .collect();
    let integrity = format!(
        "sha512-{}",
        base64::engine::general_purpose::STANDARD.encode(&raw)
    );
    let source = format!("https://registry.npmjs.org/{name}/-/{name}-{version}.tgz");
    let text = format!(
        "{{\"name\":\"{name}\",\"version\":\"{version}\",\"packument\":{{\"name\":\"{name}\",\"dist-tags\":{{\"latest\":\"{version}\"}}}},\"metadata\":{{\"name\":\"{name}\",\"version\":\"{version}\",\"dist\":{{\"tarball\":\"{source}\"}}}},\"artifact\":{{\"sha512\":\"{digest}\",\"integrity\":\"{integrity}\",\"shasum\":null,\"sourceUrl\":\"{source}\",\"legacySha1Only\":false}}}}"
    );
    let value: Value = deser_json::from_str(&text).unwrap();
    validate_artifact_record(&value).unwrap()
}

fn tarball(name: &str, version: &str) -> Vec<u8> {
    tarball_with(name, version, b"module.exports=1;")
}

fn tarball_with(name: &str, version: &str, index: &[u8]) -> Vec<u8> {
    let manifest = format!(
        "{{\"name\":\"{name}\",\"version\":\"{version}\",\"description\":\"first party\",\"type\":\"module\",\"peerDependencies\":{{\"solid-js\":\">=2.0.0\"}},\"scripts\":{{\"build\":\"never copied\"}}}}"
    );
    archive(&manifest, index)
}

fn archive(manifest: &str, index: &[u8]) -> Vec<u8> {
    let mut data = Vec::new();
    for (path, contents) in [
        ("package/package.json", manifest.as_bytes()),
        ("package/index.js", index),
    ] {
        let mut header = vec![0u8; 512];
        header[..path.len()].copy_from_slice(path.as_bytes());
        header[100..108].copy_from_slice(b"0000644\0");
        header[136..148].copy_from_slice(b"00000000000\0");
        header[148..156].copy_from_slice(b"        ");
        header[156] = b'0';
        header[257..262].copy_from_slice(b"ustar");
        header[263..265].copy_from_slice(b"00");
        header[124..132].copy_from_slice(format!("{:07o}\0", contents.len()).as_bytes());
        let sum: u32 = header.iter().map(|&byte| u32::from(byte)).sum();
        header[148..156].copy_from_slice(format!("{sum:06o}\0 ").as_bytes());
        data.extend_from_slice(&header);
        data.extend_from_slice(contents);
        while data.len() % 512 != 0 {
            data.push(0);
        }
    }
    data.extend_from_slice(&[0u8; 1024]);
    let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    encoder.write_all(&data).unwrap();
    encoder.finish().unwrap()
}

fn package(record: &ArtifactRecord) -> PackageRecord {
    PackageRecord {
        key: format!("{}@{}", record.name, record.version),
        name: record.name.clone(),
        version: Some(record.version.clone()),
        integrity: Some(record.artifact.integrity.clone()),
        resolved: Some(record.artifact.source_url.clone()),
        source_kind: SourceKind::Registry,
        aliases: Vec::new(),
        flags: PackageFlags {
            dev: false,
            optional: false,
            peer: false,
            peer_optional: false,
            link: false,
        },
        platform: PlatformConstraints { os: None, cpu: None, libc: None },
        targets: vec!["mac-arm64".to_string()],
    }
}

fn build_live(work: &Path, packages: &[(&str, &str, Vec<u8>)]) -> (PathBuf, String) {
    let state = work.join("live-state");
    let site = work.join("live-site");
    let artifacts: Vec<ArtifactRecord> = packages
        .iter()
        .map(|(name, version, bytes)| artifact(name, version, bytes))
        .collect();
    let project = ProjectRecord {
        id: "live".to_string(),
        manager: Manager::Pnpm,
        package_manager_pin: None,
        lockfile_path: "pnpm-lock.yaml".to_string(),
        lockfile_version: LockfileVersion::Pnpm("9.0".to_string()),
        targets: vec!["mac-arm64".to_string()],
        importers: vec![".".to_string()],
        roots: Vec::new(),
        packages: artifacts.iter().map(package).collect(),
        snapshot: None,
    };
    let inventory = Inventory {
        projects: vec![project],
        artifacts,
        metadata_only: Vec::new(),
    };
    save_inventory(&state, &inventory).unwrap();
    let objects = state.join("objects").join("sha512");
    fs::create_dir_all(&objects).unwrap();
    for (_, _, bytes) in packages {
        let digest = lower_hex(Sha512::digest(bytes));
        fs::write(objects.join(format!("{digest}.tgz")), bytes).unwrap();
    }
    let summary = publish_site(&PublishOptions {
        state_directory: &state,
        site_directory: &site,
        config: &npm::library_config(&Config::default()),
        render_base_url: Some(STALE_BASE.to_string()),
    })
    .unwrap();
    (site, summary.generation_id)
}

fn is_alias(relative: &str) -> bool {
    let parts: Vec<&str> = relative.split('/').collect();
    parts.len() >= 3
        && parts[0] == "generations"
        && (parts[2] == "tarballs" || (parts[2] == "-" && parts.get(3) == Some(&"tarballs")))
}

fn seed_bucket(fake: &FakeS3, live_site: &Path, generation: &str) {
    let mirror = live_site.join("mirror");
    let mut stack = vec![mirror.clone()];
    while let Some(directory) = stack.pop() {
        for entry in fs::read_dir(&directory).unwrap() {
            let entry = entry.unwrap();
            let path = entry.path();
            let file_type = entry.file_type().unwrap();
            if file_type.is_symlink() {
                continue;
            }
            if file_type.is_dir() {
                stack.push(path);
                continue;
            }
            let relative = path
                .strip_prefix(&mirror)
                .unwrap()
                .to_string_lossy()
                .replace('\\', "/");
            if relative.starts_with('.') || is_alias(&relative) {
                continue;
            }
            let body = fs::read(&path).unwrap();
            fake.seed(BUCKET, &relative, &body, "application/octet-stream");
        }
    }
    fake.seed(BUCKET, "current", generation.as_bytes(), "text/plain");
}

fn direct_generation(work: &Path, fake: &FakeS3, lockfile: &Path) -> String {
    let exchange = UnreachableExchange;
    let site = work.join("direct-site");
    let state = work.join("direct-state");
    let cache = work.join("direct-cache");
    let config = Config::default();
    let library = npm::library_config(&config);
    let snapshot =
        Snapshot::open(R2Client::new(credentials(fake)), Registry::Npm, &config, cache).unwrap();
    let store = snapshot.shared_stores().first().cloned().unwrap();
    inventory::prepare(
        &snapshot,
        &inventory::PrepareOptions {
            bucket: BUCKET,
            store: &store,
            site_dir: &site,
            state_dir: &state,
            lockfile,
            project_id: "demo",
            library: &library,
            exchange: &exchange,
        },
    )
    .unwrap();
    let summary = publish_site(&PublishOptions {
        state_directory: &state,
        site_directory: &site,
        config: &library,
        render_base_url: None,
    })
    .unwrap();
    summary.generation_id
}

fn request(lockfile: &Path, dry_run: bool) -> Request {
    Request::Publish {
        request: PublishRequest::Npm(NpmPublish {
            lockfile: lockfile.to_string_lossy().into_owned(),
            project: "demo".to_string(),
        }),
        options: Options {
            dry_run,
            ..Options::default()
        },
    }
}

fn remote_body(fake: &FakeS3, key: &str) -> Option<Vec<u8>> {
    fake.state()
        .into_iter()
        .find(|object| object.bucket == BUCKET && object.key == key)
        .map(|object| object.body)
}

fn tree(root: &Path) -> rustc_hash::FxHashMap<String, Vec<u8>> {
    let mut files = rustc_hash::FxHashMap::default();
    let mut stack = if root.exists() {
        vec![root.to_path_buf()]
    } else {
        Vec::new()
    };
    while let Some(directory) = stack.pop() {
        for entry in fs::read_dir(&directory).unwrap() {
            let entry = entry.unwrap();
            let file_type = entry.file_type().unwrap();
            if file_type.is_dir() {
                stack.push(entry.path());
            } else if file_type.is_file() {
                let path = entry.path();
                let relative = path
                    .strip_prefix(root)
                    .unwrap()
                    .to_string_lossy()
                    .replace('\\', "/");
                files.insert(relative, fs::read(&path).unwrap());
            }
        }
    }
    files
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

fn compare_generation(fake: &FakeS3, generation: &str, direct_site: &Path) {
    let mirror = direct_site.join("mirror").join("generations").join(generation);
    let prefix = format!("generations/{generation}/");
    let mut checked = 0;
    for object in fake.state() {
        if object.bucket != BUCKET || !object.key.starts_with(&prefix) {
            continue;
        }
        let relative = object.key.strip_prefix(&prefix).unwrap();
        let expected = fs::read(mirror.join(relative))
            .unwrap_or_else(|error| panic!("missing local {relative}: {error}"));
        assert_eq!(object.body, expected, "{relative}");
        checked += 1;
    }
    assert!(checked > 0, "no generation objects were uploaded");
}

fn decoy_path(work: &Path) -> (String, PathBuf) {
    let directory = work.join("bin");
    fs::create_dir(&directory).unwrap();
    let marker = work.join("mynpm-was-run");
    let script = directory.join("mynpm");
    write_executable(
        &script,
        &format!("#!/bin/sh\ntouch '{}'\nexit 1\n", marker.display()),
    );
    let path = format!(
        "{}:{}",
        directory.display(),
        std::env::var("PATH").unwrap_or_default()
    );
    (path, marker)
}

const NETWORK_NAME: &str = "network-demo";
const NETWORK_VERSION: &str = "2.0.0";
const NETWORK_TARBALL: &str =
    "https://registry.npmjs.org/network-demo/-/network-demo-2.0.0.tgz";
const NETWORK_PACKUMENT: &str = "https://registry.npmjs.org/network-demo";

fn integrity(bytes: &[u8]) -> String {
    format!(
        "sha512-{}",
        base64::engine::general_purpose::STANDARD.encode(Sha512::digest(bytes))
    )
}

struct UnreachableExchange;

impl Exchange for UnreachableExchange {
    fn fetch(&self, url: &stuff_url::Url, _max_bytes: u64) -> mynpm::error::Result<FetchedResponse> {
        Err(mynpm::error::Error::Operation(format!(
            "unexpected upstream request {url}"
        )))
    }
}

struct RecordingExchange {
    tarball: Vec<u8>,
    requests: Mutex<Vec<String>>,
}

impl RecordingExchange {
    fn new(tarball: Vec<u8>) -> Self {
        RecordingExchange {
            tarball,
            requests: Mutex::new(Vec::new()),
        }
    }

    fn requests(&self) -> Vec<String> {
        self.requests.lock().unwrap().clone()
    }
}

impl Exchange for RecordingExchange {
    fn fetch(&self, url: &stuff_url::Url, _max_bytes: u64) -> mynpm::error::Result<FetchedResponse> {
        self.requests.lock().unwrap().push(url.as_str().to_string());
        match url.as_str() {
            NETWORK_TARBALL => Ok(FetchedResponse {
                status: 200,
                location: None,
                retry_after: None,
                body: self.tarball.clone(),
            }),
            NETWORK_PACKUMENT => {
                let integrity = integrity(&self.tarball);
                let body = format!(
                    "{{\"name\":\"{NETWORK_NAME}\",\"dist-tags\":{{\"latest\":\"{NETWORK_VERSION}\"}},\"versions\":{{\"{NETWORK_VERSION}\":{{\"name\":\"{NETWORK_NAME}\",\"version\":\"{NETWORK_VERSION}\",\"dist\":{{\"tarball\":\"{NETWORK_TARBALL}\",\"integrity\":\"{integrity}\"}}}}}}}}"
                );
                Ok(FetchedResponse {
                    status: 200,
                    location: None,
                    retry_after: None,
                    body: body.into_bytes(),
                })
            }
            other => Err(mynpm::error::Error::Operation(format!(
                "unexpected upstream request {other}"
            ))),
        }
    }
}

fn network_lockfile(work: &Path, integrity: &str) -> PathBuf {
    let path = work.join("package-lock.json");
    let text = format!(
        "{{\"name\":\"demo\",\"version\":\"1.0.0\",\"lockfileVersion\":3,\"requires\":true,\"packages\":{{\"\":{{\"name\":\"demo\",\"version\":\"1.0.0\",\"dependencies\":{{\"{NETWORK_NAME}\":\"{NETWORK_VERSION}\"}}}},\"node_modules/{NETWORK_NAME}\":{{\"version\":\"{NETWORK_VERSION}\",\"resolved\":\"{NETWORK_TARBALL}\",\"integrity\":\"{integrity}\"}}}}}}"
    );
    fs::write(&path, text).unwrap();
    path
}

#[test]
fn a_lockfile_package_absent_from_live_and_state_is_downloaded_and_published() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let (live_site, live_generation) =
        build_live(work.path(), &[("retained-demo", "1.0.0", tarball("retained-demo", "1.0.0"))]);
    seed_bucket(&fake, &live_site, &live_generation);

    let tarball_bytes = tarball(NETWORK_NAME, NETWORK_VERSION);
    let lockfile = network_lockfile(work.path(), &integrity(&tarball_bytes));
    let exchange = RecordingExchange::new(tarball_bytes.clone());
    assert!(!work.path().join("stuff-state/npm").exists(), "the test started with npm state");

    let (path, marker) = decoy_path(work.path());
    let environment = environment(work.path(), &fake, &path);
    let outcome = stuff::publish::npm::publish_with_exchange(
        &NpmPublish {
            lockfile: lockfile.to_string_lossy().into_owned(),
            project: "demo".to_string(),
        },
        Options::default(),
        &environment,
        &exchange,
    )
    .unwrap();
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert!(!marker.exists(), "an mynpm child process was spawned");

    let requests = exchange.requests();
    assert!(
        requests.iter().any(|url| url == NETWORK_TARBALL),
        "the tarball was never requested: {requests:?}"
    );
    assert!(
        requests.iter().any(|url| url == NETWORK_PACKUMENT),
        "the packument was never requested: {requests:?}"
    );

    let digest = lower_hex(Sha512::digest(&tarball_bytes));
    assert!(
        work.path()
            .join("stuff-state/npm/objects/sha512")
            .join(format!("{digest}.tgz"))
            .is_file(),
        "the acquired tarball was not stored in state"
    );

    let generation = String::from_utf8(remote_body(&fake, "current").unwrap()).unwrap();
    let manifest =
        remote_body(&fake, &format!("generations/{generation}/manifest.json")).unwrap();
    let text = String::from_utf8(manifest).unwrap();
    assert!(text.contains(NETWORK_NAME), "{text}");
    assert!(text.contains("retained-demo"), "{text}");
}

#[test]
fn a_package_that_brings_its_dependencies_along_is_mirrored() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let tarball_bytes = tarball(NETWORK_NAME, NETWORK_VERSION);
    let lockfile = network_lockfile(work.path(), &integrity(&tarball_bytes));
    let text = fs::read_to_string(&lockfile).unwrap();
    let inner = format!("}},\"node_modules/{NETWORK_NAME}/node_modules/inner\":{{\"version\":\"1.0.0\",\"inBundle\":true,\"license\":\"MIT\"}}}}}}");
    fs::write(&lockfile, format!("{}{inner}", text.strip_suffix("}}}").unwrap())).unwrap();
    let outcome = stuff::publish::npm::publish_with_exchange(
        &NpmPublish { lockfile: lockfile.to_string_lossy().into_owned(), project: "demo".to_string() },
        Options::default(),
        &environment(work.path(), &fake, &std::env::var("PATH").unwrap()),
        &RecordingExchange::new(tarball_bytes),
    )
    .unwrap();
    assert_eq!(outcome.packages, [format!("{NETWORK_NAME}@{NETWORK_VERSION}")]);
}

#[test]
fn a_lockfile_that_cannot_be_published_does_not_block_later_publishes() {
    let git = "{\"name\":\"demo\",\"version\":\"1.0.0\",\"lockfileVersion\":3,\"requires\":true,\"packages\":{\"\":{\"name\":\"demo\",\"version\":\"1.0.0\",\"dependencies\":{\"forked\":\"github:example/forked\"}},\"node_modules/forked\":{\"version\":\"1.0.0\",\"resolved\":\"git+ssh://git@github.com/example/forked.git#0123456789abcdef0123456789abcdef01234567\"}}}";
    let missing = integrity(&tarball(NETWORK_NAME, NETWORK_VERSION));
    for (reason, lock) in [("a git dependency", Some(git)), ("a package that upstream does not serve", None)] {
        let fake = FakeS3::start_verified();
        let work = tempfile::tempdir().unwrap();
        live_with_retained(work.path(), &fake);
        let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
        let publish = |lockfile: &Path, project: &str| {
            stuff::publish::npm::publish_with_exchange(
                &NpmPublish { lockfile: lockfile.to_string_lossy().into_owned(), project: project.to_string() },
                Options::default(),
                &environment,
                &UnreachableExchange,
            )
        };
        let refused = network_lockfile(work.path(), &missing);
        if let Some(text) = lock {
            fs::write(&refused, text).unwrap();
        }
        let first = publish(&refused, "refused").unwrap_err();
        assert_eq!(publish(&refused, "refused").unwrap_err().to_string(), first.to_string());

        let outcome = publish(Path::new(LOCK_FIXTURE), "good")
            .unwrap_or_else(|error| panic!("{reason} still blocks another project: {error}"));
        assert_eq!(outcome.registry, Registry::Npm);
    }
}

#[test]
fn publish_matches_the_library_and_retains_the_live_packages() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let (live_site, live_generation) = build_live(
        work.path(),
        &[
            ("flatdemo", "1.2.3", fs::read(TARBALL_FIXTURE).unwrap()),
            ("retained-demo", "1.0.0", tarball("retained-demo", "1.0.0")),
        ],
    );
    seed_bucket(&fake, &live_site, &live_generation);

    let lockfile = PathBuf::from(LOCK_FIXTURE);
    let direct = direct_generation(work.path(), &fake, &lockfile);
    assert_ne!(direct, live_generation);

    let (path, marker) = decoy_path(work.path());
    let environment = environment(work.path(), &fake, &path);

    let outcome = stuff::publish::run(request(&lockfile, false), &environment).unwrap();
    assert_eq!(outcome.registry, Registry::Npm);
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert!(!marker.exists(), "an mynpm child process was spawned");

    assert_eq!(
        remote_body(&fake, "current").unwrap(),
        direct.as_bytes(),
        "the promoted generation id differs from the library publish"
    );
    compare_generation(&fake, &direct, &work.path().join("direct-site"));

    let manifest = remote_body(&fake, &format!("generations/{direct}/manifest.json")).unwrap();
    let text = String::from_utf8(manifest).unwrap();
    assert!(text.contains("\"flatdemo\""), "{text}");
    assert!(text.contains("\"retained-demo\""), "{text}");

    let second = stuff::publish::run(request(&lockfile, false), &environment).unwrap();
    assert_eq!(second.status, Status::Unchanged, "{second:?}");
    assert!(!marker.exists(), "an mynpm child process was spawned");
    assert_eq!(
        remote_body(&fake, "current").unwrap(),
        direct.as_bytes(),
        "the unchanged publish moved the current generation"
    );
}

#[test]
fn publish_without_local_state_keeps_the_live_packages() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let (live_site, live_generation) = build_live(
        work.path(),
        &[
            ("flatdemo", "1.2.3", fs::read(TARBALL_FIXTURE).unwrap()),
            ("retained-demo", "1.0.0", tarball("retained-demo", "1.0.0")),
        ],
    );
    seed_bucket(&fake, &live_site, &live_generation);

    let lockfile = PathBuf::from(LOCK_FIXTURE);
    let state = work.path().join("stuff-state");
    let (path, marker) = decoy_path(work.path());
    let environment = environment(work.path(), &fake, &path);
    assert!(!state.join("npm").exists(), "the test started with local mynpm state");

    let outcome = stuff::publish::run(request(&lockfile, false), &environment).unwrap();
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert!(!marker.exists(), "an mynpm child process was spawned");

    let promoted = remote_body(&fake, "current").unwrap();
    let generation = String::from_utf8(promoted).unwrap();
    let manifest =
        remote_body(&fake, &format!("generations/{generation}/manifest.json")).unwrap();
    let text = String::from_utf8(manifest).unwrap();
    assert!(text.contains("\"flatdemo\""), "{text}");
    assert!(text.contains("\"retained-demo\""), "{text}");

    let second = stuff::publish::run(request(&lockfile, false), &environment).unwrap();
    assert_eq!(second.status, Status::Unchanged, "{second:?}");
}

#[test]
fn an_npm_dry_run_leaves_local_state_and_remote_unchanged() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let (live_site, live_generation) = build_live(
        work.path(),
        &[
            ("flatdemo", "1.2.3", fs::read(TARBALL_FIXTURE).unwrap()),
            ("retained-demo", "1.0.0", tarball("retained-demo", "1.0.0")),
        ],
    );
    seed_bucket(&fake, &live_site, &live_generation);

    let lockfile = PathBuf::from(LOCK_FIXTURE);
    let (path, marker) = decoy_path(work.path());
    let environment = environment(work.path(), &fake, &path);
    let first = stuff::publish::run(request(&lockfile, false), &environment).unwrap();
    assert_eq!(first.status, Status::Published, "{first:?}");
    assert!(!marker.exists(), "an mynpm child process was spawned");

    let state = work.path().join("stuff-state");
    let site = work.path().join("stuff-cache/npm/site");
    let state_before = tree(&state);
    let site_before = tree(&site);
    let remote_before = remote_snapshot(&fake);
    let requests_before = fake.requests().len();
    let conditions_before = fake.put_conditions().len();
    assert!(!state_before.is_empty(), "the first publish wrote no local state");
    assert!(!site_before.is_empty(), "the first publish wrote no local site");

    let dry = stuff::publish::run(request(&lockfile, true), &environment).unwrap();
    assert_eq!(dry.registry, Registry::Npm);

    assert_eq!(tree(&state), state_before, "the dry run changed local state");
    assert_eq!(tree(&site), site_before, "the dry run changed the local site");
    assert_eq!(remote_snapshot(&fake), remote_before, "the dry run changed the remote");
    assert_eq!(fake.put_conditions().len(), conditions_before);
    assert_eq!(mutation_count(&fake, requests_before), 0, "the dry run mutated the remote");
    assert!(!marker.exists(), "an mynpm child process was spawned");
}

const FIRST_PARTY: &str = "@scope/ui";

fn pack(work: &Path, label: &str, name: &str, version: &str, index: &[u8]) -> (String, Vec<u8>) {
    let bytes = tarball_with(name, version, index);
    let path = work.join(format!("{label}.tgz"));
    fs::write(&path, &bytes).unwrap();
    (path.to_string_lossy().into_owned(), bytes)
}

fn tarball_request(paths: &[&str], dry_run: bool) -> Request {
    Request::Publish {
        request: PublishRequest::NpmTarballs(paths.iter().map(|path| path.to_string()).collect()),
        options: Options {
            dry_run,
            ..Options::default()
        },
    }
}

fn current_file(fake: &FakeS3, relative: &str) -> Option<Vec<u8>> {
    let generation = String::from_utf8(remote_body(fake, "current")?).unwrap();
    remote_body(fake, &format!("generations/{generation}/{relative}"))
}

fn packument(fake: &FakeS3, name: &str) -> Value {
    let body = current_file(fake, name).unwrap_or_else(|| panic!("no packument for {name}"));
    deser_json::from_str(std::str::from_utf8(&body).unwrap()).unwrap()
}

fn live_with_retained(work: &Path, fake: &FakeS3) -> String {
    let (live_site, live_generation) = build_live(
        work,
        &[
            ("flatdemo", "1.2.3", fs::read(TARBALL_FIXTURE).unwrap()),
            ("retained-demo", "1.0.0", tarball("retained-demo", "1.0.0")),
        ],
    );
    seed_bucket(fake, &live_site, &live_generation);
    live_generation
}

#[test]
fn a_first_party_scoped_package_is_hosted_beside_the_mirror() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (path, bytes) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());

    let outcome = stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap();
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert_eq!(outcome.packages, vec!["@scope/ui@0.1.0".to_string()]);

    let document = packument(&fake, FIRST_PARTY);
    let map = document.as_map().unwrap();
    assert_eq!(map.get("name").and_then(|v| v.as_str()), Some(FIRST_PARTY));
    let tags = map.get("dist-tags").and_then(|v| v.as_map()).unwrap();
    assert_eq!(tags.get("latest").and_then(|v| v.as_str()), Some("0.1.0"));
    let version = map.get("versions").and_then(|v| v.as_map()).unwrap().get("0.1.0").unwrap();
    let version = version.as_map().unwrap();
    assert_eq!(version.get("description").and_then(|v| v.as_str()), Some("first party"));
    assert!(version.get("scripts").is_none(), "scripts must not reach the packument");
    assert!(version.get("peerDependencies").is_some());
    let dist = version.get("dist").and_then(|v| v.as_map()).unwrap();
    assert_eq!(dist.get("integrity").and_then(|v| v.as_str()), Some(integrity(&bytes).as_str()));
    let digest = lower_hex(Sha512::digest(&bytes));
    assert_eq!(
        dist.get("tarball").and_then(|v| v.as_str()),
        Some(format!("https://npm.17166969.xyz/current/-/tarballs/{digest}.tgz").as_str())
    );
    assert!(
        fake.state().iter().any(|object| object.bucket == BUCKET && object.body == bytes),
        "the tarball was not uploaded"
    );
    for retained in ["flatdemo", "retained-demo"] {
        assert!(current_file(&fake, retained).is_some(), "{retained} was dropped");
    }
}

#[test]
fn republishing_identical_bytes_changes_nothing_and_new_versions_append() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (first, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    stuff::publish::run(tarball_request(&[&first], false), &environment).unwrap();
    let promoted = remote_body(&fake, "current").unwrap();
    let before = remote_snapshot(&fake);
    let requests_before = fake.requests().len();

    let again = stuff::publish::run(tarball_request(&[&first], false), &environment).unwrap();
    assert_eq!(again.status, Status::Unchanged, "{again:?}");
    assert!(again.packages.is_empty(), "{again:?}");
    assert_eq!(remote_body(&fake, "current").unwrap(), promoted);
    assert_eq!(remote_snapshot(&fake), before);
    assert_eq!(mutation_count(&fake, requests_before), 0);

    let (second, _) = pack(work.path(), "ui-2", FIRST_PARTY, "0.2.0", b"export const two = 2;");
    let appended = stuff::publish::run(tarball_request(&[&second], false), &environment).unwrap();
    assert_eq!(appended.status, Status::Published, "{appended:?}");
    let document = packument(&fake, FIRST_PARTY);
    let map = document.as_map().unwrap();
    let versions = map.get("versions").and_then(|v| v.as_map()).unwrap();
    assert!(versions.get("0.1.0").is_some() && versions.get("0.2.0").is_some());
    let tags = map.get("dist-tags").and_then(|v| v.as_map()).unwrap();
    assert_eq!(tags.get("latest").and_then(|v| v.as_str()), Some("0.2.0"));
    let time = map.get("time").and_then(|v| v.as_map()).unwrap();
    assert!(time.get("0.1.0").is_some() && time.get("0.2.0").is_some());
}

#[test]
fn versions_published_together_tag_the_highest_stable_one_as_latest() {
    for order in [["0.9.0", "0.10.0", "0.11.0-rc.1"], ["0.11.0-rc.1", "0.10.0", "0.9.0"]] {
        let fake = FakeS3::start_verified();
        let work = tempfile::tempdir().unwrap();
        live_with_retained(work.path(), &fake);
        let packs = order.map(|version| pack(work.path(), version, FIRST_PARTY, version, version.as_bytes()).0);
        let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
        let request = tarball_request(&packs.each_ref().map(String::as_str), false);
        let outcome = stuff::publish::run(request, &environment).unwrap();
        assert_eq!(outcome.status, Status::Published, "{outcome:?}");
        let document = packument(&fake, FIRST_PARTY);
        let map = document.as_map().unwrap();
        assert_eq!(map.get("versions").and_then(|v| v.as_map()).unwrap().len(), 3);
        let tags = map.get("dist-tags").and_then(|v| v.as_map()).unwrap();
        assert_eq!(tags.get("latest").and_then(|v| v.as_str()), Some("0.10.0"), "published as {order:?}");
    }
}

#[test]
fn different_bytes_for_a_published_first_party_version_conflict() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (first, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    stuff::publish::run(tarball_request(&[&first], false), &environment).unwrap();
    let before = remote_snapshot(&fake);
    let requests_before = fake.requests().len();

    let (changed, _) = pack(work.path(), "ui-changed", FIRST_PARTY, "0.1.0", b"export const x = 1;");
    let error = stuff::publish::run(tarball_request(&[&changed], false), &environment).unwrap_err();
    assert_eq!(error.exit_code(), 3, "{error}");
    assert_eq!(remote_snapshot(&fake), before);
    assert_eq!(mutation_count(&fake, requests_before), 0);
}

#[test]
fn a_first_party_name_cannot_reuse_a_mirrored_name() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (path, _) = pack(work.path(), "clash", "retained-demo", "9.0.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    let before = remote_snapshot(&fake);

    let error = stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap_err();
    assert_eq!(error.exit_code(), 3, "{error}");
    assert!(error.to_string().contains("mirror"), "{error}");
    assert_eq!(remote_snapshot(&fake), before);
}

#[test]
fn first_party_packages_survive_a_later_mirror_publish() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (path, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap();

    let mirrored = stuff::publish::run(request(&PathBuf::from(LOCK_FIXTURE), false), &environment).unwrap();
    assert_ne!(mirrored.status, Status::Conflict, "{mirrored:?}");
    let document = packument(&fake, FIRST_PARTY);
    let versions = document.as_map().unwrap().get("versions").and_then(|v| v.as_map()).unwrap();
    assert!(versions.get("0.1.0").is_some());
    for retained in ["flatdemo", "retained-demo"] {
        assert!(current_file(&fake, retained).is_some(), "{retained} was dropped");
    }
    let generation = String::from_utf8(remote_body(&fake, "current").unwrap()).unwrap();
    let manifest = remote_body(&fake, &format!("generations/{generation}/manifest.json")).unwrap();
    assert!(String::from_utf8(manifest).unwrap().contains("\"firstParty\": true"));

    let again = stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap();
    assert_eq!(again.status, Status::Unchanged, "{again:?}");

    stuff::publish::run(
        Request::Republish {
            registry: Registry::Npm,
            allow_drops: false,
            options: Options::default(),
            manifest: None,
        },
        &environment,
    )
    .unwrap();
    assert!(packument(&fake, FIRST_PARTY).as_map().is_some());
}

#[test]
fn a_lockfile_cannot_mirror_another_version_of_a_first_party_name() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (path, _) = pack(work.path(), "network", NETWORK_NAME, "1.0.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap();

    let upstream = tarball(NETWORK_NAME, NETWORK_VERSION);
    let lockfile = network_lockfile(work.path(), &integrity(&upstream));
    let exchange = RecordingExchange::new(upstream);
    let error = stuff::publish::npm::publish_with_exchange(
        &NpmPublish {
            lockfile: lockfile.to_string_lossy().into_owned(),
            project: "demo".to_string(),
        },
        Options::default(),
        &environment,
        &exchange,
    )
    .unwrap_err();
    assert_eq!(error.exit_code(), 3, "{error}");
    assert!(exchange.requests().is_empty(), "{:?}", exchange.requests());
}

#[test]
fn a_first_party_dry_run_plans_without_touching_state_or_remote() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (path, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    let state = work.path().join("stuff-state");
    let before = remote_snapshot(&fake);
    let requests_before = fake.requests().len();

    let dry = stuff::publish::run(tarball_request(&[&path], true), &environment).unwrap();
    assert!(dry.dry_run);
    assert_eq!(dry.packages, vec!["@scope/ui@0.1.0".to_string()]);
    assert_eq!(remote_snapshot(&fake), before);
    assert_eq!(mutation_count(&fake, requests_before), 0);
    assert!(tree(&state).is_empty(), "the dry run wrote local state");
}

#[test]
fn a_first_party_tarball_publishes_into_an_empty_bucket() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let (path, _) = pack(work.path(), "ui-boot", FIRST_PARTY, "0.1.0", b"export {};");
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());

    let published = stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap();
    assert_eq!(published.packages, vec!["@scope/ui@0.1.0".to_string()]);
    assert!(!published.generation.is_empty());
    assert!(published.uploaded_objects > 0);

    let again = stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap();
    assert!(again.packages.is_empty());
    assert_eq!(again.uploaded_objects, 0);
}

fn local_object(work: &Path, bytes: &[u8]) -> PathBuf {
    let objects = work.join("stuff-state/npm/objects/sha512");
    fs::create_dir_all(&objects).unwrap();
    objects.join(format!("{}.tgz", lower_hex(Sha512::digest(bytes))))
}

/// Leaves a tarball as a publish that was stopped while it wrote it.
fn cut_object(work: &Path, bytes: &[u8]) -> PathBuf {
    let object = local_object(work, bytes);
    fs::write(&object, &bytes[..bytes.len() / 2]).unwrap();
    object
}

#[test]
fn a_first_party_tarball_cut_by_a_stopped_publish_is_published_whole() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let (path, bytes) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let object = cut_object(work.path(), &bytes);
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());

    let outcome = stuff::publish::run(tarball_request(&[&path], false), &environment).unwrap();
    assert_eq!(outcome.packages, vec!["@scope/ui@0.1.0".to_string()]);
    let key = format!("tarballs/{}.tgz", lower_hex(Sha512::digest(&bytes)));
    assert_eq!(remote_body(&fake, &key).unwrap(), bytes, "a cut tarball was published");
    assert_eq!(fs::read(&object).unwrap(), bytes);
}

#[test]
fn mirrored_tarballs_cut_by_a_stopped_publish_are_fetched_again() {
    let mirrored = [fs::read(TARBALL_FIXTURE).unwrap(), tarball("retained-demo", "1.0.0")];
    for first_party in [false, true] {
        let fake = FakeS3::start_verified();
        let work = tempfile::tempdir().unwrap();
        live_with_retained(work.path(), &fake);
        let objects = mirrored.each_ref().map(|bytes| cut_object(work.path(), bytes));
        let (path, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
        let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());

        let request = if first_party {
            tarball_request(&[&path], false)
        } else {
            request(&PathBuf::from(LOCK_FIXTURE), false)
        };
        let outcome = stuff::publish::run(request, &environment).unwrap();
        assert_eq!(outcome.status, Status::Published, "{outcome:?}");
        for (object, bytes) in objects.iter().zip(&mirrored) {
            assert_eq!(&fs::read(object).unwrap(), bytes, "{}", object.display());
        }
    }
}

#[test]
fn a_whole_tarball_is_kept_and_an_unfinished_write_is_removed() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let retained = tarball("retained-demo", "1.0.0");
    let object = local_object(work.path(), &retained);
    fs::write(&object, &retained).unwrap();
    let inode = fs::metadata(&object).unwrap().ino();
    let unfinished = object.with_file_name(".tmp.1.1.retained.tgz");
    fs::write(&unfinished, b"cut").unwrap();
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());

    stuff::publish::run(request(&PathBuf::from(LOCK_FIXTURE), false), &environment).unwrap();
    assert_eq!(fs::metadata(&object).unwrap().ino(), inode, "a whole tarball was replaced");
    assert!(!unfinished.exists());
}

#[test]
fn a_shared_tarball_that_does_not_match_its_name_stops_the_publish() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let retained = tarball("retained-demo", "1.0.0");
    let key = format!("tarballs/{}.tgz", lower_hex(Sha512::digest(&retained)));
    fake.seed(BUCKET, &key, &retained[..retained.len() / 2], "application/octet-stream");
    let current = remote_body(&fake, "current").unwrap();
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());

    let error = stuff::publish::run(request(&PathBuf::from(LOCK_FIXTURE), false), &environment).unwrap_err();
    assert_eq!(error.exit_code(), 4, "{error}");
    assert!(error.to_string().contains(&key), "{error}");
    assert_eq!(remote_body(&fake, "current").unwrap(), current);
    assert!(!local_object(work.path(), &retained).exists());
}

struct Damaged {
    fake: FakeS3,
    work: tempfile::TempDir,
    whole: Vec<u8>,
    key: String,
    original: String,
}

/// A store whose copy of `retained-demo` was cut after its publication, and the original beside it.
fn damaged_store(fake: FakeS3) -> Damaged {
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let whole = tarball("retained-demo", "1.0.0");
    let key = format!("tarballs/{}.tgz", lower_hex(Sha512::digest(&whole)));
    fake.seed(BUCKET, &key, &whole[..whole.len() / 2], "application/octet-stream");
    let original = work.path().join("retained-demo-1.0.0.tgz");
    fs::write(&original, &whole).unwrap();
    let original = original.to_string_lossy().into_owned();
    Damaged { fake, work, whole, key, original }
}

fn repair(work: &Path, variables: &[(&str, &str)], arguments: &[&str]) -> (i32, String, String) {
    let output = std::process::Command::new(env!("CARGO_BIN_EXE_stuff"))
        .env_clear()
        .env("STUFF_CACHE_HOME", work.join("stuff-cache"))
        .env("STUFF_STATE_HOME", work.join("stuff-state"))
        .env("STUFF_CONFIG_HOME", work.join("stuff-config"))
        .envs(variables.iter().copied())
        .args(["repair", "npm"])
        .args(arguments)
        .output()
        .unwrap();
    (
        output.status.code().unwrap(),
        String::from_utf8(output.stdout).unwrap(),
        String::from_utf8(output.stderr).unwrap(),
    )
}

fn direct(fake: &FakeS3) -> [(&'static str, &str); 3] {
    [
        ("R2_S3_ENDPOINT", fake.base_url()),
        ("R2_S3_ACCESS_KEY_ID", ACCESS_KEY),
        ("R2_S3_SECRET_ACCESS_KEY", SECRET_KEY),
    ]
}

#[test]
fn repair_restores_a_cut_shared_tarball_and_the_next_publish_passes() {
    let Damaged { fake, work, whole, key, original } = damaged_store(FakeS3::start_verified());
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    let publish = || stuff::publish::run(request(&PathBuf::from(LOCK_FIXTURE), false), &environment);
    assert_eq!(publish().unwrap_err().exit_code(), 4);
    let before = remote_snapshot(&fake);

    let (code, stdout, stderr) =
        repair(work.path(), &direct(&fake), &[&key, "--original", &original, "--dry-run"]);
    assert_eq!((code, stderr.as_str()), (0, ""));
    assert_eq!(stdout, format!("npm repaired (dry run) {key} uploaded {} bytes\n", whole.len()));
    assert_eq!(remote_snapshot(&fake), before, "the dry run changed the store");

    let requests_before = fake.requests().len();
    let (code, stdout, stderr) = repair(work.path(), &direct(&fake), &[&key, "--original", &original, "--json"]);
    assert_eq!((code, stderr.as_str()), (0, ""));
    assert_eq!(
        stdout,
        format!(
            "{{\"registry\":\"npm\",\"object\":\"{key}\",\"status\":\"repaired\",\"dry_run\":false,\"uploaded_bytes\":{},\"recorded_damaged\":[]}}\n",
            whole.len()
        )
    );
    assert_eq!(remote_body(&fake, &key).unwrap(), whole);
    assert_eq!(mutation_count(&fake, requests_before), 1);
    let others = |objects: Vec<(String, String, u64, String, Vec<u8>)>| -> Vec<_> {
        objects.into_iter().filter(|object| object.1 != key).collect()
    };
    assert_eq!(others(remote_snapshot(&fake)), others(before), "another object changed");

    assert_eq!(publish().unwrap().status, Status::Published);
}

#[test]
fn repair_restores_a_tarball_whose_recorded_etag_still_names_the_whole_one() {
    let Damaged { fake, work, whole, key, original } = damaged_store(FakeS3::start_verified());
    let whole_etag = md5_etag(&whole);
    fake.seed_with_etag(BUCKET, &key, &whole[..whole.len() / 2], &whole_etag);

    let (code, _, stderr) = repair(work.path(), &direct(&fake), &[&key, "--original", &original]);
    assert_eq!((code, stderr.as_str()), (0, ""));
    assert_eq!(remote_body(&fake, &key).unwrap(), whole);
}

#[test]
fn repair_refuses_what_is_not_the_original_and_leaves_a_whole_or_missing_object_alone() {
    let Damaged { fake, work, whole, key, original } = damaged_store(FakeS3::start_verified());
    let (other, _) = pack(work.path(), "other", "retained-demo", "1.0.0", b"export {};");
    let absent_bytes = tarball("absent", "1.0.0");
    let absent = work.path().join("absent.tgz");
    fs::write(&absent, &absent_bytes).unwrap();
    let absent = absent.to_string_lossy().into_owned();
    let absent_key = format!("tarballs/{}.tgz", lower_hex(Sha512::digest(&absent_bytes)));
    let whole_key = format!("tarballs/{}.tgz", lower_hex(Sha512::digest(fs::read(TARBALL_FIXTURE).unwrap())));
    let before = remote_snapshot(&fake);

    for (object, file, code, message) in [
        (key.as_str(), other.as_str(), 4, "is not the original of"),
        (absent_key.as_str(), absent.as_str(), 2, "the store has no"),
        ("current", original.as_str(), 2, "is not a shared npm tarball"),
        (key.as_str(), "/nonexistent/original.tgz", 2, "could not read"),
    ] {
        let (actual, stdout, stderr) = repair(work.path(), &direct(&fake), &[object, "--original", file]);
        assert_eq!((actual, stdout.as_str()), (code, ""), "{object} {file}: {stderr}");
        assert!(stderr.contains(message), "{stderr}");
    }
    let (code, stdout, stderr) =
        repair(work.path(), &direct(&fake), &[&whole_key, "--original", TARBALL_FIXTURE]);
    assert_eq!((code, stderr.as_str()), (0, ""));
    assert_eq!(stdout, format!("npm unchanged {whole_key} uploaded 0 bytes\n"));
    assert_eq!(remote_snapshot(&fake), before);
    assert_eq!(mutation_count(&fake, 0), 0);
    assert_ne!(remote_body(&fake, &key).unwrap(), whole);
}

#[test]
fn repair_names_the_generations_that_recorded_the_damaged_copy() {
    let Damaged { fake, work, whole, key, original } = damaged_store(FakeS3::start_verified());
    let current = String::from_utf8(remote_body(&fake, "current").unwrap()).unwrap();
    let cut = &whole[..whole.len() / 2];
    for (generation, body) in [("recorded-cut", cut), ("recorded-whole", &whole[..])] {
        let manifest = format!(
            "{{\"objects\":[{{\"etag\":\"{}\",\"key\":\"{key}\",\"size\":{}}}],\"schemaVersion\":1}}",
            md5_etag(body).trim_matches('"'),
            body.len()
        );
        fake.seed(BUCKET, &format!("manifests/{generation}.json"), manifest.as_bytes(), "application/json");
    }

    for dry_run in [true, false] {
        let mut arguments = vec![key.as_str(), "--original", &original];
        if dry_run {
            arguments.push("--dry-run");
        }
        let (code, stdout, stderr) = repair(work.path(), &direct(&fake), &arguments);
        assert_eq!(code, 0, "{stderr}");
        assert_eq!(stdout.lines().count(), 2, "{stdout}");
        assert!(stdout.contains("npm generation recorded-cut records the damaged copy"), "{stdout}");
    }
    assert_eq!(remote_body(&fake, "current").unwrap(), current.as_bytes());
}

/// The publishing service: a coordinator that grants one lease, and a gateway that writes only under it.
struct Service {
    endpoint: String,
    seen: Arc<Mutex<Vec<String>>>,
}

const LEASE: &str = "lease-1";

/// `replaces` says whether this gateway honors `If-Match`, or only ever creates an object.
fn publishing_service(fake: &Arc<FakeS3>, replaces: bool) -> Service {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let (log, store) = (Arc::clone(&seen), Arc::clone(fake));
    std::thread::spawn(move || {
        for socket in listener.incoming() {
            let mut socket = socket.unwrap();
            let (method, path, headers, body) = read_http(&mut socket);
            let header = |name: &str| headers.iter().find(|(key, _)| key == name).map(|(_, value)| value.as_str());
            if let Some(operation) = path.strip_prefix("/_publication/npm/") {
                log.lock().unwrap().push(operation.to_string());
                write_http(&mut socket, 200, &[], format!("{{\"token\":\"{LEASE}\",\"revision\":7}}").as_bytes());
                continue;
            }
            let object = path.strip_prefix("/_s3").unwrap();
            let reply = if method == "PUT" {
                log.lock().unwrap().push("put".to_string());
                if header("x-amz-security-token") != Some(LEASE) {
                    write_http(&mut socket, 403, &[], b"forbidden");
                    continue;
                }
                let condition = header("if-match").unwrap();
                let conditions: &[(&str, &str)] =
                    if replaces { &[("if-match", condition)] } else { &[("if-none-match", "*")] };
                store.put_with_headers(object, &body, conditions)
            } else {
                store.get(object)
            };
            let etag = reply.header("etag").unwrap_or_default().to_string();
            write_http(&mut socket, reply.status, &[("etag", &etag)], &reply.body);
        }
    });
    Service { endpoint, seen }
}

fn read_http(socket: &mut TcpStream) -> (String, String, Vec<(String, String)>, Vec<u8>) {
    let mut reader = BufReader::new(socket.try_clone().unwrap());
    let mut line = String::new();
    reader.read_line(&mut line).unwrap();
    let mut words = line.split_whitespace().map(str::to_string);
    let (method, path) = (words.next().unwrap(), words.next().unwrap());
    let mut headers = Vec::new();
    loop {
        line.clear();
        reader.read_line(&mut line).unwrap();
        let Some((name, value)) = line.trim_end().split_once(':') else { break };
        headers.push((name.to_ascii_lowercase(), value.trim().to_string()));
    }
    let length = headers.iter().find(|(name, _)| name == "content-length").map_or(0, |(_, value)| value.parse().unwrap());
    let mut body = vec![0; length];
    reader.read_exact(&mut body).unwrap();
    (method, path, headers, body)
}

fn write_http(socket: &mut TcpStream, status: u16, headers: &[(&str, &str)], body: &[u8]) {
    let headers: String = headers.iter().map(|(name, value)| format!("{name}: {value}\r\n")).collect();
    write!(socket, "HTTP/1.1 {status} Reply\r\n{headers}content-length: {}\r\nconnection: close\r\n\r\n", body.len()).unwrap();
    socket.write_all(body).unwrap();
}

#[test]
fn repair_writes_under_the_coordinators_lease_and_reports_a_gateway_that_never_replaces() {
    for replaces in [true, false] {
        let Damaged { fake, work, whole, key, original } = damaged_store(FakeS3::start());
        let fake = Arc::new(fake);
        let service = publishing_service(&fake, replaces);
        let variables = [
            ("STUFF_COORDINATOR_URL", service.endpoint.as_str()),
            ("STUFF_COORDINATOR_TOKEN", "service"),
            ("STUFF_S3_ACCESS_KEY_ID", ACCESS_KEY),
            ("STUFF_S3_SECRET_ACCESS_KEY", SECRET_KEY),
        ];

        let (code, _, stderr) =
            repair(work.path(), &variables, &[&key, "--original", &original, "--dry-run"]);
        assert_eq!(code, 0, "{stderr}");
        assert!(service.seen.lock().unwrap().is_empty(), "the dry run took a lease");

        let (code, stdout, stderr) = repair(work.path(), &variables, &[&key, "--original", &original]);
        assert_eq!(*service.seen.lock().unwrap(), ["begin", "put", "abort"], "{stderr}");
        let stored = remote_body(&fake, &key).unwrap();
        if replaces {
            assert_eq!(code, 0, "{stderr}");
            assert_eq!(stored, whole);
        } else {
            assert_eq!((code, stdout.as_str()), (3, ""), "{stderr}");
            assert!(stderr.contains("the store refused to replace"), "{stderr}");
            assert_eq!(stored, whole[..whole.len() / 2]);
        }
    }
}

#[test]
fn repair_waits_for_the_publish_lock() {
    let Damaged { fake, work, whole, key, original } = damaged_store(FakeS3::start_verified());
    let state = work.path().join("stuff-state/npm");
    fs::create_dir_all(&state).unwrap();
    let lock = stuff_store::FileLock::acquire(&state.join("publish.lock"), Duration::from_secs(1)).unwrap();
    std::thread::scope(|scope| {
        let running = scope.spawn(|| repair(work.path(), &direct(&fake), &[&key, "--original", &original]));
        std::thread::sleep(Duration::from_millis(700));
        assert!(!running.is_finished(), "the repair did not wait for the lock");
        assert_eq!(mutation_count(&fake, 0), 0);
        drop(lock);
        assert_eq!(running.join().unwrap().0, 0);
    });
    assert_eq!(remote_body(&fake, &key).unwrap(), whole);
}

struct PlatformPackage {
    name: &'static str,
    os: &'static str,
    cpu: &'static str,
    libc: Option<&'static str>,
    tarball: Vec<u8>,
}

impl PlatformPackage {
    fn new(name: &'static str, os: &'static str, cpu: &'static str, libc: Option<&'static str>) -> Self {
        let mut package = PlatformPackage { name, os, cpu, libc, tarball: Vec::new() };
        let manifest = format!("{{\"name\":\"{name}\",\"version\":\"1.0.0\",{}}}", package.platform_json());
        package.tarball = archive(&manifest, b"module.exports=1;");
        package
    }

    fn tarball_url(&self) -> String {
        format!("https://registry.npmjs.org/{0}/-/{0}-1.0.0.tgz", self.name)
    }

    fn platform_json(&self) -> String {
        let libc = self.libc.map(|libc| format!(",\"libc\":[\"{libc}\"]")).unwrap_or_default();
        format!("\"os\":[\"{}\"],\"cpu\":[\"{}\"]{libc}", self.os, self.cpu)
    }

    fn lock_entry(&self) -> String {
        format!(
            "\"node_modules/{}\":{{\"version\":\"1.0.0\",\"resolved\":\"{}\",\"integrity\":\"{}\",\"optional\":true,{}}}",
            self.name,
            self.tarball_url(),
            integrity(&self.tarball),
            self.platform_json()
        )
    }

    fn packument(&self) -> String {
        format!(
            "{{\"name\":\"{0}\",\"dist-tags\":{{\"latest\":\"1.0.0\"}},\"time\":{{\"1.0.0\":\"2026-11-01T00:00:00.000Z\"}},\"versions\":{{\"1.0.0\":{{\"name\":\"{0}\",\"version\":\"1.0.0\",{1},\"dist\":{{\"tarball\":\"{2}\",\"integrity\":\"{3}\"}}}}}}}}",
            self.name,
            self.platform_json(),
            self.tarball_url(),
            integrity(&self.tarball)
        )
    }
}

struct PlatformExchange {
    packages: Vec<PlatformPackage>,
    requests: Mutex<Vec<String>>,
}

impl PlatformExchange {
    fn requests(&self) -> Vec<String> {
        self.requests.lock().unwrap().clone()
    }
}

impl Exchange for PlatformExchange {
    fn fetch(&self, url: &stuff_url::Url, _max_bytes: u64) -> mynpm::error::Result<FetchedResponse> {
        self.requests.lock().unwrap().push(url.as_str().to_string());
        for package in &self.packages {
            if url.as_str() == package.tarball_url() {
                return Ok(FetchedResponse { status: 200, location: None, retry_after: None, body: package.tarball.clone() });
            }
            if url.as_str() == format!("https://registry.npmjs.org/{}", package.name) {
                return Ok(FetchedResponse { status: 200, location: None, retry_after: None, body: package.packument().into_bytes() });
            }
        }
        Err(mynpm::error::Error::Operation(format!("unexpected upstream request {url}")))
    }
}

fn platform_lockfile(work: &Path, packages: &[PlatformPackage]) -> PathBuf {
    let path = work.join("package-lock.json");
    let dependencies: Vec<String> = packages.iter().map(|package| format!("\"{}\":\"1.0.0\"", package.name)).collect();
    let entries: Vec<String> = packages.iter().map(PlatformPackage::lock_entry).collect();
    let text = format!(
        "{{\"name\":\"demo\",\"version\":\"1.0.0\",\"lockfileVersion\":3,\"requires\":true,\"packages\":{{\"\":{{\"name\":\"demo\",\"version\":\"1.0.0\",\"optionalDependencies\":{{{}}}}},{}}}}}",
        dependencies.join(","),
        entries.join(",")
    );
    fs::write(&path, text).unwrap();
    path
}

fn manifest_names(fake: &FakeS3, field: &str) -> Vec<String> {
    let generation = String::from_utf8(remote_body(fake, "current").unwrap()).unwrap();
    let body = remote_body(fake, &format!("generations/{generation}/manifest.json")).unwrap();
    let manifest: Value = deser_json::from_str(std::str::from_utf8(&body).unwrap()).unwrap();
    let records = manifest.as_map().and_then(|map| map.get(field)).and_then(|value| value.as_seq());
    let mut names: Vec<String> = records
        .map(|records| {
            records
                .iter()
                .filter_map(|record| record.as_map()?.get("name")?.as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default();
    names.sort();
    names
}

#[test]
fn packages_for_platforms_outside_the_floor_are_never_downloaded() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let (live_site, live_generation) =
        build_live(work.path(), &[("retained-demo", "1.0.0", tarball("retained-demo", "1.0.0"))]);
    seed_bucket(&fake, &live_site, &live_generation);

    let packages = vec![
        PlatformPackage::new("native-linux-x64-musl", "linux", "x64", Some("musl")),
        PlatformPackage::new("native-linux-arm64-musl", "linux", "arm64", Some("musl")),
        PlatformPackage::new("native-darwin-arm64", "darwin", "arm64", None),
        PlatformPackage::new("native-linux-x64-gnu", "linux", "x64", Some("glibc")),
        PlatformPackage::new("native-linux-arm64-gnu", "linux", "arm64", Some("glibc")),
        PlatformPackage::new("native-darwin-x64", "darwin", "x64", None),
        PlatformPackage::new("native-win32-x64", "win32", "x64", None),
    ];
    let lockfile = platform_lockfile(work.path(), &packages);
    let exchange = PlatformExchange { packages, requests: Mutex::new(Vec::new()) };
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    let outcome = stuff::publish::npm::publish_with_exchange(
        &NpmPublish { lockfile: lockfile.to_string_lossy().into_owned(), project: "demo".to_string() },
        Options::default(),
        &environment,
        &exchange,
    )
    .unwrap();
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");

    let requests = exchange.requests();
    let downloaded: Vec<&str> = exchange
        .packages
        .iter()
        .filter(|package| requests.contains(&package.tarball_url()))
        .map(|package| package.name)
        .collect();
    assert_eq!(downloaded, ["native-linux-x64-musl", "native-linux-arm64-musl", "native-darwin-arm64"], "{requests:?}");
    assert_eq!(
        manifest_names(&fake, "artifacts"),
        ["native-darwin-arm64", "native-linux-arm64-musl", "native-linux-x64-musl", "retained-demo"]
    );
    assert_eq!(
        manifest_names(&fake, "metadataOnly"),
        ["native-darwin-x64", "native-linux-arm64-gnu", "native-linux-x64-gnu", "native-win32-x64"]
    );
}

fn legacy_library() -> mynpm::config::Config {
    use mynpm::config::{DarwinTarget, LinuxTarget, Target};
    let mut library = npm::library_config(&Config::default());
    let node = library.targets[0].node().to_string();
    let darwin = |id: &str, cpu: &str| Target::Darwin(DarwinTarget { id: id.to_string(), cpu: cpu.to_string(), node: node.clone() });
    let linux = |id: &str, cpu: &str, libc: &str| {
        Target::Linux(LinuxTarget { id: id.to_string(), cpu: cpu.to_string(), libc: libc.to_string(), node: node.clone() })
    };
    library.targets = vec![
        darwin("mac-arm64", "arm64"),
        darwin("mac-x64", "x64"),
        linux("linux-x64-gnu", "x64", "glibc"),
        linux("linux-x64-musl", "x64", "musl"),
        linux("linux-arm64-gnu", "arm64", "glibc"),
        linux("linux-arm64-musl", "arm64", "musl"),
    ];
    library
}

fn platform_artifact(package: &PlatformPackage) -> ArtifactRecord {
    let base = artifact(package.name, "1.0.0", &package.tarball);
    let mut value = mynpm::inventory::artifact_to_value(&base).unwrap();
    let text = deser_json::to_string(&value).unwrap().replacen(
        "\"metadata\":{",
        &format!("\"metadata\":{{{},", package.platform_json()),
        1,
    );
    value = deser_json::from_str(&text).unwrap();
    validate_artifact_record(&value).unwrap()
}

#[test]
fn an_inventory_imported_for_retired_targets_publishes_and_keeps_their_packages() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let legacy = legacy_library();
    let retired = PlatformPackage::new("native-linux-x64-gnu", "linux", "x64", Some("glibc"));
    let retired_artifact = platform_artifact(&retired);
    let mut retired_package = package(&retired_artifact);
    retired_package.platform = PlatformConstraints {
        os: Some(vec!["linux".to_string()]),
        cpu: Some(vec!["x64".to_string()]),
        libc: Some(vec!["glibc".to_string()]),
    };
    let legacy_ids: Vec<String> = legacy.targets.iter().map(|target| target.id().to_string()).collect();
    retired_package.targets = legacy_ids.clone();
    let project = ProjectRecord {
        id: "live".to_string(),
        manager: Manager::Npm,
        package_manager_pin: None,
        lockfile_path: "package-lock.json".to_string(),
        lockfile_version: LockfileVersion::Npm(3),
        targets: legacy_ids,
        importers: vec![".".to_string()],
        roots: Vec::new(),
        packages: vec![retired_package],
        snapshot: None,
    };
    let state = work.path().join("stuff-state").join("npm");
    save_inventory(&state, &Inventory { projects: vec![project], artifacts: vec![retired_artifact], metadata_only: Vec::new() })
        .unwrap();
    let objects = state.join("objects").join("sha512");
    fs::create_dir_all(&objects).unwrap();
    fs::write(objects.join(format!("{}.tgz", lower_hex(Sha512::digest(&retired.tarball)))), &retired.tarball).unwrap();
    let live_site = work.path().join("live-site");
    let live = publish_site(&PublishOptions {
        state_directory: &state,
        site_directory: &live_site,
        config: &legacy,
        render_base_url: None,
    })
    .unwrap();
    seed_bucket(&fake, &live_site, &live.generation_id);

    let tarball_bytes = tarball(NETWORK_NAME, NETWORK_VERSION);
    let lockfile = network_lockfile(work.path(), &integrity(&tarball_bytes));
    let exchange = RecordingExchange::new(tarball_bytes);
    let environment = environment(work.path(), &fake, &std::env::var("PATH").unwrap());
    let outcome = stuff::publish::npm::publish_with_exchange(
        &NpmPublish { lockfile: lockfile.to_string_lossy().into_owned(), project: "demo".to_string() },
        Options::default(),
        &environment,
        &exchange,
    )
    .unwrap();
    assert_eq!(outcome.status, Status::Published, "{outcome:?}");
    assert_eq!(manifest_names(&fake, "artifacts"), ["native-linux-x64-gnu", NETWORK_NAME]);
    assert!(manifest_names(&fake, "metadataOnly").is_empty());

    let saved = fs::read_to_string(state.join("inventory.json")).unwrap();
    for target in npm::RETIRED_TARGETS {
        assert!(!saved.contains(&format!("\"{target}\"")), "{target} survived in the saved inventory");
    }
}

/// A second store with everything the first one holds except the marker that names the live generation.
fn store_without_current(fake: &FakeS3) -> FakeS3 {
    let store = FakeS3::start_verified();
    for object in fake.state().iter().filter(|object| object.key != "current") {
        store.seed(&object.bucket, &object.key, &object.body, &object.content_type);
    }
    store
}

#[test]
fn a_publish_refuses_to_replace_a_registry_that_lost_its_live_generation() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    live_with_retained(work.path(), &fake);
    let path = std::env::var("PATH").unwrap();
    let (first, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let promoted = stuff::publish::run(tarball_request(&[&first], false), &environment(work.path(), &fake, &path)).unwrap();

    let store = store_without_current(&fake);
    let environment = environment(work.path(), &store, &path);
    let before = remote_snapshot(&store);
    let (second, _) = pack(work.path(), "ui-2", "@scope/other", "0.1.0", b"export {};");
    for dry_run in [true, false] {
        let error = stuff::publish::run(tarball_request(&[&second], dry_run), &environment)
            .expect_err("the publish replaced the registry with less than it held");
        let text = error.to_string();
        assert!(text.contains(&promoted.generation) && text.contains("stuff rollback npm"), "{text}");
    }
    assert_eq!(remote_snapshot(&store), before, "a refused publish changed the store");

    let rollback = Request::Rollback { registry: Registry::Npm, generation: promoted.generation.clone(), options: Options::default() };
    stuff::publish::run(rollback, &environment).expect("bring the generation back");
    stuff::publish::run(tarball_request(&[&second], false), &environment).expect("publish after the repair");
    for name in ["flatdemo", "retained-demo", FIRST_PARTY, "@scope/other"] {
        assert!(current_file(&store, name).is_some(), "{name} was dropped");
    }
}

fn restore_npm(environment: &Environment, confirm: Option<&str>) -> Result<restore::RestoreOutcome, stuff::publish::PublishError> {
    let request = Restore { confirm: confirm.map(str::to_string), ..Restore::default() };
    restore::run(Registry::Npm, &request, environment)
}

fn sha512(bytes: &[u8]) -> String {
    lower_hex(Sha512::digest(bytes))
}

#[test]
fn a_registry_that_lost_every_object_comes_back_from_the_local_state() {
    let work = tempfile::tempdir().unwrap();
    let lost = FakeS3::start_retry();
    live_with_retained(work.path(), &lost);
    let path = std::env::var("PATH").unwrap();
    let (ui, ui_bytes) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let first = stuff::publish::run(tarball_request(&[&ui], false), &environment(work.path(), &lost, &path)).unwrap();
    let served: Vec<_> = ["flatdemo", "retained-demo", FIRST_PARTY].map(|name| (name, current_file(&lost, name))).into();
    // Two runs that keep their tarballs here and stop before the promotion. They also take the place of the
    // first generation in the local site.
    let (other, other_bytes) = pack(work.path(), "other", "@scope/other", "0.1.0", b"export {};");
    lost.reject_current(4, None);
    stuff::publish::run(tarball_request(&[&other], false), &environment(work.path(), &lost, &path))
        .expect_err("the promotion is refused");
    let network_bytes = tarball(NETWORK_NAME, NETWORK_VERSION);
    let lockfile = network_lockfile(work.path(), &integrity(&network_bytes));
    lost.reject_current(4, None);
    npm::publish_with_exchange(
        &NpmPublish { lockfile: lockfile.to_string_lossy().into_owned(), project: "demo".to_string() },
        Options::default(),
        &environment(work.path(), &lost, &path),
        &RecordingExchange::new(network_bytes.clone()),
    )
    .expect_err("the promotion is refused");
    drop(lost);

    let store = FakeS3::start_retry();
    let environment = environment(work.path(), &store, &path);
    let state = work.path().join("stuff-state/npm");
    let state_before = tree(&state);
    let plan = restore_npm(&environment, None).expect("show the plan");
    assert!(!plan.published && plan.index_complete, "{plan:?}");
    assert_eq!((&plan.promoted, &plan.generation), (&first.generation, &first.generation));
    assert_eq!(plan.restored.native, ["@scope/ui@0.1.0"]);
    assert_eq!(plan.restored.upstream, ["flatdemo@1.2.3", "retained-demo@1.0.0"]);
    assert_eq!(plan.left_out.native, ["@scope/other@0.1.0"]);
    assert_eq!(plan.left_out.upstream, ["network-demo@2.0.0"]);
    assert!(plan.missing.is_empty(), "{plan:?}");

    let error = restore_npm(&environment, Some(&"0".repeat(64))).expect_err("a generation that no plan named");
    assert_eq!(error.exit_code(), 3, "{error}");
    assert!(remote_snapshot(&store).is_empty(), "nothing may go out before the plan is confirmed");
    assert!(tree(&state) == state_before, "a plan or a refusal changed the local state");

    store.reject_current(1, None);
    restore_npm(&environment, Some(&plan.generation)).expect_err("the promotion is refused");
    let outcome = restore_npm(&environment, Some(&plan.generation)).expect("publish the plan after a stopped upload");
    assert!(outcome.published, "{outcome:?}");
    for (name, packument) in &served {
        assert!(packument.is_some() && &current_file(&store, name) == packument, "{name} came back changed");
    }
    for bytes in [&ui_bytes, &fs::read(TARBALL_FIXTURE).unwrap(), &tarball("retained-demo", "1.0.0")] {
        assert_eq!(remote_body(&store, &format!("tarballs/{}.tgz", sha512(bytes))).as_ref(), Some(bytes));
    }
    for bytes in [&other_bytes, &network_bytes] {
        let digest = sha512(bytes);
        assert!(!store.state().iter().any(|object| object.key.contains(&digest)), "a version that was never served came back");
    }

    let live = remote_snapshot(&store);
    for confirm in [None, Some(plan.generation.as_str())] {
        let error = restore_npm(&environment, confirm).expect_err("the registry is live again");
        assert_eq!(error.exit_code(), 3, "{error}");
        assert!(error.to_string().contains(&first.generation), "{error}");
    }
    assert!(remote_snapshot(&store) == live, "a refused rebuild changed the store");
    let outcome = stuff::publish::run(tarball_request(&[&ui], false), &environment).expect("publish after the rebuild");
    assert_eq!((outcome.status, outcome.generation), (Status::Unchanged, first.generation));
}

/// A second loss right after a rebuild must not be worse than the first one.
#[test]
fn a_rebuilt_registry_names_what_is_missing_and_can_be_rebuilt_again() {
    let work = tempfile::tempdir().unwrap();
    let lost = FakeS3::start_verified();
    live_with_retained(work.path(), &lost);
    let path = std::env::var("PATH").unwrap();
    let (old, old_bytes) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let (new, new_bytes) = pack(work.path(), "ui-2", FIRST_PARTY, "0.2.0", b"export default 2;");
    let (other, _) = pack(work.path(), "other", "@scope/other", "0.1.0", b"export {};");
    stuff::publish::run(tarball_request(&[&old], false), &environment(work.path(), &lost, &path)).unwrap();
    let first = stuff::publish::run(tarball_request(&[&new, &other], false), &environment(work.path(), &lost, &path)).unwrap();
    drop(lost);
    let objects = work.path().join("stuff-state/npm/objects/sha512");
    let copies = work.path().join("stuff-cache/npm/site/mirror/tarballs");
    // One version loses both copies, and the other one keeps only the copy in the site.
    for (bytes, whole) in [(&new_bytes, false), (&old_bytes, true)] {
        let name = format!("{}.tgz", sha512(bytes));
        fs::remove_file(objects.join(&name)).unwrap();
        fs::write(objects.join(&name), &bytes[..40]).unwrap();
        if !whole {
            fs::remove_file(copies.join(&name)).unwrap();
        }
    }

    let store = FakeS3::start_verified();
    // What the coordinator does to an emptied store: it writes the marker back, and nothing else.
    store.seed(BUCKET, "current", first.generation.as_bytes(), "text/plain");
    let error = stuff::publish::run(tarball_request(&[&new], false), &environment(work.path(), &store, &path))
        .expect_err("the marker alone is no live generation");
    assert!(error.to_string().contains("stuff republish npm --from-local-state"), "{error}");
    let run = |extra: &[&str]| {
        let output = std::process::Command::new(env!("CARGO_BIN_EXE_stuff"))
            .env_clear()
            .envs(environment(work.path(), &store, &path).variables())
            .args(["republish", "npm", "--from-local-state"])
            .args(extra)
            .output()
            .expect("run stuff republish");
        let text = String::from_utf8_lossy(&output.stdout).into_owned();
        assert!(output.status.success(), "{text}{}", String::from_utf8_lossy(&output.stderr));
        text
    };
    let text = run(&[]);
    let generation = text
        .lines()
        .last()
        .and_then(|line| line.trim().strip_prefix("stuff republish npm --from-local-state --confirm "))
        .unwrap_or_else(|| panic!("the plan doesn't end with the command that publishes it:\n{text}"));
    assert_ne!(generation, first.generation);
    assert!(text.starts_with("npm has no live generation"), "{text}");
    assert!(text.contains("and 2 mirrored versions from registry.npmjs.org"), "{text}");
    let missing = text.split("Can't bring back 1 version").nth(1).expect("the plan names the missing version");
    assert!(missing.contains("\n  @scope/ui@0.2.0\n"), "{text}");
    assert_eq!(mutation_count(&store, 0), 0, "a plan wrote to the store");

    let text = run(&["--confirm", generation, "--json"]);
    let outcome: Value = deser_json::from_str(&text).expect("one JSON object");
    let field = |name: &str| outcome.as_map().unwrap().get(name).unwrap().as_str().map(str::to_string);
    assert_eq!(field("registry").as_deref(), Some("npm"));
    assert_eq!(field("status").as_deref(), Some("published"));
    assert_eq!(field("generation").as_deref(), Some(generation));
    let ui = packument(&store, FIRST_PARTY);
    let member = |name: &str| ui.as_map().unwrap().get(name).unwrap().as_map().unwrap().clone();
    assert_eq!(member("dist-tags").get("latest").and_then(|tag| tag.as_str()), Some("0.1.0"));
    assert!(member("versions").get("0.2.0").is_none());

    // The next loss comes before any other publish, and takes the local site along.
    fs::remove_dir_all(work.path().join("stuff-cache/npm/site")).unwrap();
    let again = restore_npm(&environment(work.path(), &FakeS3::start_verified(), &path), None).expect("plan another rebuild");
    assert_eq!((again.promoted.as_str(), again.generation.as_str()), (generation, generation));
    assert_eq!(again.restored.native, ["@scope/other@0.1.0", "@scope/ui@0.1.0"]);
    stuff::publish::run(tarball_request(&[&new], false), &environment(work.path(), &store, &path))
        .expect("publish the missing version again");
}

#[test]
fn a_rebuilt_package_whose_newest_version_is_gone_has_a_latest_version() {
    let work = tempfile::tempdir().unwrap();
    let lost = FakeS3::start_verified();
    let path = std::env::var("PATH").unwrap();
    let (old, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let (new, new_bytes) = pack(work.path(), "ui-2", FIRST_PARTY, "0.2.0", b"export default 2;");
    stuff::publish::run(tarball_request(&[&old, &new], false), &environment(work.path(), &lost, &path)).unwrap();
    for directory in ["stuff-state/npm/objects/sha512", "stuff-cache/npm/site/mirror/tarballs"] {
        fs::remove_file(work.path().join(directory).join(format!("{}.tgz", sha512(&new_bytes)))).unwrap();
    }

    let store = FakeS3::start_verified();
    let environment = environment(work.path(), &store, &path);
    let latest = || {
        let packument = packument(&store, FIRST_PARTY);
        let tags = packument.as_map().unwrap().get("dist-tags").unwrap().as_map().unwrap().clone();
        tags.get("latest").and_then(|tag| tag.as_str()).map(str::to_string)
    };
    let plan = restore_npm(&environment, None).expect("show the plan");
    assert_eq!(plan.missing.native, ["@scope/ui@0.2.0"]);
    restore_npm(&environment, Some(&plan.generation)).expect("publish the plan");
    assert_eq!(latest().as_deref(), Some("0.1.0"));
    stuff::publish::run(tarball_request(&[&new], false), &environment).expect("publish the lost version again");
    assert_eq!(latest().as_deref(), Some("0.2.0"));
}

#[test]
fn a_rebuild_refuses_a_manifest_that_does_not_match_its_generation() {
    let work = tempfile::tempdir().unwrap();
    let lost = FakeS3::start_verified();
    live_with_retained(work.path(), &lost);
    let path = std::env::var("PATH").unwrap();
    let store = FakeS3::start_verified();
    let environment_for = |fake| environment(work.path(), fake, &path);
    let error = restore_npm(&environment_for(&store), None).expect_err("nothing was ever promoted here");
    assert_eq!(error.exit_code(), 2, "{error}");

    let (ui, _) = pack(work.path(), "ui-1", FIRST_PARTY, "0.1.0", b"export {};");
    let first = stuff::publish::run(tarball_request(&[&ui], false), &environment_for(&lost)).unwrap();
    let manifest = work.path().join("stuff-cache/npm/site/mirror/generations").join(&first.generation).join("manifest.json");
    let text = fs::read_to_string(&manifest).unwrap();
    let damaged = text.replace(">=2.0.0", ">=3.0.0");
    assert_ne!(damaged, text);
    fs::write(&manifest, damaged).unwrap();
    let error = restore_npm(&environment_for(&store), None).expect_err("the metadata is not what was served");
    assert!(error.to_string().contains("does not match its name"), "{error}");
    fs::remove_file(&manifest).unwrap();
    let error = restore_npm(&environment_for(&store), None).expect_err("no manifest is left");
    assert!(error.to_string().contains("no longer has its manifest"), "{error}");
    assert!(remote_snapshot(&store).is_empty());
}
