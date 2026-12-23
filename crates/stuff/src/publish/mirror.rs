#![forbid(unsafe_code)]

use std::path::{Path, PathBuf};

use mymirror::alpine::{AlpineManifest, IndexSigner, PublicKey};
use mymirror::{Acquire, AlpineBuild, HttpsAcquire};
use rustc_hash::FxHashMap;

use crate::publish::config::Config;
use crate::publish::paths::Paths;
use crate::publish::r2::client::R2Client;
use crate::publish::r2::credentials;
use crate::publish::r2::promote;
use crate::publish::r2::xml::ListedObject;
use crate::publish::staging::{prune_stale_generations, Staging};
use crate::publish::transaction::{Staged, Transaction, TransactionOptions};
use crate::publish::{Environment, MirrorPublish, Options, Outcome, PublishError, Registry};

const SITE_DIRECTORY: &str = "site";
const DEFAULT_MANIFEST: &str = "mirror/manifest.toml";
const ALPINE_SIGNING_KEY: &str = "STUFF_ALPINE_SIGNING_KEY";
const ALPINE_SIGNING_KEY_FILE: &str = "alpine-signing-key.pem";
const MAX_KEY_FILE_BYTES: u64 = 65_536;

pub fn publish(
    request: &MirrorPublish,
    options: Options,
    environment: &Environment,
) -> Result<Outcome, PublishError> {
    let acquire = HttpsAcquire::new();
    publish_with_acquire(request, options, environment, &acquire)
}

pub fn publish_with_acquire(
    request: &MirrorPublish,
    options: Options,
    environment: &Environment,
    acquire: &dyn Acquire,
) -> Result<Outcome, PublishError> {
    run_publication(request, options, environment, acquire, false)
}

pub(crate) fn republish(
    allow_drops: bool,
    manifest: Option<String>,
    options: &Options,
    environment: &Environment,
) -> Result<Outcome, PublishError> {
    let acquire = HttpsAcquire::new();
    republish_with_acquire(allow_drops, manifest, options, environment, &acquire)
}

pub fn republish_with_acquire(
    allow_drops: bool,
    manifest: Option<String>,
    options: &Options,
    environment: &Environment,
    acquire: &dyn Acquire,
) -> Result<Outcome, PublishError> {
    let request = MirrorPublish { manifest, allow_drops };
    run_publication(&request, *options, environment, acquire, true)
}

