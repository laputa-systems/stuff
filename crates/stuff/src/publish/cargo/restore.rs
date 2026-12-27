//! Rebuilds a lost cargo registry from what this machine still holds of it.
//!
//! The local state alone can't say which versions the registry served: a stopped run leaves versions there,
//! and so does a rollback. The index files of the generation that this machine promoted last can, so the
//! rebuild starts from those and only takes archives that still match their checksums.

use std::fs;
use std::path::{Path, PathBuf};

use rustc_hash::FxHashSet;
use stuff_store::{HashAlg, stream_file_hash, sync_immutable_file, write_file_durable};

use super::adopt::{NativeRecord, Record, UpstreamRecord, View, index_files, reconstruct_index};
use super::render::{CargoUrls, render, sha256_hex};
use super::run::{SiteBuild, rejection_error, store_error};
use super::snapshot::{self, LiveSnapshot};
use super::store::Store;
use crate::publish::config::Config;
use crate::publish::coordinator::Coordinator;
use crate::publish::paths::Paths;
use crate::publish::r2::credentials::resolve;
use crate::publish::r2::promote::MANIFEST_DIRECTORY;
use crate::publish::snapshot::{SharedStore, Snapshot};
use crate::publish::staging::Staging;
use crate::publish::state::CargoLayout;
use crate::publish::transaction::{RECORD_FILE, Transaction, TransactionOptions, read_record};
use crate::publish::{Environment, Options, PublishError, Registry};

const VIEWS: [View; 2] = [View::Native, View::Upstream];

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CargoRestore {
    /// The generation that the plan named. Without it the run only shows the plan.
    pub confirm: Option<String>,
    pub options: Options,
}

