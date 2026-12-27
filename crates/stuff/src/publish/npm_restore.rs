//! Rebuilds a lost npm registry from what this machine still holds of it.
//!
//! The inventory in the local state only knows the packages of lockfiles, and also those of runs that never
//! went live. So the rebuild starts from the manifest of the generation that this machine promoted last. It
//! lists every version with its checksum and its metadata.

use std::fs;
use std::path::{Path, PathBuf};

use mynpm::first_party::{FirstPartyTimes, first_party_artifact};
use mynpm::inventory_store::load_inventory;
use mynpm::publish::{Generation, publish_generation, read_generation};
use rustc_hash::FxHashSet;
use stuff_store::{HashAlg, write_file_durable};

use crate::publish::config::Config;
use crate::publish::coordinator::Coordinator;
use crate::publish::inventory::{library_error, replace_lost_latest};
use crate::publish::npm::{SITE_DIRECTORY, library_config};
use crate::publish::objects::Objects;
use crate::publish::paths::Paths;
use crate::publish::r2::credentials::resolve;
use crate::publish::restore::{Archives, Restore, RestoreOutcome, Versions, label, remaining, shared_store};
use crate::publish::staging::Staging;
use crate::publish::transaction::{RECORD_FILE, Transaction, TransactionOptions, read_record};
use crate::publish::{Environment, PublishError, Registry};

/// What `read_generation` needs of a generation.
const DESCRIPTION: [&str; 4] = ["manifest.json", "catalog.json", "index.html", "llms.txt"];

pub(crate) fn run(request: &Restore, environment: &Environment) -> Result<RestoreOutcome, PublishError> {
    let publishes = request.confirm.is_some();
    if publishes && request.options.dry_run {
        return Err(PublishError::Usage("--confirm publishes, so it does not go with --dry-run".to_string()));
    }
    let paths = Paths::from_environment(environment);
    let config = Config::load(&paths.config_file())?;
    let credentials = resolve(environment, &config.npm.bucket)?;
    let state_dir = paths.publish_state_dir(Registry::Npm);
    let cache_dir = paths.cache_dir("npm");
    let downloads = cache_dir.join(&config.npm.bucket);
    let staging = Staging::create(&cache_dir, "npm-restore")?;
    let (transaction_state, snapshot_cache) = if publishes {
        (state_dir.clone(), cache_dir.clone())
    } else {
        (staging.join("transaction"), staging.join("cache"))
    };
    let pending = Transaction::begin(
        credentials,
        Registry::Npm,
        &config,
        transaction_state,
        snapshot_cache,
        TransactionOptions {
            coordinator: Coordinator::configured(environment, Registry::Npm)?,
            dry_run: !publishes,
            ..TransactionOptions::default()
        },
    )?
    .require_a_lost_registry()?
    .against_live_generation();

    let promoted = read_record(&state_dir)?.ok_or_else(|| {
        PublishError::Usage(format!(
            "{} is missing, so this machine never promoted an npm generation and has nothing to rebuild",
            state_dir.join(RECORD_FILE).display()
        ))
    })?;
    let site = cache_dir.join(SITE_DIRECTORY).join("mirror");
    let served = held_generation([&site, &downloads], &promoted)?;
    let objects = state_dir.join("objects").join("sha512");
    let base_url = library_config(&config).public_base_url;
    let left_out = left_out(&state_dir, &objects, &base_url, &served)?;

    let site_dir = staging.join("site");
    let mirror = site_dir.join("mirror");
    let shared = shared_store(pending.snapshot())?;
    let archives = Archives {
        snapshot: pending.snapshot(),
        shared,
        held: vec![objects, site.join("tarballs"), downloads.join("tarballs")],
        target: mirror.join("tarballs"),
        hash: HashAlg::Sha512,
    };
    let (mut restored, mut missing) = (Versions::default(), Versions::default());
    let mut generation = Generation { artifacts: Vec::new(), metadata_only: served.metadata_only };
    for record in served.artifacts {
        let found = archives.bring(&format!("{}.tgz", record.artifact.sha512), &record.artifact.sha512)?;
        let versions = if found { &mut restored } else { &mut missing };
        let list = if record.artifact.first_party { &mut versions.native } else { &mut versions.upstream };
        list.push(label(&record.name, &record.version));
        if found {
            generation.artifacts.push(record);
        }
    }
    if restored.is_empty() {
        return Err(PublishError::Integrity(format!(
            "no tarball of generation {promoted} is left on this machine or in the store ({} versions), so there is nothing to publish",
            missing.len()
        )));
    }
    if !missing.is_empty() {
        replace_lost_latest(&mut generation.artifacts)?;
    }
    let rebuilt = publish_generation(&site_dir, &generation, &base_url).map_err(library_error)?.generation_id;
    if let Some(confirmed) = &request.confirm {
        if confirmed != &rebuilt {
            return Err(PublishError::Conflict(format!(
                "what this machine can bring back is now generation {rebuilt}, not {confirmed}. Nothing was published; \
                 run `stuff republish npm --from-local-state` again to see the plan"
            )));
        }
        // Keeps the new generation here beside the one it comes from, so that it can be rebuilt again and
        // so can the old one if this upload stops.
        let mut objects = Objects::open(pending.snapshot(), shared, &state_dir)?;
        for record in &generation.artifacts {
            let digest = &record.artifact.sha512;
            objects.keep_file(&archives.target.join(format!("{digest}.tgz")), digest)?;
        }
        keep_description(&mirror, &downloads, &rebuilt)?;
    }
    let remaining = remaining(pending.snapshot());
    let report = pending.stage_complete(&mirror)?.run()?;
    Ok(RestoreOutcome {
        registry: Registry::Npm,
        published: publishes,
        promoted,
        generation: rebuilt,
        restored: restored.sort(),
        missing: missing.sort(),
        left_out,
        // The manifest has to match the name of its generation, so it is always whole.
        index_complete: true,
        remaining,
        uploaded_objects: report.uploaded_objects,
        uploaded_bytes: report.uploaded_bytes,
    })
}

