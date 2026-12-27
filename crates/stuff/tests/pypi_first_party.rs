#![forbid(unsafe_code)]

mod support;

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};

use deser_value::Value;
use mypypi::models::{Target, ValidatedArtifact, WheelIdentity};
use stuff::publish::config::Config;
use stuff::publish::r2::{Credentials, R2Client};
use support::{write_executable, FakeS3, ACCESS_KEY, SECRET_KEY};

const BUCKET: &str = "stuff-mypypi";
const FIRST_PARTY_WHEEL: &str = "first_party_demo-0.1.0-py3-none-any.whl";
const MIRRORED_WHEEL: &str = "validation_fixture-1.0-py3-none-any.whl";

const FAKE_PYTHON: &str = r#"#!/bin/sh
case "$*" in
*implementation.name*) echo 'cpython 3 15' ;;
*version_info.micro*) echo '3 15 1' ;;
*sys.executable*) echo /fake/python ;;
*cache_tag*) printf 'cpython\n3.15.1\ncpython-315\nfake-platform\n' ;;
esac
"#;

const WHEEL_SCRIPT: &str = r#"
import base64, hashlib, sys, zipfile
path, name, version, tag, body, tamper = sys.argv[1:7]
module = name.replace("-", "_")
py, abi, plat = tag.split("-")
tags = "".join(f"Tag: {p}-{a}-{l}\n" for p in py.split(".") for a in abi.split(".") for l in plat.split("."))
dist = f"{module}-{version}.dist-info"
files = {
    f"{module}/__init__.py": body.encode(),
    f"{dist}/METADATA": f"Metadata-Version: 2.4\nName: {name}\nVersion: {version}\nRequires-Python: >=3.15,<3.16\n\n".encode(),
    f"{dist}/WHEEL": f"Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: true\n{tags}".encode(),
}
def digest(data):
    return base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
record = ""
for member, data in files.items():
    shown = b"tampered" if tamper == "1" and member.endswith("__init__.py") else data
    record += f"{member},sha256={digest(shown)},{len(data)}\n"
record += f"{dist}/RECORD,,\n"
with zipfile.ZipFile(path, "w") as archive:
    for member, data in files.items():
        archive.writestr(member, data)
    archive.writestr(f"{dist}/RECORD", record)
"#;

fn build_wheel(dir: &Path, filename: &str, name: &str, version: &str, body: &str, tamper: bool) -> PathBuf {
    let path = dir.join(filename);
    let tag = filename
        .trim_end_matches(".whl")
        .splitn(3, '-')
        .nth(2)
        .expect("wheel tags")
        .to_string();
    let status = Command::new("python3")
        .arg("-I")
        .arg("-c")
        .arg(WHEEL_SCRIPT)
        .args([path.to_str().unwrap(), name, version, &tag, body, if tamper { "1" } else { "0" }])
        .status()
        .expect("run python3 to build a wheel");
    assert!(status.success(), "python3 could not build {filename}");
    path
}

struct Workspace {
    fake: FakeS3,
    root: tempfile::TempDir,
    bin: PathBuf,
    wheels: PathBuf,
}

impl Workspace {
    fn new() -> Self {
        let root = tempfile::tempdir().unwrap();
        let bin = root.path().join("bin");
        fs::create_dir(&bin).unwrap();
        write_executable(&bin.join("python"), FAKE_PYTHON);
        write_executable(
            &bin.join("uv"),
            &format!(
                r#"#!/bin/sh
case "$1" in
--version) echo "uv {version} (fake)" ;;
venv)
  for last; do :; done
  mkdir -p "$last/bin"
  printf '#!/bin/sh\ncase "$*" in *native_broken*) echo "native import failed" >&2; exit 1 ;; esac\nexit 0\n' > "$last/bin/python"
  chmod +x "$last/bin/python"
  ;;
pip)
  case "$2" in
  compile) cat ;;
  esac
  ;;
