#![forbid(unsafe_code)]

use std::path::{Path, PathBuf};

use rustc_hash::FxHashMap;

use stuff_oci::{parse_blobs_json, Digest, RepositoryName, Tag};

use crate::publish::config::Config;
use crate::publish::paths::Paths;
use crate::publish::r2::credentials;
use crate::publish::r2::pull::{self, PullOptions};
use crate::publish::r2::promote;
use crate::publish::r2::client::RawRequest;
use crate::publish::r2::{Credentials, R2Client};
use crate::publish::staging::Staging;
use crate::publish::transaction::{Staged, Transaction, TransactionOptions};
use crate::publish::{Environment, OciSource, Options, Outcome, PublishError, Registry};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OciPaths {
    pub state_dir: PathBuf,
    pub site_dir: PathBuf,
    pub transaction_state_dir: PathBuf,
    pub cache_dir: PathBuf,
}

impl OciPaths {
    pub fn from_environment(env: &Environment) -> Self {
        let paths = Paths::from_environment(env);
        let base = paths.state_dir("oci");
        OciPaths {
            state_dir: base.join("state"),
            site_dir: base.join("site"),
            transaction_state_dir: paths.publish_state_dir(Registry::Oci),
            cache_dir: paths.cache_dir("oci"),
        }
    }
}

pub struct Context {
    pub coordinator: Option<crate::publish::coordinator::Coordinator>,
    pub config: Config,
    pub credentials: Credentials,
    pub paths: OciPaths,
}

pub fn publish(
    source: &OciSource,
    options: &Options,
    environment: &Environment,
) -> Result<Outcome, PublishError> {
    let paths = OciPaths::from_environment(environment);
    let config = Config::load(&Paths::from_environment(environment).config_file())?;
    let credentials = credentials::resolve(environment, &config.oci.bucket)?;
    publish_with(
        source,
        options,
        &Context {
            coordinator: crate::publish::coordinator::Coordinator::configured(environment, Registry::Oci)?,
            config,
            credentials,
            paths,
        },
    )
}

pub fn publish_with(
    source: &OciSource,
    options: &Options,
    context: &Context,
) -> Result<Outcome, PublishError> {
    check_source(source)?;
    let staging = if options.dry_run {
        Some(Staging::create(&context.paths.cache_dir, "oci-dry-run")?)
    } else {
        None
    };
    let (paths, snapshot_cache) = match &staging {
        Some(staging) => (
            OciPaths {
                state_dir: staging.join("state"),
                site_dir: staging.join("site"),
                transaction_state_dir: staging.join("transaction"),
                cache_dir: context.paths.cache_dir.clone(),
            },
            staging.join("cache"),
        ),
        None => (context.paths.clone(), context.paths.cache_dir.clone()),
    };
    let pending = Transaction::begin(
        context.credentials.clone(),
        Registry::Oci,
        &context.config,
        paths.transaction_state_dir.clone(),
        snapshot_cache,
        TransactionOptions {
            coordinator: context.coordinator.clone(),
            dry_run: options.dry_run,
            ..TransactionOptions::default()
        },
    )?
    .refuse_a_lost_registry(&context.paths.transaction_state_dir)?
    .against_live_generation();
    let mut packages = Vec::new();
    let report = pending.publish(|pending| {
        let remote_blobs = sync_live_state(
            pending.client(),
            &context.config.oci.bucket,
            &context.config.oci.blobs_bucket,
            &paths,
        )?;

        let state = myoci::state::State::new(paths.state_dir.clone()).with_remote_blobs(remote_blobs);
        packages = import_source(&state, source)?;
        myoci::publish::publish(&state, &paths.site_dir, &context.config.oci.public_base_url)
            .map_err(map_myoci_error)?;
        cache_site_blobs(&paths.site_dir, &paths.cache_dir)?;
        Ok(Staged::new(paths.site_dir.clone()))
    })?;
    let mut outcome = report.outcome();
    outcome.packages = packages;
    Ok(outcome)
}

pub(crate) fn sibling_dir(dir: &std::path::Path, sibling: &str) -> std::path::PathBuf {
    dir.with_file_name(format!(
        "{}.{sibling}",
        dir.file_name().and_then(|name| name.to_str()).unwrap_or("state")
    ))
}

