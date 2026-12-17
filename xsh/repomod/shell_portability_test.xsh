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
pure site(name: Str, args: List[Str], path: Str = "tool.sh", kind: Str = "shell", line: Int = 1) -> command_scan.CallSite {
  command_scan.CallSite(path:, kind:, line:, name:, arguments: args)
}
pure file(path: Str, kind: Str, text: Str) -> command_surface.SurfaceFile { command_surface.SurfaceFile(path:, kind:, text:) }
test flags_and_boundaries {
  let sites = [site("shasum", []), site("echo", ["-en"]), site("echo", ["-name"]), site("grep", ["--", "-P"]), site("grep", ["--perl-regexp=x"]), site("sysctl", ["-n", "hw.ncpu"])]
  let rows = shell_portability.evaluate_text("acme/demo", policy, [], sites)?
  assert rows.len() == 5
  assert [row.message for row in rows if "echo -e " in row.message].len() == 1
  assert [row.message for row in rows if "echo -n " in row.message].len() == 1
  assert [row.message for row in rows if "grep --perl-regexp " in row.message].len() == 1
}
test platform_and_workflow_exemptions {
  let text = "jobs:\n  fixed:\n    runs-on: ubuntu-latest\n    steps:\n      - run: |\n          shasum x\n  matrix:\n    runs-on: " + r"${{ matrix.os }}" + "\n    steps:\n      - run: shasum y\n  multi:\n    runs-on: [ubuntu-latest, macos-latest]\n    steps:\n      - run: shasum z\n"
  let path = ".github/workflows/ci.yml"
  let files = [file(path, "workflow", text), file("Dockerfile", "dockerfile", ""), file("darwin/x.sh", "shell", "")]
  let sites = [site("shasum", [], path:, kind: "workflow", line: 6), site("shasum", [], path:, kind: "workflow", line: 10), site("shasum", [], path:, kind: "workflow", line: 14), site("shasum", [], path: "Dockerfile", kind: "dockerfile"), site("shasum", [], path: "darwin/x.sh")]
  let rows = shell_portability.evaluate_text("acme/demo", policy, files, sites)?
  assert rows.len() == 2
  assert rows[0].line == 10 and rows[1].line == 14
}
test rejects_bad_policy {
  assert shell_portability.evaluate_text("acme/demo", "version = 1\n", [], []) is Err(_)
  assert shell_portability.evaluate_text("acme/demo", "version = 1\n[[rule]]\ncommands = ['x']\nuse = ''\n", [], []) is Err(_)
}
test check_uses_policy_and_scanner [fs, env, process, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let fleet = base / "fleet"
  let root = base / "project"
  root.mkdir()?
  (fleet / "policy").mkdir(parents: true)?
  (fleet / "policy/shell-portability.toml").write(policy)?
  (fleet / "policy/command-baseline.toml").write("ast_grep_version = '1.0'\ncommands = ['shasum']\n")?
  let catalog = fleet / "catalog.toml"
  catalog.write("version = 4\n[workspace]\nroot = '/tmp'\npersonal_owner = 'acme'\n[repos.acme]\ndemo = ['tool']\n[overrides]\n")?
  let scanner = base / "ast-grep"
  scanner.write("#!/bin/sh\nif [ \"$1\" = --version ]; then printf 'ast-grep 1.0\\n'; else printf '%s' '[{\"text\":\"shasum\",\"range\":{\"byteOffset\":{\"start\":0},\"start\":{\"column\":0}},\"lines\":\"shasum x\"}]'; fi\n", mode: 0o755)?
  (root / "test.sh").write("shasum x\n")?
  let rows = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) { shell_portability.check(root, "acme/demo", [])? }?
  assert rows.len() == 1 and rows[0].file == "test.sh" and rows[0].line == 1
  assert rows[0].message == "shasum is not portable in shared shell; sha256sum"
  let exemption = "\n[exempt.\"acme/demo\"]\nreason = 'legacy'\nreassess = 'later'\npaths = ['test.*']\n"
  (fleet / "policy/shell-portability.toml").write(policy + exemption)?
  let covered = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) { shell_portability.check(root, "acme/demo", [])? }?
  assert covered.is_empty()
  (fleet / "policy/shell-portability.toml").write(policy + exemption.replace("test.*", with: "other/*"))?
  let stale = env ({REPOMOD_CATALOG: f"{catalog}", REPOMOD_AST_GREP: f"{scanner}"}) { shell_portability.check(root, "acme/demo", [])? }?
  assert stale.len() == 2 and "stale exemption" in stale[1].message
}
test committed_policy_cases [fs, error] {
  let source = p"fleet/policy/shell-portability.toml".read_text()?
  let forbidden = [site("shasum", ["-a", "256"]), site("grep", ["s/\\w/x/"]), site("date", ["+%N"]), site("stat", ["-c", "%s"]), site("sed", ["-i.bak", "s/a/b/"]), site("sysctl", ["-n", "hw.ncpu"])]
  let rows = shell_portability.evaluate_text("acme/demo", source, [], forbidden)?
  assert rows.len() == 6
  let safe = [site("sha256sum", ["f"]), site("grep", ["--", "-P"]), site("echo", ["-name"]), site("date", ["-u", "+%s"])]
  assert shell_portability.evaluate_text("acme/demo", source, [], safe)?.is_empty()
}
test workflow_merge_and_run_line_scopes {
  let text = "defaults: &fixed\n  runs-on: macos-15\njobs:\n  fixed:\n    <<: *fixed\n    steps:\n      - run: |\n          shasum x\n  unknown:\n    runs-on: [ubuntu-latest, macos-latest]\n    steps:\n      - run: shasum y\n"
  let path = ".github/workflows/ci.yml"
  let files = [file(path, "workflow", text)]
  let sites = [site("shasum", [], path:, kind: "workflow", line: 8), site("shasum", [], path:, kind: "workflow", line: 12)]
  let rows = shell_portability.evaluate_text("acme/demo", policy, files, sites)?
  assert rows.len() == 1 and rows[0].line == 12
}