/// Versions as `name@version`, the published crates apart from the crates.io copies.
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

    fn sort(mut self) -> Self {
        self.native.sort();
        self.upstream.sort();
        self
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RestoreOutcome {
    /// False for a plan, which changes neither the store nor the local state.
    pub published: bool,
    /// The generation that this machine promoted last.
    pub promoted: String,
    /// The generation that the restored versions make. It is `promoted` again when nothing is missing.
    pub generation: String,
    pub restored: Versions,
    /// Versions of the promoted generation whose archive is gone.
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

#[derive(Default)]
struct Index {
    native: Vec<NativeRecord>,
    upstream: Vec<UpstreamRecord>,
    complete: bool,
}

pub fn run(request: &CargoRestore, environment: &Environment) -> Result<RestoreOutcome, PublishError> {
    let publishes = request.confirm.is_some();
    if publishes && request.options.dry_run {
        return Err(PublishError::Usage("--confirm publishes, so it does not go with --dry-run".to_string()));
    }
    let config = Config::load(&Paths::from_environment(environment).config_file())?;
    let layout = CargoLayout::from_environment(environment);
    layout.prepare(environment)?;
    let credentials = resolve(environment, &config.cargo.bucket)?;
    let staging = Staging::create(&layout.cache_dir, "cargo-restore")?;
    let (transaction_state, snapshot_cache) = if publishes {
        (layout.state_dir.clone(), layout.cache_dir.clone())
    } else {
        (staging.join("transaction"), staging.join("cache"))
    };
    let pending = Transaction::begin(
        credentials,
        Registry::Cargo,
        &config,
        transaction_state,
        snapshot_cache,
        TransactionOptions {
            coordinator: Coordinator::configured(environment, Registry::Cargo)?,
            dry_run: !publishes,
            ..TransactionOptions::default()
        },
    )?
    .require_a_lost_registry()?
    .against_live_generation();

    let promoted = read_record(&layout.state_dir)?.ok_or_else(|| {
        PublishError::Usage(format!(
            "{} is missing, so this machine never promoted a cargo generation and has nothing to rebuild",
            layout.state_dir.join(RECORD_FILE).display()
        ))
    })?;
    let urls = config.cargo.urls();
    let index = held_index(&layout, &config, &urls, &promoted)?;
    let store = Store::new(&layout.state_dir);
    let left_out = left_out(&store, &index)?;

    let site_dir = staging.join("site");
    let archives = Archives {
        snapshot: pending.snapshot(),
        shared: pending
            .snapshot()
            .shared_stores()
            .first()
            .ok_or_else(|| PublishError::Config("cargo has no shared blob store".to_string()))?,
        // All three keep archives as `blobs/<checksum>.crate`.
        held: [
            store.clone(),
            Store::new(&layout.site_dir),
            Store::new(layout.cache_dir.join(&config.cargo.bucket)),
        ],
        target: site_dir.join("blobs"),
    };
    let (mut restored, mut missing) = (Versions::default(), Versions::default());
    let (mut native, mut upstream) = (Vec::new(), Vec::new());
    for record in index.native {
        let id = label(&record.entry.name, &record.entry.vers);
        if archives.bring(&record.entry.cksum)? {
            restored.native.push(id);
            native.push(record);
        } else {
            missing.native.push(id);
        }
    }
    for record in index.upstream {
        let id = label(&record.name, &record.vers);
        if archives.bring(&record.checksum)? {
            restored.upstream.push(id);
            upstream.push(record);
        } else {
            missing.upstream.push(id);
        }
    }
    if restored.is_empty() {
        return Err(PublishError::Integrity(format!(
            "no archive of generation {promoted} is left on this machine or in the store ({} versions), so there is nothing to publish",
            missing.len()
        )));
    }

    let live = snapshot::load(pending.snapshot(), &config)?;
    let build = |site_dir: &Path, stores: &[Store], live: &LiveSnapshot| {
        SiteBuild {
            snapshot: pending.snapshot(),
            shared: archives.shared,
            site_dir,
            native: &native,
            upstream: &upstream,
            stores,
            live,
            urls: &urls,
            auth_required: false,
        }
        .run()
    };
    build(&site_dir, &[], &live)?;
    let generation = crate::publish::r2::sync::active_generation(&site_dir)?;
    if let Some(confirmed) = &request.confirm {
        if confirmed != &generation {
            return Err(PublishError::Conflict(format!(
                "what this machine can bring back is now generation {generation}, not {confirmed}. Nothing was published; \
                 run `stuff republish cargo --from-local-state` again to see the plan"
            )));
        }
        // Keeps the index here, so that the generation can be rebuilt again. The one it comes from stays
        // until the next publish, in case this upload stops.
        build(&layout.site_dir, &[Store::new(&site_dir)], &live)?;
    }
    let remaining = remaining(pending.snapshot());
    let report = pending.stage_complete(&site_dir)?.run()?;
    Ok(RestoreOutcome {
        published: publishes,
        promoted,
        generation,
        restored: restored.sort(),
        missing: missing.sort(),
        left_out,
        index_complete: index.complete,
        remaining,
        uploaded_objects: report.uploaded_objects,
        uploaded_bytes: report.uploaded_bytes,
    })
}

fn label(name: &str, version: &str) -> String {
    format!("{name}@{version}")
}

/// The index of `promoted`, from the site that this machine rendered or from the files it downloaded when a
/// later run started. A site directory gets its name only once it is whole. Downloads can stop halfway, so
/// those count as whole only when they render to the same generation again.
fn held_index(layout: &CargoLayout, config: &Config, urls: &CargoUrls, promoted: &str) -> Result<Index, PublishError> {
    let site = layout.site_dir.join("generations").join(promoted);
    let damaged = match read_index(&site) {
        Ok(Some(index)) => return Ok(Index { complete: true, ..index }),
        Ok(None) => None,
        Err(error) => Some(error),
    };
    let cache = layout.cache_dir.join(&config.cargo.bucket).join("generations").join(promoted);
    if let Some(index) = read_index(&cache)? {
        let rendered = render(&index.native, &index.upstream, urls, false).map_err(rejection_error)?;
        return Ok(Index { complete: rendered.generation_id == promoted, ..index });
    }
    Err(damaged.unwrap_or_else(|| PublishError::Integrity(format!(
        "this machine promoted generation {promoted} but no longer has its index, so it can't tell which versions the registry served. \
         Looked in {} and {}. Publish the crates again from their sources with `stuff publish cargo -p NAME`",
        site.display(),
        cache.display()
    ))))
}

fn read_index(generation: &Path) -> Result<Option<Index>, PublishError> {
    let mut index = Index::default();
    let mut found = false;
    for view in VIEWS {
        let root = generation.join(snapshot::view_dir(view));
        if !root.is_dir() {
            continue;
        }
        for path in index_files(&root).map_err(rejection_error)? {
            found = true;
            for line in read_shard(view, &root, &path)? {
                match line {
                    Record::Native(record) => index.native.push(record),
                    Record::Upstream(record) => index.upstream.push(record),
                }
            }
        }
    }
    Ok(found.then_some(index))
}

fn read_shard(view: View, root: &Path, path: &Path) -> Result<Vec<Record>, PublishError> {
    let damaged = |error: String| PublishError::Integrity(format!("could not read {}: {error}", path.display()));
    let relative = path.strip_prefix(root).map_err(|error| damaged(error.to_string()))?.to_string_lossy();
    let text = fs::read_to_string(path).map_err(|error| damaged(error.to_string()))?;
    let lines = reconstruct_index(view, &relative, &text).map_err(|rejection| damaged(rejection.detail))?;
    Ok(lines.into_iter().map(|line| line.record).collect())
}

fn left_out(store: &Store, index: &Index) -> Result<Versions, PublishError> {
    let native: FxHashSet<_> = index.native.iter().map(NativeRecord::id).collect();
    let upstream: FxHashSet<_> = index.upstream.iter().map(|record| (record.name.as_str(), record.vers.as_str())).collect();
    let (local_native, local_upstream) = store
        .with_lock(|| Ok((store.load_native_records()?, store.load_upstream_records()?)))
        .map_err(rejection_error)?;
    Ok(Versions {
        native: local_native
            .iter()
            .filter(|record| !native.contains(&record.id()))
            .map(|record| label(&record.entry.name, &record.entry.vers))
            .collect(),
        upstream: local_upstream
            .iter()
            .filter(|record| !upstream.contains(&(record.name.as_str(), record.vers.as_str())))
            .map(|record| label(&record.name, &record.vers))
            .collect(),
    }
    .sort())
}

struct Archives<'a> {
    snapshot: &'a Snapshot,
    shared: &'a SharedStore,
    held: [Store; 3],
    target: PathBuf,
}

impl Archives<'_> {
    /// Puts the archive with this checksum into the staged site, or says that no whole copy is left. A
    /// damaged copy counts as none, since the next place may hold a good one.
    fn bring(&self, checksum: &str) -> Result<bool, PublishError> {
        let name = format!("{checksum}.crate");
        let target = self.target.join(&name);
        if target.is_file() {
            return Ok(true);
        }
        fs::create_dir_all(&self.target).map_err(|error| {
            PublishError::Config(format!("could not create {}: {error}", self.target.display()))
        })?;
        for path in self.held.iter().map(|store| store.blob_path(checksum)) {
            if path.is_file() && stream_file_hash(&path, HashAlg::Sha256).is_ok_and(|actual| actual == checksum) {
                sync_immutable_file(&path, &target, checksum, HashAlg::Sha256).map_err(store_error)?;
                return Ok(true);
            }
        }
        let key = format!("{}{name}", self.shared.prefix);
        if self.snapshot.listing(&self.shared.bucket).is_some_and(|objects| objects.contains_key(&key)) {
            let bytes = self.snapshot.fetch_shared(self.shared, &key)?;
            if sha256_hex(&bytes) == checksum {
                write_file_durable(&target, &bytes).map_err(store_error)?;
                return Ok(true);
            }
        }
        Ok(false)
    }
}

/// The generations whose manifest is still in the store. The manifest is the last object of one to be uploaded.
fn remaining(snapshot: &Snapshot) -> Vec<String> {
    let mut generations: Vec<_> = snapshot
        .metadata()
        .keys()
        .filter_map(|key| key.strip_prefix(MANIFEST_DIRECTORY)?.strip_suffix(".json"))
        .map(str::to_string)
        .collect();
    generations.sort();
    generations
}