fn swap_state_aside(state_dir: &std::path::Path, stale_dir: &std::path::Path) -> Result<(), PublishError> {
    std::fs::rename(state_dir, stale_dir).map_err(|error| {
        PublishError::Integrity(format!(
            "could not move {} aside to {} for the state rebuild: {error}",
            state_dir.display(),
            stale_dir.display()
        ))
    })
}

/// Reconciles the local site and state with the live generation and returns
/// the blobs the live generation lists that this machine does not hold,
/// each verified to exist in the blob bucket at the size its manifest states.
fn sync_live_state(
    client: &R2Client,
    metadata_bucket: &str,
    blobs_bucket: &str,
    paths: &OciPaths,
) -> Result<FxHashMap<Digest, u64>, PublishError> {
    let fresh_dir = sibling_dir(&paths.state_dir, "fresh");
    let stale_dir = sibling_dir(&paths.state_dir, "stale");

    // Recover a state rebuild interrupted between the two renames. The
    // adopted generation is complete and verified, so it is preferred;
    // the sidelined old state is the fallback.
    if !paths.state_dir.exists() {
        if fresh_dir.is_dir() {
            std::fs::rename(&fresh_dir, &paths.state_dir).map_err(|error| {
                PublishError::Integrity(format!(
                    "could not restore {} after an interrupted state rebuild: {error}",
                    fresh_dir.display()
                ))
            })?;
            let _ = remove_dir_if_present(&stale_dir);
        } else if stale_dir.is_dir() {
            std::fs::rename(&stale_dir, &paths.state_dir).map_err(|error| {
                PublishError::Integrity(format!(
                    "could not restore {} after an interrupted state rebuild: {error}",
                    stale_dir.display()
                ))
            })?;
        }
    }

    let Some(marker) = promote::read_marker(client, metadata_bucket)? else {
        return Ok(FxHashMap::default());
    };
    let current = stuff_store::Site::new(paths.site_dir.clone())
        .current_generation()
        .map_err(|error| PublishError::Integrity(error.to_string()))?;
    let remote_blobs;
    if current.as_deref() != Some(marker.generation.as_str()) {
        // Pull beside the site and swap it in only once its blobs are
        // accounted for, so an interrupted pull never leaves `site/` naming a
        // generation whose blobs are missing.
        let pulling_dir = sibling_dir(&paths.site_dir, "pulling");
        remove_dir_if_present(&pulling_dir)?;
        let pulled = pull::pull(client, metadata_bucket, &pulling_dir, PullOptions::default()).and_then(|report| {
            account_for_generation_blobs(client, blobs_bucket, &pulling_dir, &paths.cache_dir, &report.generation)
        });
        match pulled {
            Ok(remote) => remote_blobs = remote,
            Err(error) => {
                // The partial pull is useless; removing it is best effort because
                // the next run clears it before pulling again.
                let _ = remove_dir_if_present(&pulling_dir);
                return Err(error);
            }
        }
        remove_dir_if_present(&paths.site_dir)?;
        std::fs::rename(&pulling_dir, &paths.site_dir).map_err(|error| {
            PublishError::Integrity(format!(
                "could not move {} into place after the state pull: {error}",
                pulling_dir.display()
            ))
        })?;
    } else {
        remote_blobs = account_for_generation_blobs(
            client,
            blobs_bucket,
            &paths.site_dir,
            &paths.cache_dir,
            &marker.generation,
        )?;
    }

    // Rebuild the local state from the live generation without deleting
    // the directory any concurrent command may have open: adopt into a
    // fresh directory, then swap it into place atomically. The old
    // directory is sidelined first and removed only after the new one is
    // complete.
    remove_dir_if_present(&fresh_dir)?;
    remove_dir_if_present(&stale_dir)?;
    let fresh_state =
        myoci::state::State::new(fresh_dir.clone()).with_remote_blobs(remote_blobs.clone());
    myoci::publish::adopt(&fresh_state, &paths.site_dir).map_err(map_myoci_error)?;
    // Persist the declaration with the state so `myoci verify` of this state
    // accounts for the blobs it lists without their bytes.
    fresh_state.persist_remote_blobs().map_err(map_myoci_error)?;
    if paths.state_dir.exists() {
        swap_state_aside(&paths.state_dir, &stale_dir)?;
    }
    std::fs::rename(&fresh_dir, &paths.state_dir).map_err(|error| {
        PublishError::Integrity(format!(
            "could not move {} into place after the state rebuild: {error}",
            fresh_dir.display()
        ))
    })?;
    let _ = remove_dir_if_present(&stale_dir);
    Ok(remote_blobs)
}

