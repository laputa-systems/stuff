use rustc_hash::{FxHashMap, FxHashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use sha2::{Digest, Sha256};
use stuff_store::{HashAlg, Site, sync_dir, sync_immutable_file, write_file_durable};

use super::adopt::{NativeRecord, UpstreamRecord};
use super::render::{CargoUrls, render, sha256_hex};
use super::server::{PublishServer, ServerConfig};
use super::stop::Stop;
use super::snapshot::{self, LiveSnapshot, merge_native, merge_upstream, reset_directory};
use super::store::Store;
use super::{Limits, Rejection, RejectionKind};
use crate::publish::config::Config;
use crate::publish::paths::Paths;
use crate::publish::r2::client::ObjectMeta;
use crate::publish::r2::credentials::resolve;
use crate::publish::staging::{Staging, prune_stale_generations};
use crate::publish::state::CargoLayout;
use crate::publish::snapshot::SharedStore;
use crate::publish::transaction::{Pending, Staged, Transaction, TransactionOptions};
use crate::publish::{CargoPublish, Environment, Options, Outcome, PublishError, Registry};

pub const DEFAULT_REGISTRY: &str = "stuff";
const SERVER_SITE_DIRECTORY: &str = "server-site";
/// The Cargo registry name the crates.io patches of a run resolve through; see
/// [`PublishServer::patch_index_url`].
const PATCH_REGISTRY: &str = "stuff-crates-io-patch";

pub fn publish(
    request: &CargoPublish,
    options: Options,
    environment: &Environment,
) -> Result<Outcome, PublishError> {
    if request.packages.is_empty() {
        return Err(PublishError::Usage(
            "publish cargo requires at least one -p NAME".to_string(),
        ));
    }
    let registry = request.registry.as_deref().unwrap_or(DEFAULT_REGISTRY);
    validate_registry_name(registry)?;
    check_request(request, registry, environment)?;

    let Begun { config, layout, staging, work_state, site_dir, pending, live, shared } =
        begin(options, environment)?;
    let (server_site, cargo_home) = match &staging {
        Some(staging) => (staging.join(SERVER_SITE_DIRECTORY), staging.join("cargo-home")),
        None => (layout.cache_dir.join(SERVER_SITE_DIRECTORY), layout.cargo_home.clone()),
    };
    fs::create_dir_all(&cargo_home).map_err(|error| {
        PublishError::Config(format!(
            "could not create {}: {error}",
            cargo_home.display()
        ))
    })?;
    reset_directory(&server_site)?;
    let public_index_url = config.cargo.urls().native_index_url();
    let mut command = CargoPublishCommand {
        manifest_path: request.manifest_path.as_deref(),
        registry,
        registry_index_url: &public_index_url,
        patch_index_url: &public_index_url,
        token: "",
        cargo_home: &cargo_home,
        environment,
    };
    let workspace = command.workspace()?;
    require_committed(&workspace.root, environment, |_| true)?;
    let published_store = Store::new(&layout.state_dir);
    let selection = Selection { request, workspace: &workspace, config: &config, pending: &pending, live: &live };
    let staged = selection.unpromoted(&published_store)?;
    let named = selection.versions();
    let (native, upstream, left_out) = published_store
        .with_lock(|| {
            if !options.dry_run {
                forget(&published_store, &staged)?;
            }
            let mut local_native = published_store.load_native_records()?;
            let left_out = leftovers(&local_native, &named, &live);
            local_native.retain(|record| !record.is_listed(&staged) && !record.is_listed(&left_out));
            let native = merge_native(local_native, live.native().to_vec())
                .map_err(publish_to_rejection)?;
            let upstream = merge_upstream(
                published_store.load_upstream_records()?,
                live.upstream().to_vec(),
            )
            .map_err(publish_to_rejection)?;
            SiteBuild {
                snapshot: pending.snapshot(),
                shared: &shared,
                site_dir: &server_site,
                native: &native,
                upstream: &upstream,
                stores: std::slice::from_ref(&published_store),
                live: &live,
                urls: &config.cargo.urls(),
                auth_required: false,
            }
            .run()
            .map_err(publish_to_rejection)
            .map(|_| (native, upstream, left_out))
        })
        .map_err(rejection_error)?;

    let indexed_versions: FxHashMap<_, _> = native
        .iter()
        .map(|record| {
            let entry = &record.entry;
            ((entry.name.clone(), entry.vers.clone()), entry.yanked)
        })
        .collect();
    let server = PublishServer::start_seeded(
        ServerConfig {
            state_dir: work_state.clone(),
            published_state_dir: layout.state_dir.clone(),
            site_dir: server_site,
            urls: config.cargo.urls(),
            auth_required: false,
            token: generate_token(),
            limits: Limits::default(),
        },
        native,
        upstream,
        left_out,
    )?;
    let (registry_index_url, patch_index_url) = (server.registry_index_url(), server.patch_index_url());
    command.registry_index_url = &registry_index_url;
    command.patch_index_url = &patch_index_url;
    command.token = server.token();
    let lockfile = workspace.root.join("Cargo.lock");
    let lock_before = match fs::read(&lockfile) {
        Ok(bytes) => Some(bytes),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
        Err(error) => {
            return Err(PublishError::Config(format!(
                "could not read {}: {error}",
                lockfile.display()
            )));
        }
    };
    let mut available: Vec<_> = indexed_versions
        .iter()
        .filter(|((name, _), yanked)| !**yanked && workspace.versions.contains_key(name))
        .map(|(id, _)| id.clone())
        .collect();
    available.sort();
    let stop = Stop::install()?;
    let mut published = Ok(());
    let mut selected = Vec::new();
    for package in &request.packages {
        let member = crate_name_of(package)
            .and_then(|name| workspace.versions.get_key_value(name))
            .map(|(name, version)| (name.clone(), version.clone()));
        let indexed = member.as_ref().is_some_and(|id| indexed_versions.contains_key(id));
        let skip = indexed && member.as_ref().is_some_and(|(_, version)| {
            package.split_once('@').is_none_or(|(_, requested)| requested == version)
        });
        if !skip {
            published = command.run(package, &available, &stop);
            if published.is_err() {
                break;
            }
        }
        if let Some(id) = member {
            if !indexed && !available.contains(&id) {
                available.push(id.clone());
            }
            selected.push(id);
        }
    }
    if let Some(bytes) = lock_before
        && fs::read(&lockfile).as_ref().ok() != Some(&bytes)
    {
        let restored = fs::write(&lockfile, bytes).map_err(|error| {
            PublishError::Config(format!("could not restore {}: {error}", lockfile.display()))
        });
        published = published.and(restored);
    }
    let published = published.and(stop.finish());
    drop(server);
    let store = Store::new(&layout.state_dir);
    if let Err(error) = published {
        // They would only stay behind as leftovers. A failure here must not hide the first one, and the
        // next run that selects these versions forgets them too.
        if !options.dry_run
            && let Ok(packed) = selection.unpromoted(&store)
        {
            let _ = store.with_lock(|| forget(&store, &packed));
        }
        return Err(error);
    }
    let work_store = (options.dry_run && work_state != layout.state_dir)
        .then(|| Store::new(&work_state));
    publish_generation(
        pending,
        Generation {
            config: &config,
            shared: &shared,
            site_dir: &site_dir,
            store: &store,
            work_store: work_store.as_ref(),
            selected: &named,
            repacked: &staged,
        },
        |native, live| {
            let mut ids: Vec<_> = native
                .iter()
                .filter(|record| {
                    let entry = &record.entry;
                    selected.iter().any(|(name, version)| name == &entry.name && version == &entry.vers)
                        && !live.native().iter().any(|record| {
                            record.entry.name == entry.name && record.entry.vers == entry.vers
                        })
                })
                .map(|record| format!("{}@{}", record.entry.name, record.entry.vers))
                .collect();
            ids.sort();
            ids
        },
    )
}

/// Finds what is wrong with the request before the publish waits for another one or reads the registry. The
/// publish looks at the workspace again when its turn comes.
fn check_request(request: &CargoPublish, registry: &str, environment: &Environment) -> Result<(), PublishError> {
    let config = Config::load(&Paths::from_environment(environment).config_file())?;
    let public_index_url = config.cargo.urls().native_index_url();
    let command = CargoPublishCommand {
        manifest_path: request.manifest_path.as_deref(),
        registry,
        registry_index_url: &public_index_url,
        patch_index_url: &public_index_url,
        token: "",
        cargo_home: &CargoLayout::from_environment(environment).cargo_home,
        environment,
    };
    let workspace = command.workspace()?;
    for name in request.packages.iter().filter_map(|package| crate_name_of(package)) {
        if !workspace.versions.contains_key(name) {
            return Err(PublishError::Usage(format!("the workspace at {} has no crate {name}", workspace.root.display())));
        }
    }
    // A publish of the same workspace changes its Cargo.lock for a while, and this one then waits for it.
    require_committed(&workspace.root, environment, |file| !file.ends_with("Cargo.lock"))
}

/// The versions that a run was asked to publish, against the store as the run found it.
struct Selection<'a> {
    request: &'a CargoPublish,
    workspace: &'a Workspace,
    config: &'a Config,
    pending: &'a Pending,
    live: &'a LiveSnapshot,
}

