#![forbid(unsafe_code)]

use std::io::Read as _;
use std::path::Path;
use std::process::Command;

struct Output {
    code: i32,
    stdout: String,
    stderr: String,
}

fn stuff(args: &[&str]) -> Output {
    let output = Command::new(env!("CARGO_BIN_EXE_stuff")).args(args).output().unwrap();
    Output {
        code: output.status.code().unwrap(),
        stdout: String::from_utf8(output.stdout).unwrap(),
        stderr: String::from_utf8(output.stderr).unwrap(),
    }
}

fn ok(args: &[&str]) -> String {
    let output = stuff(args);
    assert_eq!(output.code, 0, "stuff {args:?}: {}", output.stderr);
    output.stdout
}

fn write_catalog(dir: &Path, generation: &str, packages: &str) {
    std::fs::create_dir_all(dir).unwrap();
    std::fs::write(
        dir.join("catalog.json"),
        format!(r#"{{"schema_version":1,"registry":"npm","generation":"{generation}","packages":[{packages}]}}"#),
    )
    .unwrap();
}

fn package(name: &str, latest: &str, versions: &[(&str, bool)]) -> String {
    let versions: Vec<String> = versions
        .iter()
        .map(|(version, yanked)| format!(r#"{{"version":"{version}","yanked":{yanked}}}"#))
        .collect();
    format!(r#"{{"name":"{name}","source":null,"latest":"{latest}","versions":[{}]}}"#, versions.join(","))
}

#[test]
fn local_catalogs_list_search_diff_and_render() {
    let work = tempfile::tempdir().unwrap();
    let (before, after) = (work.path().join("before"), work.path().join("after"));
    write_catalog(
        &before,
        "g1",
        &[package("alpha", "1.0.0", &[("1.0.0", false)]), package("gone", "1.0.0", &[("1.0.0", false)])].join(","),
    );
    write_catalog(
        &after,
        "g2",
        &[
            package("alpha", "1.1.0", &[("1.0.0", true), ("1.1.0", false)]),
            package("beta", "2.0.0", &[("2.0.0", false)]),
        ]
        .join(","),
    );
    let (before_arg, after_arg) = (before.to_str().unwrap(), after.to_str().unwrap());

    assert_eq!(
        ok(&["ls", "--npm-dir", before_arg]),
        "REGISTRY PACKAGE                  SOURCE    VERSIONS LATEST\n\
         npm      alpha                    -         1        1.0.0\n\
         npm      gone                     -         1        1.0.0\n\
         \n\
         2 packages · 2 versions\n"
    );
    let versions = ok(&["ls", "--npm-dir", after_arg, "--versions"]);
    assert!(versions.contains("1.0.0 (yanked)\n"), "{versions}");
    assert!(versions.contains("1.1.0 (latest)\n"), "{versions}");
    let json = ok(&["ls", "--npm-dir", before_arg, "--json"]);
    assert!(json.starts_with("{\"catalogs\":[{") && json.contains("\"generation\": \"g1\""), "{json}");

    let found = ok(&["search", "ALP", "--npm-dir", after_arg]);
    assert!(found.contains("alpha") && !found.contains("beta"), "{found}");
    assert_eq!(ok(&["search", "zzz", "--npm-dir", after_arg]), "no packages match 'zzz'\n");
    let mixed = work.path().join("mixed");
    write_catalog(&mixed, "g3", &package("Gamma-Tool", "3.0.0", &[("3.0.0", false)]));
    assert!(ok(&["search", "gamma", "--npm-dir", mixed.to_str().unwrap()]).contains("Gamma-Tool"));

    assert_eq!(
        ok(&["diff", before_arg, after_arg]),
        "added package beta\nremoved package gone\nadded alpha 1.1.0\nyanked alpha 1.0.0\nlatest alpha: 1.0.0 -> 1.1.0\n"
    );
    assert_eq!(
        ok(&["diff", before_arg, after_arg, "--json"]),
        "{\"added_packages\":[{\"name\":\"beta\",\"source\":null}],\"removed_packages\":[{\"name\":\"gone\",\"source\":null}],\"changed\":[{\"name\":\"alpha\",\"source\":null,\"added_versions\":[\"1.1.0\"],\"removed_versions\":[],\"yanked_now\":[\"1.0.0\"],\"unyanked_now\":[],\"latest_before\":\"1.0.0\",\"latest_after\":\"1.1.0\"}]}\n"
    );
    assert_eq!(ok(&["diff", before_arg, before_arg]), "no changes (g1 -> g1)\n");

    let page = work.path().join("index.html");
    let llms = work.path().join("llms.txt");
    assert_eq!(
        ok(&["render", "--npm-dir", after_arg, "--output", page.to_str().unwrap()]),
        format!("rendered 1 catalogs to {}\n", page.display())
    );
    ok(&["render", "--npm-dir", after_arg, "--output", llms.to_str().unwrap()]);
    let html = std::fs::read_to_string(&page).unwrap();
    assert!(html.contains("<html") && html.contains("alpha") && html.contains("beta"), "{html}");
    let text = std::fs::read_to_string(&llms).unwrap();
    assert!(text.starts_with("# stuff registries") && text.contains("`beta`"), "{text}");
}

#[test]
fn failures_map_to_the_documented_exit_codes() {
    let work = tempfile::tempdir().unwrap();
    let broken = work.path().join("broken");
    std::fs::create_dir_all(&broken).unwrap();
    std::fs::write(broken.join("catalog.json"), "{").unwrap();
    let healthy = work.path().join("healthy");
    write_catalog(&healthy, "g1", &package("alpha", "1.0.0", &[("1.0.0", false)]));
    let (broken_arg, healthy_arg) = (broken.to_str().unwrap(), healthy.to_str().unwrap());
    let missing = work.path().join("missing");

    for args in [
        vec!["bogus"],
        vec!["ls", "--registry", "bogus"],
        vec!["ls", "extra"],
        vec!["search"],
        vec!["diff", healthy_arg],
        vec!["render", "--npm-dir", healthy_arg],
        vec!["doctor", "--remote"],
        vec!["ls", "--npm-dir", missing.to_str().unwrap()],
    ] {
        let output = stuff(&args);
        assert_eq!(output.code, 2, "{args:?}: {}", output.stderr);
        assert!(output.stderr.starts_with("stuff: "), "{}", output.stderr);
    }

    let corrupt = stuff(&["ls", "--npm-dir", broken_arg]);
    assert_eq!(corrupt.code, 3, "{}", corrupt.stderr);
    assert!(corrupt.stderr.starts_with("stuff: corrupt: "), "{}", corrupt.stderr);

    let failed = stuff(&["doctor", "--npm-dir", broken_arg]);
    assert_eq!(failed.code, 1, "{}", failed.stderr);
    assert!(failed.stdout.contains("FAIL: catalog load"), "{}", failed.stdout);
    let incomplete = stuff(&["doctor", "--npm-dir", healthy_arg]);
    assert_eq!(incomplete.code, 1);
    assert!(incomplete.stdout.contains("ok: npm catalog"), "{}", incomplete.stdout);
}

#[test]
fn a_filtered_registry_without_a_source_is_refused_instead_of_fetching_production() {
    let work = tempfile::tempdir().unwrap();
    let local = work.path().join("local");
    write_catalog(&local, "g1", &package("alpha", "1.0.0", &[("1.0.0", false)]));
    let local_arg = local.to_str().unwrap();

    for command in ["ls", "search"] {
        let mut args = vec![command];
        if command == "search" {
            args.push("alpha");
        }
        args.extend(["--npm-dir", local_arg, "--registry", "cargo"]);
        let refused = stuff(&args);
        assert_eq!(refused.code, 2, "{args:?}: {}", refused.stderr);
        assert!(refused.stderr.contains("cargo has no local source"), "{}", refused.stderr);
        assert!(refused.stderr.contains("--cargo-dir") && refused.stderr.contains("--cargo-base"), "{}", refused.stderr);
    }

    let explicit = stuff(&["ls", "--npm-dir", local_arg, "--registry", "cargo", "--cargo-base", "http://127.0.0.1:1"]);
    assert_ne!(explicit.code, 2, "{}", explicit.stderr);
    assert!(!explicit.stderr.contains("no local source"), "{}", explicit.stderr);
}

#[test]
fn primary_help_names_the_maintained_repository_and_other_output_does_not() {
    let help = ok(&["--help"]);
    assert!(help.starts_with("stuff\n"));
    assert!(help.contains("Bugs and features: follow that repository's AGENTS.md or use its issue tracker.\n"));
    assert!(help.contains("\nMaintained by Joshua Li: https://github.com/laputa-systems/stuff\n"));
    assert!(help.ends_with("owned-tools.md\n"));
    let work = tempfile::tempdir().unwrap();
    let dir = work.path().join("owned-help");
    write_catalog(&dir, "g1", &package("left-pad", "1.0.0", &[("1.0.0", false)]));
    let catalog = dir.join("catalog.json");
    let catalog = catalog.to_str().unwrap();
    let diff = ok(&["diff", catalog, catalog, "--json"]);
    assert!(!diff.contains("Maintained by"));
    let error = stuff(&["unknown-command"]);
    assert_ne!(error.code, 0);
    assert!(error.stderr.contains("|preflight|"));
    assert!(!error.stderr.contains("Maintained by"));
}

fn on_a_terminal(args: &[&str]) -> String {
    use rustix::pty::{OpenptFlags, grantpt, openpt, ptsname, unlockpt};
    let controller = openpt(OpenptFlags::RDWR | OpenptFlags::NOCTTY).unwrap();
    grantpt(&controller).unwrap();
    unlockpt(&controller).unwrap();
    let name = ptsname(&controller, Vec::new()).unwrap();
    let terminal = std::fs::File::options().read(true).write(true).open(name.to_str().unwrap()).unwrap();
    let reader = std::thread::spawn(move || {
        let mut shown = Vec::new();
        let _ = std::fs::File::from(controller).read_to_end(&mut shown);
        shown
    });
    assert!(Command::new(env!("CARGO_BIN_EXE_stuff")).args(args).stdout(terminal).status().unwrap().success());
    String::from_utf8(reader.join().unwrap()).unwrap().replace("\r\n", "\n")
}

#[test]
fn version_names_the_build_and_adds_the_maintainer_only_on_a_terminal() {
    for selector in ["--version", "version"] {
        let line = ok(&[selector]);
        assert!(line.starts_with("stuff 0.1.0 (") && line.ends_with(")\n") && line.lines().count() == 1, "{line}");
        assert_eq!(on_a_terminal(&[selector]), format!("{line}\n{}", stuff::cli::OWNED_TOOL_FOOTER));
    }
    assert_eq!(stuff::cli::version_text(Some("4dbd0ed5adb1"), false), "stuff 0.1.0 (git 4dbd0ed5adb1)\n");
    assert_eq!(stuff(&["--version", "extra"]).code, 2);
}

#[test]
fn built_help_is_complete_offline_and_examples_parse() {
    let top = stuff(&["--help"]);
    assert_eq!(top.code, 0);
    assert!(top.stderr.is_empty());
    assert_eq!(stuff(&["-h"]).stdout, top.stdout);
    let bare = stuff(&[]);
    assert_eq!(bare.code, 0);
    assert!(bare.stderr.is_empty());
    assert_eq!(bare.stdout, top.stdout);
    let footer = stuff::cli::OWNED_TOOL_FOOTER;
    assert_eq!(top.stdout.matches(footer).count(), 1);
    assert!(top.stdout.ends_with(footer));
    let commands = [
        "ls", "search", "diff", "doctor", "preflight", "render", "publish", "publish cargo",
        "publish npm", "publish pypi", "publish oci", "publish mirror", "republish", "rollback", "repair",
        "credentials", "lock-path",
    ];
    for command in commands {
        assert!(top.stdout.contains(&format!("  stuff {command} ")), "missing {command}");
        let words: Vec<&str> = command.split_whitespace().collect();
        for flag in ["-h", "--help"] {
            let mut args = words.clone();
            args.push(flag);
            let result = stuff(&args);
            assert_eq!(result.code, 0, "{args:?}: {}", result.stderr);
            assert!(result.stderr.is_empty());
            assert!(result.stdout.contains(&format!("stuff {command} ")));
            assert!(!result.stdout.contains(footer));
        }
    }
    for option in ["--registry", "--versions", "--json", "--sample-artifacts", "--expected-generation", "--output", "--cargo-base", "--npm-base", "--pypi-base", "--oci-base", "--mirror-base", "--cargo-dir", "--npm-dir", "--pypi-dir", "--oci-dir", "--mirror-dir", "-p NAME", "--manifest-path", "--lockfile", "--project", "--tarball", "--allow-sdist", "--wheel", "--built-wheel", "--image", "--layout", "--repository", "--tag", "--inventory", "--lock", "--manifest", "--allow-drops", "--original", "--dry-run", "--verbose"] {
        assert!(top.stdout.contains(option), "missing {option}");
    }
    let examples = top.stdout.split_once("Examples:\n").unwrap().1.split_once("\n\n").unwrap().0;
    let mut count = 0;
    for line in examples.lines() {
        let mut words = line.split_whitespace();
        assert_eq!(words.next(), Some("stuff"));
        let args: Vec<String> = words.map(str::to_owned).collect();
        stuff::cli::parse_args(&args).unwrap_or_else(|error| panic!("{line}: {error}"));
        count += 1;
    }
    assert_eq!(count, commands.len());
    assert!(examples.lines().any(|line| line.trim() == "stuff preflight publish-cargo --json"));
}

/// More output than a pipe holds, so the command always meets the closed end.
fn write_long_catalog(dir: &Path) {
    let packages: Vec<String> =
        (0..3000).map(|index| package(&format!("package-{index:04}"), "1.0.0", &[("1.0.0", false)])).collect();
    write_catalog(dir, "g1", &packages.join(","));
}

#[test]
fn a_reader_that_stops_early_is_no_failure() {
    let work = tempfile::tempdir().unwrap();
    write_long_catalog(work.path());
    let dir = work.path().to_str().unwrap();
    for args in [&["ls", "--npm-dir", dir][..], &["ls", "--npm-dir", dir, "--json"], &["search", "package", "--npm-dir", dir]] {
        let mut child = Command::new(env!("CARGO_BIN_EXE_stuff"))
            .args(args)
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        let mut first = [0; 8];
        child.stdout.take().unwrap().read_exact(&mut first).unwrap();
        let output = child.wait_with_output().unwrap();
        assert_eq!(String::from_utf8(output.stderr).unwrap(), "", "stuff {args:?}");
        assert_eq!(output.status.code(), Some(0), "stuff {args:?}");
    }
}

#[cfg(target_os = "linux")]
#[test]
fn output_that_cannot_be_written_is_an_error() {
    let work = tempfile::tempdir().unwrap();
    write_long_catalog(work.path());
    let full = std::fs::OpenOptions::new().write(true).open("/dev/full").unwrap();
    let output = Command::new(env!("CARGO_BIN_EXE_stuff"))
        .args(["ls", "--npm-dir", work.path().to_str().unwrap()])
        .stdout(full)
        .output()
        .unwrap();
    assert_eq!(
        String::from_utf8(output.stderr).unwrap(),
        "stuff: could not write the output: No space left on device (os error 28)\n"
    );
    assert_eq!(output.status.code(), Some(1));
}

/// Serves the files of `root` over loopback HTTP and answers 404 for the rest.
fn serve(root: &Path) -> String {
    use std::io::{BufRead as _, BufReader, Write as _};
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let root = root.to_path_buf();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let mut stream = stream.unwrap();
            let mut lines = BufReader::new(stream.try_clone().unwrap()).lines();
            let request = lines.next().unwrap().unwrap();
            while lines.next().is_some_and(|line| !line.unwrap().is_empty()) {}
            let path = request.split(' ').nth(1).unwrap().trim_start_matches('/').to_string();
            let (status, body) = match std::fs::read(root.join(path)) {
                Ok(body) => ("200 OK", body),
                Err(_) => ("404 Not Found", Vec::new()),
            };
            let head = format!("HTTP/1.1 {status}\r\ncontent-length: {}\r\nconnection: close\r\n\r\n", body.len());
            stream.write_all(head.as_bytes()).and_then(|()| stream.write_all(&body)).unwrap();
        }
    });
    base
}

/// A port that nothing listens on.
const CLOSED: &str = "http://127.0.0.1:1";

#[test]
fn doctor_checks_the_other_registries_when_one_does_not_answer() {
    let work = tempfile::tempdir().unwrap();
    let catalog = package("alpha", "1.0.0", &[("1.0.0", false)]);
    write_catalog(&work.path().join("npm/current"), "g1", &catalog);
    write_catalog(&work.path().join("npm/generations/g1"), "g1", &catalog);
    let npm = format!("{}/npm", serve(work.path()));
    let checked = stuff(&[
        "doctor", "--cargo-base", CLOSED, "--npm-base", &npm, "--pypi-base", CLOSED, "--oci-base", CLOSED, "--mirror-base", CLOSED,
    ]);
    assert_eq!(checked.code, 1, "{}", checked.stderr);
    for name in ["cargo", "pypi", "oci", "mirror"] {
        assert!(checked.stdout.contains(&format!("FAIL: catalog load — {name}: ")), "{name}: {}", checked.stdout);
    }
    assert!(checked.stdout.contains("ok: npm immutable catalog"), "{}", checked.stdout);
}

#[test]
fn doctor_takes_an_empty_registry() {
    let work = tempfile::tempdir().unwrap();
    for directory in ["current", "generations/g1"] {
        write_catalog(&work.path().join(directory), "g1", "");
    }
    let base = serve(work.path());
    assert_eq!(
        ok(&["doctor", "--registry", "npm", "--npm-base", &base]).lines().take(3).collect::<Vec<_>>(),
        [
            "ok: npm catalog — generation g1: 0 packages",
            "ok: npm immutable catalog — generations/g1/catalog.json matches",
            "ok: npm endpoints — empty catalog: nothing further to check",
        ]
    );
}

#[test]
fn ls_and_search_show_the_registries_that_answer() {
    let work = tempfile::tempdir().unwrap();
    write_catalog(&work.path().join("npm/current"), "g1", &package("alpha", "1.0.0", &[("1.0.0", false)]));
    let npm = format!("{}/npm", serve(work.path()));
    let bases = ["--cargo-base", CLOSED, "--npm-base", &npm, "--pypi-base", CLOSED, "--oci-base", CLOSED, "--mirror-base", CLOSED];
    for command in [&["ls"][..], &["search", "alp"]] {
        let listed = stuff(&[command, &bases].concat());
        assert_eq!(listed.code, 6, "{command:?}: {}", listed.stderr);
        assert!(listed.stdout.contains("npm      alpha"), "{command:?}: {}", listed.stdout);
        assert_eq!(listed.stderr.lines().count(), 4, "{command:?}: {}", listed.stderr);
        // A reader of the JSON sees every selected registry or none.
        let json = stuff(&[command, &bases, &["--json"]].concat());
        assert_eq!((json.code, json.stdout.as_str()), (6, ""), "{command:?}: {}", json.stderr);
    }
    let missing = stuff(&[&["search", "zzz"][..], &bases].concat());
    assert_eq!((missing.code, missing.stdout.as_str()), (6, "no packages match 'zzz'\n"), "{}", missing.stderr);
}

#[test]
fn a_yanked_latest_version_is_marked() {
    let work = tempfile::tempdir().unwrap();
    write_catalog(work.path(), "g1", &package("alpha", "1.1.0", &[("1.1.0", true), ("1.0.0", true)]));
    let dir = work.path().to_str().unwrap();
    assert!(ok(&["ls", "--npm-dir", dir]).contains(" 2        1.1.0 (yanked)\n"));
    let versions = ok(&["ls", "--npm-dir", dir, "--versions"]);
    assert!(versions.contains(" 1.1.0 (latest, yanked)\n") && versions.contains(" 1.0.0 (yanked)\n"), "{versions}");
}

#[test]
fn search_takes_the_other_spellings_of_a_crate_or_project() {
    let work = tempfile::tempdir().unwrap();
    for (registry, name) in [("cargo", "serde_json"), ("pypi", "ruamel-yaml-clib"), ("npm", "is-odd")] {
        write_catalog(&work.path().join(registry), "g1", &package(name, "1.0.0", &[("1.0.0", false)]));
        let file = work.path().join(registry).join("catalog.json");
        std::fs::write(&file, std::fs::read_to_string(&file).unwrap().replace("\"npm\"", &format!("\"{registry}\""))).unwrap();
    }
    let dir = |registry: &str| work.path().join(registry).to_str().unwrap().to_string();
    let found = |registry: &str, query: &str| !ok(&["search", query, &format!("--{registry}-dir"), &dir(registry)]).starts_with("no packages");
    assert!(found("cargo", "serde-json") && found("cargo", "serde_json"));
    assert!(found("pypi", "ruamel.yaml") && found("pypi", "Ruamel_YAML"));
    // npm keeps names apart that differ in these characters.
    assert!(found("npm", "is-odd") && !found("npm", "is_odd"));
}

#[test]
fn diff_lists_versions_in_version_order() {
    let work = tempfile::tempdir().unwrap();
    let (before, after) = (work.path().join("before"), work.path().join("after"));
    write_catalog(&before, "g1", &package("alpha", "1.8.0", &[("1.8.0", false)]));
    write_catalog(&after, "g2", &package("alpha", "1.10.0", &[("1.10.0", false), ("1.9.0", false), ("1.8.0", false)]));
    assert_eq!(
        ok(&["diff", before.to_str().unwrap(), after.to_str().unwrap()]),
        "added alpha 1.9.0\nadded alpha 1.10.0\nlatest alpha: 1.8.0 -> 1.10.0\n"
    );
}

#[cfg(unix)]
#[test]
fn a_site_is_found_through_its_current_link_and_from_inside_a_generation() {
    let work = tempfile::tempdir().unwrap();
    let generation = work.path().join("generations/g1");
    let tarball = b"tarball";
    write_catalog(&generation, "g1", &package("alpha", "1.0.0", &[("1.0.0", false)]));
    std::os::unix::fs::symlink("generations/g1", work.path().join("current")).unwrap();
    let digest: String = <sha2::Sha512 as sha2::Digest>::digest(tarball).iter().map(|byte| format!("{byte:02x}")).collect();
    std::fs::create_dir(work.path().join("tarballs")).unwrap();
    std::fs::write(work.path().join(format!("tarballs/{digest}.tgz")), tarball).unwrap();
    std::fs::write(generation.join("manifest.json"), format!(r#"{{"artifacts":[{{"artifact":{{"sha512":"{digest}"}}}}]}}"#)).unwrap();
    for (directory, path) in [(work.path(), "current"), (&generation, "."), (&generation, "catalog.json")] {
        let checked = Command::new(env!("CARGO_BIN_EXE_stuff"))
            .args(["doctor", "--npm-dir", path, "--sample-artifacts"])
            .current_dir(directory)
            .output()
            .unwrap();
        let stdout = String::from_utf8(checked.stdout).unwrap();
        assert!(stdout.contains(&format!("tarballs/{digest}.tgz hash matches")), "{path}: {stdout}{}", String::from_utf8_lossy(&checked.stderr));
    }
}

#[cfg(unix)]
#[test]
fn text_that_is_not_utf_8_stops_only_the_argument_that_holds_it() {
    use std::os::unix::ffi::OsStrExt as _;
    let work = tempfile::tempdir().unwrap();
    write_catalog(work.path(), "g1", &package("alpha", "1.0.0", &[("1.0.0", false)]));
    let odd = std::ffi::OsStr::from_bytes(b"\xff");
    let run = |dir: &std::ffi::OsStr| {
        Command::new(env!("CARGO_BIN_EXE_stuff")).args(["ls", "--npm-dir"]).arg(dir).env("STUFF_TEST_ODD", odd).output().unwrap()
    };
    let listed = run(work.path().as_os_str());
    assert_eq!(listed.status.code(), Some(0), "{}", String::from_utf8_lossy(&listed.stderr));
    let refused = run(odd);
    assert_eq!(refused.status.code(), Some(2));
    assert_eq!(String::from_utf8(refused.stderr).unwrap(), "stuff: usage: argument is not UTF-8: \u{fffd}\n");
}
