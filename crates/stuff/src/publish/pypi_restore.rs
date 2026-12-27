//! Rebuilds a lost pypi registry from what this machine still holds of it.
//!
//! A pypi publish renders its site in a directory that goes away when it ends. So each publish first keeps
//! the manifest and the wheels of the generation it is about to promote, under `served` in the state
//! directory. A manifest lists every wheel with its checksum, its targets and why it was yanked.

use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

use mypypi::models::ValidatedArtifact;
use mypypi::store::{PublishedWheel, read_manifest};
use rustc_hash::{FxHashMap, FxHashSet};
use stuff_store::{HashAlg, stream_file_hash, write_file_durable};

use crate::publish::config::Config;
use crate::publish::coordinator::Coordinator;
use crate::publish::paths::Paths;
use crate::publish::pypi::map_mypypi;
use crate::publish::r2::credentials::resolve;
use crate::publish::r2::sync::active_generation;
use crate::publish::restore::{Archives, Restore, RestoreOutcome, Versions, remaining, shared_store};
use crate::publish::staging::Staging;
use crate::publish::transaction::{RECORD_FILE, Transaction, TransactionOptions, read_record};
use crate::publish::{Environment, PublishError, Registry};

const WHEELS: &str = "wheels";

fn manifests(state_dir: &Path) -> PathBuf {
    state_dir.join("served").join("manifests")
}

/// The wheels that this machine kept of what the registry served.
pub(crate) fn kept_wheels(state_dir: &Path) -> PathBuf {
    state_dir.join("served").join(WHEELS)
}

/// Keeps what a rebuild needs of the generation that `site` is about to promote. The caller holds the
/// publish lock.
pub(crate) fn keep(site: &Path, state_dir: &Path) -> Result<(), PublishError> {
    let generation = active_generation(site)?;
    let manifest = site.join("generations").join(&generation).join("manifest.json");
    let kept = kept_wheels(state_dir);
    fs::create_dir_all(&kept).map_err(|error| unwritable(&kept, error))?;
    for wheel in read_manifest(&manifest).map_err(map_mypypi)? {
        let name = &wheel.wheel.filename;
        keep_wheel(&site.join(WHEELS).join(name), &state_dir.join(WHEELS).join(name), &kept.join(name), &wheel.sha256)?;
    }
    let target = manifests(state_dir).join(format!("{generation}.json"));
    fs::create_dir_all(manifests(state_dir)).map_err(|error| unwritable(&target, error))?;
    let bytes = fs::read(&manifest).map_err(|error| unwritable(&target, error))?;
    write_file_durable(&target, &bytes).map_err(|error| unwritable(&target, error))
}

/// A wheel of the download cache is linked, because nothing writes into one. Any other is copied: it can
/// be a link to the file that `--wheel` named, and a later build may write into that.
fn keep_wheel(source: &Path, cached: &Path, kept: &Path, sha256: &str) -> Result<(), PublishError> {
    let inode = |path: &Path| fs::symlink_metadata(path).ok().map(|meta| (meta.dev(), meta.ino()));
    let held = inode(kept);
    if held.is_some() && (held == inode(source) || is_whole(kept, sha256)) {
        return Ok(());
    }
    let failed = |error: String| unwritable(kept, error);
    let temporary = stuff_store::tmp_sibling(kept).map_err(|error| failed(error.to_string()))?;
    let linked = inode(cached) == inode(source) && fs::hard_link(cached, &temporary).is_ok();
    if !linked {
        fs::copy(source, &temporary).map_err(|error| failed(error.to_string()))?;
        fs::File::open(&temporary).and_then(|file| file.sync_all()).map_err(|error| failed(error.to_string()))?;
    }
    fs::rename(&temporary, kept).map_err(|error| failed(error.to_string()))
}

fn is_whole(path: &Path, sha256: &str) -> bool {
    stream_file_hash(path, HashAlg::Sha256).is_ok_and(|actual| actual == sha256)
}

fn unwritable(path: &Path, error: impl std::fmt::Display) -> PublishError {
    PublishError::Config(format!("could not keep {}: {error}", path.display()))
}

