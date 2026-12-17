##! Shell portability policy and source-position checks.
use command_scan
use command_surface
use shell_portability

const policy = """
  version = 1
  [[rule]]
  commands = ["shasum"]
  use = "sha256sum"
  [[rule]]
  commands = ["echo"]
  options = ["-e", "-n"]
  letters = "enE"
  use = "printf"
  [[rule]]
  commands = ["grep"]
  options = ["-P", "--perl-regexp"]
  patterns = ['\\\\[sw+?|]']
  use = "grep -E"
  [[rule]]
  commands = ["sysctl"]
  options = ["-n hw.ncpu"]
  use = "getconf"
  """

pure site(name: Str, args: List[Str], path = "tool.sh", kind = "shell", line = 1) -> command_scan.CallSite {
  command_scan.CallSite(path:, kind:, line:, name:, arguments: args)
}

pure file(path: Str, kind: Str, text: Str) -> command_surface.SurfaceFile {
  command_surface.SurfaceFile(path:, kind:, text:)
}

test flags_and_boundaries {
  let sites = [
    site("shasum", []),
    site("echo", ["-en"]),
    site("echo", ["-name"]),
    site("grep", ["--", "-P"]),
    site("grep", ["--perl-regexp=x"]),
    site("sysctl", ["-n", "hw.ncpu"]),
  ]
  let rows = shell_portability.evaluate_text("acme/demo", policy, [], sites)?
  assert rows.len() == 5
  assert [row.message for row in rows if "echo -e " in row.message].len() == 1
  assert [row.message for row in rows if "echo -n " in row.message].len() == 1
  assert [row.message for row in rows if "grep --perl-regexp " in row.message].len() == 1
}

test platform_and_workflow_exemptions {
  let text = """
    jobs:
      fixed:
        runs-on: ubuntu-latest
        steps:
          - run: |
              shasum x
      matrix:
        runs-on: \${{ matrix.os }}
        steps:
          - run: shasum y
      multi:
        runs-on: [ubuntu-latest, macos-latest]
        steps:
          - run: shasum z

    """
  let path = ".github/workflows/ci.yml"
  let files = [file(path, "workflow", text), file("Dockerfile", "dockerfile", ""), file("darwin/x.sh", "shell", "")]
  let sites = [
    site("shasum", [], path:, kind: "workflow", line: 6),
    site("shasum", [], path:, kind: "workflow", line: 10),
    site("shasum", [], path:, kind: "workflow", line: 14),
    site("shasum", [], path: "Dockerfile", kind: "dockerfile"),
    site("shasum", [], path: "darwin/x.sh"),
  ]
  let rows = shell_portability.evaluate_text("acme/demo", policy, files, sites)?
  assert rows.len() == 2
  assert rows[0].line == 10 and rows[1].line == 14
}

test rejects_bad_policy {
  assert shell_portability.evaluate_text("acme/demo", "version = 1\n", [], []) is Err(_)
  assert shell_portability.evaluate_text("acme/demo", "version = 1\n[[rule]]\ncommands = ['x']\nuse = ''\n", [], []) is Err(_)
}