/// Fails unless every digest in the generation's `blobs.json` exists in the
/// blob bucket, so activating the generation cannot serve a missing layer.
pub fn verify_generation_blobs(
    metadata: &R2Client,
    metadata_bucket: &str,
    blobs: &R2Client,
    blobs_bucket: &str,
    generation: &str,
) -> Result<(), PublishError> {
    let key = format!("generations/{generation}/blobs.json");
    let response = metadata.request(object_request("GET", metadata_bucket, &key))?;
    if response.status != 200 {
        return Err(PublishError::Integrity(format!(
            "GET {metadata_bucket}/{key}: HTTP {}",
            response.status
        )));
    }
    let text = String::from_utf8_lossy(&response.body);
    let digests = parse_blobs_json(&text)
        .map_err(|error| PublishError::Integrity(format!("{metadata_bucket}/{key}: {error}")))?;
    let mut missing = Vec::new();
    for digest in &digests {
        let blob = format!("sha256/{}", digest.hex());
        let response = blobs.request(object_request("HEAD", blobs_bucket, &blob))?;
        match response.status {
            200 => {}
            404 => missing.push(digest.to_string()),
            status => {
                return Err(PublishError::Integrity(format!(
                    "HEAD {blobs_bucket}/{blob}: HTTP {status}"
                )));
            }
        }
    }
    if missing.is_empty() {
        return Ok(());
    }
    Err(PublishError::Integrity(format!(
        "generation {generation} references {} blob(s) missing from {blobs_bucket}: {}",
        missing.len(),
        missing.join(", ")
    )))
}

fn object_request<'a>(method: &'a str, bucket: &'a str, key: &'a str) -> RawRequest<'a> {
    RawRequest {
        method,
        bucket,
        key,
        query: Vec::new(),
        body: &[],
        content_type: None,
        extra_headers: Vec::new(),
    }
}

/// Accounts for every blob the generation's `blobs.json` lists without
/// downloading any of them. A blob already in the site is left for adoption
/// to hash. Any other is verified against the blob bucket's listing at the
/// size its manifest descriptor states and returned as remote-held; blobs are
/// immutable and content-addressed, so the listing and the inventory stand in
/// for re-reading bytes the registry already stores. A blob absent from the
/// bucket is restored from the local blob cache so this publication uploads
/// it again; with no cached copy, or at the wrong size, the publication fails.
fn account_for_generation_blobs(
    client: &R2Client,
    blobs_bucket: &str,
    site_dir: &Path,
    cache_dir: &Path,
    generation: &str,
) -> Result<FxHashMap<Digest, u64>, PublishError> {
    let blobs_path = site_dir
        .join("generations")
        .join(generation)
        .join("blobs.json");
    let text = std::fs::read_to_string(&blobs_path).map_err(|error| {
        PublishError::Integrity(format!(
            "could not read {}: {error}",
            blobs_path.display()
        ))
    })?;
    let mut digests: Vec<Digest> = parse_blobs_json(&text)
        .map_err(|error| PublishError::Integrity(error.to_string()))?
        .into_iter()
        .collect();
    digests.sort();
    let directory = site_dir.join("blobs/sha256");
    std::fs::create_dir_all(&directory).map_err(|error| {
        PublishError::Config(format!(
            "could not create {}: {error}",
            directory.display()
        ))
    })?;
    let absent: Vec<Digest> = digests
        .into_iter()
        .filter(|digest| !directory.join(digest.hex()).is_file())
        .collect();
    if absent.is_empty() {
        return Ok(FxHashMap::default());
    }
    let sizes = myoci::publish::generation_blob_sizes(site_dir).map_err(map_myoci_error)?;
    let listing = crate::publish::r2::sync::remote_index(client, blobs_bucket)?;
    let cached_dir = cache_dir.join("blobs/sha256");
    let mut remote = FxHashMap::default();
    for digest in absent {
        let expected = *sizes.get(&digest).ok_or_else(|| {
            PublishError::Integrity(format!(
                "generation {generation} lists blob {digest} but no manifest describes it"
            ))
        })?;
        match listing.get(&format!("sha256/{}", digest.hex())) {
            Some(object) if object.size == expected => {
                remote.insert(digest, expected);
            }
            Some(object) => {
                return Err(PublishError::Integrity(format!(
                    "blob {digest} is {} bytes in {blobs_bucket}, but its manifest says {expected}",
                    object.size
                )));
            }
            None => {
                let cached = cached_dir.join(digest.hex());
                if !is_file_valid(&cached, &digest)? {
                    return Err(PublishError::Integrity(format!(
                        "blob {digest} is missing from {blobs_bucket} and has no valid local copy to upload again"
                    )));
                }
                link_or_copy(&cached, &directory.join(digest.hex()))?;
            }
        }
    }
    Ok(remote)
}