impl Selection<'_> {
    fn versions(&self) -> Vec<(String, String)> {
        self.request
            .packages
            .iter()
            .filter_map(|package| {
                let (name, version) = self.workspace.versions.get_key_value(crate_name_of(package)?)?;
                let named = package.split_once('@').is_none_or(|(_, requested)| requested == version);
                named.then(|| (name.clone(), version.clone()))
            })
            .collect()
    }

    /// The selected versions that a run stored here but that no run promoted. Nobody can have them, and
    /// the source may have changed since, so they are packed again instead of being taken as published.
    /// A version that a rollback took back is not among them: it keeps the bytes that it was served with.
    fn unpromoted(&self, store: &Store) -> Result<Vec<(String, String)>, PublishError> {
        let (selected, promoted) = (self.versions(), live_versions(self.live));
        let mut unpromoted = Vec::new();
        for record in store.with_lock(|| store.load_native_records()).map_err(rejection_error)? {
            if record.is_listed(&selected)
                && !record.is_listed(&promoted)
                && !snapshot::was_offered(self.pending.snapshot(), self.config, self.live, &record)?
            {
                unpromoted.push(record.id());
            }
        }
        Ok(unpromoted)
    }
}

/// The versions in the local state that are neither live nor selected: a stopped run packed them, or a
/// rollback took them back. A publish that doesn't name them must not bring them into the registry.
fn leftovers(local: &[NativeRecord], selected: &[(String, String)], live: &LiveSnapshot) -> Vec<(String, String)> {
    let promoted = live_versions(live);
    local
        .iter()
        .filter(|record| !record.is_listed(selected) && !record.is_listed(&promoted))
        .map(NativeRecord::id)
        .collect()
}

