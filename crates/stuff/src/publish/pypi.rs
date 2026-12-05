#![forbid(unsafe_code)]

use std::path::{Path, PathBuf};

use deser_value::Value;
use mypypi::build::{acquire_or_build, BuildOptions};
use mypypi::catalog::{parse_catalog, Catalog};
use mypypi::cli::create_plan;
use mypypi::models::{PackageVersion, Target, WheelIdentity};
use mypypi::planner::PlanOutcome;
use stuff_catalog::platform::Host;
use stuff_store::{HashAlg, stream_file_hash};

use crate::publish::config::Config;
use crate::publish::paths::Paths;
use crate::publish::r2::client::{Credentials, R2Client};
use crate::publish::r2::credentials;
use crate::publish::r2::parallel::{map_bounded, REQUEST_CONCURRENCY};
use crate::publish::r2::promote;
use crate::publish::r2::pull::{self, PART_SIZE};
use crate::publish::r2::xml::ListedObject;
use crate::publish::staging::Staging;
use crate::publish::transaction::{Staged, Transaction, TransactionOptions};
use crate::publish::{Environment, Options, Outcome, PublishError, PypiPublish, PypiSpec, Registry};

const PYTHON_SPECIFIER: &str = ">=3.15,<3.16";
const LINUX_REPAIR_POLICY: &str = "manylinux_2_28";
const PYPI_SIMPLE_INDEX: &str = "https://pypi.org/simple";
fn supported_platforms() -> Vec<&'static str> {
    Host::FLOOR.into_iter().map(mypypi::platforms::floor_platform).collect()
}

pub fn run(
    publish: &PypiPublish,
    options: &Options,
    environment: &Environment,
) -> Result<Outcome, PublishError> {
    let paths = Paths::from_environment(environment);
    let config = Config::load(&paths.config_file())?;
    let settings = project_settings(&config.pypi.public_base_url)?;
    let credentials = credentials::resolve(environment, &config.pypi.bucket)?;
    publish_internal(
        credentials,
        &config,
        &settings,
        publish,
        &paths.publish_state_dir(Registry::Pypi),
        &paths.cache_dir("pypi"),
        TransactionOptions {
            coordinator: crate::publish::coordinator::Coordinator::configured(environment, Registry::Pypi)?,
            dry_run: options.dry_run,
            ..TransactionOptions::default()
        },
    )
}

pub fn project_settings(
    public_base_url: &str,
) -> Result<mypypi::config::ProjectSettings, PublishError> {
    let platform = local_platform()?;
    let settings = mirror_settings(public_base_url)?;
    if !settings.platforms.iter().any(|name| name == &platform) {
        return Err(PublishError::Config(format!(
            "pypi publish requires a supported host platform for wheel validation: {platform}"
        )));
    }
    Ok(settings)
}

fn mirror_settings(
    public_base_url: &str,
) -> Result<mypypi::config::ProjectSettings, PublishError> {
    let platforms = supported_platforms()
        .iter()
        .map(|name| format!("\"{name}\""))
        .collect::<Vec<_>>()
        .join(", ");
    let source = format!(
        "[project]\nrequires-python = \"{PYTHON_SPECIFIER}\"\n\n[tool.mypypi]\npublic_base_url = \"{}\"\n\n[tool.mypypi.targets]\nplatforms = [{platforms}]\nlinux_repair_policy = \"{LINUX_REPAIR_POLICY}\"\n",
        toml_string(public_base_url)
    );
    mypypi::config::parse_project_settings(&source).map_err(map_mypypi)
}

fn local_platform() -> Result<String, PublishError> {
    mypypi::validate::local_platform().ok_or_else(|| {
        PublishError::Config(
            "pypi publish requires a supported host platform for wheel validation".to_string(),
        )
    })
}

pub fn package_catalog(
    specs: &[PypiSpec],
) -> Result<mypypi::catalog::Catalog, PublishError> {
    let mut source = String::new();
    for spec in specs {
        source.push_str("[[packages]]\n");
        source.push_str(&format!("name = \"{}\"\n", toml_string(&spec.name)));
        source.push_str(&format!("version = \"{}\"\n", toml_string(&spec.version)));
    }
    mypypi::catalog::parse_catalog(&source).map_err(map_mypypi)
}

fn publish_internal(
    credentials: Credentials,
    config: &Config,
    settings: &mypypi::config::ProjectSettings,
    publish: &PypiPublish,
    state_dir: &Path,
    cache_dir: &Path,
    options: TransactionOptions,
) -> Result<Outcome, PublishError> {
    let targets = settings.targets();
    let built = admit_built_wheels(
        &publish.specs,
        &publish.built_wheels,
        &targets,
        &settings.linux_repair_policy,
    )?;
    refuse_cache_conflicts(&built, state_dir)?;
    let catalog = resolved_catalog(&publish.specs, settings, cache_dir)?;
    let _platform = local_platform()?;
    let platforms: Vec<String> = targets.iter().map(|target| target.platform.clone()).collect();
    let staging = Staging::create(cache_dir, "pypi-site")?;
    let site = staging.path().join("site");
    let selection = staging.path().join("selection");
    let transaction_state = if options.dry_run {
        staging.join("transaction")
    } else {
        state_dir.to_path_buf()
    };
    let snapshot_cache = if options.dry_run {
        staging.join("cache")
    } else {
        cache_dir.to_path_buf()
    };
    let pending = Transaction::begin(
        credentials,
        Registry::Pypi,
        config,
        transaction_state,
        snapshot_cache,
        options,
    )?
    .against_live_generation();
    let mut acquired = false;
    let report = pending.publish(|pending| {
        remove_dir_if_present(&site)?;
        std::fs::create_dir_all(&site).map_err(|error| {
            PublishError::Config(format!("could not create {}: {error}", site.display()))
        })?;
        pull_live(pending.client(), &config.pypi.bucket, &site, state_dir)?;
        if !acquired {
            select_built_wheels(&built, &selection)?;
            select_cached_wheels(&catalog, state_dir, &selection)?;
            acquire_wheels(&catalog, settings, &targets, &site, state_dir, &selection, publish.allow_sdist)?;
            select_cached_wheels(&catalog, state_dir, &selection)?;
            acquired = true;
        }
        mypypi::publish::publish(&mypypi::publish::PublishOptions {
            settings,
            output: &site,
            state_dir: &selection,
            catalog: &catalog,
            platforms: &platforms,
        })
        .map_err(map_mypypi)?;
        Ok(Staged::new(site.clone()))
    })?;
    let mut outcome = report.outcome();
    outcome.packages = publish
        .specs
        .iter()
        .map(|spec| format!("{}=={}", spec.name, spec.version))
        .collect();
    Ok(outcome)
}