fn is_file_valid(path: &Path, digest: &Digest) -> Result<bool, PublishError> {
    if !path.is_file() {
        return Ok(false);
    }
    let mut file = match std::fs::File::open(path) {
        Ok(file) => file,
        Err(_) => return Ok(false),
    };
    use std::io::Read as _;
    use sha2::Digest as _;
    let mut hasher = sha2::Sha256::new();
    let mut buf = [0u8; 65536];
    loop {
        match file.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => hasher.update(&buf[..n]),
            Err(_) => return Ok(false),
        }
    }
    let actual = crate::publish::lower_hex(hasher.finalize());
    Ok(actual == digest.hex())
}

fn link_or_copy(source: &Path, destination: &Path) -> Result<(), PublishError> {
    if destination.exists() {
        let _ = std::fs::remove_file(destination);
    }
    if std::fs::hard_link(source, destination).is_ok() {
        return Ok(());
    }
    std::fs::copy(source, destination).map_err(|error| {
        PublishError::Config(format!(
            "could not copy {} to {}: {error}",
            source.display(),
            destination.display()
        ))
    })?;
    Ok(())
}

pub(crate) fn cache_site_blobs(site_dir: &Path, cache_dir: &Path) -> Result<(), PublishError> {
    let source_dir = site_dir.join("blobs/sha256");
    if !source_dir.is_dir() {
        return Ok(());
    }
    let target_dir = cache_dir.join("blobs/sha256");
    std::fs::create_dir_all(&target_dir).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", target_dir.display()))
    })?;
    if let Ok(entries) = std::fs::read_dir(&source_dir) {
        for entry in entries.flatten() {
            let path = entry.path();
            if !path.is_file() {
                continue;
            }
            if let Some(name) = path.file_name() {
                let dest = target_dir.join(name);
                if !dest.exists() {
                    let _ = link_or_copy(&path, &dest);
                }
            }
        }
    }
    Ok(())
}

pub(crate) fn remove_dir_if_present(path: &Path) -> Result<(), PublishError> {
    match std::fs::remove_dir_all(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(PublishError::Config(format!(
            "could not remove {}: {error}",
            path.display()
        ))),
    }
}

/// Finds what is wrong with the arguments before the publish waits for another one or reads the registry.
fn check_source(source: &OciSource) -> Result<(), PublishError> {
    match source {
        OciSource::Layout { dir, repository, tag } => {
            repository_name(repository)?;
            myoci::import::check_layout(Path::new(dir), parse_tag(tag.as_deref())?.as_ref()).map_err(map_myoci_error)
        }
        OciSource::Images(images) => {
            images.iter().try_for_each(|image| repository_name(&image.repository).map(|_| ()))?;
            myoci::import::pinned_oras().map(|_| ()).map_err(map_myoci_error)
        }
        OciSource::Mirror { inventory, lock } => {
            let parsed = myoci::mirror::Inventory::load(Path::new(inventory)).map_err(map_myoci_error)?;
            if parsed.entries.is_empty() {
                return Err(PublishError::Usage(format!(
                    "mirror inventory {inventory} has no entries; refusing to publish an empty generation"
                )));
            }
            let lock = myoci::mirror::MirrorLock::load(Path::new(lock)).map_err(map_myoci_error)?;
            lock.validate_for_inventory(&parsed).map_err(map_myoci_error)
        }
    }
}

