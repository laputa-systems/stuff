#![forbid(unsafe_code)]

use std::path::{Path, PathBuf};

use mynpm::acquire::{Exchange, HttpsExchange};
use mynpm::config::{Config as LibraryConfig, Policy, Target};
use mynpm::inventory::{Inventory, SourceKind};
use mynpm::inventory_store::{load_inventory, save_inventory};
use mynpm::publish::{publish_site, PublishOptions};

use crate::publish::config::Config;
use crate::publish::inventory::{import_lockfile, library_error, prepare, PrepareOptions};
use crate::publish::paths::Paths;
use crate::publish::r2::credentials;
use crate::publish::snapshot::{SharedStore, Snapshot};
use crate::publish::staging::{prune_stale_generations, Staging};
use crate::publish::transaction::{Staged, Transaction, TransactionOptions};
use crate::publish::{Environment, NpmPublish, Options, Outcome, PublishError, Registry};
use stuff_catalog::platform::Host;

const NODE_VERSION: &str = "26.12.0";
pub(crate) const SITE_DIRECTORY: &str = "site";

pub const RETIRED_TARGETS: [&str; 3] = ["mac-x64", "linux-x64-gnu", "linux-arm64-gnu"];

pub fn library_config(config: &Config) -> LibraryConfig {
    let mut public_base_url = config.npm.public_base_url.clone();
    if !public_base_url.ends_with('/') {
        public_base_url.push('/');
    }
    LibraryConfig {
        public_base_url,
        upstream_registry: "https://registry.npmjs.org/".to_string(),
        targets: Host::FLOOR.into_iter().map(|host| Target::for_host(host, NODE_VERSION)).collect(),
        policy: Policy { allow_legacy_sha1_only: false },
    }
}

/// The library settings of this environment.
pub(crate) fn library(environment: &Environment) -> Result<LibraryConfig, PublishError> {
    Ok(library_config(&Config::load(&Paths::from_environment(environment).config_file())?))
}

fn resolve_lockfile(lockfile: &str) -> Result<PathBuf, PublishError> {
    let path = PathBuf::from(lockfile);
    if path.is_absolute() {
        return Ok(path);
    }
    std::env::current_dir()
        .map(|cwd| cwd.join(path))
        .map_err(|error| PublishError::Config(format!("could not resolve the working directory: {error}")))
}

pub fn publish(
    request: &NpmPublish,
    options: Options,
    environment: &Environment,
) -> Result<Outcome, PublishError> {
    publish_with_exchange(request, options, environment, &HttpsExchange::new())
}

pub fn publish_with_exchange(
    request: &NpmPublish,
    options: Options,
    environment: &Environment,
    exchange: &dyn Exchange,
) -> Result<Outcome, PublishError> {
    let lockfile = resolve_lockfile(&request.lockfile)?;
    // A lockfile that can't be read must not wait for another publish, or for the registry, to say so.
    let empty = Inventory { projects: Vec::new(), artifacts: Vec::new(), metadata_only: Vec::new() };
    import_lockfile(empty, &lockfile, &request.project, &library(environment)?)?;
    run_publication(options, environment, |snapshot, publication| {
        let before = load_inventory(&publication.state_dir).map_err(library_error)?;
        let staged = stage_lockfile(snapshot, publication, &lockfile, &request.project, exchange);
        if staged.is_err() {
            // The inventory keeps every lockfile it was given and each publish fetches all of them, so
            // one that cannot be published would block every later publish. The failure that is being
            // reported matters more than one here.
            let _ = save_inventory(&publication.state_dir, &before);
        }
        staged
    })
}

fn stage_lockfile(
    snapshot: &Snapshot,
    publication: &Publication<'_>,
    lockfile: &Path,
    project: &str,
    exchange: &dyn Exchange,
) -> Result<Vec<String>, PublishError> {
    prepare(
        snapshot,
        &PrepareOptions {
            bucket: publication.bucket,
            store: &publication.store,
            site_dir: &publication.site_dir,
            state_dir: &publication.state_dir,
            lockfile,
            project_id: project,
            library: &publication.library,
            exchange,
        },
    )?;
    publish_site(&PublishOptions {
        state_directory: &publication.state_dir,
        site_directory: &publication.site_dir,
        config: &publication.library,
        render_base_url: None,
    })
    .map_err(library_error)?;
    package_ids(&publication.state_dir, project)
}

pub struct Publication<'a> {
    pub bucket: &'a str,
    pub store: SharedStore,
    pub site_dir: PathBuf,
    pub state_dir: PathBuf,
    pub library: LibraryConfig,
}