fn live_versions(live: &LiveSnapshot) -> Vec<(String, String)> {
    live.native().iter().map(NativeRecord::id).collect()
}

fn forget(store: &Store, versions: &[(String, String)]) -> Result<(), Rejection> {
    versions.iter().try_for_each(|(name, version)| store.remove_native_record(name, version))
}

/// A started cargo publication: the transaction against the live generation, and where this
/// run writes. A dry run writes its state and site under `staging`, which is dropped afterwards.
pub(super) struct Begun {
    pub config: Config,
    pub layout: CargoLayout,
    pub staging: Option<Staging>,
    pub work_state: PathBuf,
    pub site_dir: PathBuf,
    pub pending: Pending,
    pub live: LiveSnapshot,
    pub shared: SharedStore,
}

pub(super) fn begin(options: Options, environment: &Environment) -> Result<Begun, PublishError> {
    let paths = Paths::from_environment(environment);
    let config = Config::load(&paths.config_file())?;
    let layout = CargoLayout::from_environment(environment);
    layout.prepare(environment)?;
    let credentials = resolve(environment, &config.cargo.bucket)?;
    let staging = if options.dry_run {
        Some(Staging::create(&layout.cache_dir, "cargo-dry-run")?)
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
            layout.state_dir.clone(),
            layout.site_dir.clone(),
            layout.state_dir.clone(),
            layout.cache_dir.clone(),
        ),
    };
    let pending = Transaction::begin(
        credentials,
        Registry::Cargo,
        &config,
        transaction_state,
        snapshot_cache,
        TransactionOptions {
            coordinator: crate::publish::coordinator::Coordinator::configured(environment, Registry::Cargo)?,
            dry_run: options.dry_run,
            ..TransactionOptions::default()
        },
    )?
    .refuse_a_lost_registry(&layout.state_dir)?
    .against_live_generation();
    let live = snapshot::load(pending.snapshot(), &config)?;
    let shared = pending
        .snapshot()
        .shared_stores()
        .first()
        .cloned()
        .ok_or_else(|| PublishError::Config("cargo has no shared blob store".to_string()))?;
    Ok(Begun { config, layout, staging, work_state, site_dir, pending, live, shared })
}

