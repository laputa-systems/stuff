#![forbid(unsafe_code)]

use crate::publish::restore::{RestoreOutcome, Versions};
use crate::publish::repair::RepairOutcome;
use crate::publish::{Outcome, PublishError, Registry};

fn one_line(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub(crate) fn escape(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for c in value.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out
}

fn packages(values: &[String]) -> String {
    let entries: Vec<String> = values
        .iter()
        .map(|value| format!("\"{}\"", escape(value)))
        .collect();
    format!("[{}]", entries.join(","))
}

struct Fields<'a> {
    registry: Registry,
    status: &'a str,
    generation: Option<&'a str>,
    packages: &'a [String],
    dry_run: bool,
    uploaded_objects: usize,
    uploaded_bytes: u64,
    skipped_objects: usize,
    reason: Option<&'a str>,
}

fn object(fields: &Fields<'_>) -> String {
    let generation = match fields.generation {
        Some(value) => format!("\"{}\"", escape(value)),
        None => "null".to_string(),
    };
    let reason = match fields.reason {
        Some(value) => format!("\"{}\"", escape(&one_line(value))),
        None => "null".to_string(),
    };
    format!(
        "{{\"registry\":\"{}\",\"status\":\"{}\",\"generation\":{},\"packages\":{},\"dry_run\":{},\"uploaded_objects\":{},\"uploaded_bytes\":{},\"skipped_objects\":{},\"reason\":{}}}",
        fields.registry.as_str(),
        fields.status,
        generation,
        packages(fields.packages),
        fields.dry_run,
        fields.uploaded_objects,
        fields.uploaded_bytes,
        fields.skipped_objects,
        reason,
    )
}

/// One line, and with `verbose` a line for every package after it.
pub fn human(outcome: &Outcome, verbose: bool) -> String {
    let dry_run = if outcome.dry_run { " (dry run)" } else { "" };
    let mut out = format!(
        "{} {}{} generation {} uploaded {} objects ({} bytes), skipped {} objects",
        outcome.registry.as_str(),
        outcome.status.as_str(),
        dry_run,
        outcome.generation,
        outcome.uploaded_objects,
        outcome.uploaded_bytes,
        outcome.skipped_objects,
    );
    if verbose {
        out.extend(outcome.packages.iter().map(|package| format!("\n  {package}")));
    }
    out
}

pub fn json(outcome: &Outcome) -> String {
    object(&Fields {
        registry: outcome.registry,
        status: outcome.status.as_str(),
        generation: Some(&outcome.generation),
        packages: &outcome.packages,
        dry_run: outcome.dry_run,
        uploaded_objects: outcome.uploaded_objects,
        uploaded_bytes: outcome.uploaded_bytes,
        skipped_objects: outcome.skipped_objects,
        reason: None,
    })
}

pub fn conflict_json(registry: Registry, dry_run: bool, reason: &str) -> String {
    object(&Fields {
        registry,
        status: "conflict",
        generation: None,
        packages: &[],
        dry_run,
        uploaded_objects: 0,
        uploaded_bytes: 0,
        skipped_objects: 0,
        reason: Some(reason),
    })
}

pub fn repair_human(outcome: &RepairOutcome) -> String {
    let dry_run = if outcome.dry_run { " (dry run)" } else { "" };
    let mut out = format!(
        "npm {}{dry_run} {} uploaded {} bytes",
        outcome.status.as_str(),
        outcome.object,
        outcome.uploaded_bytes,
    );
    for generation in &outcome.recorded_damaged {
        out.push_str(&format!(
            "\nnpm generation {generation} records the damaged copy, so a rollback to it is refused after the repair"
        ));
    }
    out
}

pub fn repair_json(outcome: &RepairOutcome) -> String {
    format!(
        "{{\"registry\":\"npm\",\"object\":\"{}\",\"status\":\"{}\",\"dry_run\":{},\"uploaded_bytes\":{},\"recorded_damaged\":{}}}",
        escape(&outcome.object),
        outcome.status.as_str(),
        outcome.dry_run,
        outcome.uploaded_bytes,
        packages(&outcome.recorded_damaged),
    )
}

const LISTED_GENERATIONS: usize = 5;

fn unit(registry: Registry) -> &'static str {
    if registry == Registry::Oci { "image" } else { "version" }
}

fn count(number: usize, thing: &str) -> String {
    format!("{number} {thing}{}", if number == 1 { "" } else { "s" })
}

/// The versions published here by name. The copies of an upstream registry are many, and a lockfile brings
/// them back, so they are only counted unless `all` is set.
fn listed(registry: Registry, versions: &Versions, all: bool) -> String {
    let upstream = match registry {
        Registry::Npm => "registry.npmjs.org",
        Registry::Pypi => "pypi.org",
        Registry::Oci => "other registries",
        _ => "crates.io",
    };
    let mut out: String = versions.native.iter().map(|version| format!("\n  {version}")).collect();
    if all {
        out.extend(versions.upstream.iter().map(|version| format!("\n  {version} (from {upstream})")));
    } else if !versions.upstream.is_empty() {
        out.push_str(&format!("\n  and {} from {upstream}", count(versions.upstream.len(), &format!("mirrored {}", unit(registry)))));
    }
    out
}