test check_uses_policy_and_scanner [fs, process, env, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let fleet = base / "fleet"
  let root = base / "project"
  root.mkdir()
  (fleet / "policy").mkdir()
  (fleet / "policy/shell-portability.toml").write(policy)
  (fleet / "policy/command-baseline.toml").write("ast_grep_version = '1.0'\ncommands = ['shasum']\n")
  let catalog = fleet / "catalog.toml"
  catalog.write(
    "version = 4\n[workspace]\nroot = '/tmp'\npersonal_owner = 'acme'\n[repos.acme]\ndemo = ['tool']\n[overrides]\n",
  )
  let scanner = base / "ast-grep"
  scanner.write(
    "#!/bin/sh\nif [ \"$1\" = --version ]; then printf 'ast-grep 1.0\\n'; else printf '%s' '[{\"text\":\"shasum\",\"range\":{\"byteOffset\":{\"start\":0},\"start\":{\"column\":0}},\"lines\":\"shasum x\"}]'; fi\n",
    mode: 0o755,
  )
  (root / "test.sh").write("shasum x\n")
  let rows = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) {
    shell_portability.check(root, "acme/demo")?
  }?
  assert rows.len() == 1 and rows[0].file == "test.sh" and rows[0].line == 1
  assert rows[0].message == "shasum is not portable in shared shell; sha256sum"
  let exemption = "\n[exempt.\"acme/demo\"]\nreason = 'legacy'\nreassess = 'later'\npaths = ['test.*']\n"
  (fleet / "policy/shell-portability.toml").write(policy + exemption)
  let covered = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) {
    shell_portability.check(root, "acme/demo")?
  }?
  assert covered.is_empty()
  (root / "other.sh").write("shasum x\n")
  let partial = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) {
    shell_portability.check(root, "acme/demo")?
  }?
  assert partial.len() == 1 and partial[0].file == "other.sh"
  (root / "other.sh").remove()
  (fleet / "policy/shell-portability.toml").write(policy + exemption.replace("test.*", with: "other/*"))
  let stale = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) {
    shell_portability.check(root, "acme/demo")?
  }?
  assert stale.len() == 2 and "stale exemption" in stale[1].message
  let whole = "\n[exempt.\"acme/demo\"]\nreason = 'legacy'\nreassess = 'later'\n"
  (fleet / "policy/shell-portability.toml").write(policy + whole)
  let suppressed = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) {
    shell_portability.check(root, "acme/demo")?
  }?
  assert suppressed.is_empty()
  (root / "test.sh").remove()
  let unused = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) {
    shell_portability.check(root, "acme/demo")?
  }?
  assert unused.len() == 1 and "stale exemption" in unused[0].message
  assert "matches no shell-portability finding" in unused[0].message
  (fleet / "policy/shell-portability.toml").write(policy + whole.replace("acme/demo", with: "acme/unknown"))
  let unknown = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) {
    shell_portability.check(root, "acme/demo")?
  }?
  assert unknown.len() == 1 and "exempt.acme/unknown is not an active catalog repository" in unknown[0].message
}

test committed_policy_cases [fs, error] {
  let source = p"fleet/policy/shell-portability.toml".read_text()?
  let forbidden = [
    site("shasum", ["-a", "256"]),
    site("grep", ["s/\\w/x/"]),
    site("date", ["+%N"]),
    site("stat", ["-c", "%s"]),
    site("sed", ["-i.bak", "s/a/b/"]),
    site("sysctl", ["-n", "hw.ncpu"]),
  ]
  let rows = shell_portability.evaluate_text("acme/demo", source, [], forbidden)?
  assert rows.len() == 6
  let safe = [
    site("sha256sum", ["f"]),
    site("grep", ["--", "-P"]),
    site("echo", ["-name"]),
    site("date", ["-u", "+%s"]),
  ]
  assert shell_portability.evaluate_text("acme/demo", source, [], safe)?.is_empty()
}

test workflow_merge_and_run_line_scopes {
  let text = "defaults: &fixed\n  runs-on: macos-15\njobs:\n  fixed:\n    <<: *fixed\n    steps:\n      - run: |\n          shasum x\n  unknown:\n    runs-on: [ubuntu-latest, macos-latest]\n    steps:\n      - run: shasum y\n"
  let path = ".github/workflows/ci.yml"
  let files = [file(path, "workflow", text)]
  let sites = [
    site("shasum", [], path:, kind: "workflow", line: 8),
    site("shasum", [], path:, kind: "workflow", line: 12),
  ]
  let rows = shell_portability.evaluate_text("acme/demo", policy, files, sites)?
  assert rows.len() == 1 and rows[0].line == 12
}

type Case = {name: Str, args: List[Str], expected: Str}

