#![forbid(unsafe_code)]

mod support;

use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use mymirror::{Acquire, Error};
use support::{FakeS3, ACCESS_KEY, SECRET_KEY};

const BUCKET: &str = "stuff-mirror";
const UPSTREAM: &str = "https://upstream.example.test";

fn environment(work: &Path, fake: &FakeS3) -> stuff::publish::Environment {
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
    ] {
        pairs.push((name.to_string(), value));
    }
    stuff::publish::Environment::from_pairs(pairs)
}

fn tar_gz(entries: &[(&str, &[u8], u32)]) -> Vec<u8> {
    let mut builder = tar::Builder::new(Vec::new());
    for (name, data, mode) in entries {
        let mut header = tar::Header::new_gnu();
        header.set_mode(*mode);
        header.set_entry_type(tar::EntryType::file());
        header.set_size(data.len() as u64);
        header.set_cksum();
        builder.append_data(&mut header, name, *data).unwrap();
    }
    let tar_bytes = builder.into_inner().unwrap();
    let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    encoder.write_all(&tar_bytes).unwrap();
    encoder.finish().unwrap()
}

fn fixtures(work: &Path) -> PathBuf {
    let directory = work.join("fixtures");
    fs::create_dir_all(&directory).unwrap();
    let archive = tar_gz(&[
        ("pkg-1.0.0/bin/app", b"#!/bin/sh\nexit 0\n", 0o755),
        ("pkg-1.0.0/bin/helper", b"helper", 0o644),
        ("pkg-1.0.0/docs/guide.txt", b"guide", 0o644),
        ("pkg-1.0.0/share/ignored.txt", b"ignored", 0o644),
    ]);
    fs::write(directory.join("app.tar.gz"), archive).unwrap();
    fs::write(directory.join("install.sh"), b"#!/bin/sh\necho install\n").unwrap();
    directory
}

