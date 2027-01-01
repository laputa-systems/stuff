use std::fs::{self, File};
use std::time::{Duration, SystemTime};

use super::super::adopt::{self, Record, View};
use super::super::{NativeRecord, Rejection, RejectionKind, UpstreamRecord, adopt_site, names};
use super::{STALE_UPLOAD_AGE, Store};

fn store() -> (tempfile::TempDir, Store) {
    let root = tempfile::tempdir().unwrap();
    let store = Store::new(root.path().join("state"));
    store.ensure_dirs().unwrap();
    (root, store)
}

fn line(name: &str, vers: &str, cksum: &str) -> String {
    format!(
        r#"{{"name":"{name}","vers":"{vers}","deps":[],"cksum":"{cksum}","features":{{}},"yanked":false}}"#
    )
}

fn record(view: View, name: &str, vers: &str, cksum: &str) -> Record {
    let shard = names::shard_for_name(&names::lower_name(name)).unwrap();
    adopt::reconstruct_line(view, &shard, &line(name, vers, cksum))
        .unwrap()
        .record
}

fn native(name: &str, vers: &str, cksum: &str) -> NativeRecord {
    match record(View::Native, name, vers, cksum) {
        Record::Native(record) => record,
        Record::Upstream(_) => unreachable!(),
    }
}

fn upstream(name: &str, vers: &str, cksum: &str) -> UpstreamRecord {
    match record(View::Upstream, name, vers, cksum) {
        Record::Upstream(record) => record,
        Record::Native(_) => unreachable!(),
    }
}

fn refused<T>(result: Result<T, Rejection>, kind: RejectionKind, text: &str) {
    let error = result.err().unwrap_or_else(|| panic!("accepted: {text}"));
    assert_eq!(error.kind, kind, "{}", error.detail);
    assert!(error.detail.contains(text), "{}", error.detail);
}

fn digest(digit: &str) -> String {
    digit.repeat(64)
}

fn file_count(store: &Store) -> usize {
    fs::read_dir(store.blobs_dir()).unwrap().count()
}

#[test]
fn archives_are_stored_once_under_their_digest() {
    let (_root, store) = store();
    let first = store.ingest_blob(&b"archive"[..]).unwrap();
    assert_eq!(store.ingest_blob(&b"archive"[..]).unwrap(), first);
    assert_ne!(store.ingest_blob(&b"another"[..]).unwrap(), first);
    assert_eq!(fs::read(store.blob_path(&first)).unwrap(), b"archive");
    assert_eq!(file_count(&store), 2);
}

#[test]
fn verification_finds_corrupted_and_missing_archives() {
    let (_root, store) = store();
    let checksum = store.ingest_blob(&b"archive"[..]).unwrap();
    store.put_native_record(&native("demo", "1.0.0", &checksum)).unwrap();
    store.put_upstream_record(&upstream("other", "1.0.0", &checksum)).unwrap();
    store.verify().unwrap();

    fs::write(store.blob_path(&checksum), b"changed").unwrap();
    refused(store.verify(), RejectionKind::Integrity, "corrupted blob");

    fs::remove_file(store.blob_path(&checksum)).unwrap();
    refused(store.verify(), RejectionKind::Integrity, "missing blob for native crate demo 1.0.0");
    store.remove_native_record("demo", "1.0.0").unwrap();
    refused(store.verify(), RejectionKind::Integrity, "missing blob for upstream crate other 1.0.0");
}

#[test]
fn the_lock_clears_interrupted_archives_and_old_uploads() {
    let (_root, store) = store();
    let partial = store.blobs_dir().join(".tmp.1.crate");
    let recent = store.uploads_dir().join("recent");
    let old = store.uploads_dir().join("old");
    for path in [&partial, &recent, &old] {
        fs::write(path, b"partial").unwrap();
    }
    let age = Duration::from_secs(STALE_UPLOAD_AGE + 60);
    File::options().write(true).open(&old).unwrap().set_modified(SystemTime::now() - age).unwrap();

    store.with_lock(|| Ok(())).unwrap();
    assert!(!partial.exists() && !old.exists());
    assert!(recent.exists());
}

#[test]
fn a_repeated_record_is_not_new_and_other_bytes_conflict() {
    let (_root, store) = store();
    assert!(store.put_native_record(&native("demo", "1.0.0", &digest("a"))).unwrap());
    assert!(!store.put_native_record(&native("demo", "1.0.0", &digest("a"))).unwrap());
    refused(
        store.put_native_record(&native("demo", "1.0.0", &digest("b"))),
        RejectionKind::Conflict,
        "already exists with different checksum",
    );
    assert!(store.put_upstream_record(&upstream("demo", "1.0.0", &digest("a"))).unwrap());
    assert!(!store.put_upstream_record(&upstream("demo", "1.0.0", &digest("a"))).unwrap());
    refused(
        store.put_upstream_record(&upstream("demo", "1.0.0", &digest("b"))),
        RejectionKind::Conflict,
        "already exists with different checksum",
    );
    let loaded = store.load_native_records().unwrap();
    assert_eq!(loaded.len(), 1);
    assert_eq!(loaded[0].entry.cksum, digest("a"));
}