pub fn run_publication(
    options: Options,
    environment: &Environment,
    mut stage: impl FnMut(&Snapshot, &Publication<'_>) -> Result<Vec<String>, PublishError>,
) -> Result<Outcome, PublishError> {
    let paths = Paths::from_environment(environment);
    let config = Config::load(&paths.config_file())?;
    let bucket = config.npm.bucket.clone();
    let credentials = credentials::resolve(environment, &bucket)?;
    let library = library_config(&config);

    let cache_dir = paths.cache_dir("npm");
    let state_dir = paths.publish_state_dir(Registry::Npm);
    let staging = if options.dry_run {
        Some(Staging::create(&cache_dir, "npm-dry-run")?)
    } else {
        None
    };
    let (work_state, site_dir, transaction_state, snapshot_cache) = match &staging {
        Some(staging) => (
            staging.join("state"),
            staging.join("site"),
            staging.join("transaction"),
            staging.join("cache"),
        ),
        None => (
            state_dir.clone(),
            cache_dir.join(SITE_DIRECTORY),
            state_dir.clone(),
            cache_dir,
        ),
    };
    let mirror = site_dir.join("mirror");

    let pending = Transaction::begin(
        credentials,
        Registry::Npm,
        &config,
        transaction_state,
        snapshot_cache,
        TransactionOptions {
            coordinator: crate::publish::coordinator::Coordinator::configured(environment, Registry::Npm)?,
            dry_run: options.dry_run,
            ..TransactionOptions::default()
        },
    )?
    .refuse_a_lost_registry(&state_dir)?
    .against_live_generation();
    if options.dry_run {
        copy_inventory(&state_dir, &work_state)?;
    }
    let store = pending
        .snapshot()
        .shared_stores()
        .first()
        .cloned()
        .ok_or_else(|| PublishError::Config("npm has no shared tarball store".to_string()))?;
    let publication = Publication {
        bucket: &bucket,
        store,
        site_dir,
        state_dir: work_state,
        library,
    };
    let mut packages = Vec::new();
    let report = pending.publish(|pending| {
        packages = stage(pending.snapshot(), &publication)?;
        prune_stale_generations(&mirror)?;
        Ok(Staged::new(mirror.clone()))
    })?;
    let mut outcome = report.outcome();
    outcome.packages = packages;
    Ok(outcome)
}

fn package_ids(state_dir: &Path, project: &str) -> Result<Vec<String>, PublishError> {
    let inventory = load_inventory(state_dir).map_err(library_error)?;
    let mut ids = Vec::new();
    for record in &inventory.projects {
        if record.id != project {
            continue;
        }
        for package in &record.packages {
            if package.source_kind != SourceKind::Registry {
                continue;
            }
            if let Some(version) = &package.version {
                ids.push(format!("{}@{}", package.name, version));
            }
        }
    }
    ids.sort();
    ids.dedup();
    Ok(ids)
}

fn copy_inventory(from: &Path, to: &Path) -> Result<(), PublishError> {
    let source = from.join("inventory.json");
    if !source.is_file() {
        return Ok(());
    }
    std::fs::create_dir_all(to).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", to.display()))
    })?;
    let target = to.join("inventory.json");
    std::fs::copy(&source, &target).map(|_| ()).map_err(|error| {
        PublishError::Config(format!(
            "could not copy {} to {}: {error}",
            source.display(),
            target.display()
        ))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_library_config_ends_the_public_url_with_a_slash() {
        let mut config = Config::default();
        config.npm.public_base_url = "https://npm.example.test".to_string();
        let library = library_config(&config);
        assert_eq!(library.public_base_url, "https://npm.example.test/");
        assert_eq!(library.upstream_registry, "https://registry.npmjs.org/");
        let ids: Vec<&str> = library.targets.iter().map(|target| target.id()).collect();
        assert_eq!(ids, ["linux-x64-musl", "linux-arm64-musl", "mac-arm64"]);
        assert!(ids.iter().all(|id| !RETIRED_TARGETS.contains(id)));
    }

    #[test]
    fn the_public_url_keeps_an_existing_slash() {
        let library = library_config(&Config::default());
        assert_eq!(library.public_base_url, "https://npm.17166969.xyz/");
    }

    #[test]
    fn stale_generations_are_removed_but_the_current_one_survives() {
        let dir = tempfile::tempdir().unwrap();
        let mirror = dir.path();
        for generation in ["keep", "drop"] {
            let directory = mirror.join("generations").join(generation);
            std::fs::create_dir_all(&directory).unwrap();
            std::fs::write(directory.join("catalog.json"), b"{}").unwrap();
        }
        std::os::unix::fs::symlink("generations/keep", mirror.join("current")).unwrap();
        prune_stale_generations(mirror).unwrap();
        assert!(mirror.join("generations/keep/catalog.json").is_file());
        assert!(!mirror.join("generations/drop").exists());
    }
}