esac
"#,
                version = mypypi::build::UV_VERSION,
            ),
        );
        let wheels = root.path().join("wheels");
        fs::create_dir(&wheels).unwrap();
        Workspace { fake: FakeS3::start_verified(), root, bin, wheels }
    }

    fn state_dir(&self) -> PathBuf {
        self.root.path().join("state/pypi")
    }

    fn wheel(&self, filename: &str, name: &str, version: &str, body: &str) -> PathBuf {
        let directory = self.wheels.join(format!("{name}-{version}-{body}"));
        fs::create_dir_all(&directory).unwrap();
        build_wheel(&directory, filename, name, version, body, false)
    }

    fn run(&self, args: &[&str]) -> Output {
        let path = format!("{}:{}", self.bin.display(), std::env::var("PATH").unwrap_or_default());
        Command::new(env!("CARGO_BIN_EXE_stuff"))
            .args(args)
            .env("PATH", path)
            .env("PYTHON", self.bin.join("python"))
            .env("R2_S3_ENDPOINT", self.fake.base_url())
            .env("R2_S3_ACCESS_KEY_ID", ACCESS_KEY)
            .env("R2_S3_SECRET_ACCESS_KEY", SECRET_KEY)
            .env("STUFF_CONFIG_HOME", self.root.path().join("config"))
            .env("STUFF_CACHE_HOME", self.root.path().join("cache"))
            .env("STUFF_STATE_HOME", self.root.path().join("state"))
            .output()
            .expect("run stuff")
    }

    fn publish_wheels(&self, wheels: &[&Path], extra: &[&str]) -> Output {
        let mut args: Vec<&str> = vec!["publish", "pypi"];
        for wheel in wheels {
            args.push("--wheel");
            args.push(wheel.to_str().unwrap());
        }
        args.extend_from_slice(extra);
        self.run(&args)
    }

    fn client(&self) -> R2Client {
        R2Client::new(Credentials {
            endpoint: self.fake.base_url().to_string(),
            access_key_id: ACCESS_KEY.to_string(),
            secret_access_key: SECRET_KEY.to_string(),
            region: "auto".to_string(),
            session_token: None,
        })
    }

    fn current(&self) -> String {
        let body = self.client().get_object(BUCKET, "current").expect("read current");
        String::from_utf8(body).unwrap().trim().to_string()
    }

    fn object(&self, key: &str) -> Vec<u8> {
        self.client().get_object(BUCKET, key).unwrap_or_else(|error| panic!("{key}: {error:?}"))
    }

    fn manifest(&self) -> Vec<(String, bool)> {
        let body = self.object(&format!("generations/{}/manifest.json", self.current()));
        let value: Value = deser_json::from_slice(&body).expect("manifest is JSON");
        value
            .as_map()
            .and_then(|map| map.get("artifacts"))
            .and_then(|artifacts| artifacts.as_seq())
            .expect("manifest artifacts")
            .iter()
            .map(|artifact| {
                let map = artifact.as_map().expect("manifest artifact");
                let filename = map.get("filename").and_then(|value| value.as_str()).unwrap().to_string();
                let first_party = map.get("first_party").is_some();
                (filename, first_party)
            })
            .collect()
    }

    fn seed_mirrored(&self) {
        let fixture = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../tests/fixtures/mypypi/wheels")
            .join(MIRRORED_WHEEL);
        let cache = self.state_dir().join("wheels");
        fs::create_dir_all(&cache).unwrap();
        fs::copy(fixture, cache.join(MIRRORED_WHEEL)).unwrap();
    }

    fn requests_mutating(&self, since: usize) -> usize {
        self.fake.requests()[since..]
            .iter()
            .filter(|request| matches!(request.method.as_str(), "PUT" | "POST" | "DELETE"))
            .count()
    }
}

