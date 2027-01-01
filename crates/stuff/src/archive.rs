#![forbid(unsafe_code)]

//! Cargo archive maintenance. Publication remains the responsibility of `stuff publish`.

use std::path::{Path, PathBuf};

use crate::error::{Error, Result};
use crate::publish::cargo::{self, archive_config::Config, mirror::acquire, store::{migrate, pins, validate}};
use cargo::{CargoUrls, Publisher, Rejection, RejectionKind, Store};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    Init, SetPublicBaseUrl(String), Plan, ImportLock(String), Add(String), Adopt,
    Fetch, BuildSite, Verify, Doctor, Validate, MigrateState,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub action: Action,
    pub state_dir: Option<PathBuf>,
    pub site_dir: Option<PathBuf>,
    pub config: Option<PathBuf>,
    pub project: Option<String>,
    pub from_site: Option<PathBuf>,
    pub project_dir: Option<PathBuf>,
    pub manifest_path: Option<PathBuf>,
    pub mirror_url: Option<String>,
}

pub const HELP: &str = "Cargo archive maintenance (never publishes)\n\nUsage: stuff archive cargo <COMMAND> [OPTIONS]\n\n  init [--state-dir DIR] [--site-dir DIR]\n  config set-public-base-url URL [--state-dir DIR]\n  plan [--state-dir DIR]\n  import-lock LOCKFILE [--project NAME] [--state-dir DIR]\n  add NAME@VERSION [--state-dir DIR] [--config PATH]\n  adopt --from-site DIR [--state-dir DIR]\n  fetch [--state-dir DIR] [--config PATH]\n  build-site [--state-dir DIR] [--site-dir DIR] [--config PATH]\n  verify [--state-dir DIR]\n  doctor [--state-dir DIR]\n  validate [--project NAME] [--project-dir DIR | --manifest-path PATH]\n           [--mirror-url URL] [--state-dir DIR] [--config PATH]\n  migrate-state [--state-dir DIR]\n\nDefaults: state DIR is .work/state, site DIR is .work/site, config PATH is\nSTATE/config.json; validate defaults to the configured public crates-io mirror.\nExit codes: 0 success, 1 operation, 2 input, 3 integrity, 4 conflict,\n5 limit, 6 network.\n";