pub(crate) fn run(request: &Restore, environment: &Environment) -> Result<RestoreOutcome, PublishError> {
    let publishes = request.confirm.is_some();
    if publishes && request.options.dry_run {
        return Err(PublishError::Usage("--confirm publishes, so it does not go with --dry-run".to_string()));
    }
    let paths = Paths::from_environment(environment);
    let config = Config::load(&paths.config_file())?;
    let credentials = resolve(environment, &config.pypi.bucket)?;
    let state_dir = paths.publish_state_dir(Registry::Pypi);
    let cache_dir = paths.cache_dir("pypi");
    let staging = Staging::create(&cache_dir, "pypi-restore")?;
    let (transaction_state, snapshot_cache) = if publishes {
        (state_dir.clone(), cache_dir.clone())
    } else {
        (staging.join("transaction"), staging.join("cache"))
    };
    let pending = Transaction::begin(
        credentials,
        Registry::Pypi,
        &config,
        transaction_state,
        snapshot_cache,
        TransactionOptions {
            coordinator: Coordinator::configured(environment, Registry::Pypi)?,
            dry_run: !publishes,
            ..TransactionOptions::default()
        },
    )?
    .require_a_lost_registry()?
    .against_live_generation();

    let promoted = read_record(&state_dir)?.ok_or_else(|| {
        PublishError::Usage(format!(
            "{} is missing, so this machine never promoted a pypi generation and has nothing to rebuild",
            state_dir.join(RECORD_FILE).display()
        ))
    })?;
    let manifest = manifests(&state_dir).join(format!("{promoted}.json"));
    if !manifest.exists() {
        return Err(PublishError::Integrity(format!(
            "this machine promoted generation {promoted} but has no copy of its manifest at {}, so it can't tell which versions the registry served. \
             Publish the packages again with `stuff publish pypi`",
            manifest.display()
        )));
    }
    let served = read_manifest(&manifest).map_err(map_mypypi)?;
    let left_out = left_out(&state_dir, &served)?;

    let brought = staging.join("brought");
    let archives = Archives {
        snapshot: pending.snapshot(),
        shared: shared_store(pending.snapshot())?,
        held: vec![kept_wheels(&state_dir), state_dir.join(WHEELS)],
        target: brought.clone(),
        hash: HashAlg::Sha256,
    };
    let mut lost = FxHashSet::default();
    for wheel in &served {
        if !archives.bring(&wheel.wheel.filename, &wheel.sha256)? {
            lost.insert(wheel.wheel.package.clone());
        }
    }
    // A version comes back whole or not at all. One of ours is immutable, so the wheel that it lacks could
    // never be added again.
    let (mut restored, mut missing) = (Versions::default(), Versions::default());
    let (mut artifacts, mut yanked) = (Vec::new(), FxHashMap::default());
    for wheel in served {
        let found = !lost.contains(&wheel.wheel.package);
        add(if found { &mut restored } else { &mut missing }, &wheel);
        if !found {
            continue;
        }
        let filename = wheel.wheel.filename.clone();
        let artifact = ValidatedArtifact::new(wheel.wheel, brought.join(&filename), wheel.sha256, wheel.targets).map_err(map_mypypi)?;
        artifacts.push(if wheel.first_party { artifact.into_first_party() } else { artifact });
        if wheel.yanked.is_some() {
            yanked.insert(filename, wheel.yanked);
        }
    }
    if restored.is_empty() {
        return Err(PublishError::Integrity(format!(
            "no version of generation {promoted} is left whole on this machine or in the store ({} versions), so there is nothing to publish",
            missing.len()
        )));
    }
    let site = staging.join("site");
    let (_, activation) = mypypi::store::publish(&artifacts, &site, &yanked, &config.pypi.public_base_url).map_err(map_mypypi)?;
    let generation = activation.generation_id;
    if let Some(confirmed) = &request.confirm {
        if confirmed != &generation {
            return Err(PublishError::Conflict(format!(
                "what this machine can bring back is now generation {generation}, not {confirmed}. Nothing was published; \
                 run `stuff republish pypi --from-local-state` again to see the plan"
            )));
        }
        keep(&site, &state_dir)?;
    }
    let remaining = remaining(pending.snapshot());
    let report = pending.stage_complete(&site)?.run()?;
    Ok(RestoreOutcome {
        registry: Registry::Pypi,
        published: publishes,
        promoted,
        generation,
        restored: restored.sort(),
        missing: missing.sort(),
        left_out,
        // A manifest gets its name only once it is whole.
        index_complete: true,
        remaining,
        uploaded_objects: report.uploaded_objects,
        uploaded_bytes: report.uploaded_bytes,
    })
}

/// Names the version of this wheel once, however many wheels it has.
fn add(versions: &mut Versions, wheel: &PublishedWheel) {
    let list = if wheel.first_party { &mut versions.native } else { &mut versions.upstream };
    let version = wheel.wheel.package.to_string();
    if !list.contains(&version) {
        list.push(version);
    }
}

/// The versions of the other generations that this machine kept, and those in the download cache, which
/// `served` doesn't list.
fn left_out(state_dir: &Path, served: &[PublishedWheel]) -> Result<Versions, PublishError> {
    let mut known: FxHashSet<_> = served.iter().map(|wheel| wheel.wheel.package.clone()).collect();
    let mut versions = Versions::default();
    for manifest in files(&manifests(state_dir), "json")? {
        for wheel in read_manifest(&manifest).map_err(map_mypypi)? {
            if known.insert(wheel.wheel.package.clone()) {
                add(&mut versions, &wheel);
            }
        }
    }
    for path in files(&state_dir.join(WHEELS), "whl")? {
        let name = path.file_name().unwrap_or_default().to_string_lossy();
        if let Ok(wheel) = mypypi::models::WheelIdentity::parse(&name)
            && known.insert(wheel.package.clone())
        {
            versions.upstream.push(wheel.package.to_string());
        }
    }
    Ok(versions.sort())
}

fn files(directory: &Path, extension: &str) -> Result<Vec<PathBuf>, PublishError> {
    let failed = |error: std::io::Error| PublishError::Config(format!("could not read {}: {error}", directory.display()));
    let entries = match fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(failed(error)),
    };
    let mut found = Vec::new();
    for entry in entries {
        let path = entry.map_err(failed)?.path();
        if path.extension().is_some_and(|actual| actual == extension) {
            found.push(path);
        }
    }
    Ok(found)
}