fn sha256_file(path: &Path) -> String {
    use sha2::{Digest, Sha256};
    let bytes = fs::read(path).unwrap();
    let digest = Sha256::digest(&bytes);
    digest.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn setup(work: &Path) -> PathBuf {
    let directory = fixtures(work);
    let manifest = work.join("manifest.toml");
    let app_sha = sha256_file(&directory.join("app.tar.gz"));
    let script_sha = sha256_file(&directory.join("install.sh"));
    fs::write(
        &manifest,
        format!(
            "schema_version = 1\n\
             \n\
             [[artifact]]\n\
             id = \"app\"\n\
             version = \"1.0.0\"\n\
             url = \"{UPSTREAM}/app.tar.gz\"\n\
             sha256 = \"{app_sha}\"\n\
             strip_components = 1\n\
             keep = [\"bin/**\", \"docs/**\"]\n\
             \n\
             [[artifact]]\n\
             id = \"tool-install\"\n\
             version = \"2026-11-13\"\n\
             url = \"{UPSTREAM}/install.sh\"\n\
             sha256 = \"{script_sha}\"\n"
        ),
    )
    .unwrap();
    manifest
}

struct FakeAcquire {
    responses: HashMap<String, Vec<u8>>,
    requests: Mutex<Vec<String>>,
}

impl Acquire for FakeAcquire {
    fn fetch(&self, url: &str) -> Result<Vec<u8>, Error> {
        self.requests.lock().unwrap().push(url.to_string());
        self.responses
            .get(url)
            .cloned()
            .ok_or_else(|| Error::Transport(format!("no fake response for {url}")))
    }
}

fn acquire(work: &Path) -> FakeAcquire {
    let directory = work.join("fixtures");
    FakeAcquire {
        responses: [
            (format!("{UPSTREAM}/app.tar.gz"), fs::read(directory.join("app.tar.gz")).unwrap()),
            (format!("{UPSTREAM}/install.sh"), fs::read(directory.join("install.sh")).unwrap()),
        ]
        .into_iter()
        .collect(),
        requests: Mutex::new(Vec::new()),
    }
}

fn publish(
    manifest: &Path,
    dry_run: bool,
    allow_drops: bool,
    environment: &stuff::publish::Environment,
    acquire: &FakeAcquire,
) -> Result<stuff::publish::Outcome, stuff::publish::PublishError> {
    stuff::publish::mirror::publish_with_acquire(
        &stuff::publish::MirrorPublish {
            manifest: Some(manifest.to_string_lossy().into_owned()),
            allow_drops,
        },
        stuff::publish::Options {
            dry_run,
            ..stuff::publish::Options::default()
        },
        environment,
        acquire,
    )
}

fn remote_body(fake: &FakeS3, key: &str) -> Option<Vec<u8>> {
    fake.state()
        .into_iter()
        .find(|object| object.bucket == BUCKET && object.key == key)
        .map(|object| object.body)
}

fn remote_keys(fake: &FakeS3) -> Vec<String> {
    let mut keys: Vec<String> = fake
        .state()
        .into_iter()
        .filter(|object| object.bucket == BUCKET)
        .map(|object| object.key)
        .collect();
    keys.sort();
    keys
}

#[test]
fn publish_builds_the_mirror_and_is_idempotent() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup(work.path());
    let environment = environment(work.path(), &fake);
    let first = publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap();
    assert_eq!(first.status, stuff::publish::Status::Published, "{first:?}");
    assert_eq!(first.registry, stuff::publish::Registry::Mirror);
    assert_eq!(first.packages, vec!["app", "tool-install"]);

    let generation = String::from_utf8(remote_body(&fake, "current").unwrap()).unwrap();
    let prefix = format!("generations/{generation}/");
    let keys = remote_keys(&fake);
    for expected in [
        format!("{prefix}app.tar.xz"),
        format!("{prefix}tool-install.tar.xz"),
        format!("{prefix}catalog.json"),
        format!("{prefix}SHA256SUMS"),
        format!("manifests/{generation}.json"),
        "current".to_string(),
    ] {
        assert!(keys.contains(&expected), "missing {expected} in {keys:?}");
    }
    let catalog =
        String::from_utf8(remote_body(&fake, &format!("{prefix}catalog.json")).unwrap()).unwrap();
    assert!(catalog.contains("\"registry\": \"mirror\""), "{catalog}");
    assert!(catalog.contains("\"name\": \"app\""), "{catalog}");

    let sums = String::from_utf8(remote_body(&fake, &format!("{prefix}SHA256SUMS")).unwrap()).unwrap();
    for line in sums.lines() {
        let digest = line.split_whitespace().next().unwrap();
        assert_eq!(digest.len(), 64);
    }

    let second = publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap();
    assert_eq!(second.status, stuff::publish::Status::Unchanged, "{second:?}");
}

const LIVE: &str = "https://mirror.17166969.xyz/current";

struct LiveMirror {
    fake: FakeS3,
    work: tempfile::TempDir,
    manifest: PathBuf,
    environment: stuff::publish::Environment,
    generation: String,
    stored: Vec<u8>,
}

impl LiveMirror {
    fn publish() -> Self {
        let fake = FakeS3::start_verified();
        let work = tempfile::tempdir().unwrap();
        let manifest = setup(work.path());
        let environment = environment(work.path(), &fake);
        publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap();
        let generation = String::from_utf8(remote_body(&fake, "current").unwrap()).unwrap();
        let stored = remote_body(&fake, &format!("generations/{generation}/app.tar.xz")).unwrap();
        LiveMirror { fake, work, manifest, environment, generation, stored }
    }

    fn stored_key(&self) -> String {
        format!("generations/{}/app.tar.xz", self.generation)
    }