pub fn parse(args: &[String]) -> Result<Request> {
    if args.first().map(String::as_str) != Some("cargo") {
        return Err(Error::usage("archive requires the cargo registry"));
    }
    let name = args.get(1).ok_or_else(|| Error::usage("archive cargo requires a command"))?.as_str();
    let (name, start) = if name == "config" {
        if args.get(2).map(String::as_str) != Some("set-public-base-url") {
            return Err(Error::usage("archive cargo config requires set-public-base-url"));
        }
        ("set-public-base-url", 3)
    } else { (name, 2) };
    if !matches!(name, "init" | "set-public-base-url" | "plan" | "import-lock" | "add" | "adopt" | "fetch" | "build-site" | "verify" | "doctor" | "validate" | "migrate-state") {
        return Err(Error::usage(format!("unknown cargo archive command '{name}'")));
    }
    let mut request = Request {
        action: Action::Plan, state_dir: None, site_dir: None, config: None,
        project: None, from_site: None, project_dir: None, manifest_path: None, mirror_url: None,
    };
    let mut positional = None;
    let mut i = start;
    let mut end_options = false;
    while i < args.len() {
        let arg = &args[i];
        if !end_options && arg == "--" { end_options = true; i += 1; continue; }
        if !end_options && arg.starts_with('-') {
            let (flag, inline) = arg.split_once('=').map_or((arg.as_str(), None), |(f, v)| (f, Some(v)));
            let allowed = match flag {
                "--state-dir" => true,
                "--site-dir" => matches!(name, "init" | "build-site"),
                "--config" => matches!(name, "add" | "fetch" | "build-site" | "validate"),
                "--project" => matches!(name, "import-lock" | "validate"),
                "--from-site" => name == "adopt",
                "--project-dir" | "--manifest-path" | "--mirror-url" => name == "validate",
                _ => false,
            };
            if !allowed { return Err(Error::usage(format!("{name} does not take option {flag}"))); }
            let value = match inline {
                Some(value) => value,
                None => {
                    i += 1;
                    args.get(i).filter(|v| !v.starts_with('-')).ok_or_else(|| Error::usage(format!("{flag} requires a value")))?
                }
            };
            if value.is_empty() { return Err(Error::usage(format!("{flag} requires a value"))); }
            macro_rules! set {
                ($field:ident, $value:expr) => {{
                    if request.$field.is_some() { return Err(Error::usage(format!("{flag} may only be specified once"))); }
                    request.$field = Some($value);
                }};
            }
            match flag {
                "--state-dir" => set!(state_dir, PathBuf::from(value)),
                "--site-dir" => set!(site_dir, PathBuf::from(value)),
                "--config" => set!(config, PathBuf::from(value)),
                "--project" => set!(project, value.to_string()),
                "--from-site" => set!(from_site, PathBuf::from(value)),
                "--project-dir" => set!(project_dir, PathBuf::from(value)),
                "--manifest-path" => set!(manifest_path, PathBuf::from(value)),
                "--mirror-url" => set!(mirror_url, value.to_string()),
                _ => unreachable!(),
            }
        } else if positional.replace(arg.clone()).is_some() {
            return Err(Error::usage(format!("{name} takes at most one positional argument")));
        }
        i += 1;
    }
    let argument = |value: Option<String>| value.ok_or_else(|| Error::usage(format!("{name} requires an argument")));
    request.action = match name {
        "set-public-base-url" => Action::SetPublicBaseUrl(argument(positional)?),
        "import-lock" => Action::ImportLock(argument(positional)?),
        "add" => Action::Add(argument(positional)?),
        _ => {
            if positional.is_some() { return Err(Error::usage(format!("{name} does not take positional arguments"))); }
            match name {
                "init" => Action::Init, "plan" => Action::Plan, "adopt" => Action::Adopt,
                "fetch" => Action::Fetch, "build-site" => Action::BuildSite, "verify" => Action::Verify, "doctor" => Action::Doctor,
                "validate" => Action::Validate, "migrate-state" => Action::MigrateState,
                _ => unreachable!(),
            }
        }
    };
    if matches!(request.action, Action::Adopt) && request.from_site.is_none() {
        return Err(Error::usage("adopt requires --from-site DIR"));
    }
    if request.project_dir.is_some() && request.manifest_path.is_some() {
        return Err(Error::usage("validate: supply only one of --project-dir and --manifest-path"));
    }
    Ok(request)
}

fn operation(message: impl Into<String>) -> Rejection {
    Rejection::new(RejectionKind::Operation, message)
}