fn assert_success(output: &Output) {
    assert!(
        output.status.success(),
        "status {:?}\nstdout: {}\nstderr: {}",
        output.status,
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

fn assert_exit(output: &Output, code: i32, needle: &str) {
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        output.status.code(),
        Some(code),
        "stdout: {}\nstderr: {stderr}",
        String::from_utf8_lossy(&output.stdout)
    );
    assert!(stderr.contains(needle), "missing {needle:?} in {stderr}");
}

fn sha256_of(path: &Path) -> String {
    mypypi::acquire::sha256_file(path).expect("hash a wheel")
}

fn tree_files(directory: &Path) -> Vec<PathBuf> {
    let mut files = Vec::new();
    if let Ok(entries) = fs::read_dir(directory) {
        for entry in entries {
            let path = entry.unwrap().path();
            if path.is_dir() {
                files.extend(tree_files(&path));
            } else {
                files.push(path);
            }
        }
    }
    files
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn a_first_party_wheel_is_served_with_its_hash_and_core_metadata() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    let output = work.publish_wheels(&[&wheel], &["--json"]);
    assert_success(&output);
    let value: Value = deser_json::from_slice(&output.stdout).expect("stdout is JSON");
    let map = value.as_map().expect("json object");
    assert_eq!(map.get("status").and_then(|v| v.as_str()), Some("published"));
    let packages: Vec<&str> = map
        .get("packages")
        .and_then(|v| v.as_seq())
        .expect("packages")
        .iter()
        .map(|v| v.as_str().unwrap())
        .collect();
    assert_eq!(packages, ["first-party-demo==0.1.0"]);

    let generation = work.current();
    assert_eq!(work.manifest(), vec![(FIRST_PARTY_WHEEL.to_string(), true)]);

    let sha256 = sha256_of(&wheel);
    let page = String::from_utf8(work.object(&format!("generations/{generation}/simple/first-party-demo/index.html"))).unwrap();
    assert!(
        page.contains(&format!("href=\"../../wheels/{FIRST_PARTY_WHEEL}#sha256={sha256}\"")),
        "{page}"
    );
    assert!(page.contains("data-requires-python=\"&gt;=3.15,&lt;3.16\""), "{page}");
    assert!(page.contains("data-core-metadata=\"sha256="), "{page}");
    let root = String::from_utf8(work.object(&format!("generations/{generation}/simple/index.html"))).unwrap();
    assert!(root.contains("first-party-demo"), "{root}");

    assert_eq!(work.object(&format!("wheels/{FIRST_PARTY_WHEEL}")), fs::read(&wheel).unwrap());
    let metadata = work.object(&format!("wheels/{FIRST_PARTY_WHEEL}.metadata"));
    assert!(String::from_utf8(metadata).unwrap().contains("Name: first-party-demo"));

    let kept = work.state_dir().join("served/wheels").join(FIRST_PARTY_WHEEL);
    let wheels_in_state: Vec<PathBuf> = tree_files(&work.root.path().join("state"))
        .into_iter()
        .filter(|path| path.extension().is_some_and(|extension| extension == "whl"))
        .collect();
    assert_eq!(wheels_in_state, [kept.clone()], "only the copy for a rebuild may stay");
    fs::write(&wheel, b"a later build into the same file").unwrap();
    assert_eq!(sha256_of(&kept), sha256, "a later build changed the kept copy");
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn republishing_the_identical_wheel_is_a_no_op_even_without_local_state() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    assert_success(&work.publish_wheels(&[&wheel], &[]));
    let generation = work.current();
    fs::remove_dir_all(work.root.path().join("state")).unwrap();
    fs::remove_dir_all(work.root.path().join("cache")).unwrap();
    let requests = work.fake.requests().len();

    let output = work.publish_wheels(&[&wheel], &["--json"]);
    assert_success(&output);
    let value: Value = deser_json::from_slice(&output.stdout).unwrap();
    assert_eq!(value.as_map().and_then(|m| m.get("status")).and_then(|v| v.as_str()), Some("unchanged"));
    assert_eq!(work.current(), generation);
    assert_eq!(work.requests_mutating(requests), 0);

    let republished = work.run(&["republish", "pypi"]);
    assert_success(&republished);
    assert_eq!(work.current(), generation);
    assert_eq!(work.manifest(), vec![(FIRST_PARTY_WHEEL.to_string(), true)]);
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn a_publish_refuses_to_replace_a_registry_that_lost_its_live_generation() {
    let mut work = Workspace::new();
    let first = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    assert_success(&work.publish_wheels(&[&first], &[]));
    let promoted = work.current();

    let store = FakeS3::start_verified();
    for object in work.fake.state().iter().filter(|object| object.key != "current") {
        store.seed(&object.bucket, &object.key, &object.body, &object.content_type);
    }
    work.fake = store;
    work.seed_mirrored();
    let other = "other_demo-0.1.0-py3-none-any.whl";
    let second = work.wheel(other, "other-demo", "0.1.0", "A = 1\n");
    let rollback = format!("stuff rollback pypi {promoted}");
    assert_exit(&work.publish_wheels(&[&second], &["--dry-run"]), 3, &rollback);
    assert_exit(&work.publish_wheels(&[&second], &[]), 3, &rollback);
    assert_exit(&work.run(&["publish", "pypi", "validation-fixture==1.0"]), 3, &rollback);
    assert_eq!(work.requests_mutating(0), 0);

    assert_success(&work.run(&["rollback", "pypi", &promoted]));
    assert_success(&work.publish_wheels(&[&second], &[]));
    assert_eq!(work.manifest(), vec![(FIRST_PARTY_WHEEL.to_string(), true), (other.to_string(), true)]);
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn different_bytes_for_a_published_version_conflict() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    assert_success(&work.publish_wheels(&[&wheel], &[]));
    let generation = work.current();
    let requests = work.fake.requests().len();

    let changed = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 2\n");
    assert_ne!(sha256_of(&changed), sha256_of(&wheel));
    assert_exit(&work.publish_wheels(&[&changed], &[]), 3, "different bytes");
    assert_eq!(work.current(), generation);
    assert_eq!(work.requests_mutating(requests), 0);

    let other_tag = work.wheel("first_party_demo-0.1.0-py2.py3-none-any.whl", "first-party-demo", "0.1.0", "A = 1\n");
    assert_exit(&work.publish_wheels(&[&other_tag], &[]), 3, "immutable");
    assert_eq!(work.current(), generation);

    let twice = work.wheel("first_party_demo-0.2.0-py3-none-any.whl", "first-party-demo", "0.2.0", "A = 1\n");
    let twice_changed = work.wheel("first_party_demo-0.2.0-py3-none-any.whl", "first-party-demo", "0.2.0", "A = 3\n");
    assert_exit(&work.publish_wheels(&[&twice, &twice_changed], &[]), 3, "twice with different bytes");
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn a_first_party_name_cannot_reuse_a_mirrored_name() {
    let work = Workspace::new();
    work.seed_mirrored();
    assert_success(&work.run(&["publish", "pypi", "validation-fixture==1.0"]));
    let generation = work.current();
    let requests = work.fake.requests().len();

    let wheel = work.wheel("validation_fixture-2.0-py3-none-any.whl", "validation-fixture", "2.0", "A = 1\n");
    assert_exit(&work.publish_wheels(&[&wheel], &[]), 3, "hosted by the upstream mirror");
    assert_eq!(work.current(), generation);
    assert_eq!(work.requests_mutating(requests), 0);
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn a_mirror_publish_carries_the_first_party_wheel_forward_and_cannot_add_its_versions() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    assert_success(&work.publish_wheels(&[&wheel], &[]));
    let first = work.current();
    let first_page = work.object(&format!("generations/{first}/simple/first-party-demo/index.html"));

    work.seed_mirrored();
    assert_success(&work.run(&["publish", "pypi", "validation-fixture==1.0"]));
    let second = work.current();
    assert_ne!(first, second);
    let mut manifest = work.manifest();
    manifest.sort();
    assert_eq!(
        manifest,
        vec![(FIRST_PARTY_WHEEL.to_string(), true), (MIRRORED_WHEEL.to_string(), false)]
    );
    assert_eq!(
        work.object(&format!("generations/{second}/simple/first-party-demo/index.html")),
        first_page
    );
    assert_eq!(work.object(&format!("wheels/{FIRST_PARTY_WHEEL}")), fs::read(&wheel).unwrap());

    let cache = work.state_dir().join("wheels");
    let other = work.wheel("first_party_demo-0.2.0-py3-none-any.whl", "first-party-demo", "0.2.0", "A = 2\n");
    fs::copy(&other, cache.join("first_party_demo-0.2.0-py3-none-any.whl")).unwrap();
    let output = work.run(&["publish", "pypi", "first-party-demo==0.2.0"]);
    assert_eq!(output.status.code(), Some(3), "{}", String::from_utf8_lossy(&output.stderr));
    assert_eq!(work.current(), second);
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn wheels_outside_the_platform_floor_are_rejected() {
    let work = Workspace::new();
    for filename in [
        "plat_demo-1.0-py3-none-manylinux_2_28_x86_64.whl",
        "plat_demo-1.0-cp315-abi3-win_amd64.whl",
        "plat_demo-1.0-cp315-abi3-macosx_11_0_x86_64.whl",
    ] {
        let wheel = work.wheel(filename, "plat-demo", "1.0", "A = 1\n");
        let output = work.publish_wheels(&[&wheel], &[]);
        assert_exit(&output, 2, "fits no configured target");
    }
    assert!(work.fake.state().is_empty());
}

const FLOOR_WHEELS: [&str; 3] = [
    "plat_demo-1.0-cp315-abi3-macosx_11_0_arm64.whl",
    "plat_demo-1.0-cp315-abi3-musllinux_1_2_aarch64.whl",
    "plat_demo-1.0-cp315-abi3-musllinux_1_2_x86_64.whl",
];

fn manifest_targets(work: &Workspace) -> Vec<(String, Vec<String>)> {
    let body = work.object(&format!("generations/{}/manifest.json", work.current()));
    let value: Value = deser_json::from_slice(&body).expect("manifest is JSON");
    let artifacts = value
        .as_map()
        .and_then(|map| map.get("artifacts"))
        .and_then(|artifacts| artifacts.as_seq())
        .expect("manifest artifacts");
    let mut rows = Vec::new();
    for artifact in artifacts {
        let map = artifact.as_map().expect("manifest artifact");
        let filename = map.get("filename").and_then(|value| value.as_str()).unwrap().to_string();
        let targets = map
            .get("targets")
            .and_then(|value| value.as_seq())
            .expect("manifest targets")
            .iter()
            .map(|target| target.as_str().unwrap().to_string())
            .collect();
        rows.push((filename, targets));
    }
    rows.sort();
    rows
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn platform_wheels_covering_the_floor_publish_once_per_target() {
    let work = Workspace::new();
    let wheels: Vec<PathBuf> =
        FLOOR_WHEELS.iter().map(|filename| work.wheel(filename, "plat-demo", "1.0", "A = 1\n")).collect();
    let paths: Vec<&Path> = wheels.iter().map(PathBuf::as_path).collect();
    assert_success(&work.publish_wheels(&paths, &[]));
    let generation = work.current();
    let rows = manifest_targets(&work);
    let platforms: Vec<(&str, Vec<&str>)> = rows
        .iter()
        .map(|(filename, targets)| {
            let platforms = targets.iter().map(|target| target.rsplit(':').next().unwrap()).collect();
            (filename.as_str(), platforms)
        })
        .collect();
    assert_eq!(
        platforms,
        vec![
            (FLOOR_WHEELS[0], vec!["macos-arm64"]),
            (FLOOR_WHEELS[1], vec!["linux-musl-aarch64"]),
            (FLOOR_WHEELS[2], vec!["linux-musl-x86_64"]),
        ],
        "each platform wheel serves only its own target: {rows:?}"
    );
    assert!(work.manifest().iter().all(|(_, first_party)| *first_party));

    assert_success(&work.publish_wheels(&paths, &[]));
    assert_eq!(work.current(), generation, "the identical wheel set is unchanged");

    let rebuilt = work.wheel(FLOOR_WHEELS[2], "plat-demo", "1.0", "A = 2\n");
    let changed = [paths[0], paths[1], rebuilt.as_path()];
    assert_exit(&work.publish_wheels(&changed, &[]), 3, "different bytes");
    let retagged = work.wheel("plat_demo-1.0-cp315-abi3-musllinux_1_1_x86_64.whl", "plat-demo", "1.0", "A = 1\n");
    let renamed = [paths[0], paths[1], retagged.as_path()];
    assert_exit(&work.publish_wheels(&renamed, &[]), 3, "first-party versions are immutable");
    assert_eq!(work.current(), generation);
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn a_platform_version_needs_exactly_one_wheel_for_every_floor_target() {
    let work = Workspace::new();
    let mac = work.wheel(FLOOR_WHEELS[0], "plat-demo", "1.0", "A = 1\n");
    assert_exit(&work.publish_wheels(&[&mac], &[]), 2, "has no wheel for linux-musl-");

    let wheels: Vec<PathBuf> =
        FLOOR_WHEELS.iter().map(|filename| work.wheel(filename, "plat-demo", "1.0", "A = 1\n")).collect();
    let pure = work.wheel("plat_demo-1.0-py3-none-any.whl", "plat-demo", "1.0", "A = 1\n");
    let overlapping = [wheels[0].as_path(), wheels[1].as_path(), wheels[2].as_path(), pure.as_path()];
    assert_exit(&work.publish_wheels(&overlapping, &[]), 3, "one wheel per target");
    assert!(work.fake.state().is_empty());
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn the_native_platform_wheel_must_import_before_anything_is_uploaded() {
    let work = Workspace::new();
    let wheels: Vec<PathBuf> = FLOOR_WHEELS
        .iter()
        .map(|filename| {
            let filename = filename.replace("plat_demo", "native_broken");
            work.wheel(&filename, "native-broken", "1.0", "A = 1\n")
        })
        .collect();
    let paths: Vec<&Path> = wheels.iter().map(PathBuf::as_path).collect();
    let output = work.publish_wheels(&paths, &[]);
    assert!(!output.status.success(), "a wheel whose import fails must not publish");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("import native_broken failed"), "{stderr}");
    assert!(work.fake.state().is_empty());
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn invalid_wheels_are_rejected_before_anything_is_uploaded() {
    let work = Workspace::new();
    let directory = work.wheels.join("tampered");
    fs::create_dir_all(&directory).unwrap();
    let tampered = build_wheel(&directory, FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n", true);
    assert_exit(&work.publish_wheels(&[&tampered], &[]), 2, "RECORD hash does not match");

    let mismatched = work.wheel("first_party_demo-0.2.0-py3-none-any.whl", "first-party-demo", "0.1.0", "A = 1\n");
    assert_exit(&work.publish_wheels(&[&mismatched], &[]), 2, "invalid wheel");

    let missing = work.wheels.join("missing-1.0-py3-none-any.whl");
    assert_exit(&work.publish_wheels(&[&missing], &[]), 2, "not a readable file");
    assert!(work.fake.state().is_empty());
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn a_dry_run_changes_neither_the_remote_nor_local_state() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    assert_success(&work.publish_wheels(&[&wheel], &["--dry-run"]));
    assert!(work.fake.state().is_empty());
    assert_eq!(work.requests_mutating(0), 0);
}

#[test]
fn wheel_and_spec_arguments_do_not_combine() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    let path = wheel.to_str().unwrap();
    for args in [
        vec!["publish", "pypi", "--wheel", path, "other==1.0"],
        vec!["publish", "pypi", "--wheel", path, "--allow-sdist"],
        vec!["publish", "pypi", "--wheel"],
    ] {
        assert_eq!(work.run(&args).status.code(), Some(2), "{args:?}");
    }
}

fn seed_pulled_site(work: &Workspace, destination: &Path) {
    let generation = work.current();
    let client = work.client();
    for object in client.list_objects_v2(BUCKET).unwrap() {
        if !(object.key.starts_with(&format!("generations/{generation}/")) || object.key.starts_with("wheels/")) {
            continue;
        }
        let path = destination.join(&object.key);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, client.get_object(BUCKET, &object.key).unwrap()).unwrap();
    }
    std::os::unix::fs::symlink(format!("generations/{generation}"), destination.join("current")).unwrap();
    std::os::unix::fs::symlink(
        "../../wheels",
        destination.join("generations").join(&generation).join("wheels"),
    )
    .unwrap();
}

struct StaticServer {
    child: Child,
}

impl Drop for StaticServer {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn serve(directory: &Path, port: u16) -> StaticServer {
    let child = Command::new("python3")
        .arg("-I")
        .args(["-m", "http.server", &port.to_string(), "--bind", "127.0.0.1", "--directory"])
        .arg(directory)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("serve the pulled site");
    for _ in 0..100 {
        if std::net::TcpStream::connect(("127.0.0.1", port)).is_ok() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    StaticServer { child }
}

fn free_port() -> u16 {
    std::net::TcpListener::bind(("127.0.0.1", 0)).unwrap().local_addr().unwrap().port()
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn uv_installs_the_first_party_wheel_from_the_generated_site() {
    let python = Command::new("uv").args(["python", "find", "3.15"]).output();
    let Some(python) = python.ok().filter(|output| output.status.success()) else {
        eprintln!("skipping: uv with a CPython 3.15 interpreter is unavailable");
        return;
    };
    let python = String::from_utf8(python.stdout).unwrap().trim().to_string();

    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    assert_success(&work.publish_wheels(&[&wheel], &[]));
    let site = work.root.path().join("site");
    seed_pulled_site(&work, &site);
    let port = free_port();
    let _server = serve(&site, port);

    let target = work.root.path().join("target");
    let output = Command::new("uv")
        .args(["pip", "install", "--no-cache", "--python", &python, "--target"])
        .arg(&target)
        .arg("--index-url")
        .arg(format!("http://127.0.0.1:{port}/current/simple/"))
        .arg("first-party-demo==0.1.0")
        .env("UV_NO_CONFIG", "1")
        .output()
        .expect("run uv pip install");
    assert!(
        output.status.success(),
        "stdout: {}\nstderr: {}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(fs::read_to_string(target.join("first_party_demo/__init__.py")).unwrap(), "A = 1\n");
}

const FROM_LOCAL_STATE: [&str; 3] = ["republish", "pypi", "--from-local-state"];

impl Workspace {
    /// Shows the plan as text and gives the generation that its last line names.
    fn rebuild_plan(&self) -> (String, String) {
        let output = self.run(&FROM_LOCAL_STATE);
        assert_success(&output);
        let text = String::from_utf8(output.stdout).unwrap();
        let last = text.lines().last().unwrap_or_default().trim();
        let generation = last
            .strip_prefix("stuff republish pypi --from-local-state --confirm ")
            .unwrap_or_else(|| panic!("the plan doesn't end with the command that publishes it:\n{text}"));
        (text.clone(), generation.to_string())
    }

    fn rebuild(&self, generation: &str) -> Output {
        self.run(&[FROM_LOCAL_STATE.as_slice(), &["--confirm", generation]].concat())
    }

    fn served(&self) -> Vec<(String, Vec<u8>)> {
        let generation = format!("generations/{}/", self.current());
        let mut objects: Vec<_> = self
            .fake
            .state()
            .into_iter()
            .filter(|object| object.key.starts_with(&generation) || object.key.starts_with("wheels/"))
            .map(|object| (object.key, object.body))
            .collect();
        objects.sort();
        objects
    }

    /// The registry as another machine left it, with the given wheels. The rows with a reason are yanked, and
    /// the bool tells ours from mirrored ones.
    fn seed_registry(&self, wheels: &[(&Path, bool, Option<&str>)], public_base_url: &str) {
        let site = self.root.path().join("seeded");
        let mut yanked = rustc_hash::FxHashMap::default();
        let artifacts: Vec<_> = wheels
            .iter()
            .map(|(path, first_party, reason)| {
                let name = path.file_name().unwrap().to_str().unwrap();
                if let Some(reason) = reason {
                    yanked.insert(name.to_string(), Some(reason.to_string()));
                }
                let targets = vec![Target::new("3.15", "macos-arm64").unwrap()];
                let artifact =
                    ValidatedArtifact::new(WheelIdentity::parse(name).unwrap(), path.to_path_buf(), sha256_of(path), targets).unwrap();
                if *first_party { artifact.into_first_party() } else { artifact }
            })
            .collect();
        let (_, activation) = mypypi::store::publish(&artifacts, &site, &yanked, public_base_url).unwrap();
        for file in tree_files(&site) {
            let key = file.strip_prefix(&site).unwrap().to_str().unwrap().to_string();
            if !key.starts_with("current") && !key.starts_with('.') && !key.contains("/wheels/") {
                self.fake.seed(BUCKET, &key, &fs::read(&file).unwrap(), "application/octet-stream");
            }
        }
        self.fake.seed(BUCKET, "current", activation.generation_id.as_bytes(), "text/plain");
    }
}

#[test]
#[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
fn a_registry_that_lost_every_object_comes_back_from_the_local_state() {
    let mut work = Workspace::new();
    work.fake = FakeS3::start_retry();
    let live = work.wheel("live_demo-1.0-py3-none-any.whl", "live-demo", "1.0", "A = 1\n");
    work.seed_registry(&[(&live, false, Some("it was broken"))], "https://pypi.live.test");
    let first = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    assert_success(&work.publish_wheels(&[&first], &[]));
    let (promoted, served) = (work.current(), work.served());
    // A run that keeps its wheel here and stops before the promotion.
    let second = work.wheel("other_demo-0.1.0-py3-none-any.whl", "other-demo", "0.1.0", "A = 1\n");
    work.fake.reject_current(4, None);
    assert!(!work.publish_wheels(&[&second], &[]).status.success(), "the promotion is refused");

    work.fake = FakeS3::start_retry();
    assert_exit(&work.publish_wheels(&[&second], &[]), 3, "stuff republish pypi --from-local-state");
    let state_before: Vec<_> = tree_files(&work.state_dir()).iter().map(|path| (path.clone(), fs::read(path).unwrap())).collect();
    let (text, generation) = work.rebuild_plan();
    assert_eq!(generation, promoted);
    let left_out = text.split("Leaves out 1 version").nth(1).expect("the plan names what it leaves out");
    assert!(left_out.contains("\n  other-demo==0.1.0\n"), "{text}");
    assert!(text.contains("\n  first-party-demo==0.1.0\n  and 1 mirrored version from pypi.org\n"), "{text}");
    assert_exit(&work.rebuild(&"0".repeat(64)), 3, "Nothing was published");
    assert_eq!(work.requests_mutating(0), 0, "nothing may go out before the plan is confirmed");
    let state: Vec<_> = tree_files(&work.state_dir()).iter().map(|path| (path.clone(), fs::read(path).unwrap())).collect();
    assert!(state == state_before, "a plan or a refusal changed the local state");

    work.fake.reject_current(1, None);
    assert!(!work.rebuild(&generation).status.success(), "the promotion is refused");
    assert_success(&work.rebuild(&generation));
    assert_eq!(work.current(), promoted);
    assert!(work.served() == served, "the registry came back changed");
    assert_exit(&work.rebuild(&generation), 3, &promoted);
    assert_success(&work.publish_wheels(&[&first], &[]));
    assert_eq!(work.current(), promoted, "the next publish changed something");
}

/// A second loss right after a rebuild must not be worse than the first one.
#[test]
fn a_rebuilt_registry_names_what_is_missing_and_can_be_rebuilt_again() {
    let mut work = Workspace::new();
    let whole = work.wheel("whole_demo-1.0-py3-none-any.whl", "whole-demo", "1.0", "A = 1\n");
    let own = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    let platforms: Vec<_> = FLOOR_WHEELS.iter().map(|name| work.wheel(name, "plat-demo", "1.0", "A = 1\n")).collect();
    let mut wheels: Vec<(&Path, bool, Option<&str>)> = vec![(&whole, false, Some("it was broken")), (&own, true, None)];
    wheels.extend(platforms.iter().map(|path| (path.as_path(), true, None)));
    work.seed_registry(&wheels, "https://pypi.live.test");
    assert_exit(&work.run(&FROM_LOCAL_STATE), 3, "live generation");
    assert_success(&work.run(&["republish", "pypi"]));
    let promoted = work.current();

    // One wheel of a version with three is damaged, and another version keeps only the copy in the cache.
    let kept = work.state_dir().join("served/wheels");
    fs::write(kept.join(FLOOR_WHEELS[1]), b"cut").unwrap();
    let cache = work.state_dir().join("wheels");
    fs::create_dir_all(&cache).unwrap();
    fs::rename(kept.join("whole_demo-1.0-py3-none-any.whl"), cache.join("whole_demo-1.0-py3-none-any.whl")).unwrap();
    work.fake = FakeS3::start_verified();
    let (text, generation) = work.rebuild_plan();
    assert_ne!(generation, promoted);
    assert!(text.starts_with(&format!("pypi has no live generation. This machine promoted {promoted} last")), "{text}");
    let missing = text.split("Can't bring back 1 version").nth(1).expect("the plan names the missing version");
    assert!(missing.contains("\n  plat-demo==1.0\n"), "{text}");
    assert_eq!(work.requests_mutating(0), 0, "a plan wrote to the store");

    assert_success(&work.rebuild(&generation));
    assert_eq!(work.current(), generation);
    let rows = vec![(FIRST_PARTY_WHEEL.to_string(), true), ("whole_demo-1.0-py3-none-any.whl".to_string(), false)];
    assert_eq!(work.manifest(), rows);
    let page = String::from_utf8(work.object(&format!("generations/{generation}/simple/whole-demo/index.html"))).unwrap();
    assert!(page.contains("data-yanked=\"it was broken\""), "{page}");
    let served = work.served();

    fs::remove_dir_all(&cache).unwrap();
    work.fake = FakeS3::start_verified();
    let (text, again) = work.rebuild_plan();
    assert_eq!(again, generation, "{text}");
    assert_success(&work.rebuild(&again));
    assert!(work.served() == served, "the registry came back changed");

    let manifest = work.state_dir().join("served/manifests").join(format!("{generation}.json"));
    fs::remove_file(manifest).unwrap();
    work.fake = FakeS3::start_verified();
    assert_exit(&work.run(&FROM_LOCAL_STATE), 4, "has no copy of its manifest");
}

#[test]
fn the_store_rejects_a_mirrored_version_of_a_first_party_name() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    let site = work.root.path().join("direct");
    let identity = WheelIdentity::parse(FIRST_PARTY_WHEEL).unwrap();
    let targets = vec![Target::new("3.15", "macos-arm64").unwrap()];
    let artifact =
        ValidatedArtifact::new(identity, wheel.clone(), sha256_of(&wheel), targets.clone()).unwrap();
    let url = &Config::default().pypi.public_base_url;
    mypypi::store::publish(
        &[artifact.clone().into_first_party()],
        &site,
        &rustc_hash::FxHashMap::default(),
        url,
    )
    .unwrap();

    let other = work.wheel("first_party_demo-0.2.0-py3-none-any.whl", "first-party-demo", "0.2.0", "A = 2\n");
    let mirrored = ValidatedArtifact::new(
        WheelIdentity::parse("first_party_demo-0.2.0-py3-none-any.whl").unwrap(),
        other.clone(),
        sha256_of(&other),
        targets,
    )
    .unwrap();
    let error = mypypi::store::publish(&[mirrored], &site, &rustc_hash::FxHashMap::default(), url).unwrap_err();
    assert!(matches!(error.kind, mypypi::error::Kind::Conflict), "{error}");
}

#[test]
#[cfg(all(target_os = "linux", not(target_env = "musl")))]
fn a_non_musl_linux_host_refuses_to_publish_before_contacting_the_store() {
    let work = Workspace::new();
    let wheel = work.wheel(FIRST_PARTY_WHEEL, "first-party-demo", "0.1.0", "A = 1\n");
    let before = work.fake.requests().len();
    let output = work.publish_wheels(&[&wheel], &[]);
    assert_eq!(output.status.code(), Some(2), "{output:?}");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(stderr.contains("requires a supported host platform for wheel validation"), "{stderr}");
    assert_eq!(work.fake.requests().len(), before);
}