/// The stores and site a cargo publication renders from: the canonical state, plus the dry-run
/// work store whose records and blobs never reach the canonical state.
pub(super) struct Generation<'a> {
    pub config: &'a Config,
    pub shared: &'a SharedStore,
    pub site_dir: &'a Path,
    pub store: &'a Store,
    pub work_store: Option<&'a Store>,
    /// The native versions that this publication adds. Other local versions stay out unless they are live.
    pub selected: &'a [(String, String)],
    /// Versions that a dry run packed again: the canonical state still holds an earlier archive of them.
    pub repacked: &'a [(String, String)],
}

/// Render the merged local and live records into a generation and promote it through `pending`.
pub(super) fn publish_generation(
    pending: Pending,
    generation: Generation<'_>,
    packages: impl Fn(&[NativeRecord], &LiveSnapshot) -> Vec<String>,
) -> Result<Outcome, PublishError> {
    let Generation { config, shared, site_dir, store, work_store, selected, repacked } = generation;
    let mut blob_stores = vec![store.clone()];
    if let Some(work_store) = work_store {
        blob_stores.push(work_store.clone());
    }
    let mut published = Vec::new();
    let report = pending.publish(|pending| {
        let live = snapshot::load(pending.snapshot(), config)?;
        let known = store
            .with_lock(|| {
                let mut local_native = store.load_native_records()?;
                let mut local_upstream = store.load_upstream_records()?;
                if let Some(work_store) = work_store {
                    local_native.retain(|record| !record.is_listed(repacked));
                    local_native.extend(work_store.load_native_records()?);
                    local_upstream.extend(work_store.load_upstream_records()?);
                }
                let left_out = leftovers(&local_native, selected, &live);
                local_native.retain(|record| !record.is_listed(&left_out));
                let native = merge_native(local_native, live.native().to_vec())
                    .map_err(publish_to_rejection)?;
                let upstream = merge_upstream(local_upstream, live.upstream().to_vec())
                    .map_err(publish_to_rejection)?;
                published = packages(&native, &live);
                SiteBuild {
                    snapshot: pending.snapshot(),
                    shared,
                    site_dir,
                    native: &native,
                    upstream: &upstream,
                    stores: &blob_stores,
                    live: &live,
                    urls: &config.cargo.urls(),
                    auth_required: false,
                }
                .run()
                .map_err(publish_to_rejection)
            })
            .map_err(rejection_error)?;
        // The upload takes everything in the site, and a stopped run left its generation there.
        prune_stale_generations(site_dir)?;
        Ok(Staged {
            site: site_dir.to_path_buf(),
            known,
        })
    })?;
    let mut outcome = report.outcome();
    outcome.packages = published;
    Ok(outcome)
}

pub(super) struct SiteBuild<'a> {
    pub snapshot: &'a crate::publish::snapshot::Snapshot,
    pub shared: &'a crate::publish::snapshot::SharedStore,
    pub site_dir: &'a Path,
    pub native: &'a [NativeRecord],
    pub upstream: &'a [UpstreamRecord],
    pub stores: &'a [Store],
    pub live: &'a LiveSnapshot,
    pub urls: &'a CargoUrls,
    pub auth_required: bool,
}