pure forbidden_cases() -> List[Case] {
  [
    Case(name: "shasum", args: ["-a", "256"], expected: "sha256sum"),
    Case(name: "md5", args: ["file"], expected: "sha256sum"),
    Case(name: "md5sum", args: ["file"], expected: "sha256sum"),
    Case(name: "nproc", args: [], expected: "getconf _NPROCESSORS_ONLN"),
    Case(name: "flock", args: ["/tmp/l"], expected: "mkdir lock directory"),
    Case(name: "getopt", args: ["-o", "ab"], expected: "getopts"),
    Case(name: "tac", args: ["file"], expected: "awk to reverse"),
    Case(name: "which", args: ["git"], expected: "command -v"),
    Case(name: "stat", args: ["-c", "%s"], expected: "wc -c"),
    Case(name: "stat", args: ["-f", "file"], expected: "find FILE -newer REF"),
    Case(name: "sed", args: ["-i", "s/a/b/"], expected: "temp file"),
    Case(name: "sed", args: ["-i.bak", "s/a/b/"], expected: "temp file"),
    Case(name: "sed", args: ["--in-place", "s/a/b/"], expected: "temp file"),
    Case(name: "grep", args: ["-P", "pat"], expected: "grep -E"),
    Case(name: "grep", args: ["--perl-regexp", "pat"], expected: "grep -E"),
    Case(name: "date", args: ["-d", "tomorrow"], expected: "date -u +%s"),
    Case(name: "date", args: ["--date", "tomorrow"], expected: "date -u +%s"),
    Case(name: "date", args: ["-j", "100"], expected: "date -u +%s"),
    Case(name: "date", args: ["-v+1d"], expected: "date -u +%s"),
    Case(name: "date", args: ["+%N"], expected: "date -u +%s"),
    Case(name: "find", args: ["-printf", "%p"], expected: "POSIX find"),
    Case(name: "find", args: ["-regextype", "gnu"], expected: "POSIX find"),
    Case(name: "sort", args: ["-V"], expected: "POSIX sort"),
    Case(name: "sort", args: ["--version-sort"], expected: "POSIX sort"),
    Case(name: "du", args: ["-b"], expected: "wc -c"),
    Case(name: "du", args: ["--bytes"], expected: "wc -c"),
    Case(name: "readlink", args: ["-e"], expected: "readlink -f"),
    Case(name: "readlink", args: ["-m"], expected: "readlink -f"),
    Case(name: "cp", args: ["--reflink=auto", "a", "b"], expected: "cp -a"),
    Case(name: "cp", args: ["-T", "a", "b"], expected: "cp -a"),
    Case(name: "mv", args: ["-T", "a", "b"], expected: "POSIX mv"),
    Case(name: "ln", args: ["-r", "a", "b"], expected: "ln -sfn"),
    Case(name: "install", args: ["-D", "a", "b"], expected: "mkdir -p"),
    Case(name: "tail", args: ["-r", "f"], expected: "awk to reverse"),
    Case(name: "echo", args: ["-e", "x"], expected: "printf"),
    Case(name: "echo", args: ["-n", "x"], expected: "printf"),
    Case(name: "openssl", args: ["dgst", "-sha256"], expected: "sha256sum"),
    Case(name: "sysctl", args: ["-n", "hw.ncpu"], expected: "getconf _NPROCESSORS_ONLN"),
    Case(name: "sed", args: ["s/\\s/_/g"], expected: "[[:space:]]"),
    Case(name: "grep", args: ["a\\|b"], expected: "[[:alnum:]_]"),
    Case(name: "grep", args: ["\\w+"], expected: "[[:alnum:]_]"),
    Case(name: "sed", args: ["s/a\\+b/c/"], expected: "[[:alnum:]_]"),
    Case(name: "sed", args: ["s/a\\?b/c/"], expected: "[[:alnum:]_]"),
  ]
}

test every_forbidden_policy_case [fs, error] {
  assert forbidden_cases().len() == 43
  let source = p"fleet/policy/shell-portability.toml".read_text()?
  for item in forbidden_cases() {
    let rows = shell_portability.evaluate_text("acme/demo", source, [], [site(item.name, item.args)])?
    assert ! rows.is_empty(), item.name
    assert ! [row for row in rows if item.expected in row.message].is_empty(), item.name
  }
}

test safe_lookalikes_and_option_terminators [fs, error] {
  let source = p"fleet/policy/shell-portability.toml".read_text()?
  let safe = [
    site("sha256sum", ["file"]),
    site("getopts", ["x"]),
    site("sed", ["-E", "s/a/b/"]),
    site("grep", ["-E", "pat"]),
    site("printf", ["%s", "x"]),
    site("command", ["-v", "git"]),
    site("stat", ["file"]),
    site("stat", ["-t", "%Y", "file"]),
    site("echo", ["shasum"]),
    site("echo", ["-name"]),
    site("cp", ["-a", "src", "dst"]),
    site("find", [".", "-name", "x"]),
    site("date", ["-u", "+%s"]),
    site("date", ["-u", "+%Y-%m-%dT%H:%M:%SZ"]),
    site("openssl", ["list", "-digest-algorithms"]),
    site("sysctl", ["kern.hostname"]),
    site("tail", ["-n", "+5", "f"]),
    site("du", ["-h"]),
    site("readlink", ["-f"]),
    site("sort", ["-k2"]),
    site("sed", ["s/[|]/x/g"]),
    site("grep", ["--", "-P"]),
    site("stat", ["--", "-c"]),
  ]
  for item in safe { assert shell_portability.evaluate_text("acme/demo", source, [], [item])?.is_empty(), item.name }
}