fn run_publication(
    request: &MirrorPublish,
    options: Options,
    environment: &Environment,
    acquire: &dyn Acquire,
    against_live: bool,
) -> Result<Outcome, PublishError> {
    let paths = Paths::from_environment(environment);
    let config = Config::load(&paths.config_file())?;
    let bucket = config.mirror.bucket.clone();
    let base_url = config.mirror.public_base_url.trim_end_matches('/').to_string();
    let manifest_path = resolve_manifest(request.manifest.as_deref())?;
    let manifest_text = std::fs::read_to_string(&manifest_path).map_err(|error| {
        PublishError::Config(format!("could not read {}: {error}", manifest_path.display()))
    })?;
    let manifest = mymirror::manifest::Manifest::parse(&manifest_text)
        .map_err(|error| PublishError::Usage(error.to_string()))?;
    let alpine = match &manifest.alpine {
        Some(relative) => Some(load_alpine(&manifest_path, relative, &paths, environment)?),
        None => None,
    };
    let alpine_build = alpine
        .as_ref()
        .map(|(manifest, signer)| AlpineBuild { manifest, signer });
    let credentials = credentials::resolve(environment, &bucket)?;

    let cache_dir = paths.cache_dir("mirror");
    let state_dir = paths.publish_state_dir(Registry::Mirror);
    let dry_run_staging = if options.dry_run {
        Some(Staging::create(&cache_dir, "mirror-dry-run")?)
    } else {
        None
    };
    let (site_dir, snapshot_cache, transaction_state, artifacts_dir) = match &dry_run_staging {
        Some(staging) => (
            staging.join(SITE_DIRECTORY),
            staging.join("cache"),
            staging.join("transaction"),
            staging.join("artifacts"),
        ),
        None => (
            cache_dir.join(SITE_DIRECTORY),
            cache_dir.clone(),
            state_dir.clone(),
            cache_dir.join("artifacts"),
        ),
    };
    let objects = cache_dir.join("objects");
    let pending = Transaction::begin(
        credentials,
        Registry::Mirror,
        &config,
        transaction_state,
        snapshot_cache,
        TransactionOptions {
            coordinator: crate::publish::coordinator::Coordinator::configured(environment, Registry::Mirror)?,
            dry_run: options.dry_run,
            allow_drops: request.allow_drops,
            ..TransactionOptions::default()
        },
    )?;
    if artifacts_dir.exists() {
        std::fs::remove_dir_all(&artifacts_dir).map_err(|error| {
            PublishError::Config(format!("could not remove {}: {error}", artifacts_dir.display()))
        })?;
    }
    let pending = if against_live {
        pending.against_live_generation()
    } else {
        pending
    };
    let mut packages = Vec::new();
    let report = pending.publish(|pending| {
        let generation = mymirror::generation_id(
            &manifest,
            alpine_build.map(|alpine| (alpine.manifest, alpine.signer.public_key())),
            &base_url,
        )
        .map_err(|error| PublishError::Usage(error.to_string()))?;
        let marker = promote::read_marker(pending.client(), &bucket)?;
        let live = marker.as_ref().map(|marker| marker.generation.as_str());
        let expected_keys = expected_generation_keys(&manifest, alpine_build.map(|alpine| alpine.manifest), &generation);
        let remote = pending.snapshot().metadata();
        if live == Some(generation.as_str())
            && expected_keys.iter().all(|key| remote.contains_key(key))
        {
            ensure_current(&site_dir, &generation)?;
            prune_stale_generations(&site_dir)?;
            packages = manifest
                .artifacts
                .iter()
                .map(|artifact| artifact.id.clone())
                .collect();
            if let Some(alpine) = alpine_build {
                packages.extend(alpine.manifest.package_rows().into_iter().map(|(name, _)| name));
            }
            let known = expected_keys
                .into_iter()
                .filter_map(|key| {
                    remote.get(&key).map(|object| {
                        (
                            key,
                            crate::publish::r2::client::ObjectMeta {
                                size: object.size,
                                etag: object.etag.clone(),
                                content_type: None,
                            },
                        )
                    })
                })
                .collect();
            return Ok(Staged {
                site: site_dir.clone(),
                known,
            });
        }
        let acquire = LiveAcquire {
            upstream: acquire,
            client: pending.client(),
            bucket: &bucket,
            objects: remote,
            current_url: format!("{base_url}/current/"),
            generation: live,
        };
        let built = mymirror::build(&manifest, alpine_build, &base_url, &acquire, Some(&objects), &artifacts_dir)
            .map_err(mirror_error)?;
        mymirror::assemble(&site_dir, &built).map_err(mirror_error)?;
        packages = built.artifacts.iter().map(|artifact| artifact.id.clone()).collect();
        if let Some(alpine) = &built.alpine {
            packages.extend(alpine.packages.iter().map(|(name, _)| name.clone()));
        }
        prune_stale_generations(&site_dir)?;
        Ok(Staged::new(site_dir.clone()))
    })?;
    let mut outcome = report.outcome();
    outcome.packages = packages;
    Ok(outcome)
}

/// Reads a URL the live generation serves from the store, since the mirror's own name may
/// resolve to an address `HttpsAcquire` refuses. Every other URL goes to `upstream`.
struct LiveAcquire<'a> {
    upstream: &'a dyn Acquire,
    client: &'a R2Client,
    bucket: &'a str,
    objects: &'a FxHashMap<String, ListedObject>,
    current_url: String,
    generation: Option<&'a str>,
}

impl LiveAcquire<'_> {
    fn live_key(&self, url: &str) -> Option<String> {
        let file = url.strip_prefix(&self.current_url)?;
        let key = format!("generations/{}/{file}", self.generation?);
        self.objects.contains_key(&key).then_some(key)
    }
}

impl Acquire for LiveAcquire<'_> {
    fn fetch(&self, url: &str) -> Result<Vec<u8>, mymirror::Error> {
        match self.live_key(url) {
            Some(key) => self
                .client
                .get_object(self.bucket, &key)
                .map_err(|error| mymirror::Error::Transport(format!("{url}: {error}"))),
            None => self.upstream.fetch(url),
        }
    }
}

fn expected_generation_keys(
    manifest: &mymirror::manifest::Manifest,
    alpine: Option<&AlpineManifest>,
    generation: &str,
) -> Vec<String> {
    let mut keys = vec![
        format!("generations/{generation}/catalog.json"),
        format!("generations/{generation}/SHA256SUMS"),
        format!("manifests/{generation}.json"),
    ];
    for artifact in &manifest.artifacts {
        keys.push(format!("generations/{generation}/{}", artifact.file_name()));
    }
    for file in alpine.map(AlpineManifest::files).unwrap_or_default() {
        keys.push(format!("generations/{generation}/{file}"));
    }
    keys
}