fn parse_tag(tag: Option<&str>) -> Result<Option<Tag>, PublishError> {
    tag.map(Tag::parse).transpose().map_err(|error| PublishError::Usage(format!("--tag: {error}")))
}

/// Imports what the publish names and returns the `repository:tag` of each image, sorted.
fn import_source(
    state: &myoci::state::State,
    source: &OciSource,
) -> Result<Vec<String>, PublishError> {
    let mut packages = Vec::new();
    match source {
        OciSource::Layout {
            dir,
            repository,
            tag,
        } => {
            let repository = repository_name(repository)?;
            let tag = parse_tag(tag.as_deref())?;
            let summary = myoci::import::import_layout(state, Path::new(dir), &repository, tag.as_ref())
                .map_err(map_myoci_error)?;
            packages.push(package_id(repository.as_str(), summary.tag.as_str()));
        }
        OciSource::Images(images) => {
            for image in images {
                let repository = repository_name(&image.repository)?;
                let summary = myoci::import::import_from(state, &image.reference, &repository, None)
                    .map_err(map_myoci_error)?;
                packages.push(package_id(repository.as_str(), summary.tag.as_str()));
            }
        }
        OciSource::Mirror { inventory, lock } => {
            myoci::mirror::sync::run_locked(state, Path::new(inventory), Path::new(lock), false)
                .map_err(map_myoci_error)?;
            let lock = myoci::mirror::MirrorLock::load(Path::new(lock)).map_err(map_myoci_error)?;
            packages.extend(lock.entries.iter().flat_map(|entry| {
                entry.aliases.iter().map(|alias| package_id(&entry.destination, alias))
            }));
        }
    }
    packages.sort();
    packages.dedup();
    Ok(packages)
}

fn package_id(repository: &str, tag: &str) -> String {
    format!("{repository}:{tag}")
}

fn repository_name(text: &str) -> Result<RepositoryName, PublishError> {
    RepositoryName::parse(text)
        .map_err(|error| PublishError::Usage(format!("--repository: {error}")))
}

pub(crate) fn map_myoci_error(error: myoci::Error) -> PublishError {
    match error {
        myoci::Error::Usage(detail) | myoci::Error::Input(detail) => PublishError::Usage(detail),
        myoci::Error::Integrity(detail) => PublishError::Integrity(detail),
        myoci::Error::Conflict(detail) => PublishError::Conflict(detail),
        myoci::Error::Limit(detail) => PublishError::Usage(detail),
        myoci::Error::Network(detail) => PublishError::Transport(detail),
        myoci::Error::Operation(detail) => PublishError::Integrity(detail),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_are_scoped_to_the_oci_registry() {
        let paths = OciPaths::from_environment(&Environment::from_pairs([
            ("STUFF_STATE_HOME", "/state"),
            ("STUFF_CACHE_HOME", "/cache"),
        ]));
        assert_eq!(paths.state_dir, PathBuf::from("/state/oci/state"));
        assert_eq!(paths.site_dir, PathBuf::from("/state/oci/site"));
        assert_eq!(
            paths.transaction_state_dir,
            PathBuf::from("/state/oci/transaction")
        );
        assert_eq!(paths.cache_dir, PathBuf::from("/cache/oci"));
    }

    #[test]
    fn myoci_errors_map_to_the_p8_exit_codes() {
        assert_eq!(
            map_myoci_error(myoci::Error::Usage("x".to_string())).exit_code(),
            2
        );
        assert_eq!(
            map_myoci_error(myoci::Error::Input("x".to_string())).exit_code(),
            2
        );
        assert_eq!(
            map_myoci_error(myoci::Error::Conflict("x".to_string())).exit_code(),
            3
        );
        assert_eq!(
            map_myoci_error(myoci::Error::Integrity("x".to_string())).exit_code(),
            4
        );
        assert_eq!(
            map_myoci_error(myoci::Error::Limit("x".to_string())).exit_code(),
            2
        );
        assert_eq!(
            map_myoci_error(myoci::Error::Network("x".to_string())).exit_code(),
            5
        );
        assert_eq!(
            map_myoci_error(myoci::Error::Operation("x".to_string())).exit_code(),
            4
        );
    }
}
