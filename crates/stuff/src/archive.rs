#![forbid(unsafe_code)]

//! Cargo archive maintenance. Publication remains the responsibility of `stuff publish`.

use std::fmt::Write as _;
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

struct Opt {
    flag: &'static str,
    value: &'static str,
    help: &'static str,
}

const STATE_DIR: Opt = Opt { flag: "--state-dir", value: "DIR", help: "Archive state (default: .work/state)." };
const SITE_DIR: Opt = Opt { flag: "--site-dir", value: "DIR", help: "Generated site (default: .work/site)." };
const CONFIG: Opt = Opt { flag: "--config", value: "PATH", help: "Configuration (default: config.json in the state directory)." };
const PROJECT: Opt = Opt { flag: "--project", value: "NAME", help: "Project name of the pins." };
const FROM_SITE: Opt = Opt { flag: "--from-site", value: "DIR", help: "Required published site to read." };
const PROJECT_DIR: Opt = Opt { flag: "--project-dir", value: "DIR", help: "Cargo project to resolve; excludes --manifest-path." };
const MANIFEST_PATH: Opt = Opt { flag: "--manifest-path", value: "PATH", help: "Cargo manifest to resolve; excludes --project-dir." };
const MIRROR_URL: Opt = Opt { flag: "--mirror-url", value: "URL", help: "Index to resolve from (default: the configured public crates-io mirror)." };

