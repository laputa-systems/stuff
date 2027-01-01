//! In-place, resumable conversion of legacy TOML archive records.

use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};

use deser_value::{Kind, Value};

use super::{Store, conflict, integrity, message_of, names, native_from_value, native_record_json,
    operation, pretty, read_dir, store_error, sync_dir, unique_suffix, Version};
use super::pins::Pins;
use super::super::Rejection;

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct MigrationSummary {
    pub native: usize,
    pub pins: usize,
}

/// Convert legacy native records, then pins, under the exclusive store lock.
/// Completed records remain converted on error; rerunning resumes at the first source left.
pub fn migrate_state(store: &Store) -> Result<MigrationSummary, Rejection> {
    store.with_lock(|| {
        let mut summary = MigrationSummary::default();
        let mut native = Vec::new();
        for dir in read_dir(&store.native_dir())? {
            let path = dir.path();
            let ty = dir.file_type().map_err(|e| operation(format!("could not inspect {}: {e}", path.display())))?;
            if ty.is_symlink() {
                return Err(integrity(format!("unexpected symlink {}", path.display())));
            }
            if ty.is_dir() {
                native.extend(toml_paths(&path)?);
            }
        }
        native.sort();
        for path in native {
            migrate_native(store, &path)?;
            summary.native += 1;
        }
        for path in toml_paths(&store.pins_dir())? {
            migrate_pins(&path)?;
            summary.pins += 1;
        }
        Ok(summary)
    })
}

fn toml_paths(dir: &Path) -> Result<Vec<PathBuf>, Rejection> {
    let mut paths: Vec<_> = read_dir(dir)?.into_iter().map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "toml")).collect();
    paths.sort();
    Ok(paths)
}

fn load(path: &Path) -> Result<Value, Rejection> {
    let metadata = fs::symlink_metadata(path).map_err(|e| integrity(format!("cannot read legacy record {}: {e}", path.display())))?;
    if !metadata.file_type().is_file() {
        return Err(integrity(format!("legacy record {} is not a regular file", path.display())));
    }
    let text = fs::read_to_string(path).map_err(|e| integrity(format!("cannot read legacy record {}: {e}", path.display())))?;
    deser_toml::from_str(&text).map_err(|e| integrity(format!("cannot read legacy record {}: {e}", path.display())))
}

fn component(value: &str) -> bool {
    !value.is_empty() && value != "." && value != ".."
        && !value.chars().any(|c| c == '/' || c == '\\' || c == '\0')
}

fn validate_native_path(path: &Path, name: &str, vers: &str, checksum: &str) -> Result<Version, Rejection> {
    let invalid = |e: String| integrity(format!("invalid native record {}: {e}", path.display()));
    names::validate_crate_name(name).map_err(|e| invalid(message_of(&e)))?;
    let version = Version::parse(vers).map_err(|e| invalid(message_of(&e)))?;
    if path.parent().and_then(Path::file_name).and_then(|s| s.to_str()) != Some(names::lower_name(name).as_str())
        || path.file_stem().and_then(|s| s.to_str()) != Some(vers)
        || !component(checksum) {
        return Err(invalid("path or checksum does not match a safe record identity".into()));
    }
    Ok(version)
}

// The shared JSON writer maps unsupported values and non-finite floats to null.
// Do not delete the legacy source if an unknown entry field would lose information.
fn json_compatible(value: &Value) -> bool {
    match value.kind() {
        Kind::Null | Kind::Bool(_) | Kind::U64(_) | Kind::I64(_) | Kind::Str(_) => true,
        Kind::F32(n) => n.is_finite(),
        Kind::F64(n) => n.is_finite(),
        Kind::Seq(items) => items.iter().all(json_compatible),
        Kind::Map(items) => items.iter().all(|(key, value)| key.as_str().is_some() && json_compatible(value)),
        _ => false,
    }
}

