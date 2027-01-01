#![forbid(unsafe_code)]

use std::io::IsTerminal as _;

use stuff::cli::{parse_args, print_help, render_table, Command};
use stuff::doctor::{load_catalogs, load_readable_catalogs, run_doctor, RegistrySources};
use stuff::error::{Error, Result};
use stuff::publish::{output, Environment, PublishError, Status};
use stuff::{out, outln};

fn main() {
    let argv: Vec<String> = match std::env::args_os().skip(1).map(std::ffi::OsString::into_string).collect() {
        Ok(argv) => argv,
        Err(argument) => {
            let error = Error::usage(format!("argument is not UTF-8: {}", argument.display()));
            eprintln!("stuff: {error}");
            std::process::exit(error.exit_code());
        }
    };
    if argv.is_empty() {
        print_help();
        return;
    }
    let bare_archive = match argv.as_slice() {
        [command] => command == "archive",
        [command, registry] => command == "archive" && registry == "cargo",
        _ => false,
    };
    if bare_archive || argv.iter().any(|a| a == "-h" || a == "--help") {
        if argv.first().is_some_and(|arg| arg == "archive") {
            out!("{}", stuff::archive::help_text());
        } else if argv.first().is_some_and(|arg| arg == "-h" || arg == "--help") {
            print_help();
        } else {
            let help = stuff::cli::help_text();
            outln!("{}See stuff --help for the complete reference and repository information.", help.strip_suffix(stuff::cli::OWNED_TOOL_FOOTER).unwrap());
        }
        return;
    }
    if matches!(argv.as_slice(), [selector] if selector == "--version" || selector == "version") {
        out!("{}", stuff::cli::version_text(option_env!("STUFF_REVISION"), std::io::stdout().is_terminal()));
        return;
    }
    let parsed = match parse_args(&argv) {
        Ok(p) => p,
        Err(e) => {
            if argv.first().is_some_and(|arg| arg == "archive") {
                match &e {
                    Error::Usage(detail) => eprintln!("input: {detail}"),
                    _ => eprintln!("stuff: {e}"),
                }
                eprintln!("usage: stuff archive cargo <COMMAND> [OPTIONS]; see --help");
            } else {
                eprintln!("stuff: {e}");
                if !is_publishing(&argv) {
                    eprintln!(
                        "usage: stuff <ls|search|diff|doctor|preflight|render|publish|republish|rollback|repair|credentials|lock-path|archive> [options]"
                    );
                }
            }
            std::process::exit(e.exit_code());
        }
    };
    let cancellation = if parsed.command == Command::Preflight {
        let flag = mypypi::process_policy::preflight_cancellation();
        let interrupted = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        for signal in [signal_hook::consts::SIGINT, signal_hook::consts::SIGTERM] {
            let installed = signal_hook::flag::register_conditional_default(signal, std::sync::Arc::clone(&interrupted))
                .and_then(|_| signal_hook::flag::register_usize(signal, std::sync::Arc::clone(&flag), signal as usize))
                .and_then(|_| signal_hook::flag::register(signal, std::sync::Arc::clone(&interrupted)));
            if installed.is_err() {
                eprintln!("stuff: could not install preflight signal handler");
                std::process::exit(1);
            }
        }
        Some(flag)
    } else {
        None
    };
    let code = match run(&parsed, &Environment::from_pairs(mypypi::process_policy::utf8_variables())) {
        Ok(code) => code,
        Err(e) => {
            eprintln!("stuff: {e}");
            e.exit_code()
        }
    };
    if let Some(flag) = cancellation {
        let signal = flag.load(std::sync::atomic::Ordering::SeqCst) as i32;
        if signal != 0 {
            eprintln!("stuff: preflight interrupted");
            let _ = signal_hook::low_level::emulate_default_handler(signal);
            std::process::exit(1);
        }
    }
    std::process::exit(code);
}

fn lock_path(
    parsed: &stuff::cli::Parsed,
    environment: &Environment,
) -> std::result::Result<std::path::PathBuf, PublishError> {
    match parsed.registry_filter().and_then(stuff::publish::Registry::parse) {
        Some(registry) => Ok(stuff::publish::paths::Paths::from_environment(environment).publish_lock(registry)),
        None => stuff::publish::publish_lock_for_bucket(environment, &parsed.positionals[0]),
    }
}