/// Run the selected archive operation and return its human-readable status.
pub fn run(request: &Request) -> std::result::Result<String, Rejection> {
    let default_dir = || std::env::current_dir().map(|dir| dir.join(".work"))
        .map_err(|e| operation(format!("could not resolve working directory: {e}")));
    let state = match &request.state_dir { Some(path) => path.clone(), None => default_dir()?.join("state") };
    let site = || match &request.site_dir { Some(path) => Ok(path.clone()), None => default_dir().map(|dir| dir.join("site")) };
    let store = Store::new(&state);
    let config_path = request.config.clone().unwrap_or_else(|| state.join("config.json"));
    match &request.action {
        Action::Init => {
            cargo::archive_config::init(&store, &site()?)?;
            Ok(format!("initialized state at {}\n", state.display()))
        }
        Action::SetPublicBaseUrl(url) => {
            cargo::archive_config::set_public_base_url(&store, url)?;
            Ok(format!("set public_base_url to {url}\n"))
        }
        Action::Plan => {
            let items = pins::plan(&store)?;
            if items.is_empty() { return Ok("plan: no packages to fetch\n".into()); }
            let mut report = format!("plan: {} packages to fetch:\n", items.len());
            for item in items { report.push_str(&format!("  {}@{} ({})\n", item.name, item.version, item.checksum)); }
            Ok(report)
        }
        Action::ImportLock(path) => pins::import_lock(&store, Path::new(path), request.project.as_deref()),
        Action::Add(target) => acquire::add(&store, &Config::load(&config_path)?, target),
        Action::Adopt => {
            let summary = cargo::adopt_site(&store, request.from_site.as_deref().expect("validated --from-site"))?;
            Ok(format!("adopted {} native and {} upstream index entries ({} new blobs)\n", summary.native, summary.upstream, summary.blobs))
        }
        Action::Fetch => acquire::fetch(&store, &Config::load(&config_path)?),
        Action::BuildSite => {
            let config = Config::load(&config_path)?;
            let publisher = Publisher::new(&store, site()?, CargoUrls::on_one_host(config.public_base_url.as_str()), config.auth_required);
            let built = store.with_lock(|| publisher.publish())?;
            Ok(format!("built generation {} (noop: {})\n", built.generation_id, built.is_noop))
        }
        Action::Verify => { store.assert_current_format()?; store.verify()?; Ok("verification passed: all blobs and records intact\n".into()) }
        Action::Doctor => pins::doctor(&store),
        Action::MigrateState => {
            let summary = migrate::migrate_state(&store)?;
            Ok(format!("migrated {} native records and {} pin files to JSON\n", summary.native, summary.pins))
        }
        Action::Validate => {
            let config = if config_path.exists() { Config::load(&config_path)? } else { Config::default() };
            let mirror = request.mirror_url.clone().unwrap_or_else(|| format!("{}/current/crates-io/", config.public_base_url.trim_end_matches('/')));
            validate::validate(&store, request.project.as_deref(), request.project_dir.as_deref().or(request.manifest_path.as_deref()), &mirror)?;
            validation_report(&state, request.project.as_deref())
        }
    }
}

fn validation_report(state: &Path, project: Option<&str>) -> std::result::Result<String, Rejection> {
    let directory = state.join("pins");
    if !directory.exists() { return Ok(format!("validate: no pinned projects found in {}\n", directory.display())); }
    let mut paths = std::fs::read_dir(&directory).map_err(|e| operation(format!("could not read {}: {e}", directory.display())))?
        .map(|entry| entry.map(|e| e.path()).map_err(|e| operation(e.to_string())))
        .collect::<std::result::Result<Vec<_>, _>>()?;
    paths.sort();
    let mut report = String::new();
    for path in paths {
        if path.extension().is_none_or(|ext| ext != "json") || project.is_some_and(|name| path.file_stem().is_none_or(|stem| stem != name)) { continue; }
        let item = pins::read_pins(&path)?;
        let name = item.project.as_deref().filter(|s| !s.is_empty()).unwrap_or_else(|| path.file_stem().and_then(|s| s.to_str()).unwrap_or(""));
        report.push_str(&format!("project '{name}': {} registry packages verified (partial: {})\n", item.registry.len(), !item.unsupported.is_empty()));
    }
    Ok(report)
}