    /// Publishes a manifest that also pins the stored `app.tar.xz` bytes at `url`.
    fn publish_copy(&self, url: &str, acquire: &FakeAcquire) -> Result<stuff::publish::Outcome, stuff::publish::PublishError> {
        let manifest = self.work.path().join("copy.toml");
        let text = fs::read_to_string(&self.manifest).unwrap();
        fs::write(
            &manifest,
            format!(
                "{text}\n[[artifact]]\nid = \"copy\"\nversion = \"1\"\nurl = \"{url}\"\nsha256 = \"{}\"\nverbatim = true\n",
                mymirror::sha256_hex(&self.stored)
            ),
        )
        .unwrap();
        publish(&manifest, false, false, &self.environment, acquire)
    }

    fn stored_reads(&self) -> usize {
        let path = format!("/{BUCKET}/{}", self.stored_key());
        self.fake.requests().iter().filter(|request| request.method == "GET" && request.path == path).count()
    }

    fn current(&self) -> String {
        String::from_utf8(remote_body(&self.fake, "current").unwrap()).unwrap()
    }
}

#[test]
fn a_url_the_live_generation_serves_is_read_from_the_store() {
    let live = LiveMirror::publish();
    let upstream = acquire(live.work.path());
    let outcome = live.publish_copy(&format!("{LIVE}/app.tar.xz"), &upstream).unwrap();
    assert_eq!(outcome.status, stuff::publish::Status::Published, "{outcome:?}");
    assert_eq!(*upstream.requests.lock().unwrap(), Vec::<String>::new());
    let current = live.current();
    assert_ne!(current, live.generation);
    assert_eq!(remote_body(&live.fake, &format!("generations/{current}/copy")).unwrap(), live.stored);
}

#[test]
fn a_mirror_url_missing_from_the_live_generation_goes_upstream() {
    let live = LiveMirror::publish();
    let url = format!("{LIVE}/absent.tar.xz");
    let upstream = acquire(live.work.path());
    let error = live.publish_copy(&url, &upstream).unwrap_err();
    assert_eq!(error.classification(), stuff::publish::ExitCode::Transport, "{error}");
    assert_eq!(*upstream.requests.lock().unwrap(), [url]);
    assert_eq!(live.current(), live.generation);
}

#[test]
fn wrong_stored_bytes_fail_the_pin() {
    let live = LiveMirror::publish();
    live.fake.seed(BUCKET, &live.stored_key(), b"wrong bytes", "application/x-xz");
    let upstream = acquire(live.work.path());
    let error = live.publish_copy(&format!("{LIVE}/app.tar.xz"), &upstream).unwrap_err();
    assert_eq!(error.classification(), stuff::publish::ExitCode::Integrity, "{error}");
    assert!(error.to_string().contains("sha256 mismatch"), "{error}");
    assert_eq!(*upstream.requests.lock().unwrap(), Vec::<String>::new());
    assert_eq!(live.current(), live.generation);
}

#[test]
fn a_url_that_only_resembles_the_mirror_never_reads_the_store() {
    let live = LiveMirror::publish();
    let reads = live.stored_reads();
    for url in [
        "https://mirror.17166969.xyz:443/current/app.tar.xz",
        "https://MIRROR.17166969.xyz/current/app.tar.xz",
        "https://mirror.17166969.xyz/Current/app.tar.xz",
        "https://mirror.17166969.xyz/current%2Fapp.tar.xz",
        "https://mirror.17166969.xyz/current/%61pp.tar.xz",
        "https://mirror.17166969.xyz/current/x/../app.tar.xz",
        "https://mirror.17166969.xyz/current/app.tar.xz?x=1",
        "https://mirror.17166969.xyz.example.test/current/app.tar.xz",
    ] {
        let upstream = acquire(live.work.path());
        let error = live.publish_copy(url, &upstream).unwrap_err();
        assert_eq!(error.classification(), stuff::publish::ExitCode::Transport, "{url}: {error}");
        assert_eq!(*upstream.requests.lock().unwrap(), [url]);
    }
    for url in [
        "https://user@mirror.17166969.xyz/current/app.tar.xz",
        "https://mirror.17166969.xyz@example.test/current/app.tar.xz",
    ] {
        let upstream = acquire(live.work.path());
        let error = live.publish_copy(url, &upstream).unwrap_err();
        assert_eq!(error.classification(), stuff::publish::ExitCode::Usage, "{url}: {error}");
        assert_eq!(*upstream.requests.lock().unwrap(), Vec::<String>::new());
    }
    assert_eq!(live.stored_reads(), reads);
    assert_eq!(live.current(), live.generation);
}