fn migrate_native(store: &Store, path: &Path) -> Result<(), Rejection> {
    let record = native_from_value(&load(path)?, path)?;
    let entry = &record.entry;
    if entry.extra.iter().any(|(_, value)| !json_compatible(value)) {
        return Err(integrity(format!("invalid legacy native record {}: unsupported JSON value", path.display())));
    }
    let version = validate_native_path(path, &entry.name, &entry.vers, &entry.cksum)?;
    // Existing JSON may have a different spelling or build metadata but the same identity.
    for dir in read_dir(&store.native_dir())? {
        let dir_path = dir.path();
        if names::normalized_key(&dir.file_name().to_string_lossy()) != names::normalized_key(&entry.name) {
            continue;
        }
        let ty = dir.file_type().map_err(|e| operation(format!("could not inspect {}: {e}", dir_path.display())))?;
        if !ty.is_dir() { return Err(integrity(format!("invalid native directory {}", dir_path.display()))); }
        for file in read_dir(&dir_path)? {
            let other_path = file.path();
            if other_path.extension().is_none_or(|ext| ext != "json") || other_path == path.with_extension("json") { continue; }
            let ty = file.file_type().map_err(|e| operation(format!("could not inspect {}: {e}", other_path.display())))?;
            if !ty.is_file() { return Err(integrity(format!("invalid native record {}", other_path.display()))); }
            let other = store.read_native(&other_path)?;
            let other_version = validate_native_path(&other_path, &other.entry.name, &other.entry.vers, &other.entry.cksum)?;
            if other.entry.name != entry.name {
                return Err(conflict(format!("crate name {} conflicts with {}", entry.name, other.entry.name)));
            }
            if other_path != path.with_extension("json") && other_version.uniqueness_key() == version.uniqueness_key() {
                return Err(conflict(format!("version {} conflicts with {}", entry.vers, other.entry.vers)));
            }
        }
    }
    replace(path, native_record_json(entry).as_bytes())
}

fn migrate_pins(path: &Path) -> Result<(), Rejection> {
    let pins = Pins::from_value(&load(path)?).map_err(|e| integrity(format!("invalid legacy pins {}: {}", path.display(), message_of(&e))))?;
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("");
    if !component(stem) || pins.project.as_deref().is_some_and(|s| !component(s)) {
        return Err(integrity(format!("invalid legacy pins project {}", path.display())));
    }
    for pin in &pins.registry {
        names::validate_crate_name(&pin.name).map_err(|e| integrity(format!("invalid legacy pins {}: {}", path.display(), message_of(&e))))?;
        Version::parse(&pin.version).map_err(|e| integrity(format!("invalid legacy pins {}: {}", path.display(), message_of(&e))))?;
        if !component(&pin.checksum) { return Err(integrity(format!("invalid legacy pin checksum in {}", path.display()))); }
    }
    replace(path, pretty(&pins.to_value()).as_bytes())
}