pub fn exit_code(kind: RejectionKind) -> i32 {
    match kind {
        RejectionKind::Operation => 1, RejectionKind::Input => 2, RejectionKind::Integrity => 3,
        RejectionKind::Conflict => 4, RejectionKind::Limit => 5, RejectionKind::Network => 6,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn parse_words(words: &[&str]) -> Result<Request> { parse(&words.iter().map(|s| s.to_string()).collect::<Vec<_>>()) }

    #[test]
    fn parses_actions_and_rejects_wrong_options() {
        for words in [vec!["cargo", "init"], vec!["cargo", "config", "set-public-base-url", "http://localhost:8080"],
            vec!["cargo", "plan"], vec!["cargo", "import-lock", "Cargo.lock", "--project", "demo"],
            vec!["cargo", "add", "foo@1.0.0"], vec!["cargo", "adopt", "--from-site", "site"],
            vec!["cargo", "fetch"], vec!["cargo", "build-site", "--site-dir", "site"], vec!["cargo", "verify"], vec!["cargo", "doctor"],
            vec!["cargo", "validate", "--manifest-path=proj/Cargo.toml"], vec!["cargo", "migrate-state"]] {
            assert!(parse_words(&words).is_ok(), "{words:?}");
        }
        for words in [vec!["cargo"], vec!["npm", "init"], vec!["cargo", "publish"], vec!["cargo", "serve-publish"],
            vec!["cargo", "adopt"], vec!["cargo", "import-lock"], vec!["cargo", "plan", "--config", "x"],
            vec!["cargo", "init", "--state-dir", "--site-dir"], vec!["cargo", "plan", "--state-dir", "x", "--state-dir", "y"],
            vec!["cargo", "validate", "--project-dir", "x", "--manifest-path", "y"]] {
            assert!(parse_words(&words).is_err(), "{words:?}");
        }
    }

    #[test]
    fn integrates_with_top_level_parser_and_help() {
        let args = ["archive", "cargo", "plan", "--state-dir", "local"]
            .iter().map(|s| s.to_string()).collect::<Vec<_>>();
        let parsed = crate::cli::parse_args(&args).unwrap();
        assert_eq!(parsed.command, crate::cli::Command::Archive);
        assert_eq!(parse(&parsed.positionals).unwrap().state_dir, Some(PathBuf::from("local")));
        assert!(crate::cli::help_text().contains("stuff archive cargo"));
        for name in ["init", "config", "plan", "import-lock", "add", "adopt", "fetch", "build-site", "verify", "doctor", "validate", "migrate-state"] {
            assert!(HELP.contains(name));
        }
        assert!(!HELP.contains("serve-publish"));
    }

    #[test]
    fn dispatches_import_and_validation_of_empty_projects() {
        let dir = tempfile::tempdir().unwrap();
        let state = dir.path().join("state");
        let lock = dir.path().join("Cargo.lock");
        std::fs::write(&lock, "version = 4\n[[package]]\nname = \"fork\"\nversion = \"1.0.0\"\nsource = \"git+https://example.invalid/fork\"\n").unwrap();
        let mut request = parse_words(&["cargo", "import-lock", lock.to_str().unwrap(), "--project", "demo"]).unwrap();
        request.state_dir = Some(state.clone());
        let report = run(&request).unwrap();
        assert!(report.contains("imported 0 registry packages for project 'demo'"));
        assert!(report.contains("git: fork 1.0.0"));
        request.action = Action::Doctor;
        assert!(run(&request).unwrap().contains("[unsupported] git: fork 1.0.0"));
        request.action = Action::Validate;
        assert_eq!(run(&request).unwrap(), "project 'demo': 0 registry packages verified (partial: true)\n");
        request.project = Some("missing".into());
        assert_eq!(run(&request).unwrap_err().kind, RejectionKind::Input);
        request.action = Action::Adopt;
        request.from_site = Some(dir.path().join("nonexistent"));
        assert!(run(&request).is_err());
    }

    #[test]
    fn dispatches_local_maintenance_and_failure_kinds() {
        let dir = tempfile::tempdir().unwrap();
        let state = dir.path().join("state");
        let site = dir.path().join("site");
        let mut request = parse_words(&["cargo", "init"]).unwrap();
        request.state_dir = Some(state.clone()); request.site_dir = Some(site.clone());
        assert!(run(&request).unwrap().starts_with("initialized state at "));
        assert!(state.join("config.json").exists() && site.is_dir());
        request.action = Action::Plan;
        assert_eq!(run(&request).unwrap(), "plan: no packages to fetch\n");
        request.action = Action::Fetch;
        assert_eq!(run(&request).unwrap(), "fetched 0 packages (0 bytes)\n");
        request.action = Action::BuildSite;
        let built = run(&request).unwrap();
        let generation = built.strip_prefix("built generation ").and_then(|rest| rest.strip_suffix(" (noop: false)\n")).unwrap();
        assert_eq!(std::fs::read_link(site.join("current")).unwrap(), Path::new("generations").join(generation));
        assert_eq!(run(&request).unwrap(), format!("built generation {generation} (noop: true)\n"));
        request.action = Action::Verify;
        assert!(run(&request).unwrap().starts_with("verification passed"));
        request.action = Action::SetPublicBaseUrl("ftp://example.invalid".into());
        assert_eq!(run(&request).unwrap_err().kind, RejectionKind::Input);
        request.action = Action::MigrateState;
        assert_eq!(run(&request).unwrap(), "migrated 0 native records and 0 pin files to JSON\n");
        assert_eq!(exit_code(RejectionKind::Integrity), 3);
    }
}
