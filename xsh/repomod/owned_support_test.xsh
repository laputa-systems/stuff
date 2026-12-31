##! Offline fixtures for owned-tool support.
use owned_support
use ownedpolicy

const header = "version = 1\nmaintainer = 'Joshua Li'\nprocedure = 'https://example.invalid'\nowners = ['acme']\ninstall_manifest = 'state.json'\n"
const policy_text = "[producers.'acme/tool'.commands]\ntool = { help = { source = 'src/help.rs', test = 'tests/help.rs' } }\n[not_applicable]\n'acme/site' = 'web application'\n"

proc write(root: Path, name: Str, content: Str) {
  let target = root / name
  target.parent().mkdir()
  target.write(content)
}

test coverage_and_exemptions [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let policy = ownedpolicy.check(header + policy_text)?
  let missing = owned_support.check(root, "acme/new", ["tool", "fork"], policy)?
  assert missing.len() == 1 and missing[0].message == "missing owned-tool coverage: declare its commands or a not_applicable reason"
  assert owned_support.check(root, "acme/lib", ["library"], policy)?.is_empty()
  assert owned_support.check(root, "other/tool", ["tool"], policy)?.is_empty()
  assert owned_support.check(root, "acme/site", ["app"], policy)?.is_empty()
  assert owned_support.check(root, "acme/site", ["build"], policy)?.len() == 1
}

test help_identity [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let policy = ownedpolicy.check(header + policy_text)?
  let missing = owned_support.check(root, "acme/tool", ["tool"], policy)?
  assert missing.len() == 2 and "source does not exist" in missing[0].message
  write(root, "src/help.rs", "Maintained by Joshua Li: https://github.com/acme/tool-old\n")
  write(root, "tests/help.rs", "https://github.com/acme/tool-old\n")
  let bad = owned_support.check(root, "acme/tool", ["tool"], policy)?
  assert bad.len() == 2 and "acme/tool-old instead of acme/tool" in bad[0].message
  write(
    root,
    "src/help.rs",
    "café\nMaintained by Joshua Li: <a href=\"https://github.com/acme/tool\">https://github.com/acme/tool</a>\n",
  )
  write(root, "tests/help.rs", "https://github.com/acme/tool.git\n")
  assert owned_support.check(root, "acme/tool", ["tool"], policy)?.is_empty()
  write(
    root,
    "src/help.rs",
    "Maintained by Joshua Li: <a href=\"https://github.com/acme/other\">https://github.com/acme/tool</a>\n",
  )
  assert owned_support.check(root, "acme/tool", ["tool"], policy)?.len() == 1
}

test help_tracker_destination [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let policy = ownedpolicy.check(header + policy_text)?
  let identity = "Maintained by Joshua Li: https://github.com/acme/tool\n"
  write(root, "tests/help.rs", "https://github.com/acme/tool\n")
  write(root, "src/help.rs", identity + "Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\n")
  let missing = owned_support.check(root, "acme/tool", ["tool"], policy)?
  assert missing.len() == 1 and missing[0].message == "tool: help names TODO.md but the repository has no TODO.md"
  write(root, "TODO.md", "backlog\n")
  assert owned_support.check(root, "acme/tool", ["tool"], policy)?.is_empty()
  (root / "TODO.md").remove()
  write(root, "src/help.rs", identity + "Bugs and features: follow that repository's AGENTS.md or use its issue tracker.\nconst LEGACY_TRACKER = \"TODO.md\";\n")
  assert owned_support.check(root, "acme/tool", ["tool"], policy)?.is_empty()
}

test warnings_and_manifest_links [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let policy = ownedpolicy.check(
    header + "[producers.'acme/tool']\nupstream = 'old/tool'\n[producers.'acme/tool'.commands]\ntool = { gap = 'later' }\n[not_applicable]\n",
  )?
  write(root, "Cargo.toml", "[package]\nrepository = 'https://github.com/old/tool'\n")
  write(root, "package.json", "{\"repository\":{\"url\":\"git+https://github.com/wrong/tool.git\"}}")
  let rows = owned_support.check(root, "acme/tool", ["tool"], policy)?
  assert rows.len() == 2 and rows[0].severity == "warning"
  assert rows[1].message == "repository link names wrong/tool, not the maintained acme/tool or the declared upstream old/tool"
}

test installer_and_commands [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let source = "[producers.'acme/usr']\ninstaller = 'sync'\nbin = ['bin', 'missing']\n[producers.'acme/usr'.commands]\ntodo = { exempt = 'fixture' }\n[producers.'acme/tool'.commands]\ntool = { gap = 'x' }\n[not_applicable]\n"
  let policy = ownedpolicy.check(header + source)?
  write(root, "sync/tools.json", "[\"acme/tool\", \"https://github.com/acme/renamed/releases\"]")
  (root / "bin").mkdir()
  (root / "bin/stray").write("#!/bin/sh\n", mode: 0o755)
  (root / "bin/data").write("data", mode: 0o644)
  let rows = owned_support.check(root, "acme/usr", ["config"], policy)?
  assert [row.message for row in rows] == [
    "declared command todo is not a tracked executable",
    "tracked executable stray is not declared under producers.acme/usr.commands",
    "declared command directory does not exist",
    "installs acme/renamed, which has no owned-tools producer; a renamed or uncatalogued repository must use its maintained name",
  ]
}

test symlinks_and_invalid_manifests [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let policy = ownedpolicy.check(header + policy_text)?
  write(root, "real", "Maintained by Joshua Li: https://github.com/acme/tool")
  (root / "src").mkdir()
  (root / "src/help.rs").symlink(to: root / "real")
  write(root, "tests/help.rs", "https://github.com/acme/tool")
  write(root, "Cargo.toml", "[broken")
  write(root, "package.json", "not-json")
  let rows = owned_support.check(root, "acme/tool", ["tool"], policy)?
  assert rows.len() == 1 and rows[0].message == "tool: declared help source does not exist"
}

test unreadable_installer_suppresses_consumer_checks [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let policy = ownedpolicy.check(
    header + "[producers.'acme/usr']\ninstaller = 'sync'\nbin = ['missing']\n[producers.'acme/usr'.commands]\nusr = { exempt = 'fixture' }\n[not_applicable]\n",
  )?
  let rows = owned_support.check(root, "acme/usr", ["config"], policy)?
  assert rows.len() == 1 and rows[0].kind == "operational" and "cannot read installer: sync is not a directory" in rows[0].message
}