fn resolved_catalog(
    specs: &[PypiSpec],
    settings: &mypypi::config::ProjectSettings,
    cache_dir: &Path,
) -> Result<Catalog, PublishError> {
    let staging = Staging::create(cache_dir, "pypi-catalog")?;
    let path = staging.path().join("packages.toml");
    std::fs::write(&path, root_catalog_source(specs)).map_err(|error| {
        PublishError::Config(format!("could not write {}: {error}", path.display()))
    })?;
    for group in resolution_groups(specs, &settings.targets()) {
        mypypi::add::add_packages(
            &path,
            &group.requirements,
            &group.targets,
            &mypypi::platforms::python_binary(),
        )
        .map_err(map_mypypi)?;
    }
    let text = std::fs::read_to_string(&path).map_err(|error| {
        PublishError::Config(format!("could not read {}: {error}", path.display()))
    })?;
    let mut catalog = parse_catalog(&text).map_err(map_mypypi)?;
    with_platform_restrictions(&mut catalog);
    with_undeclared_imports(&mut catalog);
    with_skipped_imports(&mut catalog);
    Ok(catalog)
}

/// Packages whose upstream wheels exist only for some supported targets, with the targets they
/// are published for and the reason. Listed packages are resolved, acquired and published for
/// those targets alone, so the publish no longer fails for the targets upstream never supports.
/// The restriction applies to every version: a package belongs here because of what it is, not
/// because of one release. A package that requires a listed one needs its own row, since
/// resolving it for a target the dependency lacks fails the same way.
const PLATFORM_RESTRICTIONS: &[(&str, &[&str], &str)] = &[
    (
        "mlx",
        &["macos-arm64"],
        "MLX is Apple's Metal array framework; upstream ships macOS arm64 wheels and glibc-only Linux wheels, never musl",
    ),
    (
        "mlx-metal",
        &["macos-arm64"],
        "the Metal kernels for MLX exist only as macOS arm64 wheels",
    ),
    (
        "mlx-audio",
        &["macos-arm64"],
        "requires mlx, which upstream does not ship for musl Linux",
    ),
];

fn platform_restriction(package: &str) -> Option<&'static [&'static str]> {
    PLATFORM_RESTRICTIONS
        .iter()
        .find(|(name, _, _)| *name == package)
        .map(|(_, platforms, _)| *platforms)
}

/// The catalog before resolution: one entry per requested package. Dependencies are added by
/// `add_packages`, which also lists every requested pin for all of its targets, so restrictions
/// are applied to the finished catalog by `with_platform_restrictions`.
fn root_catalog_source(specs: &[PypiSpec]) -> String {
    let mut source = String::new();
    for spec in specs {
        source.push_str("[[packages]]\n");
        source.push_str(&format!("name = \"{}\"\n", toml_string(&spec.name)));
        source.push_str(&format!("version = \"{}\"\n", toml_string(&spec.version)));
    }
    source
}

fn with_platform_restrictions(catalog: &mut Catalog) {
    for entry in &mut catalog.entries {
        if let Some(platforms) = platform_restriction(&entry.package.name) {
            entry.platforms = Some(platforms.iter().map(|platform| (*platform).to_string()).collect());
        }
    }
}

/// Requested pins that resolve together, on the targets they are published for.
struct ResolutionGroup {
    requirements: Vec<String>,
    targets: Vec<Target>,
}

/// Splits the requested pins by the targets they are published for, so that a restricted package
/// is never resolved on a target it has no wheel for. Groups keep the request order.
fn resolution_groups(specs: &[PypiSpec], targets: &[Target]) -> Vec<ResolutionGroup> {
    let mut groups: Vec<(Option<&'static [&'static str]>, ResolutionGroup)> = Vec::new();
    for spec in specs {
        let restriction = platform_restriction(&spec.name);
        let position = groups.iter().position(|(existing, _)| *existing == restriction);
        let index = position.unwrap_or_else(|| {
            let targets = targets
                .iter()
                .filter(|target| {
                    restriction.is_none_or(|platforms| platforms.contains(&target.platform.as_str()))
                })
                .cloned()
                .collect();
            groups.push((restriction, ResolutionGroup { requirements: Vec::new(), targets }));
            groups.len() - 1
        });
        groups[index].1.requirements.push(format!("{}=={}", spec.name, spec.version));
    }
    groups.into_iter().map(|(_, group)| group).collect()
}