#[test]
fn build_metadata_does_not_make_a_version_distinct() {
    let (_root, store) = store();
    store.put_native_record(&native("demo", "1.0.0+one", &digest("a"))).unwrap();
    refused(
        store.put_native_record(&native("demo", "1.0.0+two", &digest("a"))),
        RejectionKind::Conflict,
        "build metadata ignored",
    );
    store.put_upstream_record(&upstream("demo", "1.0.0+one", &digest("a"))).unwrap();
    refused(
        store.put_upstream_record(&upstream("demo", "1.0.0", &digest("a"))),
        RejectionKind::Conflict,
        "build metadata ignored",
    );
}

#[test]
fn names_that_differ_only_by_case_or_separator_collide() {
    for other in ["Demo-Crate", "demo_crate", "DEMO_CRATE"] {
        let (_root, store) = store();
        store.put_native_record(&native("demo-crate", "1.0.0", &digest("a"))).unwrap();
        refused(
            store.put_native_record(&native(other, "2.0.0", &digest("b"))),
            RejectionKind::Conflict,
            "crate name collision",
        );
        store.put_upstream_record(&upstream("demo-crate", "1.0.0", &digest("a"))).unwrap();
        refused(
            store.put_upstream_record(&upstream(other, "2.0.0", &digest("b"))),
            RejectionKind::Conflict,
            "crate name collision",
        );
    }
}

#[test]
fn a_native_record_must_agree_with_its_entry() {
    for (from, to, field) in [
        (r#"  "name": "demo""#, r#"  "name": "else""#, "name"),
        (r#"  "vers": "1.0.0""#, r#"  "vers": "2.0.0""#, "vers"),
        (r#"  "yanked": false"#, r#"  "yanked": true"#, "yanked"),
        (r#"  "checksum": "a"#, r#"  "checksum": "b"#, "checksum"),
    ] {
        let (_root, store) = store();
        store.put_native_record(&native("demo", "1.0.0", &digest("a"))).unwrap();
        let path = store.native_dir().join("demo/1.0.0.json");
        let text = fs::read_to_string(&path).unwrap();
        assert!(text.contains(from), "{text}");
        fs::write(&path, text.replacen(from, to, 1)).unwrap();
        refused(store.load_native_records(), RejectionKind::Integrity, field);
    }
}

#[test]
fn an_upstream_record_in_another_crates_directory_is_refused() {
    let (_root, store) = store();
    store.put_upstream_record(&upstream("demo", "1.0.0", &digest("a"))).unwrap();
    fs::rename(store.upstream_dir().join("demo"), store.upstream_dir().join("else")).unwrap();
    refused(store.load_upstream_records(), RejectionKind::Integrity, "in wrong directory else");
}

#[test]
fn toml_records_are_refused_before_anything_is_stored() {
    let (root, store) = store();
    fs::create_dir_all(store.native_dir().join("demo")).unwrap();
    fs::write(store.native_dir().join("demo/1.0.0.toml"), "").unwrap();
    let text = "run `stuff archive cargo migrate-state` once";
    refused(store.load_native_records(), RejectionKind::Input, text);
    refused(store.put_native_record(&native("demo", "2.0.0", &digest("a"))), RejectionKind::Input, text);

    let site = root.path().join("site");
    let checksum = crate::publish::lower_hex(<sha2::Sha256 as sha2::Digest>::digest(b"archive"));
    for directory in ["blobs", "generations/one/registry/de/mo", "generations/one/crates-io"] {
        fs::create_dir_all(site.join(directory)).unwrap();
    }
    fs::write(site.join(format!("blobs/{checksum}.crate")), b"archive").unwrap();
    fs::write(site.join("generations/one/registry/de/mo/demo"), line("demo", "1.0.0", &checksum)).unwrap();
    std::os::unix::fs::symlink("generations/one", site.join("current")).unwrap();
    refused(adopt_site(&store, &site), RejectionKind::Input, text);
    assert_eq!(file_count(&store), 0);

    fs::remove_file(store.native_dir().join("demo/1.0.0.toml")).unwrap();
    assert_eq!(adopt_site(&store, &site).unwrap().native, 1);
}