#[test]
fn a_dry_run_verifies_without_uploading() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup(work.path());
    let environment = environment(work.path(), &fake);
    let outcome = publish(&manifest, true, false, &environment, &acquire(work.path())).unwrap();
    assert!(outcome.dry_run);
    assert_eq!(remote_keys(&fake), Vec::<String>::new());
}

#[test]
fn bumping_an_artifact_version_requires_allow_drops() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup(work.path());
    let environment = environment(work.path(), &fake);
    let first = publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap();
    assert_eq!(first.status, stuff::publish::Status::Published);

    let bumped = fs::read_to_string(&manifest)
        .unwrap()
        .replacen("version = \"1.0.0\"", "version = \"1.0.1\"", 1);
    fs::write(&manifest, bumped).unwrap();
    let error = publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap_err();
    assert_eq!(error.classification(), stuff::publish::ExitCode::Conflict, "{error}");

    let accepted = publish(&manifest, false, true, &environment, &acquire(work.path())).unwrap();
    assert_eq!(accepted.status, stuff::publish::Status::Published, "{accepted:?}");
}

struct PanickingAcquire;

impl Acquire for PanickingAcquire {
    fn fetch(&self, url: &str) -> Result<Vec<u8>, Error> {
        panic!("unexpected upstream request {url}");
    }
}

#[test]
fn an_unchanged_mirror_does_not_touch_the_upstream() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup(work.path());
    let environment = environment(work.path(), &fake);
    let first = publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap();
    assert_eq!(first.status, stuff::publish::Status::Published);
    let rebuilt = stuff::publish::mirror::publish_with_acquire(
        &stuff::publish::MirrorPublish {
            manifest: Some(manifest.to_string_lossy().into_owned()),
            allow_drops: false,
        },
        stuff::publish::Options::default(),
        &environment,
        &PanickingAcquire,
    )
    .unwrap();
    assert_eq!(rebuilt.status, stuff::publish::Status::Unchanged, "{rebuilt:?}");
}

#[test]
fn republish_rebuilds_from_the_manifest() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup(work.path());
    let environment = environment(work.path(), &fake);
    let first = publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap();
    assert_eq!(first.status, stuff::publish::Status::Published);
    let rebuilt = stuff::publish::mirror::republish_with_acquire(
        false,
        Some(manifest.to_string_lossy().into_owned()),
        &stuff::publish::Options::default(),
        &environment,
        &acquire(work.path()),
    )
    .unwrap();
    assert_eq!(rebuilt.status, stuff::publish::Status::Unchanged, "{rebuilt:?}");
}

#[test]
fn the_upstream_bytes_are_verified_before_anything_is_uploaded() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    fixtures(work.path());
    let manifest = work.path().join("manifest.toml");
    fs::write(
        &manifest,
        format!(
            "schema_version = 1\n\n[[artifact]]\nid = \"app\"\nversion = \"1.0.0\"\nurl = \"{UPSTREAM}/app.tar.gz\"\nsha256 = \"{}\"\n",
            "0".repeat(64)
        ),
    )
    .unwrap();
    let environment = environment(work.path(), &fake);
    let error = publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap_err();
    assert_eq!(error.classification(), stuff::publish::ExitCode::Integrity, "{error}");
    assert_eq!(remote_keys(&fake), Vec::<String>::new());
}

