//! Offline validation of archived pins and, when needed, their Cargo project.

use std::collections::{HashMap, HashSet};
use std::path::Path;

use super::{Store, input, integrity, message_of, operation, read_dir};
use super::pins::{self, Pin, Pins};
use super::super::{Rejection, mirror, model::IndexEntry, names, project, semver::Version};
use crate::publish::PublishError;

/// Validate selected pin files (all when `project` is None), then verify projects
/// with Cargo outside the store lock. Empty registries need no project source.
pub fn validate(store: &Store, project: Option<&str>, project_source: Option<&Path>, mirror_url: &str) -> Result<(), Rejection> {
    validate_using(store, project, project_source, mirror_url, project::verify)
}

fn validate_using(
    store: &Store, project: Option<&str>, project_source: Option<&Path>, mirror_url: &str,
    verify: impl Fn(&Store, &str, &str, &Path) -> Result<(), Rejection>,
) -> Result<(), Rejection> {
    store.assert_current_format()?;
    if !store.pins_dir().exists() { return Ok(()); }
    let mut paths: Vec<_> = read_dir(&store.pins_dir())?.into_iter().map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "json"))
        .filter(|path| project.is_none_or(|name| path.file_stem().is_some_and(|stem| stem == name)))
        .collect();
    paths.sort();
    if paths.is_empty() && project.is_some() {
        return Err(input(format!("project '{}' not found in pins", project.unwrap_or_default())));
    }
    for path in paths {
        let pins = store.with_lock(|| {
            store.assert_current_format()?;
            let pins = pins::read_pins(&path)?;
            store.verify_locked()?;
            validate_archive(store, &pins)?;
            Ok(pins)
        })?;
        if pins.registry.is_empty() { continue; }
        let lock = pins.lock_content.as_deref().ok_or_else(|| input("validate: pins file has no captured Cargo.lock (re-import the lockfile)"))?;
        let source = project_source.ok_or_else(|| input("validate: pinned archive is intact but project manifests are required for offline verification; re-run with --project-dir <workspace>"))?;
        verify(store, lock, mirror_url, source)?;
    }
    Ok(())
}

fn validate_pin(pin: &Pin) -> Result<(), Rejection> {
    names::validate_crate_name(&pin.name)?;
    Version::parse(&pin.version)?;
    if pin.checksum.is_empty() || pin.checksum == "." || pin.checksum == ".."
        || pin.checksum.chars().any(|c| matches!(c, '/' | '\\' | '\0'))
    { return Err(input("invalid pin checksum")); }
    Ok(())
}