/// Upstream wheels that import a distribution their metadata does not declare, with the reason.
/// Validation installs the named distribution beside the wheel so its import check can pass.
const UNDECLARED_IMPORT_DEPENDENCIES: &[(&str, &str, &str)] = &[(
    "soupsieve",
    "beautifulsoup4",
    "soupsieve 4 imports bs4 at import time without declaring beautifulsoup4",
)];

fn with_undeclared_imports(catalog: &mut Catalog) {
    for entry in &mut catalog.entries {
        for (package, dependency, reason) in UNDECLARED_IMPORT_DEPENDENCIES {
            if entry.package.name == *package {
                entry.validation.validate_incorrect_missing_deps.push(((*dependency).to_string(), (*reason).to_string()));
            }
        }
    }
}

/// Wheels whose import needs a system library the validation host does not have, with the
/// module to leave out of the import check and the reason. The wheel itself is complete: the
/// library is a runtime requirement of whoever installs it.
const SKIPPED_IMPORTS: &[(&str, &str, &str)] = &[(
    "sounddevice",
    "sounddevice",
    "the pure-Python wheel binds the system PortAudio library, which no validation host provides; mlx-audio requires it",
)];

fn with_skipped_imports(catalog: &mut Catalog) {
    for entry in &mut catalog.entries {
        for (package, module, reason) in SKIPPED_IMPORTS {
            if entry.package.name == *package {
                entry.validation.validate_skip_imports.push(((*module).to_string(), (*reason).to_string()));
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct BuiltWheel {
    path: PathBuf,
    identity: WheelIdentity,
    sha256: String,
}

fn admit_built_wheels(
    specs: &[PypiSpec],
    paths: &[PathBuf],
    targets: &[Target],
    linux_repair_policy: &str,
) -> Result<Vec<BuiltWheel>, PublishError> {
    let requested: Vec<PackageVersion> = specs
        .iter()
        .filter_map(|spec| PackageVersion::parse(&spec.name, &spec.version).ok())
        .collect();
    let mut admitted: Vec<BuiltWheel> = Vec::new();
    for given in paths {
        let unreadable = || {
            PublishError::Usage(format!("--built-wheel {} is not a readable file", given.display()))
        };
        let name = given
            .file_name()
            .and_then(|name| name.to_str())
            .ok_or_else(unreadable)?;
        let path = std::fs::canonicalize(given)
            .ok()
            .filter(|path| path.is_file())
            .ok_or_else(unreadable)?;
        let identity = WheelIdentity::parse(name).map_err(|error| {
            PublishError::Usage(format!("--built-wheel {name} is not a wheel filename: {}", error.detail))
        })?;
        if !requested.contains(&identity.package) {
            let listed = specs
                .iter()
                .map(|spec| format!("{}=={}", spec.name, spec.version))
                .collect::<Vec<_>>()
                .join(", ");
            return Err(PublishError::Usage(format!(
                "--built-wheel {name} is for {}, which is not a requested SPEC ({listed}); a built wheel names a root package, not a dependency",
                identity.package
            )));
        }
        if built_wheel_platforms(&identity, targets, linux_repair_policy)?.is_empty() {
            let considered = targets
                .iter()
                .map(|target| target.platform.as_str())
                .collect::<Vec<_>>()
                .join(", ");
            return Err(PublishError::Usage(format!(
                "--built-wheel {name} installs on none of the targets {} is published for ({considered})",
                identity.package.name
            )));
        }
        let sha256 = stream_file_hash(&path, HashAlg::Sha256).map_err(|error| {
            PublishError::Config(format!("could not read {}: {error}", path.display()))
        })?;
        if let Some(previous) = admitted
            .iter()
            .find(|other| other.identity.filename == identity.filename)
        {
            if previous.sha256 == sha256 {
                continue;
            }
            return Err(PublishError::Conflict(format!(
                "--built-wheel {name} is given twice with different bytes"
            )));
        }
        admitted.push(BuiltWheel { path, identity, sha256 });
    }
    Ok(admitted)
}

fn built_wheel_platforms<'a>(
    identity: &WheelIdentity,
    targets: &'a [Target],
    linux_repair_policy: &str,
) -> Result<Vec<&'a str>, PublishError> {
    let restriction = platform_restriction(&identity.package.name);
    let mut platforms = Vec::new();
    for target in targets {
        if restriction.is_some_and(|allowed| !allowed.contains(&target.platform.as_str())) {
            continue;
        }
        let preference =
            mypypi::platforms::tag_preference(target, linux_repair_policy).map_err(map_mypypi)?;
        if mypypi::platforms::wheel_rank(&identity.filename, &preference).is_some() {
            platforms.push(target.platform.as_str());
        }
    }
    Ok(platforms)
}

fn refuse_cache_conflicts(built: &[BuiltWheel], state_dir: &Path) -> Result<(), PublishError> {
    for wheel in built {
        let cached = state_dir.join("wheels").join(&wheel.identity.filename);
        if !cached.is_file() {
            continue;
        }
        let actual = stream_file_hash(&cached, HashAlg::Sha256).map_err(|error| {
            PublishError::Config(format!("could not read {}: {error}", cached.display()))
        })?;
        if actual != wheel.sha256 {
            return Err(PublishError::Conflict(format!(
                "{} is already cached at {} with different bytes than --built-wheel {}; a wheel filename names one set of bytes",
                wheel.identity.filename,
                cached.display(),
                wheel.path.display()
            )));
        }
    }
    Ok(())
}

fn select_built_wheels(built: &[BuiltWheel], selection: &Path) -> Result<(), PublishError> {
    let selected = selection.join("wheels");
    std::fs::create_dir_all(&selected).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", selected.display()))
    })?;
    for wheel in built {
        link_or_copy(&wheel.path, &selected.join(&wheel.identity.filename))?;
    }
    Ok(())
}