fn load_alpine(
    manifest_path: &Path,
    relative: &str,
    paths: &Paths,
    environment: &Environment,
) -> Result<(AlpineManifest, IndexSigner), PublishError> {
    let directory = manifest_path.parent().unwrap_or(Path::new("."));
    let alpine_path = directory.join(relative);
    let text = std::fs::read_to_string(&alpine_path).map_err(|error| {
        PublishError::Config(format!("could not read {}: {error}", alpine_path.display()))
    })?;
    let alpine = AlpineManifest::parse(&text).map_err(|error| PublishError::Usage(error.to_string()))?;
    let key_path = alpine_path.parent().unwrap_or(Path::new(".")).join(&alpine.key);
    let public_pem = std::fs::read_to_string(&key_path).map_err(|error| {
        PublishError::Config(format!("could not read the Alpine public key {}: {error}", key_path.display()))
    })?;
    let public = PublicKey::parse(&public_pem).map_err(|error| PublishError::Usage(error.to_string()))?;
    let signing_key = environment
        .non_empty(ALPINE_SIGNING_KEY)
        .map(PathBuf::from)
        .unwrap_or_else(|| paths.config_root().join(ALPINE_SIGNING_KEY_FILE));
    let private_pem = read_owner_only(&signing_key)?;
    let signer = IndexSigner::new(&private_pem, public).map_err(|error| PublishError::Config(error.to_string()))?;
    Ok((alpine, signer))
}

fn read_owner_only(path: &Path) -> Result<String, PublishError> {
    use std::io::Read as _;
    use std::os::unix::fs::PermissionsExt as _;
    let unreadable = |error: std::io::Error| {
        PublishError::Config(format!(
            "cannot read the Alpine signing key at {}: {error}; set {ALPINE_SIGNING_KEY} or install it there with mode 600",
            path.display()
        ))
    };
    let file = std::fs::File::open(path).map_err(unreadable)?;
    let metadata = file.metadata().map_err(unreadable)?;
    if !metadata.is_file() || metadata.len() > MAX_KEY_FILE_BYTES {
        return Err(PublishError::Config(format!("{} is not an Alpine signing key file", path.display())));
    }
    if metadata.permissions().mode() & 0o077 != 0 {
        return Err(PublishError::Config(format!(
            "the Alpine signing key {} must be readable only by its owner (mode 600)",
            path.display()
        )));
    }
    let mut text = String::new();
    file.take(MAX_KEY_FILE_BYTES).read_to_string(&mut text).map_err(unreadable)?;
    Ok(text)
}

fn ensure_current(site_dir: &Path, generation: &str) -> Result<(), PublishError> {
    let generations = site_dir.join("generations").join(generation);
    std::fs::create_dir_all(&generations).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", generations.display()))
    })?;
    let current = site_dir.join("current");
    let target = format!("generations/{generation}");
    let up_to_date = std::fs::read_link(&current)
        .map(|existing| existing.to_string_lossy() == target)
        .unwrap_or(false);
    if up_to_date {
        return Ok(());
    }
    if let Err(error) = std::fs::remove_file(&current)
        && error.kind() != std::io::ErrorKind::NotFound
    {
        return Err(PublishError::Config(format!(
            "could not remove {}: {error}",
            current.display()
        )));
    }
    std::os::unix::fs::symlink(&target, &current).map_err(|error| {
        PublishError::Config(format!("could not link {} to {}: {error}", current.display(), target))
    })?;
    Ok(())
}

fn resolve_manifest(manifest: Option<&str>) -> Result<PathBuf, PublishError> {
    let path = PathBuf::from(manifest.unwrap_or(DEFAULT_MANIFEST));
    let absolute = if path.is_absolute() {
        path
    } else {
        std::env::current_dir()
            .map_err(|error| {
                PublishError::Config(format!("could not resolve the working directory: {error}"))
            })?
            .join(path)
    };
    if !absolute.is_file() {
        return Err(PublishError::Config(format!(
            "mirror manifest not found at {}; pass --manifest PATH",
            absolute.display()
        )));
    }
    Ok(absolute)
}

fn mirror_error(error: mymirror::Error) -> PublishError {
    match error {
        mymirror::Error::Manifest(detail) => PublishError::Usage(detail),
        mymirror::Error::Transport(detail) => PublishError::Transport(detail),
        mymirror::Error::Integrity(detail) => PublishError::Integrity(detail),
        mymirror::Error::Archive(detail) => PublishError::Integrity(detail),
        mymirror::Error::Operation(detail) => PublishError::Integrity(detail),
    }
}