fn is_publishing(argv: &[String]) -> bool {
    matches!(
        argv.first().map(String::as_str),
        Some("publish" | "republish" | "rollback" | "repair")
    )
}

fn run(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<i32> {
    match parsed.command {
        Command::Archive => {
            let request = stuff::archive::parse(&parsed.positionals)?;
            match stuff::archive::run(&request) {
                Ok(report) => { out!("{report}"); Ok(0) }
                Err(error) => { eprintln!("{}", error.detail); Ok(stuff::archive::exit_code(error.kind)) }
            }
        }
        Command::Ls => run_ls(parsed, environment),
        Command::Search => run_search(parsed, environment),
        Command::Diff => run_diff(parsed).map(|()| 0),
        Command::Doctor => Ok(if run_doctor(parsed, environment)? { 0 } else { 1 }),
        Command::Preflight => {
            let operation = stuff::publish::preflight::Operation::parse(&parsed.positionals[0]).expect("validated operation");
            let report = stuff::publish::preflight::run(operation, environment);
            if mypypi::process_policy::preflight_interrupted() { return Ok(1); }
            if parsed.json { outln!("{}", report.json()); } else { out!("{}", report.human()); }
            Ok(if report.ready() { 0 } else { 1 })
        }
        Command::Render => run_render(parsed, environment).map(|()| 0),
        Command::Republish if parsed.restore.is_some() => run_restore(parsed, environment),
        Command::Publish | Command::Republish | Command::Rollback => {
            run_publish(parsed, environment)
        }
        Command::Repair => run_repair(parsed, environment),
        Command::LockPath => match lock_path(parsed, environment) {
            Ok(path) => {
                outln!("{}", path.display());
                Ok(0)
            }
            Err(error) => {
                eprintln!("{}", output::error(&error));
                Ok(error.exit_code())
            }
        },
        Command::Credentials => {
            match stuff::publish::r2::credentials::shell_exports(environment, &parsed.positionals[0]) {
                Ok(exports) => {
                    out!("{exports}");
                    Ok(0)
                }
                Err(error) => {
                    eprintln!("{}", output::error(&error));
                    Ok(error.exit_code())
                }
            }
        }
    }
}

fn run_repair(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<i32> {
    let request = parsed.repair.as_ref().ok_or_else(|| Error::usage("missing repair request"))?;
    match stuff::publish::repair::npm(request, environment) {
        Ok(outcome) => {
            if request.options.json {
                outln!("{}", output::repair_json(&outcome));
            } else {
                outln!("{}", output::repair_human(&outcome));
            }
            Ok(0)
        }
        Err(error) => {
            eprintln!("{}", output::error(&error));
            Ok(error.exit_code())
        }
    }
}

fn run_restore(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<i32> {
    let (registry, request) = parsed.restore.as_ref().ok_or_else(|| Error::usage("missing restore request"))?;
    let options = request.options;
    match stuff::publish::restore::run(*registry, request, environment) {
        Ok(outcome) => {
            if options.json {
                outln!("{}", output::restore_json(&outcome));
            } else {
                outln!("{}", output::restore_human(&outcome, options.verbose));
            }
            Ok(0)
        }
        Err(error) => Ok(publish_failure(&error, *registry, options)),
    }
}

fn publish_failure(error: &PublishError, registry: stuff::publish::Registry, options: stuff::publish::Options) -> i32 {
    if options.json && let PublishError::Conflict(reason) = error {
        outln!("{}", output::conflict_json(registry, options.dry_run, reason));
    } else if let PublishError::Interrupted(_) = error {
        // The terminal can be gone, and eprintln! panics then.
        let _ = std::io::Write::write_all(&mut std::io::stderr(), format!("{}\n", output::error(error)).as_bytes());
    } else {
        eprintln!("{}", output::error(error));
    }
    if let PublishError::Interrupted(signal) = error {
        let _ = signal_hook::low_level::emulate_default_handler(*signal);
    }
    error.exit_code()
}

fn run_publish(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<i32> {
    let request = parsed
        .request
        .clone()
        .ok_or_else(|| Error::usage("missing publishing request"))?;
    let registry = request.registry();
    let options = request.options();
    match stuff::publish::run(request, environment) {
        Ok(outcome) => {
            if options.json {
                outln!("{}", output::json(&outcome));
            } else {
                outln!("{}", output::human(&outcome, options.verbose));
            }
            Ok(if outcome.status == Status::Conflict { 3 } else { 0 })
        }
        Err(error) => Ok(publish_failure(&error, registry, options)),
    }
}

/// The catalogs to list and the exit code. A registry that can't be read is named on standard error
/// and the others are still shown, except in JSON, which has every selected registry or fails.
fn catalogs_to_show(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<(Vec<stuff_catalog::Catalog>, i32)> {
    let sources = RegistrySources::from_parsed(parsed, environment)?;
    if parsed.json {
        return Ok((load_catalogs(&sources, parsed.registry_filter())?, 0));
    }
    let (catalogs, mut failures) = load_readable_catalogs(&sources, parsed.registry_filter())?;
    if catalogs.is_empty() && !failures.is_empty() {
        return Err(failures.swap_remove(0).1);
    }
    for (name, error) in &failures {
        eprintln!("stuff: {name} is left out: {error}");
    }
    Ok((catalogs, failures.first().map_or(0, |(_, error)| error.exit_code())))
}

fn run_ls(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<i32> {
    let (catalogs, code) = catalogs_to_show(parsed, environment)?;
    if parsed.json {
        out!("{{\"catalogs\":[");
        for (i, catalog) in catalogs.iter().enumerate() {
            if i > 0 {
                out!(",");
            }
            out!("{}", stuff_catalog::render_catalog_json(catalog).trim_end());
        }
        outln!("]}}");
    } else {
        out!("{}", render_table(&catalogs, parsed.versions));
    }
    Ok(code)
}

/// The name as its registry compares it: these separators are one and the same to Cargo and PyPI.
fn search_key(registry: stuff_catalog::Registry, name: &str) -> String {
    let name = name.to_lowercase();
    match registry {
        stuff_catalog::Registry::Cargo => name.replace('_', "-"),
        stuff_catalog::Registry::Pypi => name.replace(['_', '.'], "-"),
        _ => name,
    }
}

fn run_search(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<i32> {
    let (mut catalogs, code) = catalogs_to_show(parsed, environment)?;
    for catalog in &mut catalogs {
        let registry = catalog.registry;
        let query = search_key(registry, &parsed.positionals[0]);
        catalog.packages.retain(|package| search_key(registry, &package.name).contains(&query));
    }
    catalogs.retain(|c| !c.packages.is_empty());
    if parsed.json {
        out!("{{\"catalogs\":[");
        for (i, catalog) in catalogs.iter().enumerate() {
            if i > 0 {
                out!(",");
            }
            out!("{}", stuff_catalog::render_catalog_json(catalog).trim_end());
        }
        outln!("]}}");
    } else if catalogs.iter().all(|c| c.packages.is_empty()) {
        outln!("no packages match '{}'", parsed.positionals[0]);
    } else {
        out!("{}", render_table(&catalogs, false));
    }
    Ok(code)
}

fn run_diff(parsed: &stuff::cli::Parsed) -> Result<()> {
    let before = stuff::source::load_local_catalog(&parsed.positionals[0])?;
    let after = stuff::source::load_local_catalog(&parsed.positionals[1])?;
    let diff = stuff_catalog::diff_catalogs(&before, &after).map_err(Error::usage)?;
    if parsed.json {
        print_diff_json(&diff);
    } else if diff.is_empty() {
        outln!("no changes ({} -> {})", before.generation, after.generation);
    } else {
        for name in &diff.added_packages {
            outln!("added package {}", package_ref_label(name));
        }
        for name in &diff.removed_packages {
            outln!("removed package {}", package_ref_label(name));
        }
        for pkg in &diff.changed_packages {
            let label = package_label(&pkg.name, pkg.source.as_deref());
            for v in &pkg.added_versions {
                outln!("added {} {}", label, v);
            }
            for v in &pkg.removed_versions {
                outln!("removed {} {}", label, v);
            }
            for v in &pkg.yanked_now {
                outln!("yanked {} {}", label, v);
            }
            for v in &pkg.unyanked_now {
                outln!("unyanked {} {}", label, v);
            }
            if let (Some(a), Some(b)) = (&pkg.latest_before, &pkg.latest_after) {
                outln!("latest {}: {a} -> {b}", label);
            }
        }
    }
    Ok(())
}

fn escape_json(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn package_label(name: &str, source: Option<&str>) -> String {
    match source {
        Some(source) => format!("{name} ({source})"),
        None => name.to_string(),
    }
}

fn package_ref_label(package: &stuff_catalog::PackageRef) -> String {
    package_label(&package.name, package.source.as_deref())
}

fn escape_json_option(value: Option<&str>) -> String {
    match value {
        Some(value) => escape_json(value),
        None => "null".to_string(),
    }
}

fn print_diff_json(diff: &stuff_catalog::CatalogDiff) {
    let mut out = String::from("{\"added_packages\":[");
    for (i, package) in diff.added_packages.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str(&format!(
            "{{\"name\":{},\"source\":{}}}",
            escape_json(&package.name),
            escape_json_option(package.source.as_deref())
        ));
    }
    out.push_str("],\"removed_packages\":[");
    for (i, package) in diff.removed_packages.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str(&format!(
            "{{\"name\":{},\"source\":{}}}",
            escape_json(&package.name),
            escape_json_option(package.source.as_deref())
        ));
    }
    out.push_str("],\"changed\":[");
    for (i, pkg) in diff.changed_packages.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str(&format!(
            "{{\"name\":{},\"source\":{},\"added_versions\":[",
            escape_json(&pkg.name),
            escape_json_option(pkg.source.as_deref())
        ));
        for (j, v) in pkg.added_versions.iter().enumerate() {
            if j > 0 {
                out.push(',');
            }
            out.push_str(&escape_json(v));
        }
        out.push_str("],\"removed_versions\":[");
        for (j, v) in pkg.removed_versions.iter().enumerate() {
            if j > 0 {
                out.push(',');
            }
            out.push_str(&escape_json(v));
        }
        out.push_str("],\"yanked_now\":[");
        for (j, v) in pkg.yanked_now.iter().enumerate() {
            if j > 0 {
                out.push(',');
            }
            out.push_str(&escape_json(v));
        }
        out.push_str("],\"unyanked_now\":[");
        for (j, v) in pkg.unyanked_now.iter().enumerate() {
            if j > 0 {
                out.push(',');
            }
            out.push_str(&escape_json(v));
        }
        out.push_str("],\"latest_before\":");
        match &pkg.latest_before {
            Some(v) => out.push_str(&escape_json(v)),
            None => out.push_str("null"),
        }
        out.push_str(",\"latest_after\":");
        match &pkg.latest_after {
            Some(v) => out.push_str(&escape_json(v)),
            None => out.push_str("null"),
        }
        out.push('}');
    }
    out.push_str("]}\n");
    out!("{out}");
}

fn run_render(parsed: &stuff::cli::Parsed, environment: &Environment) -> Result<()> {
    let output = parsed
        .output
        .as_deref()
        .ok_or_else(|| Error::usage("--output is required"))?;
    let sources = RegistrySources::from_parsed(parsed, environment)?;
    let catalogs = load_catalogs(&sources, parsed.registry_filter())?;
    let origins = stuff_catalog::CatalogOrigins::new(
        &sources.cargo_base,
        &sources.npm_base,
        &sources.pypi_base,
        &sources.oci_base,
        &sources.mirror_base,
        stuff_catalog::DEFAULT_UNIFIED_ORIGIN,
    );
    let body = if output.ends_with(".txt") || output.ends_with(".md") {
        stuff_catalog::render_unified_llms_txt(&catalogs, &origins)
    } else {
        stuff_catalog::render_unified(&catalogs, &origins)
    };
    std::fs::write(output, body.as_bytes())
        .map_err(|e| Error::Operation(format!("could not write {output}: {e}")))?;
    outln!("rendered {} catalogs to {output}", catalogs.len());
    Ok(())
}