test all_rules_have_a_fixture [fs, error] {
  let source = p"fleet/policy/shell-portability.toml".read_text()?
  let document = toml.decode(source)?.require(Map[Str, Any])?
  let entries = document.get("rule")?.require(List[Map[Str, Any]])?
  let sites = [site(item.name, item.args) for item in forbidden_cases()]
  let rows = shell_portability.evaluate_text("acme/demo", source, [], sites)?
  for entry in entries {
    let commands = entry.get("commands")?.require(List[Str])?
    let description = entry.get("use")?.require(Str)?
    assert ! [item for item in sites if item.name in commands].is_empty(), description
    assert ! [row for row in rows if description in row.message].is_empty(), description
  }
}

test platform_paths_and_finding_details [fs, error] {
  let source = p"fleet/policy/shell-portability.toml".read_text()?
  let paths = [
    "dotfiles/darwin/setup.sh",
    "dotfiles/macos/setup.sh",
    "dotfiles/linux/setup.sh",
    "dotfiles/alpine/setup.sh",
    "scripts/tool_linux.sh",
    "scripts/tool_darwin.py",
    "scripts/tool_macos.rs",
    "scripts/tool-linux",
    "scripts/tool-macos",
  ]
  for name in paths {
    let files = [file(name, "shell", "#!/bin/sh\nshasum f\n")]
    assert shell_portability.evaluate_text("acme/demo", source, files, [site("shasum", ["f"], path: name)])?.is_empty(), name
  }

  let docker = "docker/Dockerfile"
  assert shell_portability.evaluate_text(
    "acme/demo",
    source,
    [file(docker, "dockerfile", "RUN shasum f\n")],
    [site("shasum", ["f"], path: docker, kind: "dockerfile")],
  )?.is_empty()
  let found = shell_portability.evaluate_text(
    "acme/demo",
    source,
    [file("scripts/tool.sh", "shell", "")],
    [site("shasum", ["-a", "256", "x"], path: "scripts/tool.sh", line: 3)],
  )?
  assert found.len() == 1
  let row = found[0]
  assert row.repository == "acme/demo" and row.file == "scripts/tool.sh" and row.line == 3
  assert row.rule == "shell-portability" and row.kind == "violation" and row.severity == "error" and ! row.fixable
  assert "shasum" in row.message and "sha256sum" in row.message
}

test workflow_runner_families_and_malformed_yaml {
  let path = ".github/workflows/ci.yml"
  let same = "jobs:\n  x:\n    runs-on: [ubuntu-latest, debian-12]\n    steps:\n      - run: shasum f\n"
  let mixed = "jobs:\n  x:\n    runs-on: [ubuntu-latest, macos-latest]\n    steps:\n      - run: shasum f\n"
  let broken = "jobs:\n  x:\n    runs-on: ubuntu-latest\n    runs-on: macos-latest\n    steps:\n      - run: shasum f\n"
  let calls = [site("shasum", ["f"], path:, kind: "workflow", line: 5)]
  assert shell_portability.evaluate_text("acme/demo", policy, [file(path, "workflow", same)], calls)?.is_empty()
  assert shell_portability.evaluate_text("acme/demo", policy, [file(path, "workflow", mixed)], calls)?.len() == 1
  assert shell_portability.evaluate_text("acme/demo", policy, [file(path, "workflow", broken)], calls)?.len() == 1
}

test continued_recipe_command_boundary [fs, error] {
  let recipe = "check:\n\t@test -f \"$(OUT)\" || { echo 'build first' >&2; exit 1; }; \\\n\t  if [ -n \"$(VAR)\" ]; then printf '%s\\n' \"$(VAR)\"; fi\n"
  let files = [file("Makefile", "makefile", recipe)]
  let captured = p"tests/repomod/fixtures/shell_portability/continued_recipe.json".read_text()?
  let sites = command_scan.sites(command_surface.assemble(files)?, command_scan.matches_from_json(captured)?)
  assert [item.arguments for item in sites if item.name == "echo"] == [["build first", ">&", "2"]]
  let source = p"fleet/policy/shell-portability.toml".read_text()?
  assert shell_portability.evaluate_text("acme/demo", source, files, sites)?.is_empty()
}

test custom_runner_tag_is_not_a_fixed_os {
  let text = "jobs:\n  build:\n    runs-on: !custom ubuntu-latest\n    steps:\n      - run: shasum x\n"
  let path = ".github/workflows/ci.yml"
  let files = [file(path, "workflow", text)]
  let rows = shell_portability.evaluate_text(
    "acme/demo",
    policy,
    files,
    [site("shasum", [], path:, kind: "workflow", line: 5)],
  )?
  assert rows.len() == 1 and rows[0].line == 5
}
