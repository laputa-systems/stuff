#![forbid(unsafe_code)]

use rustc_hash::FxHashSet;
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha512};
use stuff_store::HashAlg;

use crate::publish::snapshot::{SharedStore, Snapshot};
use crate::publish::{lower_hex, PublishError};

/// The npm tarballs in the state directory, each named by its SHA-512. They outlive a publication, and a later one publishes what it
/// finds there, so every tarball is hashed once before its first use and a cut one is replaced. The caller holds the publish lock.
pub(crate) struct Objects<'a> {
    snapshot: &'a Snapshot,
    store: &'a SharedStore,
    directory: PathBuf,
    checked: FxHashSet<String>,
}

impl<'a> Objects<'a> {
    pub(crate) fn open(
        snapshot: &'a Snapshot,
        store: &'a SharedStore,
        state_dir: &Path,
    ) -> Result<Self, PublishError> {
        let directory = state_dir.join("objects").join("sha512");
        std::fs::create_dir_all(&directory).map_err(|error| {
            PublishError::Config(format!("could not create {}: {error}", directory.display()))
        })?;
        remove_unfinished_writes(&directory)?;
        Ok(Objects { snapshot, store, directory, checked: FxHashSet::default() })
    }

    /// The path of an intact tarball, fetched from the shared store when it is missing or cut.
    pub(crate) fn ensure(&mut self, digest: &str) -> Result<PathBuf, PublishError> {
        let object = self.path(digest);
        if self.is_intact(&object, digest)? {
            return Ok(object);
        }
        let key = format!("{}{digest}.tgz", self.store.prefix);
        let bytes = self.snapshot.fetch_shared(self.store, &key)?;
        if lower_hex(Sha512::digest(&bytes)) != digest {
            return Err(PublishError::Integrity(format!(
                "shared tarball {key} does not hash to its name; docs/PUBLISHING.md says how to recover"
            )));
        }
        self.write(&object, digest, &bytes)?;
        Ok(object)
    }

    /// Keeps a local tarball under its digest, in place of a cut one.
    pub(crate) fn keep_file(&mut self, tarball: &Path, digest: &str) -> Result<(), PublishError> {
        let object = self.path(digest);
        if self.is_intact(&object, digest)? {
            return Ok(());
        }
        let bytes = std::fs::read(tarball).map_err(|error| {
            PublishError::Config(format!("could not read {}: {error}", tarball.display()))
        })?;
        if lower_hex(Sha512::digest(&bytes)) != digest {
            return Err(PublishError::Conflict(format!(
                "{} changed while it was being published",
                tarball.display()
            )));
        }
        self.write(&object, digest, &bytes)
    }

    fn path(&self, digest: &str) -> PathBuf {
        self.directory.join(format!("{digest}.tgz"))
    }

    fn is_intact(&mut self, object: &Path, digest: &str) -> Result<bool, PublishError> {
        if self.checked.contains(digest) {
            return Ok(true);
        }
        if !object.is_file() {
            return Ok(false);
        }
        let actual = stuff_store::stream_file_hash(object, HashAlg::Sha512).map_err(|error| {
            PublishError::Config(format!("could not read {}: {error}", object.display()))
        })?;
        if actual != digest {
            return Ok(false);
        }
        self.checked.insert(digest.to_string());
        Ok(true)
    }

    fn write(&mut self, object: &Path, digest: &str, bytes: &[u8]) -> Result<(), PublishError> {
        stuff_store::write_file_durable(object, bytes).map_err(|error| {
            PublishError::Config(format!("could not write {}: {error}", object.display()))
        })?;
        self.checked.insert(digest.to_string());
        Ok(())
    }
}

/// Removes what a stopped `write_file_durable` left beside the tarballs.
fn remove_unfinished_writes(directory: &Path) -> Result<(), PublishError> {
    let unreadable = |error: std::io::Error| {
        PublishError::Config(format!("could not read {}: {error}", directory.display()))
    };
    for entry in std::fs::read_dir(directory).map_err(unreadable)? {
        let entry = entry.map_err(unreadable)?;
        if entry.file_name().to_string_lossy().starts_with(".tmp.") {
            std::fs::remove_file(entry.path()).map_err(|error| {
                PublishError::Config(format!("could not remove {}: {error}", entry.path().display()))
            })?;
        }
    }
    Ok(())
}