impl SiteBuild<'_> {
    pub(super) fn run(&self) -> Result<FxHashMap<String, ObjectMeta>, PublishError> {
        let site_dir = self.site_dir;
        let blobs_dir = site_dir.join("blobs");
        let site = Site::new(site_dir.to_path_buf());
        site.recover_staging().map_err(store_error)?;
        site.check_no_symlinks_in_path().map_err(store_error)?;
        site.ensure_layout().map_err(store_error)?;
        fs::create_dir_all(&blobs_dir).map_err(|error| {
            PublishError::Config(format!(
                "could not create {}: {error}",
                blobs_dir.display()
            ))
        })?;
        sync_dir(&blobs_dir).map_err(store_error)?;
        let mut known = FxHashMap::default();
        let mut listed_blobs = FxHashSet::default();
        for checksum in self
            .native
            .iter()
            .map(|record| record.entry.cksum.as_str())
            .chain(self.upstream.iter().map(|record| record.checksum.as_str()))
        {
            let file_name = format!("{checksum}.crate");
            let destination = blobs_dir.join(&file_name);
            listed_blobs.insert(file_name);
            if destination.is_file() {
                let actual = stuff_store::stream_file_hash(&destination, HashAlg::Sha256)
                    .map_err(store_error)?;
                if actual != checksum {
                    return Err(PublishError::Integrity(format!(
                        "served blob {} is corrupt: expected {checksum}, got {actual}",
                        destination.display()
                    )));
                }
                continue;
            }
            match self
                .stores
                .iter()
                .map(|store| store.blob_path(checksum))
                .find(|path| path.is_file())
            {
                Some(source) => {
                    sync_immutable_file(&source, &destination, checksum, HashAlg::Sha256)
                        .map_err(store_error)?;
                }
                None if self.live.has_blob(checksum) => {
                    let key = format!("{}{checksum}.crate", self.shared.prefix);
                    let listed = self.snapshot.metadata().get(&key).ok_or_else(|| {
                        PublishError::Integrity(format!(
                            "live generation references a blob that is not in the listing: {key}"
                        ))
                    })?;
                    known.insert(
                        key,
                        ObjectMeta {
                            size: listed.size,
                            etag: listed.etag.clone(),
                            content_type: None,
                        },
                    );
                }
                None => {
                    return Err(PublishError::Integrity(format!(
                        "missing blob {checksum}: it is neither in the local state nor in the live generation"
                    )));
                }
            }
        }
        remove_unlisted(&blobs_dir, &listed_blobs)?;
        let rendered = render(
            self.native,
            self.upstream,
            self.urls,
            self.auth_required,
        )
        .map_err(rejection_error)?;
        site.publish(
            &rendered.generation_id,
            &|staging| {
                for ((view, relative), data) in &rendered.files {
                    let target = if view.is_empty() {
                        staging.join(relative)
                    } else {
                        staging.join(view).join(relative)
                    };
                    write_file_durable(&target, data)?;
                }
                Ok(())
            },
            &|generation| {
                for ((view, relative), expected) in &rendered.manifest {
                    let path = if view.is_empty() {
                        generation.join(relative)
                    } else {
                        generation.join(view).join(relative)
                    };
                    match fs::read(&path) {
                        Ok(data) if &sha256_hex(&data) == expected => {}
                        _ => return Ok(false),
                    }
                }
                Ok(true)
            },
        )
        .map_err(store_error)?;
        Ok(known)
    }
}

/// Drops the archives that an earlier run put into the site and that this generation doesn't list. The
/// local state keeps its own copy of them.
fn remove_unlisted(blobs_dir: &Path, listed: &FxHashSet<String>) -> Result<(), PublishError> {
    let failed = |path: &Path, error: std::io::Error| {
        PublishError::Config(format!("could not clear {}: {error}", path.display()))
    };
    for entry in fs::read_dir(blobs_dir).map_err(|error| failed(blobs_dir, error))? {
        let entry = entry.map_err(|error| failed(blobs_dir, error))?;
        let name = entry.file_name();
        if name.to_str().is_some_and(|name| name.ends_with(".crate") && !listed.contains(name)) {
            fs::remove_file(entry.path()).map_err(|error| failed(&entry.path(), error))?;
        }
    }
    Ok(())
}

struct Workspace {
    root: PathBuf,
    versions: FxHashMap<String, String>,
}

struct CargoPublishCommand<'a> {
    manifest_path: Option<&'a str>,
    registry: &'a str,
    registry_index_url: &'a str,
    patch_index_url: &'a str,
    token: &'a str,
    cargo_home: &'a Path,
    environment: &'a Environment,
}