enum Input {
    None(Action),
    One(&'static str, fn(String) -> Action),
}

struct Spec {
    name: &'static str,
    input: Input,
    options: &'static [Opt],
    help: &'static str,
    example: &'static str,
}

/// Every archive command. The parser and the help both read this table.
static COMMANDS: &[Spec] = &[
    Spec { name: "init", input: Input::None(Action::Init), options: &[STATE_DIR, SITE_DIR], help: "Create the state and site directories.", example: "init" },
    Spec { name: "config set-public-base-url", input: Input::One("URL", Action::SetPublicBaseUrl), options: &[STATE_DIR], help: "Set the origin that the site's links use.", example: "config set-public-base-url https://crates.example" },
    Spec { name: "plan", input: Input::None(Action::Plan), options: &[STATE_DIR], help: "List pinned packages that are not archived yet.", example: "plan" },
    Spec { name: "import-lock", input: Input::One("LOCKFILE", Action::ImportLock), options: &[PROJECT, STATE_DIR], help: "Pin the packages of a Cargo.lock.", example: "import-lock Cargo.lock --project demo" },
    Spec { name: "add", input: Input::One("NAME@VERSION", Action::Add), options: &[STATE_DIR, CONFIG], help: "Archive one upstream package.", example: "add itoa@1.0.15" },
    Spec { name: "adopt", input: Input::None(Action::Adopt), options: &[FROM_SITE, STATE_DIR], help: "Import the packages of a published site.", example: "adopt --from-site site" },
    Spec { name: "fetch", input: Input::None(Action::Fetch), options: &[STATE_DIR, CONFIG], help: "Download and verify every planned package.", example: "fetch" },
    Spec { name: "build-site", input: Input::None(Action::BuildSite), options: &[STATE_DIR, SITE_DIR, CONFIG], help: "Build a local site from the archive.", example: "build-site --site-dir site" },
    Spec { name: "verify", input: Input::None(Action::Verify), options: &[STATE_DIR], help: "Check every archived blob and record.", example: "verify" },
    Spec { name: "doctor", input: Input::None(Action::Doctor), options: &[STATE_DIR], help: "Report missing packages and unsupported sources.", example: "doctor" },
    Spec { name: "validate", input: Input::None(Action::Validate), options: &[PROJECT, PROJECT_DIR, MANIFEST_PATH, MIRROR_URL, STATE_DIR, CONFIG], help: "Resolve pinned projects with Cargo, using only the mirror.", example: "validate --project demo --project-dir ." },
    Spec { name: "migrate-state", input: Input::None(Action::MigrateState), options: &[STATE_DIR], help: "Convert old state files to JSON.", example: "migrate-state" },
];

pub fn help_text() -> String {
    let mut out = String::from("Cargo archive maintenance (never publishes)\n\nUsage: stuff archive cargo <COMMAND> [OPTIONS]\n\n");
    let mut described = Vec::new();
    for spec in COMMANDS {
        let argument = match &spec.input { Input::None(_) => String::new(), Input::One(name, _) => format!(" {name}") };
        let _ = writeln!(out, "  {}{argument}\n    {}", spec.name, spec.help);
        for option in spec.options {
            let help = if described.contains(&option.flag) { "Described above." } else {
                described.push(option.flag);
                option.help
            };
            let _ = writeln!(out, "    {} {}  {help}", option.flag, option.value);
        }
        let _ = writeln!(out, "    Example: stuff archive cargo {}\n", spec.example);
    }
    out.push_str("Exit codes: 0 success, 1 operation, 2 input, 3 integrity, 4 conflict, 5 limit, 6 network.\nSee stuff --help for publishing commands and repository information.\n");
    out
}

pub fn parse(args: &[String]) -> Result<Request> {
    if args.first().map(String::as_str) != Some("cargo") {
        return Err(Error::usage("archive requires the cargo registry"));
    }
    let words = &args[1..];
    let spec = COMMANDS.iter()
        .find(|spec| spec.name.split(' ').enumerate().all(|(i, word)| words.get(i).is_some_and(|given| given == word)))
        .ok_or_else(|| match words.first().map(String::as_str) {
            None => Error::usage("archive cargo requires a command"),
            Some("config") => Error::usage("archive cargo config requires set-public-base-url"),
            Some(name) => Error::usage(format!("unknown cargo archive command '{name}'")),
        })?;
    let name = spec.name;
    let mut request = Request {
        action: Action::Plan, state_dir: None, site_dir: None, config: None,
        project: None, from_site: None, project_dir: None, manifest_path: None, mirror_url: None,
    };
    let mut positional = None;
    let mut rest = words[name.split(' ').count()..].iter();
    let mut end_options = false;
    while let Some(arg) = rest.next() {
        if !end_options && arg == "--" { end_options = true; continue; }
        if end_options || !arg.starts_with('-') {
            if positional.replace(arg.clone()).is_some() {
                return Err(Error::usage(format!("{name} takes at most one positional argument")));
            }
            continue;
        }
        let (flag, inline) = arg.split_once('=').map_or((arg.as_str(), None), |(f, v)| (f, Some(v)));
        let option = spec.options.iter().find(|option| option.flag == flag)
            .ok_or_else(|| Error::usage(format!("{name} does not take option {flag}")))?;
        let value = inline.or_else(|| rest.next().map(String::as_str).filter(|v| !v.starts_with('-')))
            .filter(|v| !v.is_empty())
            .ok_or_else(|| Error::usage(format!("{flag} requires a value")))?;
        let repeated = match option.flag {
            "--project" => request.project.replace(value.to_string()).is_some(),
            "--mirror-url" => request.mirror_url.replace(value.to_string()).is_some(),
            path => {
                let field = match path {
                    "--state-dir" => &mut request.state_dir,
                    "--site-dir" => &mut request.site_dir,
                    "--config" => &mut request.config,
                    "--from-site" => &mut request.from_site,
                    "--project-dir" => &mut request.project_dir,
                    "--manifest-path" => &mut request.manifest_path,
                    _ => unreachable!("{path} is in COMMANDS but has no field"),
                };
                field.replace(PathBuf::from(value)).is_some()
            }
        };
        if repeated { return Err(Error::usage(format!("{flag} may only be specified once"))); }
    }
    request.action = match (&spec.input, positional) {
        (Input::None(action), None) => action.clone(),
        (Input::One(_, action), Some(value)) => action(value),
        (Input::None(_), Some(_)) => return Err(Error::usage(format!("{name} does not take positional arguments"))),
        (Input::One(..), None) => return Err(Error::usage(format!("{name} requires an argument"))),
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
            let site = request.from_site.as_deref()
                .ok_or_else(|| Rejection::new(RejectionKind::Input, "adopt requires --from-site DIR"))?;
            let summary = cargo::adopt_site(&store, site)?;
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
    }

    #[test]
    fn every_documented_example_and_option_parses() {
        for spec in COMMANDS {
            let example = std::iter::once("cargo").chain(spec.example.split(' ')).collect::<Vec<_>>();
            assert!(parse_words(&example).is_ok(), "{example:?}");
            for option in spec.options {
                let mut words = vec!["cargo"];
                words.extend(spec.name.split(' '));
                if matches!(spec.input, Input::One(..)) { words.push("value"); }
                if spec.name == "adopt" && option.flag != "--from-site" { words.extend(["--from-site", "site"]); }
                words.extend([option.flag, "value"]);
                assert!(parse_words(&words).is_ok(), "{words:?}");
            }
        }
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