/// Links the cached wheels of the packages this invocation's catalog names
/// into `selection/wheels`. The permanent cache keeps wheels from earlier
/// invocations, which mypypi would otherwise reject as absent from the
/// catalog.
fn select_cached_wheels(
    catalog: &Catalog,
    state_dir: &Path,
    selection: &Path,
) -> Result<(), PublishError> {
    let selected = selection.join("wheels");
    std::fs::create_dir_all(&selected).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", selected.display()))
    })?;
    let cache = state_dir.join("wheels");
    let entries = match std::fs::read_dir(&cache) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(error) => {
            return Err(PublishError::Config(format!(
                "could not read {}: {error}",
                cache.display()
            )));
        }
    };
    let packages = catalog.by_package();
    for entry in entries {
        let entry = entry.map_err(|error| {
            PublishError::Config(format!("could not read {}: {error}", cache.display()))
        })?;
        let name = entry.file_name();
        let Some(name) = name.to_str().filter(|name| name.ends_with(".whl")) else {
            continue;
        };
        let identity = WheelIdentity::parse(name).map_err(|error| {
            PublishError::Integrity(format!(
                "invalid cached wheel {}: {}",
                entry.path().display(),
                error.detail
            ))
        })?;
        let target = selected.join(name);
        if packages.contains_key(&identity.package) && target.symlink_metadata().is_err() {
            link_or_copy(&entry.path(), &target)?;
        }
    }
    Ok(())
}

fn acquire_wheels(
    catalog: &Catalog,
    settings: &mypypi::config::ProjectSettings,
    targets: &[Target],
    site: &Path,
    state_dir: &Path,
    selection: &Path,
    allow_sdist: bool,
) -> Result<(), PublishError> {
    let wheels = state_dir.join("wheels");
    std::fs::create_dir_all(&wheels).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", wheels.display()))
    })?;
    let data = create_plan(catalog, settings, targets, site, selection).map_err(map_mypypi)?;
    let entries = catalog.by_package();
    let prebuild_cwd = std::env::current_dir().map_err(|error| {
        PublishError::Config(format!("could not determine the working directory: {error}"))
    })?;
    for outcome in &data.outcomes {
        let (package, target) = match outcome {
            PlanOutcome::DownloadWheel { package, target, .. } => (package, target),
            PlanOutcome::BuildSdist { package, target, .. } => {
                if !allow_sdist {
                    return Err(PublishError::Usage(format!(
                        "{package} has no prebuilt wheel for {}; pass --built-wheel PATH with a wheel built for it, or --allow-sdist to permit building from source",
                        target.platform
                    )));
                }
                (package, target)
            }
            _ => continue,
        };
        let entry = entries.get(package).ok_or_else(|| {
            PublishError::Integrity(format!("catalog has no entry for {package}"))
        })?;
        let release = data.releases.get(package).ok_or_else(|| {
            PublishError::Integrity(format!("plan has no upstream release for {package}"))
        })?;
        let ignore: Vec<String> = entry
            .build
            .likely_binary_ignore
            .iter()
            .map(|(package, _)| package.clone())
            .collect();
        let prebuild: Vec<(String, String)> = entry.build.custom_prebuild.clone();
        acquire_or_build(
            release,
            target,
            &wheels,
            &BuildOptions {
                index_url: PYPI_SIMPLE_INDEX,
                likely_binary_ignore: &ignore,
                custom_prebuild: &prebuild,
                linux_repair_policy: &settings.linux_repair_policy,
                build_constraints: None,
                require_build_hashes: true,
                env: None,
                prebuild_cwd: Some(&prebuild_cwd),
            },
            entry.yanked_reason.as_deref(),
        )
        .map_err(map_mypypi)?;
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

fn link_or_copy(source: &Path, target: &Path) -> Result<(), PublishError> {
    if let Some(parent) = target.parent() {
        std::fs::create_dir_all(parent).map_err(|error| {
            PublishError::Config(format!("could not create {}: {error}", parent.display()))
        })?;
    }
    match std::fs::hard_link(source, target) {
        Ok(()) => Ok(()),
        Err(_) => std::fs::copy(source, target).map(|_| ()).map_err(|error| {
            PublishError::Config(format!(
                "could not copy {} to {}: {error}",
                source.display(),
                target.display()
            ))
        }),
    }
}

pub(crate) fn pull_live(
    client: &R2Client,
    bucket: &str,
    site: &Path,
    state_dir: &Path,
) -> Result<(), PublishError> {
    let Some(marker) = promote::read_marker(client, bucket)? else {
        return Ok(());
    };
    let generation = marker.generation;
    let objects = pull::list_all(client, bucket)?;
    let prefix = format!("generations/{generation}/");
    let generation_objects: Vec<&ListedObject> = objects
        .iter()
        .filter(|object| object.key.starts_with(&prefix))
        .collect();
    map_bounded(&generation_objects, REQUEST_CONCURRENCY, |object| {
        pull::download(client, bucket, site, object, PART_SIZE)
    })?;
    let generation_dir = site.join("generations").join(&generation);
    if !generation_dir.is_dir() {
        return Err(PublishError::Integrity(format!(
            "live generation {generation} has no objects in {bucket}"
        )));
    }
    let current = site.join("current");
    std::os::unix::fs::symlink(format!("generations/{generation}"), &current).map_err(
        |error| {
            PublishError::Config(format!("could not link {}: {error}", current.display()))
        },
    )?;
    let wheels = site.join("wheels");
    std::fs::create_dir_all(&wheels).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", wheels.display()))
    })?;
    let alias = generation_dir.join("wheels");
    if alias.symlink_metadata().is_err() {
        std::os::unix::fs::symlink("../../wheels", &alias).map_err(|error| {
            PublishError::Config(format!("could not link {}: {error}", alias.display()))
        })?;
    }
    let published = published_filenames(&generation_dir)?;
    map_bounded(&published, REQUEST_CONCURRENCY, |(filename, sha256)| {
        let local = state_dir.join("wheels").join(filename);
        let matches = local.is_file()
            && stream_file_hash(&local, HashAlg::Sha256)
                .map(|actual| &actual == sha256)
                .unwrap_or(false);
        if matches {
            link_or_copy(&local, &wheels.join(filename))?;
        } else {
            let key = format!("wheels/{filename}");
            let object = objects.iter().find(|object| object.key == key).ok_or_else(|| {
                PublishError::Integrity(format!(
                    "live generation {generation} references missing {key}"
                ))
            })?;
            pull::download(client, bucket, site, object, PART_SIZE)?;
        }
        let metadata_key = format!("wheels/{filename}.metadata");
        let object = objects
            .iter()
            .find(|object| object.key == metadata_key)
            .ok_or_else(|| {
                PublishError::Integrity(format!(
                    "live generation {generation} references missing {metadata_key}"
                ))
            })?;
        pull::download(client, bucket, site, object, PART_SIZE)
    })?;
    Ok(())
}

