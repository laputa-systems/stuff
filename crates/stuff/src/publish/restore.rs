//! Rebuilds a registry whose store lost everything from what this machine still holds of it.

use std::fs;
use std::path::PathBuf;

use stuff_store::{HashAlg, stream_file_hash, sync_immutable_file, write_file_durable};

use crate::publish::r2::promote::MANIFEST_DIRECTORY;
use crate::publish::snapshot::{SharedStore, Snapshot};
use crate::publish::{Environment, Options, PublishError, Registry};

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Restore {
    /// The generation that the plan named. Without it the run only shows the plan.
    pub confirm: Option<String>,
    pub options: Options,
}

/// Versions as `name@version` (images as `repository:tag`), those published here apart from the copies of an upstream registry.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Versions {
    pub native: Vec<String>,
    pub upstream: Vec<String>,
}

impl Versions {
    pub fn len(&self) -> usize {
        self.native.len() + self.upstream.len()
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    pub(crate) fn sort(mut self) -> Self {
        self.native.sort();
        self.upstream.sort();
        self
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RestoreOutcome {
    pub registry: Registry,
    /// False for a plan, which changes neither the store nor the local state.
    pub published: bool,
    /// The generation that this machine promoted last.
    pub promoted: String,
    /// The generation that the restored versions make. It is `promoted` again when nothing is missing.
    pub generation: String,
    pub restored: Versions,
    /// Versions of the promoted generation of which no whole copy is left.
    pub missing: Versions,
    /// Versions in the local state that the promoted generation didn't serve.
    pub left_out: Versions,
    /// False when the index came from the download cache and can't be shown to be whole.
    pub index_complete: bool,
    /// Generations that the store still holds.
    pub remaining: Vec<String>,
    pub uploaded_objects: usize,
    pub uploaded_bytes: u64,
}

/// Whether `stuff republish REGISTRY --from-local-state` exists.
pub fn covers(registry: Registry) -> bool {
    registry != Registry::Mirror
}

pub fn run(registry: Registry, request: &Restore, environment: &Environment) -> Result<RestoreOutcome, PublishError> {
    match registry {
        Registry::Cargo => crate::publish::cargo::restore::run(request, environment),
        Registry::Npm => crate::publish::npm_restore::run(request, environment),
        Registry::Pypi => crate::publish::pypi_restore::run(request, environment),
        Registry::Oci => crate::publish::oci_restore::run(request, environment),
        Registry::Mirror => Err(PublishError::Usage(
            "publish the mirror from its pinned artifacts again; it isn't rebuilt from the local state".to_string(),
        )),
    }
}

pub(crate) fn label(name: &str, version: &str) -> String {
    format!("{name}@{version}")
}

/// The generations whose manifest is still in the store. The manifest is the last object of one to be uploaded.
pub(crate) fn remaining(snapshot: &Snapshot) -> Vec<String> {
    let mut generations: Vec<_> = snapshot
        .metadata()
        .keys()
        .filter_map(|key| key.strip_prefix(MANIFEST_DIRECTORY)?.strip_suffix(".json"))
        .map(str::to_string)
        .collect();
    generations.sort();
    generations
}

pub(crate) fn shared_store(snapshot: &Snapshot) -> Result<&SharedStore, PublishError> {
    snapshot.shared_stores().first().ok_or_else(|| {
        PublishError::Config(format!("{} has no shared store", snapshot.registry().as_str()))
    })
}

/// The places that may still hold an archive. All of them, the store included, give it the same name.
pub(crate) struct Archives<'a> {
    pub snapshot: &'a Snapshot,
    pub shared: &'a SharedStore,
    pub held: Vec<PathBuf>,
    pub target: PathBuf,
    pub hash: HashAlg,
}

impl Archives<'_> {
    /// Puts the archive with this name and checksum into the staged site, or says that no whole copy is left. A
    /// damaged copy counts as none, since the next place may hold a good one.
    pub fn bring(&self, name: &str, checksum: &str) -> Result<bool, PublishError> {
        let target = self.target.join(name);
        if target.is_file() {
            return Ok(true);
        }
        let failed = |error: String| PublishError::Config(format!("could not write {}: {error}", target.display()));
        let is_whole = |path: &PathBuf| stream_file_hash(path, self.hash).is_ok_and(|actual| actual == checksum);
        fs::create_dir_all(&self.target).map_err(|error| failed(error.to_string()))?;
        for path in self.held.iter().map(|directory| directory.join(name)) {
            if path.is_file() && is_whole(&path) {
                sync_immutable_file(&path, &target, checksum, self.hash).map_err(|error| failed(error.to_string()))?;
                return Ok(true);
            }
        }
        let key = format!("{}{name}", self.shared.prefix);
        if self.snapshot.listing(&self.shared.bucket).is_some_and(|objects| objects.contains_key(&key)) {
            let bytes = self.snapshot.fetch_shared(self.shared, &key)?;
            write_file_durable(&target, &bytes).map_err(|error| failed(error.to_string()))?;
            if is_whole(&target) {
                return Ok(true);
            }
            fs::remove_file(&target).map_err(|error| failed(error.to_string()))?;
        }
        Ok(false)
    }
}