// Install without ever replacing a target, including a concurrently created one. Both
// the destination and its directory are synced before removing the only legacy copy.
fn replace(path: &Path, data: &[u8]) -> Result<(), Rejection> {
    let target = path.with_extension("json");
    let parent = path.parent().ok_or_else(|| operation("legacy path has no parent"))?;
    let temp = parent.join(format!(".tmp.migrate.{}", unique_suffix()));
    stuff_store::create_durable(&temp, |file| file.write_all(data))
        .map_err(|e| operation(format!("could not write {}: {e}", temp.display())))?;
    let install = fs::hard_link(&temp, &target);
    let _ = fs::remove_file(&temp);
    if let Err(e) = install {
        if e.kind() != std::io::ErrorKind::AlreadyExists {
            return Err(operation(format!("could not install {}: {e}", target.display())));
        }
    }
    let metadata = fs::symlink_metadata(&target).map_err(|e| operation(format!("could not inspect {}: {e}", target.display())))?;
    if !metadata.file_type().is_file() {
        return Err(conflict(format!("{} already exists and is not a regular file", target.display())));
    }
    let existing = fs::read(&target).map_err(|e| operation(format!("could not read {}: {e}", target.display())))?;
    if existing != data {
        return Err(conflict(format!("{} already exists and differs from {}", target.display(), path.display())));
    }
    File::open(&target).and_then(|file| file.sync_all())
        .map_err(|e| operation(format!("could not sync {}: {e}", target.display())))?;
    sync_dir(parent).map_err(store_error)?;
    fs::remove_file(path).map_err(|e| operation(format!("could not remove {}: {e}", path.display())))?;
    sync_dir(parent).map_err(store_error)
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::super::RejectionKind;

    const SUM: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
    const NATIVE_JSON: &str = concat!(
        "{\n  \"name\": \"alpha\",\n  \"vers\": \"0.2.0\",\n",
        "  \"checksum\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\n",
        "  \"yanked\": true,\n  \"entry\": {\n    \"name\": \"alpha\",\n    \"vers\": \"0.2.0\",\n",
        "    \"deps\": [\n      {\n        \"name\": \"serde\",\n        \"req\": \"^1\",\n",
        "        \"features\": [\n          \"std\"\n        ],\n        \"optional\": true,\n",
        "        \"default_features\": false,\n        \"target\": \"cfg(unix)\",\n",
        "        \"kind\": \"dev\",\n        \"registry\": null,\n        \"package\": \"serde_json\"\n      }\n    ],\n",
        "    \"cksum\": \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\n",
        "    \"features\": {\n      \"std\": [\n        \"dep:serde\"\n      ]\n    },\n",
        "    \"yanked\": true,\n    \"links\": \"alpha-sys\",\n    \"v\": 2\n  }\n}"
    );
    const PINS: &str = "project = \"proj\"\nunsupported = [\"git: x 1.0.0\"]\n\n[[registry]]\nname = \"itoa\"\nversion = \"1.0.0\"\nchecksum = \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\n";
    const PINS_JSON: &str = concat!(
        "{\n  \"project\": \"proj\",\n  \"registry\": [\n    {\n      \"name\": \"itoa\",\n",
        "      \"version\": \"1.0.0\",\n      \"checksum\": \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\",\n",
        "      \"source\": \"registry+https://github.com/rust-lang/crates.io-index\"\n    }\n  ],\n",
        "  \"unsupported\": [\n    \"git: x 1.0.0\"\n  ]\n}"
    );

    fn native(name: &str, version: &str) -> String {
        format!("name = \"{name}\"\nvers = \"{version}\"\nchecksum = \"{SUM}\"\nyanked = true\n\n[entry]\nname = \"{name}\"\nvers = \"{version}\"\ncksum = \"{SUM}\"\nyanked = true\nv = 2\nlinks = \"alpha-sys\"\n\n[entry.features]\nstd = [\"dep:serde\"]\n\n[[entry.deps]]\nname = \"serde\"\nreq = \"^1\"\nfeatures = [\"std\"]\noptional = true\ndefault_features = false\nkind = \"dev\"\ntarget = \"cfg(unix)\"\npackage = \"serde_json\"\n")
    }

    fn fixture() -> (tempfile::TempDir, Store) {
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../.work/tmp");
        fs::create_dir_all(&root).unwrap();
        let dir = tempfile::Builder::new().prefix("migrate-test-").tempdir_in(root).unwrap();
        let store = Store::new(dir.path().join("state"));
        store.ensure_dirs().unwrap();
        (dir, store)
    }

    fn put(store: &Store, relative: &str, text: &str) -> PathBuf {
        let path = store.state_dir().join(relative);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, text).unwrap();
        path
    }

    #[test]
    fn reference_bytes_readability_and_idempotence() {
        let (_tmp, store) = fixture();
        let source = put(&store, "native/alpha/0.2.0.toml", &native("alpha", "0.2.0"));
        let pins = put(&store, "pins/proj.toml", PINS);
        assert!(store.load_native_records().is_err());
        assert_eq!(migrate_state(&store).unwrap(), MigrationSummary { native: 1, pins: 1 });
        assert!(!source.exists() && !pins.exists());
        assert_eq!(fs::read_to_string(source.with_extension("json")).unwrap(), NATIVE_JSON);
        assert_eq!(fs::read_to_string(pins.with_extension("json")).unwrap(), PINS_JSON);
        let entries = store.load_native_records().unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].entry.index_line(), format!(concat!(
            "{{\"name\":\"alpha\",\"vers\":\"0.2.0\",\"deps\":[{{\"name\":\"serde\",\"req\":\"^1\",",
            "\"features\":[\"std\"],\"optional\":true,\"default_features\":false,\"target\":\"cfg(unix)\",",
            "\"kind\":\"dev\",\"registry\":null,\"package\":\"serde_json\"}}],\"cksum\":\"{}\",",
            "\"features\":{{\"std\":[\"dep:serde\"]}},\"yanked\":true,\"links\":\"alpha-sys\",\"v\":2}}"), SUM));
        let pins = super::super::pins::read_pins(&pins.with_extension("json")).unwrap();
        assert_eq!(pins.registry[0].name, "itoa");
        assert_eq!(pins.unsupported, ["git: x 1.0.0"]);
        assert_eq!(migrate_state(&store).unwrap(), MigrationSummary::default());
    }

    #[test]
    fn conflict_interrupts_in_order_and_matching_targets_resume() {
        let (_tmp, store) = fixture();
        let first = put(&store, "native/alpha/0.2.0.toml", &native("alpha", "0.2.0"));
        let second = put(&store, "native/beta/0.2.0.toml", &native("beta", "0.2.0"));
        let pin = put(&store, "pins/proj.toml", PINS);
        let target = put(&store, "native/beta/0.2.0.json", "different");
        assert_eq!(migrate_state(&store).unwrap_err().kind, RejectionKind::Conflict);
        assert!(!first.exists());
        assert_eq!(fs::read_to_string(first.with_extension("json")).unwrap(), NATIVE_JSON);
        assert_eq!(fs::read_to_string(&target).unwrap(), "different");
        assert!(second.exists() && pin.exists());
        fs::remove_file(&target).unwrap();
        // Simulate interruption after a durable install, before deleting the legacy source.
        put(&store, "native/alpha/0.2.0.toml", &native("alpha", "0.2.0"));
        put(&store, "pins/proj.json", PINS_JSON);
        assert_eq!(migrate_state(&store).unwrap(), MigrationSummary { native: 2, pins: 1 });
        assert_eq!(migrate_state(&store).unwrap(), MigrationSummary::default());
        assert_eq!(fs::read_to_string(pin.with_extension("json")).unwrap(), PINS_JSON);
    }

    #[test]
    fn malformed_or_unsafe_sources_are_preserved() {
        for (relative, source) in [
            ("native/alpha/0.2.0.toml", "not = [".to_string()),
            ("native/alpha/0.2.0.toml", native("alpha", "0.2.0").replacen("yanked = true", "yanked = false", 1)),
            ("native/wrong/0.2.0.toml", native("alpha", "0.2.0")),
            ("native/alpha/0.3.0.toml", native("alpha", "0.2.0")),
            ("native/alpha/0.2.0.toml", native("../alpha", "0.2.0")),
            ("native/alpha/0.2.0.toml", native("alpha", "0.2.0").replace(SUM, "../escape")),
            ("native/alpha/0.2.0.toml", native("alpha", "0.2.0").replace("v = 2", "v = 2\nextra = nan")),
            ("native/alpha/0.2.0.toml", native("alpha", "0.2.0").replace("v = 2", "v = 2\nextra = 1979-05-27")),
            ("pins/proj.toml", "registry = 42".to_string()),
            ("pins/proj.toml", PINS.replace("itoa", "../escape")),
            ("pins/proj.toml", PINS.replace("1.0.0\"\nchecksum", "../x\"\nchecksum")),
            ("pins/proj.toml", PINS.replace("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "../escape")),
        ] {
            let (_tmp, store) = fixture();
            let path = put(&store, relative, &source);
            assert!(migrate_state(&store).is_err(), "{relative}: {source}");
            assert_eq!(fs::read_to_string(&path).unwrap(), source);
            assert!(!path.with_extension("json").exists());
        }
    }

    #[test]
    fn conflicting_version_identities_and_pin_bytes_are_not_replaced() {
        let (_tmp, store) = fixture();
        let first = put(&store, "native/alpha/0.2.0+one.toml", &native("alpha", "0.2.0+one"));
        let second = put(&store, "native/alpha/0.2.0+two.toml", &native("alpha", "0.2.0+two"));
        assert_eq!(migrate_state(&store).unwrap_err().kind, RejectionKind::Conflict);
        assert!(!first.exists());
        assert!(second.exists());
        fs::remove_file(&second).unwrap();
        let pin = put(&store, "pins/proj.toml", PINS);
        let target = put(&store, "pins/proj.json", "{}");
        assert_eq!(migrate_state(&store).unwrap_err().kind, RejectionKind::Conflict);
        assert!(pin.exists());
        assert_eq!(fs::read_to_string(target).unwrap(), "{}");
    }

    #[test]
    fn migration_waits_for_the_store_lock() {
        use std::sync::mpsc;
        use std::time::Duration;
        let (_tmp, store) = fixture();
        let pin = put(&store, "pins/proj.toml", PINS);
        let (locked_tx, locked_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let (started_tx, started_rx) = mpsc::channel();
        let (done_tx, done_rx) = mpsc::channel();
        std::thread::scope(|scope| {
            let store_ref = &store;
            scope.spawn(move || store_ref.with_lock(|| {
                locked_tx.send(()).unwrap();
                release_rx.recv().unwrap();
                Ok(())
            }).unwrap());
            locked_rx.recv().unwrap();
            scope.spawn(move || {
                started_tx.send(()).unwrap();
                done_tx.send(migrate_state(store_ref)).unwrap();
            });
            started_rx.recv().unwrap();
            assert!(done_rx.recv_timeout(Duration::from_millis(150)).is_err());
            assert!(pin.exists());
            release_tx.send(()).unwrap();
            assert_eq!(done_rx.recv_timeout(Duration::from_secs(10)).unwrap().unwrap(),
                MigrationSummary { native: 0, pins: 1 });
        });
    }

    #[cfg(unix)]
    #[test]
    fn symlinks_and_unreadable_sources_remain_untouched() {
        use std::os::unix::fs::symlink;
        let (_tmp, store) = fixture();
        let outside = put(&store, "outside", PINS);
        let source = store.pins_dir().join("proj.toml");
        symlink(&outside, &source).unwrap();
        assert!(migrate_state(&store).is_err());
        assert!(source.symlink_metadata().unwrap().file_type().is_symlink());
        assert_eq!(fs::read_to_string(outside).unwrap(), PINS);
        assert!(!source.with_extension("json").exists());
        fs::remove_file(&source).unwrap();
        fs::write(&source, b"\xff\xfe").unwrap();
        assert!(migrate_state(&store).is_err());
        assert_eq!(fs::read(&source).unwrap(), b"\xff\xfe");
    }
}