#[test]
fn published_tar_xz_matches_the_built_artifact() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup(work.path());
    let environment = environment(work.path(), &fake);
    publish(&manifest, false, false, &environment, &acquire(work.path())).unwrap();
    let generation = String::from_utf8(remote_body(&fake, "current").unwrap()).unwrap();
    let bytes = remote_body(&fake, &format!("generations/{generation}/app.tar.xz")).unwrap();
    let parsed = mymirror::manifest::Manifest::parse(&fs::read_to_string(&manifest).unwrap()).unwrap();
    let expected = mymirror::build(&parsed, None, "https://mirror.example.test", &acquire(work.path()), None, &work.path().join("expected")).unwrap();
    assert_eq!(bytes, fs::read(&expected.artifacts[0].path).unwrap());
}

const BUSYBOX_BINSH: &[u8] = include_bytes!("../../mymirror/tests/fixtures/alpine/busybox-binsh-1.37.0-r32.apk");
const PYTHON3_PYC: &[u8] = include_bytes!("../../mymirror/tests/fixtures/alpine/python3-pyc-3.14.10-r2.apk");

fn alpine_key() -> &'static mymirror::alpine::GeneratedKey {
    static KEY: std::sync::OnceLock<mymirror::alpine::GeneratedKey> = std::sync::OnceLock::new();
    KEY.get_or_init(|| mymirror::alpine::generate_signing_key().unwrap())
}

fn install_signing_key(work: &Path, mode: u32) {
    use std::os::unix::fs::PermissionsExt;
    let config = work.join("stuff-config");
    fs::create_dir_all(&config).unwrap();
    let path = config.join("alpine-signing-key.pem");
    fs::write(&path, &alpine_key().private_pem).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(mode)).unwrap();
}

fn alpine_package(name: &str, version: &str, bytes: &[u8]) -> String {
    format!(
        "\n[[package]]\nrepository = \"main\"\narch = \"x86_64\"\nname = \"{name}\"\nversion = \"{version}\"\nurl = \"{UPSTREAM}/alpine/{name}-{version}.apk\"\nsha256 = \"{}\"\n",
        mymirror::sha256_hex(bytes)
    )
}

fn setup_alpine(work: &Path) -> PathBuf {
    let manifest = setup(work);
    let text = fs::read_to_string(&manifest).unwrap().replacen(
        "schema_version = 1\n",
        "schema_version = 1\nalpine = \"alpine.toml\"\n",
        1,
    );
    fs::write(&manifest, text).unwrap();
    let key = &alpine_key().public;
    fs::create_dir_all(work.join("keys")).unwrap();
    fs::write(work.join("keys").join(key.name()), key.pem()).unwrap();
    fs::write(
        work.join("alpine.toml"),
        format!(
            "schema_version = 1\nbranch = \"v3.24\"\nkey = \"keys/{}\"\n{}{}",
            key.name(),
            alpine_package("busybox-binsh", "1.37.0-r32", BUSYBOX_BINSH),
            alpine_package("python3-pyc", "3.14.10-r2", PYTHON3_PYC)
        ),
    )
    .unwrap();
    install_signing_key(work, 0o600);
    manifest
}

fn alpine_acquire(work: &Path) -> FakeAcquire {
    let mut acquire = acquire(work);
    acquire.responses.insert(format!("{UPSTREAM}/alpine/busybox-binsh-1.37.0-r32.apk"), BUSYBOX_BINSH.to_vec());
    acquire.responses.insert(format!("{UPSTREAM}/alpine/python3-pyc-3.14.10-r2.apk"), PYTHON3_PYC.to_vec());
    acquire
}

