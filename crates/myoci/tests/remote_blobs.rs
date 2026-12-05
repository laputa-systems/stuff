#![forbid(unsafe_code)]

use std::path::{Path, PathBuf};

use myoci::state::State;
use stuff_oci::RepositoryName;

fn layout() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/fixtures/oci/layout")
}

fn published_site(work: &Path) -> (PathBuf, String) {
    let state = State::new(work.join("origin-state"));
    let repository = RepositoryName::parse("example/app").unwrap();
    myoci::import::import_layout(&state, &layout(), &repository, None).unwrap();
    let site = work.join("origin-site");
    let summary = myoci::publish::publish(&state, &site, myoci::publish::DEFAULT_PUBLIC_URL).unwrap();
    (site, summary.generation)
}

fn copy_without_blobs(from: &Path, to: &Path) {
    for entry in std::fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let name = entry.file_name();
        if name == "blobs" {
            continue;
        }
        let target = to.join(&name);
        let kind = entry.file_type().unwrap();
        if kind.is_dir() {
            std::fs::create_dir_all(&target).unwrap();
            copy_without_blobs(&entry.path(), &target);
        } else if kind.is_symlink() {
            std::os::unix::fs::symlink(std::fs::read_link(entry.path()).unwrap(), &target).unwrap();
        } else {
            std::fs::copy(entry.path(), &target).unwrap();
        }
    }
}

#[test]
fn declared_remote_blobs_are_adopted_verified_and_published_without_their_bytes() {
    let work = tempfile::tempdir().unwrap();
    let (origin, generation) = published_site(work.path());
    let sizes = myoci::publish::generation_blob_sizes(&origin).unwrap();
    assert_eq!(sizes.len(), 6, "{sizes:?}");

    let sparse = work.path().join("sparse-site");
    std::fs::create_dir_all(&sparse).unwrap();
    copy_without_blobs(&origin, &sparse);

    // Undeclared, a missing blob is still an integrity failure.
    let undeclared = State::new(work.path().join("undeclared"));
    let error = myoci::publish::adopt(&undeclared, &sparse).unwrap_err();
    assert!(matches!(error, myoci::Error::Integrity(_) | myoci::Error::Operation(_)), "{error}");

    let state = State::new(work.path().join("state")).with_remote_blobs(sizes.clone());
    let adopted = myoci::publish::adopt(&state, &sparse).unwrap();
    assert_eq!(adopted.generation, generation);
    assert_eq!(adopted.blobs, 6, "blobs.json must keep listing every blob");
    assert_eq!(state.read_blobs().unwrap().len(), 6);
    assert_eq!(state.blob_digests_on_disk().unwrap().len(), 0);
    myoci::verify::verify_state(&state).unwrap();

    let output = work.path().join("output-site");
    let published = myoci::publish::publish(&state, &output, myoci::publish::DEFAULT_PUBLIC_URL).unwrap();
    assert_eq!(published.generation, generation);
    assert_eq!(published.blobs, 6);
    assert_eq!(std::fs::read_dir(output.join("blobs/sha256")).unwrap().count(), 0);

    // The same state without the declaration refuses to verify.
    let bare = State::new(work.path().join("state"));
    assert!(myoci::verify::verify_state(&bare).is_err());

    // Persisted, the declaration travels with the state and verifies it alone.
    state.persist_remote_blobs().unwrap();
    let reopened = State::new(work.path().join("state")).with_persisted_remote_blobs().unwrap();
    let summary = myoci::verify::verify_state(&reopened).unwrap();
    assert_eq!((summary.blobs, summary.remote_blobs), (6, 6));
}

#[test]
fn a_persisted_declaration_round_trips_and_a_malformed_one_is_refused() {
    let work = tempfile::tempdir().unwrap();
    let (origin, _) = published_site(work.path());
    let sizes = myoci::publish::generation_blob_sizes(&origin).unwrap();
    let root = work.path().join("state");
    std::fs::create_dir_all(&root).unwrap();
    let record = root.join(myoci::state::REMOTE_BLOBS_NAME);

    State::new(root.clone()).with_remote_blobs(sizes.clone()).persist_remote_blobs().unwrap();
    let reopened = State::new(root.clone()).with_persisted_remote_blobs().unwrap();
    for (digest, size) in &sizes {
        assert_eq!(reopened.remote_blob_size(digest), Some(*size));
    }

    // An empty declaration removes the record rather than leaving a stale one.
    State::new(root.clone()).persist_remote_blobs().unwrap();
    assert!(!record.exists());
    let absent = State::new(root.clone()).with_persisted_remote_blobs().unwrap();
    assert_eq!(absent.remote_blob_size(sizes.keys().next().unwrap()), None);

    for malformed in [
        "not json",
        "{\"blobs\":{}}",
        "{\"schemaVersion\":2,\"blobs\":{}}",
        "{\"schemaVersion\":1,\"blobs\":{\"sha256:zz\":1}}",
        "{\"schemaVersion\":1,\"blobs\":{\"sha256:0000000000000000000000000000000000000000000000000000000000000000\":\"1\"}}",
    ] {
        std::fs::write(&record, malformed).unwrap();
        let error = State::new(root.clone()).with_persisted_remote_blobs().unwrap_err();
        assert!(matches!(error, myoci::Error::Integrity(_)), "{malformed}: {error}");
    }
}

#[test]
fn blob_bytes_held_locally_are_still_verified_when_the_blob_is_declared_remote() {
    let work = tempfile::tempdir().unwrap();
    let (origin, _) = published_site(work.path());
    let sizes = myoci::publish::generation_blob_sizes(&origin).unwrap();
    let digest = sizes.keys().next().unwrap().clone();
    let corrupt = origin.join("blobs/sha256").join(digest.hex());
    std::fs::write(&corrupt, b"tampered").unwrap();

    let state = State::new(work.path().join("state")).with_remote_blobs(sizes);
    let error = myoci::publish::adopt(&state, &origin).unwrap_err();
    assert!(matches!(error, myoci::Error::Integrity(_)), "{error}");
}