fn published_filenames(generation: &Path) -> Result<Vec<(String, String)>, PublishError> {
    let path = generation.join("manifest.json");
    let text = std::fs::read_to_string(&path).map_err(|error| {
        PublishError::Integrity(format!("could not read {}: {error}", path.display()))
    })?;
    let value: Value = deser_json::from_str(&text).map_err(|error| {
        PublishError::Integrity(format!("{} is not valid JSON: {error}", path.display()))
    })?;
    let artifacts = value
        .as_map()
        .and_then(|map| map.get("artifacts"))
        .and_then(|artifacts| artifacts.as_seq())
        .ok_or_else(|| {
            PublishError::Integrity(format!(
                "{} is not a mypypi publication manifest",
                path.display()
            ))
        })?;
    let mut filenames = Vec::with_capacity(artifacts.len());
    for artifact in artifacts.iter() {
        let map = artifact.as_map().ok_or_else(|| {
            PublishError::Integrity(format!(
                "{} has an artifact that is not an object",
                path.display()
            ))
        })?;
        let filename = map
            .get("filename")
            .and_then(|filename| filename.as_str())
            .ok_or_else(|| {
                PublishError::Integrity(format!(
                    "{} has an artifact without a filename",
                    path.display()
                ))
            })?;
        let sha256 = map
            .get("sha256")
            .and_then(|sha256| sha256.as_str())
            .ok_or_else(|| {
                PublishError::Integrity(format!(
                    "{} has an artifact without a sha256",
                    path.display()
                ))
            })?;
        filenames.push((filename.to_string(), sha256.to_string()));
    }
    Ok(filenames)
}

pub(crate) fn map_mypypi(error: mypypi::error::Error) -> PublishError {
    match error.kind {
        mypypi::error::Kind::Conflict => PublishError::Conflict(error.to_string()),
        mypypi::error::Kind::Integrity => PublishError::Integrity(error.to_string()),
        mypypi::error::Kind::Network => PublishError::Transport(error.to_string()),
        mypypi::error::Kind::Io => PublishError::Config(error.to_string()),
        mypypi::error::Kind::InvalidInput
        | mypypi::error::Kind::Configuration
        | mypypi::error::Kind::MissingArtifact
        | mypypi::error::Kind::Incompatible
        | mypypi::error::Kind::Dependency
        | mypypi::error::Kind::Build
        | mypypi::error::Kind::Validation
        | mypypi::error::Kind::Limit => PublishError::Usage(error.to_string()),
    }
}