#[test]
fn the_alpine_repository_publishes_with_the_mirror_and_guards_its_versions() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup_alpine(work.path());
    let environment = environment(work.path(), &fake);
    let first = publish(&manifest, false, false, &environment, &alpine_acquire(work.path())).unwrap();
    assert_eq!(first.status, stuff::publish::Status::Published, "{first:?}");
    assert!(first.packages.contains(&"alpine/v3.24/main/x86_64/busybox-binsh".to_string()), "{first:?}");
    let generation = String::from_utf8(remote_body(&fake, "current").unwrap()).unwrap();
    let prefix = format!("generations/{generation}/");
    let keys = remote_keys(&fake);
    for expected in [
        format!("{prefix}alpine/v3.24/main/x86_64/APKINDEX.tar.gz"),
        format!("{prefix}alpine/v3.24/community/aarch64/APKINDEX.tar.gz"),
        format!("{prefix}alpine/v3.24/main/x86_64/busybox-binsh-1.37.0-r32.apk"),
        format!("{prefix}alpine/keys/{}", alpine_key().public.name()),
        format!("{prefix}app.tar.xz"),
    ] {
        assert!(keys.contains(&expected), "missing {expected} in {keys:?}");
    }
    let unchanged = stuff::publish::mirror::publish_with_acquire(
        &stuff::publish::MirrorPublish { manifest: Some(manifest.to_string_lossy().into_owned()), allow_drops: false },
        stuff::publish::Options::default(),
        &environment,
        &PanickingAcquire,
    )
    .unwrap();
    assert_eq!(unchanged.status, stuff::publish::Status::Unchanged, "{unchanged:?}");
    assert!(unchanged.packages.contains(&"alpine/v3.24/main/x86_64/busybox-binsh".to_string()), "{unchanged:?}");

    let alpine = work.path().join("alpine.toml");
    let text = fs::read_to_string(&alpine).unwrap();
    let dropped = text.replace(&alpine_package("python3-pyc", "3.14.10-r2", PYTHON3_PYC), "");
    fs::write(&alpine, dropped).unwrap();
    let error = publish(&manifest, false, false, &environment, &alpine_acquire(work.path())).unwrap_err();
    assert_eq!(error.classification(), stuff::publish::ExitCode::Conflict, "{error}");
    assert!(error.to_string().contains("alpine/v3.24/main/x86_64/python3-pyc"), "{error}");
}

#[test]
fn the_alpine_signing_key_must_be_owner_only() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup_alpine(work.path());
    install_signing_key(work.path(), 0o644);
    let environment = environment(work.path(), &fake);
    let error = publish(&manifest, true, false, &environment, &alpine_acquire(work.path())).unwrap_err();
    assert!(error.to_string().contains("mode 600"), "{error}");
    assert!(!error.to_string().contains("PRIVATE KEY"), "{error}");
    assert_eq!(remote_keys(&fake), Vec::<String>::new());
}

#[test]
fn a_waiting_publication_leaves_the_holders_artifacts_intact() {
    let fake = FakeS3::start_verified();
    let work = tempfile::tempdir().unwrap();
    let manifest = setup(work.path());
    let environment = environment(work.path(), &fake);
    let paths = stuff::publish::paths::Paths::from_environment(&environment);
    let artifact = paths.cache_dir("mirror").join("artifacts").join("in-flight.tar.xz");
    fs::create_dir_all(artifact.parent().unwrap()).unwrap();
    fs::write(&artifact, b"uploading").unwrap();
    let lock_path = paths.publish_lock(stuff::publish::Registry::Mirror);
    fs::create_dir_all(lock_path.parent().unwrap()).unwrap();
    let holder = stuff_store::FileLock::acquire_blocking(&lock_path).expect("hold the lock");
    let acquire = acquire(work.path());

    let (waited, artifact_while_waiting, outcome) = std::thread::scope(|scope| {
        let waiter = scope.spawn(|| publish(&manifest, false, false, &environment, &acquire));
        std::thread::sleep(std::time::Duration::from_millis(500));
        let waited = !waiter.is_finished();
        let artifact_while_waiting = fs::read(&artifact).ok();
        drop(holder);
        (waited, artifact_while_waiting, waiter.join().expect("thread"))
    });
    assert!(waited, "the second publication must wait for the lock");
    assert_eq!(artifact_while_waiting.as_deref(), Some(&b"uploading"[..]));
    let outcome = outcome.unwrap();
    assert_eq!(outcome.status, stuff::publish::Status::Published, "{outcome:?}");
    assert!(!artifact.exists(), "the lock holder clears stale artifacts");
}
