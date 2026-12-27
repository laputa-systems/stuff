//! Rebuilds a lost oci registry from what this machine still holds of it.
//!
//! A machine keeps the site of the generation it promoted last, and the layers it published itself. It never
//! downloads the layers that were already there, so those come back only while the blob bucket has them.

use std::fs;

use myoci::rebuild::{Held, Served, rebuild, state_tags};
use rustc_hash::{FxHashMap, FxHashSet};
use stuff_oci::Digest;

use crate::publish::config::Config;
use crate::publish::coordinator::Coordinator;
use crate::publish::oci::{OciPaths, cache_site_blobs, map_myoci_error, remove_dir_if_present, sibling_dir};
use crate::publish::paths::Paths;
use crate::publish::r2::credentials::resolve;
use crate::publish::restore::{Restore, RestoreOutcome, Versions, remaining, shared_store};
use crate::publish::staging::Staging;
use crate::publish::transaction::{RECORD_FILE, Transaction, TransactionOptions, read_record};
use crate::publish::{Environment, PublishError, Registry};

pub(crate) fn run(request: &Restore, environment: &Environment) -> Result<RestoreOutcome, PublishError> {
    let publishes = request.confirm.is_some();
    if publishes && request.options.dry_run {
        return Err(PublishError::Usage("--confirm publishes, so it does not go with --dry-run".to_string()));
    }
    let paths = OciPaths::from_environment(environment);
    let config = Config::load(&Paths::from_environment(environment).config_file())?;
    let credentials = resolve(environment, &config.oci.bucket)?;
    let staging = Staging::create(&paths.cache_dir, "oci-restore")?;
    let (transaction_state, snapshot_cache) = if publishes {
        (paths.transaction_state_dir.clone(), paths.cache_dir.clone())
    } else {
        (staging.join("transaction"), staging.join("cache"))
    };
    let pending = Transaction::begin(
        credentials,
        Registry::Oci,
        &config,
        transaction_state,
        snapshot_cache,
        TransactionOptions {
            coordinator: Coordinator::configured(environment, Registry::Oci)?,
            dry_run: !publishes,
            ..TransactionOptions::default()
        },
    )?
    .require_a_lost_registry()?
    .against_live_generation();

    let promoted = read_record(&paths.transaction_state_dir)?.ok_or_else(|| {
        PublishError::Usage(format!(
            "{} is missing, so this machine never promoted an oci generation and has nothing to rebuild",
            paths.transaction_state_dir.join(RECORD_FILE).display()
        ))
    })?;
    let generation_dir = paths.site_dir.join("generations").join(&promoted);
    if !generation_dir.join("blobs.json").is_file() {
        return Err(PublishError::Integrity(format!(
            "this machine promoted generation {promoted} but no longer has it at {}, so it can't tell which images the registry served. \
             Publish the images again with `stuff publish oci`",
            generation_dir.display()
        )));
    }
    let shared = shared_store(pending.snapshot())?;
    let stored: FxHashMap<Digest, u64> = pending
        .snapshot()
        .shared_objects(shared)
        .filter_map(|object| {
            let hex = object.key.strip_prefix(shared.prefix)?;
            Some((Digest::parse(&format!("sha256:{hex}")).ok()?, object.size))
        })
        .collect();
    let held = Held {
        manifests: vec![paths.site_dir.join("oci/manifests/sha256"), paths.state_dir.join("manifests/sha256")],
        blobs: [&paths.site_dir, &paths.state_dir, &paths.cache_dir].map(|directory| directory.join("blobs/sha256")).into(),
        stored,
    };
    let rebuilt = rebuild(staging.join("state"), &generation_dir, &held).map_err(map_myoci_error)?;
    let missing = versions(rebuilt.missing);
    if rebuilt.restored.is_empty() {
        return Err(PublishError::Integrity(format!(
            "no image of generation {promoted} is left whole on this machine or in the store ({} images), so there is nothing to publish",
            missing.len()
        )));
    }
    let restored = versions(rebuilt.restored);
    let served: FxHashSet<&String> =
        [&restored, &missing].into_iter().flat_map(|versions| versions.native.iter().chain(&versions.upstream)).collect();
    let mut left_out = state_tags(&myoci::state::State::new(paths.state_dir.clone())).map_err(map_myoci_error)?;
    left_out.retain(|tag| !served.contains(tag));

    // The local site takes the place of the old one only once the generation is live, because a rebuild that
    // stops before that needs the old one again.
    let site = if publishes { sibling_dir(&paths.site_dir, "rebuilt") } else { staging.join("site") };
    remove_dir_if_present(&site)?;
    let generation = myoci::publish::publish(&rebuilt.state, &site, &config.oci.public_base_url)
        .map_err(map_myoci_error)?
        .generation;
    if let Some(confirmed) = &request.confirm
        && confirmed != &generation
    {
        remove_dir_if_present(&site)?;
        return Err(PublishError::Conflict(format!(
            "what this machine can bring back is now generation {generation}, not {confirmed}. Nothing was published; \
             run `stuff republish oci --from-local-state` again to see the plan"
        )));
    }
    let remaining = remaining(pending.snapshot());
    let report = pending.stage_complete(&site)?.run()?;
    if publishes {
        cache_site_blobs(&site, &paths.cache_dir)?;
        remove_dir_if_present(&paths.site_dir)?;
        fs::rename(&site, &paths.site_dir).map_err(|error| {
            PublishError::Config(format!(
                "generation {generation} is live, but its copy could not move to {}: {error}",
                paths.site_dir.display()
            ))
        })?;
    }
    Ok(RestoreOutcome {
        registry: Registry::Oci,
        published: publishes,
        promoted,
        generation,
        restored,
        missing,
        left_out: Versions { native: left_out, upstream: Vec::new() }.sort(),
        index_complete: true,
        remaining,
        uploaded_objects: report.uploaded_objects,
        uploaded_bytes: report.uploaded_bytes,
    })
}

fn versions(images: Vec<Served>) -> Versions {
    let mut versions = Versions::default();
    for image in images {
        if image.mirrored { &mut versions.upstream } else { &mut versions.native }.push(image.name);
    }
    versions.sort()
}