/// What `promoted` served, from the site that this machine rendered or from the files it downloaded when a
/// later run started.
fn held_generation(places: [&Path; 2], promoted: &str) -> Result<Generation, PublishError> {
    let directories = places.map(|place| place.join("generations").join(promoted));
    let mut damaged = None;
    for directory in directories.iter().filter(|directory| directory.join("manifest.json").exists()) {
        match read_generation(directory, promoted) {
            Ok(generation) => return Ok(generation),
            Err(error) => damaged = Some(library_error(error)),
        }
    }
    Err(damaged.unwrap_or_else(|| PublishError::Integrity(format!(
        "this machine promoted generation {promoted} but no longer has its manifest, so it can't tell which versions the registry served. \
         Looked in {} and {}. Publish the packages again with `stuff publish npm`",
        directories[0].display(),
        directories[1].display()
    ))))
}

fn keep_description(mirror: &Path, downloads: &Path, generation: &str) -> Result<(), PublishError> {
    let relative = Path::new("generations").join(generation);
    for name in DESCRIPTION {
        let (from, to) = (mirror.join(&relative).join(name), downloads.join(&relative).join(name));
        let failed = |error: String| PublishError::Config(format!("could not keep {}: {error}", to.display()));
        let bytes = fs::read(&from).map_err(|error| failed(error.to_string()))?;
        fs::create_dir_all(downloads.join(&relative)).map_err(|error| failed(error.to_string()))?;
        write_file_durable(&to, &bytes).map_err(|error| failed(error.to_string()))?;
    }
    Ok(())
}

/// The versions of lockfiles, and the tarballs that no lockfile names, which `served` doesn't list.
fn left_out(state_dir: &Path, objects: &Path, base_url: &str, served: &Generation) -> Result<Versions, PublishError> {
    let mut known: FxHashSet<String> = served.artifacts.iter().map(|record| record.artifact.sha512.clone()).collect();
    let mut versions = Versions::default();
    for record in load_inventory(state_dir).map_err(library_error)?.artifacts {
        if known.insert(record.artifact.sha512.clone()) {
            let list = if record.artifact.first_party { &mut versions.native } else { &mut versions.upstream };
            list.push(label(&record.name, &record.version));
        }
    }
    for tarball in tarballs(objects)? {
        if tarball.file_stem().is_some_and(|digest| known.contains(digest.to_string_lossy().as_ref())) {
            continue;
        }
        // Only its own package.json can name it. A cut one names nothing, and nothing is lost with it.
        let times = FirstPartyTimes { created: "", published: "" };
        if let Ok(record) = first_party_artifact(&tarball, base_url, &times) {
            versions.native.push(label(&record.name, &record.version));
        }
    }
    Ok(versions.sort())
}

fn tarballs(objects: &Path) -> Result<Vec<PathBuf>, PublishError> {
    let failed = |error: std::io::Error| PublishError::Config(format!("could not read {}: {error}", objects.display()));
    let entries = match fs::read_dir(objects) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(failed(error)),
    };
    let mut found = Vec::new();
    for entry in entries {
        let path = entry.map_err(failed)?.path();
        if path.extension().is_some_and(|extension| extension == "tgz") {
            found.push(path);
        }
    }
    Ok(found)
}