pub fn restore_human(outcome: &RestoreOutcome, verbose: bool) -> String {
    let RestoreOutcome { registry, promoted, generation, restored, missing, left_out, remaining, .. } = outcome;
    let name = registry.as_str();
    let uploaded = format!("{} ({} bytes)", count(outcome.uploaded_objects, "object"), outcome.uploaded_bytes);
    let versions = count(restored.len(), unit(*registry));
    let mut out = if outcome.published {
        format!("{name} published generation {generation} from the local state, uploaded {uploaded}\nBrought back {versions} of generation {promoted}:")
    } else {
        format!("{name} has no live generation. This machine promoted {promoted} last and can bring back {versions} of it:")
    };
    out.push_str(&listed(*registry, restored, verbose));
    if !missing.is_empty() {
        out.push_str(&format!(
            "\nCan't bring back {}, because no whole copy is left on this machine or in the store:{}",
            count(missing.len(), unit(*registry)),
            listed(*registry, missing, true)
        ));
    }
    if !left_out.is_empty() {
        out.push_str(&format!(
            "\nLeaves out {} that the local state holds but that generation {promoted} did not serve:{}",
            count(left_out.len(), unit(*registry)),
            listed(*registry, left_out, verbose)
        ));
    }
    if !outcome.index_complete {
        out.push_str(&format!(
            "\nThe index of {promoted} here comes from the download cache and may be cut short, so there may have been more versions."
        ));
    }
    if outcome.published {
        return out;
    }
    if remaining.contains(promoted) {
        out.push_str(&format!(
            "\nThe store still has the manifest of {promoted}. Try `stuff rollback {name} {promoted}` first: it brings the whole generation back."
        ));
    } else if !remaining.is_empty() {
        let shown = &remaining[..remaining.len().min(LISTED_GENERATIONS)];
        let more = match remaining.len() - shown.len() {
            0 => String::new(),
            more => format!(" and {more} more"),
        };
        out.push_str(&format!(
            "\nThe store still has the manifests of other generations: {}{more}. `stuff rollback {name} GENERATION` brings one back whole, and one may be newer than {promoted}.",
            shown.join(", ")
        ));
    }
    out.push_str(&format!(
        "\nNothing was published. Another machine may have promoted a later generation, which this one can't see.\nTo upload {uploaded} and make generation {generation} live, run:\n  stuff republish {name} --from-local-state --confirm {generation}"
    ));
    out
}

pub fn restore_json(outcome: &RestoreOutcome) -> String {
    let versions = |versions: &Versions| {
        format!("{{\"published\":{},\"mirrored\":{}}}", packages(&versions.native), packages(&versions.upstream))
    };
    format!(
        "{{\"registry\":\"{}\",\"status\":\"{}\",\"generation\":\"{}\",\"promoted_generation\":\"{}\",\"restored\":{},\"missing\":{},\"left_out\":{},\"index_complete\":{},\"remaining_generations\":{},\"uploaded_objects\":{},\"uploaded_bytes\":{}}}",
        outcome.registry.as_str(),
        if outcome.published { "published" } else { "planned" },
        escape(&outcome.generation),
        escape(&outcome.promoted),
        versions(&outcome.restored),
        versions(&outcome.missing),
        versions(&outcome.left_out),
        outcome.index_complete,
        packages(&outcome.remaining),
        outcome.uploaded_objects,
        outcome.uploaded_bytes,
    )
}