impl CargoPublishCommand<'_> {
    fn registry_environment(&self, command: &mut Command) {
        command
            .env(registry_variable(self.registry, "INDEX"), self.registry_index_url)
            .env(registry_variable(self.registry, "TOKEN"), self.token)
            .env(registry_variable(PATCH_REGISTRY, "INDEX"), self.patch_index_url)
            .env("CARGO_HOME", self.cargo_home)
            .env("CARGO_TERM_COLOR", "never");
    }

    fn workspace(&self) -> Result<Workspace, PublishError> {
        let mut command = Command::new("cargo");
        command
            .env_clear()
            .envs(self.environment.variables())
            .args(["metadata", "--no-deps", "--format-version", "1"]);
        self.registry_environment(&mut command);
        if let Some(manifest_path) = self.manifest_path {
            command.arg("--manifest-path").arg(manifest_path);
        }
        let output = command
            .stdin(Stdio::null())
            .output()
            .map_err(|error| PublishError::Usage(format!("could not run cargo metadata: {error}")))?;
        if !output.status.success() {
            return Err(tool_failure("cargo metadata failed".to_string(), &String::from_utf8_lossy(&output.stderr)));
        }
        let text = String::from_utf8_lossy(&output.stdout);
        let malformed = || PublishError::Integrity("cargo metadata output is malformed".to_string());
        let value: deser_value::Value = deser_json::from_str(&text).map_err(|_| malformed())?;
        let packages = value
            .as_map()
            .and_then(|map| map.get("packages"))
            .and_then(|packages| packages.as_seq())
            .ok_or_else(malformed)?;
        let root = value
            .as_map()
            .and_then(|map| map.get("workspace_root"))
            .and_then(|root| root.as_str())
            .map(PathBuf::from)
            .ok_or_else(malformed)?;
        let mut versions = FxHashMap::default();
        for package in packages {
            let package = package.as_map().ok_or_else(malformed)?;
            let field = |name: &str| {
                package
                    .get(name)
                    .and_then(|value| value.as_str())
                    .map(str::to_string)
                    .ok_or_else(malformed)
            };
            versions.insert(field("name")?, field("version")?);
        }
        Ok(Workspace { root, versions })
    }

    fn run(&self, package: &str, available: &[(String, String)], stop: &Stop) -> Result<(), PublishError> {
        let registry = self.registry;
        let mut command = Command::new("cargo");
        command
            .env_clear()
            .envs(self.environment.variables())
            .args(["publish", "--allow-dirty"])
            .arg("--registry")
            .arg(registry)
            .arg("-p")
            .arg(package);
        for (index, (name, version)) in available.iter().enumerate() {
            let key = format!("patch.crates-io.stuff-publish-{index}");
            command.args([
                "--config",
                &format!("{key}.package=\"{name}\""),
                "--config",
                &format!("{key}.registry=\"{PATCH_REGISTRY}\""),
                "--config",
                &format!("{key}.version=\"={version}\""),
            ]);
        }
        if let Some(manifest_path) = self.manifest_path {
            command.arg("--manifest-path").arg(manifest_path);
        }
        self.registry_environment(&mut command);
        command
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let output = stop.output(&mut command)?;
        if output.status.success() {
            return Ok(());
        }
        let text = format!(
            "{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
        if already_published(&text, registry) {
            return Ok(());
        }
        Err(tool_failure(format!("cargo publish {package} failed"), &text))
    }
}

/// `cargo publish` refuses uncommitted files, but the loopback index makes it rewrite a committed
/// `Cargo.lock` before it looks, so the check happens here and Cargo runs with `--allow-dirty`.
/// A changed file for which `counts` says no is not held against the workspace.
fn require_committed(root: &Path, environment: &Environment, counts: impl Fn(&str) -> bool) -> Result<(), PublishError> {
    let output = Command::new("git")
        .env_clear()
        .envs(environment.variables())
        .env("LC_ALL", "C")
        .arg("-C")
        .arg(root)
        .args(["status", "--porcelain", "--", "."])
        .stdin(Stdio::null())
        .output()
        .map_err(|error| PublishError::Usage(format!("could not run git status: {error}")))?;
    let errors = String::from_utf8_lossy(&output.stderr);
    if !output.status.success() {
        if errors.contains("not a git repository") {
            return Ok(());
        }
        return Err(tool_failure("git status failed".to_string(), &errors));
    }
    let changed = String::from_utf8_lossy(&output.stdout);
    if !changed.lines().any(counts) {
        return Ok(());
    }
    Err(tool_failure("commit these files before publishing".to_string(), &changed))
}