fn validate_archive(store: &Store, pins: &Pins) -> Result<(), Rejection> {
    for pin in &pins.registry {
        validate_pin(pin)?;
        let path = store.upstream_dir().join(names::lower_name(&pin.name)).join(format!("{}.json", pin.version));
        if !path.exists() || !store.blob_path(&pin.checksum).exists() {
            return Err(integrity(format!("incomplete archive: missing package {} {}", pin.name, pin.version)));
        }
        let record = store.read_upstream(&path)?;
        if record.checksum != pin.checksum {
            return Err(integrity(format!("archive checksum changed for {} {}: pin {} != record {}", pin.name, pin.version, pin.checksum, record.checksum)));
        }
        if record.vers != pin.version || names::lower_name(&record.name) != names::lower_name(&pin.name) {
            return Err(integrity(format!("archive record identity changed for {} {}", pin.name, pin.version)));
        }
        let entry = IndexEntry::from_json_line(&record.raw_index_line)
            .map_err(|e| integrity(format!("invalid cached index line for {} {}: {}", pin.name, pin.version, message_of(&e))))?;
        if entry.cksum != pin.checksum || names::lower_name(&entry.name) != names::lower_name(&pin.name) || entry.vers != pin.version {
            return Err(integrity(format!("cached index line mismatch for {} {}", pin.name, pin.version)));
        }
        if entry.yanked { return Err(integrity(format!("archived package {} {} is yanked upstream", pin.name, pin.version))); }
    }
    if let Some(lock) = &pins.lock_content {
        let packages = mirror::parse_lockfile_packages(lock).map_err(|e| match e {
            PublishError::Usage(message) => input(message),
            PublishError::Integrity(message) => integrity(message),
            other => operation(other.to_string()),
        })?;
        // Like the oracle, the last checksummed entry for an identity wins,
        // irrespective of source. Reverse coverage applies only to crates.io.
        let mut locked = HashMap::new();
        for package in &packages {
            if let Some(checksum) = &package.checksum {
                locked.insert((names::lower_name(&package.name), package.version.as_str()), checksum);
            }
        }
        let mut pinned = HashSet::new();
        for pin in &pins.registry {
            let name = names::lower_name(&pin.name);
            let checksum = locked.get(&(name.clone(), pin.version.as_str()))
                .ok_or_else(|| integrity(format!("pinned package {} {} missing from lockfile", pin.name, pin.version)))?;
            if **checksum != pin.checksum {
                return Err(integrity(format!("pin checksum changed for {} {}", pin.name, pin.version)));
            }
            pinned.insert((name, pin.version.as_str(), pin.checksum.as_str()));
        }
        for package in &packages {
            if let Some(checksum) = &package.checksum
                && package.source.as_deref().is_some_and(mirror::is_crates_io_source)
                && !pinned.contains(&(names::lower_name(&package.name), package.version.as_str(), checksum.as_str()))
            {
                return Err(integrity(format!("lockfile package {} {} not in pinned archive", package.name, package.version)));
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use super::super::super::RejectionKind;
    use std::path::PathBuf;

    // Independent hand-written archive and pins, with the standard SHA-256 of "abc".
    const SUM: &str = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    const EMPTY: &str = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    const SOURCE: &str = "registry+https://github.com/rust-lang/crates.io-index";
    const URL: &str = "http://127.0.0.1:1/index/";
    const RECORD: &str = r#"{"name":"Demo","vers":"1.0.0","checksum":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad","raw_index_line":"{\"name\":\"Demo\",\"vers\":\"1.0.0\",\"deps\":[],\"cksum\":\"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\",\"features\":{},\"yanked\":false}","acquired_at":1}"#;

    struct Fixture { _tmp: tempfile::TempDir, store: Store, pins: Pins, record: PathBuf }
    impl Fixture {
        fn new() -> Self {
            let tmp = tempfile::tempdir().unwrap();
            let store = Store::new(tmp.path().join("state"));
            store.ensure_dirs().unwrap();
            fs::create_dir_all(store.upstream_dir().join("demo")).unwrap();
            let record = store.upstream_dir().join("demo/1.0.0.json");
            fs::write(&record, RECORD).unwrap();
            fs::write(store.blob_path(SUM), b"abc").unwrap();
            fs::write(store.blob_path(EMPTY), b"").unwrap();
            let pins = Pins { project: Some("p".into()), lock_content: Some(lock("Demo", Some(SOURCE), Some(SUM))),
                registry: vec![Pin { name: "Demo".into(), version: "1.0.0".into(), checksum: SUM.into(), source: SOURCE.into() }], ..Pins::default() };
            let f = Self { _tmp: tmp, store, pins, record };
            f.save(); f
        }
        fn save(&self) { pins::write_pins(&self.store.pins_dir().join("p.json"), &self.pins).unwrap(); }
        fn check(&self) -> Result<(), Rejection> { validate(&self.store, Some("p"), None, URL) }
        fn archive(&self) -> Result<(), Rejection> { self.store.with_lock(|| { self.store.verify_locked()?; validate_archive(&self.store, &self.pins) }) }
        fn reject(&self, text: &str) {
            let error = self.archive().unwrap_err();
            assert_eq!(error.kind, RejectionKind::Integrity, "{error:?}");
            assert!(error.detail.contains(text), "{error:?}");
        }
    }
    fn lock(name: &str, source: Option<&str>, checksum: Option<&str>) -> String {
        format!("[[package]]\nname = \"{name}\"\nversion = \"1.0.0\"\n{}{}",
            source.map(|s| format!("source = \"{s}\"\n")).unwrap_or_default(),
            checksum.map(|s| format!("checksum = \"{s}\"\n")).unwrap_or_default())
    }

    #[test]
    fn archive_project_selection_and_verifier_boundary() {
        let f = Fixture::new();
        f.archive().unwrap();
        assert_eq!(f.check().unwrap_err().kind, RejectionKind::Input);
        let source = f._tmp.path().join("project");
        let mut_called = std::cell::Cell::new(false);
        validate_using(&f.store, Some("p"), Some(&source), URL, |store, lock, url, path| {
            // Acquiring the lock here proves the archive lock is released before Cargo.
            store.with_lock(|| Ok(()))?;
            assert_eq!(lock, f.pins.lock_content.as_deref().unwrap());
            assert_eq!(url, URL); assert_eq!(path, source); mut_called.set(true); Ok(())
        }).unwrap();
        assert!(mut_called.get());
        assert_eq!(validate(&f.store, Some("missing"), None, URL).unwrap_err().kind, RejectionKind::Input);
        assert_eq!(validate(&f.store, None, Some(&source), URL).unwrap_err().kind, RejectionKind::Input);
        // Real verifier sees the mismatched lock before it runs Cargo.
        fs::create_dir(&source).unwrap();
        fs::write(source.join("Cargo.toml"), "[package]\nname='probe'\nversion='1.0.0'\n").unwrap();
        fs::write(source.join("Cargo.lock"), "version = 4\n").unwrap();
        assert_eq!(validate(&f.store, Some("p"), Some(&source), URL).unwrap_err().kind, RejectionKind::Integrity);
        fs::create_dir(source.join("src")).unwrap();
        fs::write(source.join("src/lib.rs"), "pub fn probe() {}\n").unwrap();
        fs::write(source.join("Cargo.toml"), "[package]\nname='probe'\nversion='1.0.0'\n[dependencies]\ndemo='1.0.0'\n").unwrap();
        let mut pins = f.pins.clone();
        pins.lock_content.as_mut().unwrap().push_str("\n[[package]]\nname = 'probe'\nversion = '1.0.0'\ndependencies = ['demo']\n");
        fs::write(source.join("Cargo.lock"), pins.lock_content.as_ref().unwrap()).unwrap();
        pins::write_pins(&f.store.pins_dir().join("p.json"), &pins).unwrap();
        let error = validate(&f.store, Some("p"), Some(&source), URL).unwrap_err();
        assert_eq!(error.kind, RejectionKind::Network);
        assert!(error.detail.contains("cargo metadata --locked"));
    }

    #[test]
    fn empty_registry_missing_locks_and_absent_state() {
        let mut f = Fixture::new();
        f.pins.registry.clear(); f.pins.lock_content = Some("version = 4\n".into()); f.save();
        validate(&f.store, Some("p"), None, "invalid-url").unwrap();
        f.pins.lock_content = None; f.save();
        validate(&f.store, None, None, URL).unwrap();
        f.pins.registry.push(Pin { name: "Demo".into(), version: "1.0.0".into(), checksum: SUM.into(), source: SOURCE.into() });
        f.save();
        assert!(f.check().unwrap_err().detail.contains("no captured Cargo.lock"));
        let absent = Store::new(f._tmp.path().join("absent"));
        validate(&absent, Some("missing"), None, URL).unwrap();
    }

    #[test]
    fn archive_identity_index_and_blob_fail_closed() {
        let mut f = Fixture::new();
        fs::remove_file(&f.record).unwrap(); f.reject("incomplete archive");
        fs::write(&f.record, RECORD).unwrap();
        fs::remove_file(f.store.blob_path(SUM)).unwrap(); f.reject("missing blob for upstream crate");
        fs::write(f.store.blob_path(SUM), b"abc").unwrap();
        f.pins.registry[0].checksum = EMPTY.into(); f.reject("archive checksum changed");
        f.pins.registry[0].checksum = SUM.into();
        fs::write(&f.record, RECORD.replacen("\"vers\":\"1.0.0\"", "\"vers\":\"2.0.0\"", 1)).unwrap(); f.reject("identity changed");
        fs::write(&f.record, RECORD.replace("\\\"name\\\":\\\"Demo\\\"", "\\\"name\\\":\\\"Other\\\"")).unwrap(); f.reject("index line mismatch");
        fs::write(&f.record, RECORD.replace(&format!("\\\"cksum\\\":\\\"{SUM}\\\""), &format!("\\\"cksum\\\":\\\"{EMPTY}\\\""))).unwrap(); f.reject("index line mismatch");
        fs::write(&f.record, RECORD.replace("\\\"vers\\\":\\\"1.0.0\\\"", "\\\"vers\\\":\\\"2.0.0\\\"")).unwrap(); f.reject("index line mismatch");
        fs::write(&f.record, RECORD.replace("\\\"yanked\\\":false", "\\\"yanked\\\":true")).unwrap(); f.reject("yanked upstream");
        fs::write(&f.record, RECORD.replace("\\\"deps\\\":[]", "\\\"deps\\\":false")).unwrap(); f.reject("invalid cached index line");
        fs::write(&f.record, RECORD).unwrap();
        fs::write(f.store.blob_path(SUM), b"bad").unwrap(); f.reject("corrupted blob");
    }

    #[test]
    fn lock_checks_all_sources_and_checksums_in_oracle_order() {
        let mut f = Fixture::new();
        f.pins.lock_content = Some(lock("Demo", Some(SOURCE), None)); f.reject("missing from lockfile");
        f.pins.lock_content = Some(lock("Demo", None, Some(SUM))); f.archive().unwrap();
        f.pins.lock_content = Some(lock("Demo", Some("git+https://example.invalid/repo"), Some(SUM))); f.archive().unwrap();
        f.pins.lock_content = Some(format!("{}{}", lock("Demo", Some(SOURCE), Some(SUM)), lock("demo", Some("registry+https://other.invalid"), Some(EMPTY))));
        f.reject("pin checksum changed");
        f.pins.lock_content = Some(format!("{}{}", lock("Demo", Some("registry+https://other.invalid"), Some(EMPTY)), lock("demo", Some(SOURCE), Some(SUM))));
        f.archive().unwrap();
        f.pins.lock_content = Some(format!("{}{}", lock("Demo", Some(SOURCE), Some(SUM)), lock("extra", Some(SOURCE), Some(EMPTY))));
        f.reject("not in pinned archive");
        f.pins.lock_content = Some(format!("{}{}", lock("Demo", Some(SOURCE), Some(SUM)), lock("extra", Some(SOURCE), None)));
        f.archive().unwrap(); // The oracle does not demand checksums during validation.
        assert!(mirror::parse_lockfile_pins(f.pins.lock_content.as_ref().unwrap()).is_err());
        let mixed_errors = format!("{}[[package]]\nname='bad'\nversion='1.0.0'\nchecksum=false\n", lock("Demo", Some(SOURCE), None));
        assert!(matches!(mirror::parse_lockfile_pins(&mixed_errors), Err(PublishError::Integrity(_))));
        f.pins.lock_content = Some("version = 99\n".into());
        assert_eq!(f.archive().unwrap_err().kind, RejectionKind::Input);
    }
}