pub fn error(error: &PublishError) -> String {
    match error {
        PublishError::Tool { summary, output } => format!("stuff: {}:\n{output}", one_line(summary)),
        error => format!("stuff: {}", one_line(&error.to_string())),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::publish::Status;

    fn outcome(status: Status, dry_run: bool) -> Outcome {
        Outcome {
            registry: Registry::Cargo,
            status,
            generation: "0123456789abcdef01234567".to_string(),
            packages: vec!["demo@1.2.3".to_string()],
            dry_run,
            uploaded_objects: 5,
            uploaded_bytes: 1234,
            skipped_objects: 2,
        }
    }

    #[test]
    fn a_rebuild_plan_names_what_comes_back_what_does_not_and_how_to_publish_it() {
        let names = |names: &[&str]| names.iter().map(|name| name.to_string()).collect::<Vec<_>>();
        let mut outcome = RestoreOutcome {
            registry: Registry::Cargo,
            published: false,
            promoted: "gen-1".to_string(),
            generation: "gen-2".to_string(),
            restored: Versions { native: names(&["demo@1.0.0"]), upstream: names(&["serde@1.0.0"]) },
            missing: Versions { native: names(&["gone@1.0.0"]), upstream: Vec::new() },
            left_out: Versions { native: names(&["unserved@1.0.0"]), upstream: Vec::new() },
            index_complete: false,
            remaining: names(&["gen-0"]),
            uploaded_objects: 9,
            uploaded_bytes: 1234,
        };
        assert_eq!(
            restore_human(&outcome, false),
            "cargo has no live generation. This machine promoted gen-1 last and can bring back 2 versions of it:\n  \
             demo@1.0.0\n  \
             and 1 mirrored version from crates.io\n\
             Can't bring back 1 version, because no whole copy is left on this machine or in the store:\n  \
             gone@1.0.0\n\
             Leaves out 1 version that the local state holds but that generation gen-1 did not serve:\n  \
             unserved@1.0.0\n\
             The index of gen-1 here comes from the download cache and may be cut short, so there may have been more versions.\n\
             The store still has the manifests of other generations: gen-0. `stuff rollback cargo GENERATION` brings one back whole, and one may be newer than gen-1.\n\
             Nothing was published. Another machine may have promoted a later generation, which this one can't see.\n\
             To upload 9 objects (1234 bytes) and make generation gen-2 live, run:\n  \
             stuff republish cargo --from-local-state --confirm gen-2"
        );
        assert!(restore_human(&outcome, true).contains("\n  serde@1.0.0 (from crates.io)\n"));
        outcome.remaining = names(&["gen-0", "gen-1"]);
        assert!(restore_human(&outcome, false).contains("Try `stuff rollback cargo gen-1` first"));

        outcome.published = true;
        let text = restore_human(&outcome, false);
        assert!(text.starts_with("cargo published generation gen-2 from the local state"), "{text}");
        assert!(!text.contains("--confirm") && text.contains("gone@1.0.0"), "{text}");
        assert_eq!(
            restore_json(&outcome),
            "{\"registry\":\"cargo\",\"status\":\"published\",\"generation\":\"gen-2\",\"promoted_generation\":\"gen-1\",\
             \"restored\":{\"published\":[\"demo@1.0.0\"],\"mirrored\":[\"serde@1.0.0\"]},\
             \"missing\":{\"published\":[\"gone@1.0.0\"],\"mirrored\":[]},\
             \"left_out\":{\"published\":[\"unserved@1.0.0\"],\"mirrored\":[]},\
             \"index_complete\":false,\"remaining_generations\":[\"gen-0\",\"gen-1\"],\"uploaded_objects\":9,\"uploaded_bytes\":1234}"
        );

        outcome.registry = Registry::Oci;
        let text = restore_human(&outcome, false);
        assert!(text.contains("2 images of generation gen-1") && text.contains("1 mirrored image from other registries"), "{text}");
    }

    #[test]
    fn human_output_is_one_line_per_outcome() {
        assert_eq!(
            human(&outcome(Status::Published, false), false),
            "cargo published generation 0123456789abcdef01234567 uploaded 5 objects (1234 bytes), skipped 2 objects"
        );
        assert_eq!(
            human(&outcome(Status::Published, true), false),
            "cargo published (dry run) generation 0123456789abcdef01234567 uploaded 5 objects (1234 bytes), skipped 2 objects"
        );
        assert_eq!(
            human(&outcome(Status::Unchanged, false), false),
            "cargo unchanged generation 0123456789abcdef01234567 uploaded 5 objects (1234 bytes), skipped 2 objects"
        );
        assert!(!human(&outcome(Status::Published, false), false).contains('\n'));
    }

    #[test]
    fn json_output_is_a_stable_object() {
        assert_eq!(
            json(&outcome(Status::Published, false)),
            "{\"registry\":\"cargo\",\"status\":\"published\",\"generation\":\"0123456789abcdef01234567\",\"packages\":[\"demo@1.2.3\"],\"dry_run\":false,\"uploaded_objects\":5,\"uploaded_bytes\":1234,\"skipped_objects\":2,\"reason\":null}"
        );
        assert_eq!(
            json(&outcome(Status::Unchanged, true)),
            "{\"registry\":\"cargo\",\"status\":\"unchanged\",\"generation\":\"0123456789abcdef01234567\",\"packages\":[\"demo@1.2.3\"],\"dry_run\":true,\"uploaded_objects\":5,\"uploaded_bytes\":1234,\"skipped_objects\":2,\"reason\":null}"
        );
        assert_eq!(
            conflict_json(Registry::Oci, false, "remote current is 'a',\n expected \"b\""),
            "{\"registry\":\"oci\",\"status\":\"conflict\",\"generation\":null,\"packages\":[],\"dry_run\":false,\"uploaded_objects\":0,\"uploaded_bytes\":0,\"skipped_objects\":0,\"reason\":\"remote current is 'a', expected \\\"b\\\"\"}"
        );
    }

    #[test]
    fn errors_render_as_a_single_stderr_line() {
        assert_eq!(
            error(&PublishError::Conflict("current\nchanged".to_string())),
            "stuff: conflict: current changed"
        );
        assert_eq!(
            error(&PublishError::Transport("boom".to_string())),
            "stuff: transport: boom"
        );
    }

    #[test]
    fn the_output_of_a_failed_program_keeps_its_lines() {
        let failed = PublishError::Tool {
            summary: "cargo publish demo failed".to_string(),
            output: "error[E0425]: cannot find function\n --> src/lib.rs:1:20".to_string(),
        };
        assert_eq!(
            error(&failed),
            "stuff: cargo publish demo failed:\nerror[E0425]: cannot find function\n --> src/lib.rs:1:20"
        );
    }
}