fn tool_failure(summary: String, output: &str) -> PublishError {
    PublishError::Tool { summary, output: output.trim_matches(['\r', '\n']).trim_end().to_string() }
}

fn registry_variable(registry: &str, key: &str) -> String {
    let suffix = registry.to_ascii_uppercase().replace('-', "_");
    format!("CARGO_REGISTRIES_{suffix}_{key}")
}

fn crate_name_of(package_spec: &str) -> Option<&str> {
    let name = package_spec
        .split_once('@')
        .map_or(package_spec, |(name, _)| name);
    super::names::validate_crate_name(name).ok()?;
    Some(name)
}

fn already_published(text: &str, registry: &str) -> bool {
    let Some((_, rest)) = text.split_once("already exists on") else {
        return false;
    };
    rest.contains(registry) && rest.contains(" index")
}

fn validate_registry_name(registry: &str) -> Result<(), PublishError> {
    let valid = !registry.is_empty()
        && registry
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_');
    if valid {
        Ok(())
    } else {
        Err(PublishError::Usage(format!(
            "--registry must be a Cargo registry name, got {registry:?}"
        )))
    }
}

fn generate_token() -> String {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    let seed = format!("{}.{nanos}.cargo-publish", std::process::id());
    crate::publish::lower_hex(Sha256::digest(seed.as_bytes()))
}

pub(super) fn publish_to_rejection(error: PublishError) -> Rejection {
    match error {
        PublishError::Usage(detail) | PublishError::Config(detail) => {
            Rejection::new(RejectionKind::Input, detail)
        }
        error @ (PublishError::Tool { .. } | PublishError::Interrupted(_)) => {
            Rejection::new(RejectionKind::Input, error.to_string())
        }
        PublishError::Conflict(detail) => Rejection::new(RejectionKind::Conflict, detail),
        PublishError::Integrity(detail) => Rejection::new(RejectionKind::Integrity, detail),
        PublishError::Transport(detail) => Rejection::new(RejectionKind::Network, detail),
        PublishError::Unavailable { .. } => {
            Rejection::new(RejectionKind::Operation, error.to_string())
        }
    }
}

pub(super) fn rejection_error(rejection: Rejection) -> PublishError {
    let detail = message_of(&rejection);
    match rejection.kind {
        RejectionKind::Input | RejectionKind::Limit => PublishError::Usage(detail),
        RejectionKind::Integrity => PublishError::Integrity(detail),
        RejectionKind::Conflict => PublishError::Conflict(detail),
        RejectionKind::Network => PublishError::Transport(detail),
        RejectionKind::Operation => PublishError::Integrity(detail),
    }
}

fn message_of(rejection: &Rejection) -> String {
    let prefix = format!("{}: ", rejection.kind.prefix());
    rejection
        .detail
        .strip_prefix(&prefix)
        .unwrap_or(&rejection.detail)
        .to_string()
}

pub(super) fn store_error(error: stuff_store::Error) -> PublishError {
    use stuff_store::Error;
    match error {
        Error::Input(message) => PublishError::Usage(message),
        Error::Integrity(message) => PublishError::Integrity(message),
        Error::Conflict(message) => PublishError::Conflict(message),
        Error::Limit(message) => PublishError::Usage(message),
        Error::Network(message) => PublishError::Transport(message),
        Error::Operation(message) => PublishError::Integrity(message),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_existing_index_version_is_treated_as_a_skip() {
        let output = "error: crate `fixture` version `0.1.0` already exists on registry `stuff-e2e` index\n";
        assert!(already_published(output, "stuff-e2e"));
        assert!(!already_published(output, "other"));
        assert!(!already_published("error: failed to select a version", "stuff-e2e"));
    }

    #[test]
    fn registry_names_are_cargo_names() {
        for good in ["stuff", "stuff-e2e", "MYCRATES", "a_b"] {
            assert!(validate_registry_name(good).is_ok(), "{good}");
        }
        for bad in ["", "a b", "a/b", "a.b"] {
            let error = validate_registry_name(bad).unwrap_err();
            assert_eq!(error.exit_code(), 2, "{bad}");
        }
    }
}