fn toml_string(value: &str) -> String {
    value.replace('\\', "\\\\").replace('"', "\\\"")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[cfg_attr(all(target_os = "linux", target_env = "gnu"), ignore = "glibc Linux is not a supported pypi publish host")]
    fn project_settings_configure_all_platforms() {
        let Some(platform) = mypypi::validate::local_platform() else {
            return;
        };
        let settings = project_settings("https://pypi.example.test").unwrap();
        assert_eq!(
            settings.platforms,
            vec![
                "linux-musl-x86_64",
                "linux-musl-aarch64",
                "macos-arm64"
            ]
        );
        assert!(settings.platforms.iter().any(|name| name == &platform));
        assert_eq!(settings.python_version.to_string(), "3.15");
        assert_eq!(settings.public_base_url, "https://pypi.example.test");
        assert_eq!(settings.linux_repair_policy, LINUX_REPAIR_POLICY);
    }

    #[test]
    fn validation_installs_a_dependency_soupsieve_imports_without_declaring() {
        let specs = [("soupsieve", "4.1.4"), ("beautifulsoup4", "4.15.0")]
            .map(|(name, version)| PypiSpec { name: name.to_string(), version: version.to_string() });
        let mut catalog = package_catalog(&specs).unwrap();
        with_undeclared_imports(&mut catalog);
        let missing = |name: &str| {
            let entry = catalog.entries.iter().find(|entry| entry.package.name == name).unwrap();
            entry.validation.validate_incorrect_missing_deps.iter().map(|(dependency, _)| dependency.clone()).collect::<Vec<_>>()
        };
        assert_eq!(missing("soupsieve"), ["beautifulsoup4"]);
        assert!(missing("beautifulsoup4").is_empty());
    }

    fn spec(name: &str, version: &str) -> PypiSpec {
        PypiSpec { name: name.to_string(), version: version.to_string() }
    }

    fn all_targets() -> Vec<Target> {
        supported_platforms()
            .iter()
            .map(|platform| Target::new("3.15", platform).unwrap())
            .collect()
    }

    #[test]
    fn imports_needing_a_system_library_are_skipped_with_their_reason() {
        let mut catalog = package_catalog(&[spec("sounddevice", "0.5.6"), spec("numpy", "2.5.5")]).unwrap();
        with_skipped_imports(&mut catalog);
        let skipped = |name: &str| {
            let entry = catalog.entries.iter().find(|entry| entry.package.name == name).unwrap();
            entry.validation.validate_skip_imports.clone()
        };
        let sounddevice = skipped("sounddevice");
        assert_eq!(sounddevice.len(), 1);
        assert_eq!(sounddevice[0].0, "sounddevice");
        assert!(!sounddevice[0].1.is_empty());
        assert!(skipped("numpy").is_empty());
    }

    #[test]
    fn restricted_packages_are_cataloged_for_their_platforms_only() {
        let specs = [spec("mlx", "0.32.4"), spec("mlx-metal", "0.32.4"), spec("mlx-audio", "0.6.7"), spec("soupsieve", "4.1.4")];
        let mut catalog = parse_catalog(&root_catalog_source(&specs)).unwrap();
        with_platform_restrictions(&mut catalog);
        let platforms = |name: &str| {
            catalog.entries.iter().find(|entry| entry.package.name == name).unwrap().platforms.clone()
        };
        for name in ["mlx", "mlx-metal", "mlx-audio"] {
            assert_eq!(platforms(name), Some(vec!["macos-arm64".to_string()]), "{name}");
        }
        assert_eq!(platforms("soupsieve"), None);
    }

    #[test]
    fn restricted_catalog_plans_no_musl_artifacts() {
        let mut catalog = parse_catalog(&root_catalog_source(&[spec("mlx-metal", "0.32.4")])).unwrap();
        with_platform_restrictions(&mut catalog);
        let package = catalog.entries[0].package.clone();
        let wheel = WheelIdentity::parse("mlx_metal-0.32.4-py3-none-macosx_14_0_arm64.whl").unwrap();
        let targets = all_targets();
        let macos = targets.iter().find(|target| target.platform == "macos-arm64").unwrap().clone();
        let upstream = [((package.clone(), macos.clone()), vec![mypypi::planner::UpstreamArtifact::Wheel(
            mypypi::planner::UpstreamWheel {
                wheel,
                url: "https://files.example.test/mlx_metal.whl".to_string(),
                sha256: "0".repeat(64),
            },
        )])]
        .into_iter()
        .collect();
        let outcomes = mypypi::planner::plan(&catalog, &targets, &Default::default(), &upstream, &Default::default(), Some(&targets)).unwrap();
        assert_eq!(outcomes.len(), 1);
        assert!(matches!(&outcomes[0], PlanOutcome::DownloadWheel { target, .. } if *target == macos));
    }

    #[test]
    fn restricted_packages_resolve_only_on_their_platforms() {
        let specs = [spec("soupsieve", "4.1.4"), spec("mlx", "0.32.4"), spec("beautifulsoup4", "4.15.0"), spec("mlx-metal", "0.32.4")];
        let groups = resolution_groups(&specs, &all_targets());
        assert_eq!(groups.len(), 2);
        assert_eq!(groups[0].requirements, ["soupsieve==4.1.4", "beautifulsoup4==4.15.0"]);
        let unrestricted: Vec<_> = groups[0].targets.iter().map(|target| target.platform.as_str()).collect();
        assert_eq!(unrestricted, supported_platforms());
        assert_eq!(groups[1].requirements, ["mlx==0.32.4", "mlx-metal==0.32.4"]);
        let restricted: Vec<_> = groups[1].targets.iter().map(|target| target.platform.as_str()).collect();
        assert_eq!(restricted, ["macos-arm64"]);
    }

    #[test]
    fn restriction_table_names_supported_platforms_with_reasons() {
        let mut names = std::collections::BTreeSet::new();
        for (name, platforms, reason) in PLATFORM_RESTRICTIONS {
            assert!(names.insert(*name), "{name} is listed twice");
            assert!(!platforms.is_empty(), "{name} has no platforms");
            assert!(platforms.iter().all(|platform| supported_platforms().contains(platform)), "{name}");
            assert!(!reason.trim().is_empty(), "{name} has no reason");
        }
    }

    const BUILT_NUMPY: &str = "numpy-2.3.5-cp315-cp315-musllinux_1_2_x86_64.whl";

    fn mirror_targets() -> (mypypi::config::ProjectSettings, Vec<Target>) {
        let settings = mirror_settings("https://pypi.example.test").unwrap();
        let targets = settings.targets();
        (settings, targets)
    }

    fn write_wheel(directory: &Path, name: &str, bytes: &[u8]) -> PathBuf {
        std::fs::create_dir_all(directory).unwrap();
        let path = directory.join(name);
        std::fs::write(&path, bytes).unwrap();
        path
    }

    fn admit(specs: &[PypiSpec], paths: &[PathBuf]) -> Result<Vec<BuiltWheel>, PublishError> {
        let (settings, targets) = mirror_targets();
        admit_built_wheels(specs, paths, &targets, &settings.linux_repair_policy)
    }

    #[test]
    fn a_built_wheel_is_admitted_for_the_targets_it_installs_on_only() {
        let (settings, targets) = mirror_targets();
        let work = tempfile::tempdir().unwrap();
        let path = write_wheel(work.path(), BUILT_NUMPY, b"musl");
        let built = admit(&[spec("numpy", "2.3.5"), spec("six", "1.16.0")], std::slice::from_ref(&path)).unwrap();
        assert_eq!(built.len(), 1);
        assert_eq!(built[0].identity.filename, BUILT_NUMPY);
        assert_eq!(built[0].path, std::fs::canonicalize(&path).unwrap());
        assert_eq!(
            built_wheel_platforms(&built[0].identity, &targets, &settings.linux_repair_policy).unwrap(),
            ["linux-musl-x86_64"]
        );
    }

    #[test]
    fn built_wheels_that_match_no_requested_spec_are_usage_errors() {
        let work = tempfile::tempdir().unwrap();
        for (name, specs) in [
            ("scipy-1.17.0-cp315-cp315-musllinux_1_2_x86_64.whl", vec![spec("numpy", "2.3.5")]),
            ("numpy-2.3.4-cp315-cp315-musllinux_1_2_x86_64.whl", vec![spec("numpy", "2.3.5")]),
            (BUILT_NUMPY, vec![spec("six", "1.16.0")]),
        ] {
            let path = write_wheel(work.path(), name, b"x");
            let error = admit(&specs, &[path]).unwrap_err();
            assert_eq!(error.exit_code(), 2, "{name}: {error}");
            assert!(error.to_string().contains("not a requested SPEC"), "{name}: {error}");
        }
    }

    #[test]
    fn built_wheels_no_target_installs_are_usage_errors() {
        let work = tempfile::tempdir().unwrap();
        for name in [
            "numpy-2.3.5-cp315-cp315-manylinux_2_28_x86_64.whl",
            "numpy-2.3.5-cp314-cp314-musllinux_1_2_x86_64.whl",
            "numpy-2.3.5-cp315-cp315-win_amd64.whl",
        ] {
            let path = write_wheel(work.path(), name, b"x");
            let error = admit(&[spec("numpy", "2.3.5")], &[path]).unwrap_err();
            assert_eq!(error.exit_code(), 2, "{name}: {error}");
            assert!(error.to_string().contains("installs on none of the targets"), "{name}: {error}");
        }
    }

    #[test]
    fn the_mirror_takes_no_wheel_built_for_a_platform_outside_the_floor() {
        let (settings, targets) = mirror_targets();
        let rank = |wheel: &str, target: &Target| {
            let preference = mypypi::platforms::tag_preference(target, &settings.linux_repair_policy).unwrap();
            mypypi::platforms::wheel_rank(wheel, &preference)
        };
        for excluded in [
            "numpy-2.3.5-cp315-cp315-manylinux_2_28_x86_64.whl",
            "numpy-2.3.5-cp315-cp315-manylinux2014_aarch64.whl",
            "numpy-2.3.5-cp315-cp315-linux_x86_64.whl",
            "numpy-2.3.5-cp315-cp315-macosx_11_0_x86_64.whl",
            "numpy-2.3.5-cp315-cp315-win_amd64.whl",
        ] {
            for target in &targets {
                assert_eq!(rank(excluded, target), None, "{excluded} on {}", target.platform);
            }
        }
        for (wheel, platform) in [
            ("numpy-2.3.5-cp315-cp315-musllinux_1_2_x86_64.whl", "linux-musl-x86_64"),
            ("numpy-2.3.5-cp315-cp315-musllinux_1_2_aarch64.whl", "linux-musl-aarch64"),
            ("numpy-2.3.5-cp315-cp315-macosx_14_0_arm64.whl", "macos-arm64"),
        ] {
            let taking: Vec<&str> = targets
                .iter()
                .filter(|target| rank(wheel, target).is_some())
                .map(|target| target.platform.as_str())
                .collect();
            assert_eq!(taking, [platform], "{wheel}");
        }
    }

    #[test]
    fn built_wheels_follow_platform_restrictions() {
        let (settings, targets) = mirror_targets();
        let work = tempfile::tempdir().unwrap();
        let musl = write_wheel(work.path(), "mlx-0.32.4-cp315-cp315-musllinux_1_2_x86_64.whl", b"x");
        let error = admit(&[spec("mlx", "0.32.4")], &[musl]).unwrap_err();
        assert_eq!(error.exit_code(), 2, "{error}");
        let macos = write_wheel(work.path(), "mlx-0.32.4-cp315-cp315-macosx_15_0_arm64.whl", b"x");
        let built = admit(&[spec("mlx", "0.32.4")], &[macos]).unwrap();
        assert_eq!(
            built_wheel_platforms(&built[0].identity, &targets, &settings.linux_repair_policy).unwrap(),
            ["macos-arm64"]
        );
    }

    #[test]
    fn unreadable_or_malformed_built_wheels_are_usage_errors() {
        let work = tempfile::tempdir().unwrap();
        let missing = work.path().join(BUILT_NUMPY);
        let sdist = write_wheel(work.path(), "numpy-2.3.5.tar.gz", b"x");
        let directory = work.path().join("numpy-2.3.5-py3-none-any.whl");
        std::fs::create_dir(&directory).unwrap();
        for path in [missing, sdist, directory] {
            let error = admit(&[spec("numpy", "2.3.5")], std::slice::from_ref(&path)).unwrap_err();
            assert_eq!(error.exit_code(), 2, "{}: {error}", path.display());
        }
    }

    #[test]
    fn one_filename_given_twice_must_carry_the_same_bytes() {
        let work = tempfile::tempdir().unwrap();
        let first = write_wheel(&work.path().join("a"), BUILT_NUMPY, b"one");
        let same = write_wheel(&work.path().join("b"), BUILT_NUMPY, b"one");
        let other = write_wheel(&work.path().join("c"), BUILT_NUMPY, b"two");
        let specs = [spec("numpy", "2.3.5")];
        assert_eq!(admit(&specs, &[first.clone(), same]).unwrap().len(), 1);
        let error = admit(&specs, &[first, other]).unwrap_err();
        assert_eq!(error.exit_code(), 3, "{error}");
    }

    #[test]
    fn a_cached_wheel_with_other_bytes_is_a_conflict() {
        let work = tempfile::tempdir().unwrap();
        let state = work.path().join("state");
        let path = write_wheel(&work.path().join("dist"), BUILT_NUMPY, b"built");
        let built = admit(&[spec("numpy", "2.3.5")], &[path]).unwrap();
        refuse_cache_conflicts(&built, &state).unwrap();
        write_wheel(&state.join("wheels"), BUILT_NUMPY, b"built");
        refuse_cache_conflicts(&built, &state).unwrap();
        write_wheel(&state.join("wheels"), BUILT_NUMPY, b"cached upstream build");
        let error = refuse_cache_conflicts(&built, &state).unwrap_err();
        assert_eq!(error.exit_code(), 3, "{error}");
        assert!(error.to_string().contains(BUILT_NUMPY), "{error}");
    }

    #[test]
    fn a_built_wheel_in_the_selection_plans_pending_validation_without_upstream_work() {
        let (settings, targets) = mirror_targets();
        let musl = targets.iter().find(|target| target.platform == "linux-musl-x86_64").unwrap().clone();
        let work = tempfile::tempdir().unwrap();
        let path = write_wheel(&work.path().join("dist"), BUILT_NUMPY, b"built");
        let built = admit(&[spec("numpy", "2.3.5")], &[path]).unwrap();
        let selection = work.path().join("selection");
        select_built_wheels(&built, &selection).unwrap();
        assert!(selection.join("wheels").join(BUILT_NUMPY).is_file());
        assert!(!work.path().join("state").exists(), "the persistent cache is not touched");

        let catalog = parse_catalog(&root_catalog_source(&[spec("numpy", "2.3.5")])).unwrap();
        let data = create_plan(&catalog, &settings, std::slice::from_ref(&musl), &work.path().join("site"), &selection).unwrap();
        assert_eq!(data.outcomes.len(), 1, "{:?}", data.outcomes);
        assert!(
            matches!(&data.outcomes[0], PlanOutcome::PendingValidation { target, wheel, .. }
                if *target == musl && wheel.filename == BUILT_NUMPY),
            "{:?}",
            data.outcomes
        );
        assert!(data.releases.is_empty(), "the planner asked upstream about a package it already has a wheel for");
    }

    #[test]
    fn package_catalog_keeps_one_entry_per_spec() {
        let catalog = package_catalog(&[
            PypiSpec {
                name: "alpha".to_string(),
                version: "1.0".to_string(),
            },
            PypiSpec {
                name: "beta".to_string(),
                version: "2.0".to_string(),
            },
        ])
        .unwrap();
        assert_eq!(catalog.entries.len(), 2);
        assert_eq!(catalog.entries[0].package.to_string(), "alpha==1.0");
        assert_eq!(catalog.entries[1].package.to_string(), "beta==2.0");
    }

    #[test]
    fn package_catalog_escapes_quotes_instead_of_splitting_entries() {
        let catalog = package_catalog(&[PypiSpec {
            name: "weird\"name".to_string(),
            version: "1.0".to_string(),
        }])
        .unwrap();
        assert_eq!(catalog.entries.len(), 1);
        assert_eq!(catalog.entries[0].package.name, "weird\"name");
    }

    #[test]
    fn non_canonical_specs_are_usage_errors() {
        let error = package_catalog(&[PypiSpec {
            name: "Not_Canonical".to_string(),
            version: "1.0".to_string(),
        }])
        .unwrap_err();
        assert_eq!(error.exit_code(), 2, "{error}");
    }

    #[test]
    fn mypypi_errors_map_to_the_documented_exit_codes() {
        let cases = [
            (mypypi::error::Kind::Conflict, 3),
            (mypypi::error::Kind::Integrity, 4),
            (mypypi::error::Kind::Network, 5),
            (mypypi::error::Kind::Configuration, 2),
            (mypypi::error::Kind::Io, 2),
            (mypypi::error::Kind::Validation, 2),
        ];
        for (kind, code) in cases {
            let error = map_mypypi(mypypi::error::Error::new(
                kind,
                "detail",
                mypypi::error::Stage::Publication,
            ));
            assert_eq!(error.exit_code(), code, "{kind:?}");
        }
    }

}
