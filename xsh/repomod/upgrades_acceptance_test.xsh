##! Offline acceptance of upgrade command dispatch, captured inputs and output contracts.
use fleet.intent

type Object = Map[Str, Any]

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Output = {stdout: Str, stderr: Str, code: Int}

const edges = "version = 1\n[[edges]]\nprovider = 'acme/a'\nconsumer = 'acme/b'\nkind = 'build'\nreason = 'build input'\nevidence = {path = 'Makefile', contains = 'a'}\n[[edges]]\nprovider = 'acme/b'\nconsumer = 'acme/c'\nkind = 'runtime'\nreason = 'runtime input'\nevidence = {path = 'Makefile', contains = 'b'}\n"

proc write(root: Path, relative: Str, content: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write(content)
}

proc save(root: Path, relative: Str, value: Any) { write(root, relative, codec.encode("json", value)?) }

pure object(raw: Any) -> Object { raw.require(Object) ?? {} }

pure field(row: Object, key: Str) -> Any { intent.field(row, key) }

proc fixture(root: Path) {
  write(
    root,
    "catalog.toml",
    f"version = 4\n[workspace]\nroot = '{root / "work"}'\npersonal_owner = 'acme'\n[repos.acme]\na = ['tool']\nb = ['tool']\nc = ['tool']\n",
  )
  write(root, "policy/owned-tools.toml", "owners = ['acme']\n")
  write(root, "upgrades.toml", edges)
  save(
    root,
    "inventory/index.json",
    {schema: 1, repositories: {"acme/a": {commit: null, state: "complete", inputs_fingerprint: "a"}}},
  )
  let repo: Object = {
    schema: 1,
    repository: "acme/a",
    tags: [
      "tool",
    ],
    inputs: [],
    inputs_fingerprint: "a",
    components: [
      {
        purl: "pkg:github/acme/c",
        name: "acme/c",
        display_name: "acme/c",
        ecosystem: "github",
      },
    ],
    instances: [
      {
        id: "c",
        component: "pkg:github/acme/c",
        purl: "pkg:github/acme/c",
        context: "",
        first_party: false,
        source_kind: "git",
      },
    ],
    edges: [
      {
        from: ".:repo",
        to: "c",
        relation: "direct",
        scope: "build",
        optional: false,
        condition: "target == apple",
        source_kind: "git",
        resolution: "resolved",
        evidence: [
          {
            path: "Makefile",
            locator: "pin",
          },
        ],
      },
    ],
  }
  save(root, "inventory/repos/acme/a.json", repo)
}

pure options(root: Path) -> List[Str] {
  [
    "--manifest",
    f"{root / "upgrades.toml"}",
    "--inventory",
    f"{root / "inventory"}",
    "--catalog",
    f"{root / "catalog.toml"}",
    "--json",
  ]
}

proc command(ctx: Ctx, arguments: List[Str]) -> Result[Output, Error] {
  let executable = ctx.xsh_bin
  let cli = ctx.core_dir / "upgrades/cli.xsh"
  env ({
    REPOMOD_ROOT: f"{ctx.temp_root / "work"}",
    GIT_CONFIG_GLOBAL: "/dev/null",
    GIT_CONFIG_NOSYSTEM: "1",
    GIT_TERMINAL_PROMPT: "0",
  }) {
    let result = run.capture --text --timeout=30s $executable $cli @arguments
    {stdout: result.stdout, stderr: result.stderr, code: result.status.shell_code()?}
  }?
}

pure decoded(output: Output) -> Result[Object, Error] { codec.decode("json", output.stdout)?.require() }

test plans_filter_targets_and_render_text [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  fixture(root)
  for pair in [["apple", "", "1"], ["linux", "", "1"], ["linux", "ACME/B", "0"], ["linux", "ACME/A", "1"]] {
    let selectors = if pair[1] == "" { [] } else { ["--repo", pair[1]] }
    let result = command(ctx, ["plan", @options(root), "--target", "acme/a=1.2.3", "--platform", pair[0], @selectors])?
    assert result.code == pair[2] as Int, result.stderr
    let document = decoded(result)?
    let targets = field(document, "targets").require(List[Object])?
    let actions = field(document, "actions").require(List[Object])?
    assert [field(row, "node").require(Str)? for row in targets] == (if pair[2] == "1" { ["acme/a"] } else { [] })
    assert actions.is_empty() == (pair[2] == "0")
  }

  let machine = command(ctx, ["plan", @options(root), "--target", "acme/a=1.2.3", "--platform", "linux"])?
  let data = decoded(machine)?
  let text_args = [value for value in options(root) if value != "--json"]
  let human = command(ctx, ["plan", @text_args, "--target", "acme/a=1.2.3", "--platform", "linux"])?
  assert human.code == 1
  let id = field(data, "id").require(Str)?
  let count = field(data, "actions").require(List[Object])?.len()
  let concurrency = field(data, "concurrency").require(Int)?
  assert human.stdout.split("\n")[0] == f"plan {id}: 1 targets, {count} actions, concurrency {concurrency}"
  assert "  wave 0 blocked  upgrade:acme/a @ 1.2.3" in human.stdout
  let invalid = command(ctx, ["plan", @options(root), "--target", "acme/missing=1.2.3"])?
  assert invalid.code == 1 and invalid.stdout == "" and "target acme/missing is not a graph node" in invalid.stderr
}

test hold_dates_and_missing_manifest [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  fixture(root)
  let missing = root / "absent.toml"
  let no_file = command(ctx, ["validate", "--json", "--manifest", f"{missing}"])?
  assert no_file.code == 1 and no_file.stdout == "" and no_file.stderr == f"error: {missing}: manifest not found\n"
  for expires in ["123", "2027-01-31T12:00:00Z"] {
    write(
      root,
      "upgrades.toml",
      edges + "[[holds]]\nrepository = 'acme/a'\nreason = 'pending review'\nreassess = 'review'\nexpires = " + expires + "\n",
    )
    let result = command(ctx, ["validate", @options(root)])?
    assert result.code == 1 and "holds[0].expires: must be a TOML date" in result.stderr
  }

  write(
    root,
    "upgrades.toml",
    edges + "[[holds]]\nrepository = 'acme/a'\nreason = 'pending review'\nreassess = 'review'\nexpires = 2000-01-01\n",
  )
  let expired = command(ctx, ["validate", @options(root)])?
  assert expired.code == 1
  let diagnostics = field(decoded(expired)?, "diagnostics").require(List[Object])?
  assert ! [row for row in diagnostics if field(row, "where") is "holds[0]" and field(row, "level") is "error" and field(
    row,
    "message",
  ) is "expired on 2000-01-01; reassess: review"].is_empty()
  write(
    root,
    "upgrades.toml",
    edges + "[[holds]]\nrepository = 'acme/a'\nreason = 'pending review'\nreassess = 'review'\nexpires = 2099-01-31\n",
  )
  let future = command(ctx, ["plan", @options(root), "--target", "acme/a=1.2.3", "--platform", "linux"])?
  assert future.code == 1 and field(decoded(future)?, "targets").require(List[Object])?[0]["node"] is "acme/a"
}

test inventory_escaping_and_malformed_record [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  fixture(root)
  let file = root / "inventory/repos/acme/a.json"
  var document = codec.read("json", file)?.require(Object)?
  let instance = field(document, "instances").require(List[Object])?[0]
  let amended = instance.set("purl", "pkg:github/acme/c?check%73um=sha256%253Aa%2Bb%252Bc%20d")
  document = document.set("instances", [amended])
  save(root, "inventory/repos/acme/a.json", document)
  let output = command(ctx, ["graph", @options(root)])?
  assert output.code == 0, output.stderr
  let graph = decoded(output)?
  let found = [row for row in field(graph, "edges").require(List[Object])? if field(row, "status") is "observed"]
  assert found.len() == 1 and field(found[0], "digests").require(List[Str])? == ["a+b+c d"]
  document = document.set("instances", [amended.set("version", 123)])
  save(root, "inventory/repos/acme/a.json", document)
  let malformed = command(ctx, ["plan", @options(root)])?
  assert malformed.code == 1 and malformed.stdout == "" and malformed.stderr != ""
}

test explain_related_unrelated_and_baseline_json [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  fixture(root)
  for name in ["acme/c", "acme/absent"] {
    let result = command(ctx, ["explain", @options(root), "--producer", "acme/a", "--consumer", name])?
    let related = name == "acme/c"
    assert result.code == (if related { 0 } else { 1 }), result.stderr
    let document = decoded(result)?
    assert field(document, "related") == related
    assert field(document, "paths").require(List[Any])?.is_empty() != related
  }

  save(root, "status.json", [])
  let empty = command(ctx, ["baseline", "--status", f"{root / "status.json"}"])?
  assert empty.code == 0 and object(field(decoded(empty)?, "repositories")).is_empty()
  let statuses: List[Object] = [
    {
      repository: "acme/a",
      default_sha: "abc",
      ci_sha: "abc",
      ci_state: "passed",
    },
    {
      repository: "acme/b",
      default_sha: "abc",
      ci_sha: "def",
      ci_state: "failed",
      open_prs: [
        {
          number: 9,
          mergeable: "CONFLICTING",
        },
        {
          number: 2,
          mergeable: "CONFLICTING",
        },
      ],
      upstream: {
        parent: "other/repo",
        behind_by: 4,
      },
    },
  ]
  save(root, "status.json", statuses)
  let populated = command(ctx, ["baseline", "--status", f"{root / "status.json"}"])?
  assert populated.code == 0
  assert object(field(decoded(populated)?, "repositories")).keys() == ["acme/a", "acme/b"]
}

test check_plan_evidence_and_stale_inputs [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  fixture(root)
  let planned = command(ctx, ["plan", @options(root), "--target", "acme/a=abc", "--platform", "linux"])?
  let base = decoded(planned)?
  let id = field(base, "id").require(Str)?
  for variant in ["empty", "skipped-milestone", "stale-input", "assessed"] {
    var document = base
    if variant == "stale-input" {
      let fingerprints = object(field(document, "fingerprints"))
      document = document.set("fingerprints", fingerprints.set("inventory", "stale"))
    }

    let records: List[Object] = if variant == "skipped-milestone" {
      [{action: "upgrade:acme/a", milestone: "source-prepared", result: "passed"}]
    } else if variant == "assessed" {
      [
        {
          action: "upgrade:acme/a",
          milestone: "researched",
          result: "passed",
          assessment: {
            current: "before",
            proposed: "abc",
            sources: [
              "release notes",
            ],
            changes: [
              {
                summary: "update",
                disposition: "adopted",
              },
            ],
          },
        },
      ]
    } else {
      []
    }
    save(root, "plan.json", document)
    save(root, "evidence.json", {schema: 1, plan: id, records})
    let checked = command(
      ctx,
      ["check", @options(root), "--plan", f"{root / "plan.json"}", "--evidence", f"{root / "evidence.json"}"],
    )?
    let good = variant in ["empty", "assessed"]
    assert checked.code == (if good { 0 } else { 1 }), checked.stderr
    assert field(decoded(checked)?, "ok") == good
  }
}

test installed_launcher_dispatches_all_upgrade_commands_offline [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  let launcher_source = (ctx.core_dir.parent() / "fleet/repomod").read_text()?
  write(root, "checkout/fleet/repomod", launcher_source)
  let launcher = root / "checkout/fleet/repomod"
  launcher.chmod(0o755)
  let fake = "#!/bin/sh\nprintf '%s\\n' \"$@\"\nexit 7\n"
  let digest = bytes.from_text(fake).sha256().hex()
  let entry = f"url = \"https://example.invalid/xsh\"\nsize = {fake.byte_len()}\nsha256 = \"{digest}\"\n"
  let targets = ["x86_64-linux-musl", "aarch64-linux-musl", "aarch64-apple-darwin"]
  let pin = "revision = \"fixture\"\n" + [f"[targets.{target}]\n{entry}" for target in targets].join("")
  write(root, "checkout/fleet/xsh-runtime.toml", pin)
  write(root, f"cache/{digest}/xsh", fake)
  let binary = root / f"cache/{digest}/xsh"
  binary.chmod(0o755)
  binary.parent().chmod(0o755)
  write(root, "bin/curl", "#!/bin/sh\nprintf attempted > \"$CURL_MARKER\"\nexit 98\n")
  (root / "bin/curl").chmod(0o755)
  let vars = {
    REPOMOD_ENGINE: "xsh",
    REPOMOD_XSH_CACHE: f"{root / "cache"}",
    CURL_MARKER: f"{root / "curl-attempt"}",
    PATH: f"{root / "bin"}:/usr/bin:/bin:/usr/sbin:/sbin",
  }
  let script = root / "checkout/xsh/upgrades/cli.xsh"
  for arguments in [
    ["validate", "--json"],
    ["graph", "--json"],
    ["plan", "--json"],
    ["explain", "--producer", "acme/a", "--consumer", "acme/b"],
    ["baseline", "--status", "status.json"],
    ["check", "--plan", "plan.json", "--evidence", "result.json"],
  ] {
    let result = env (vars) { run.capture --text --timeout=10s $launcher upgrades @arguments }?
    assert result.status.shell_code()? == 7, result.stderr
    assert result.stdout.split("\n") == [f"{script}", @arguments, ""]
  }

  let refused = env ({...vars, REPOMOD_ENGINE: "python"}) {
    run.capture --text --timeout=10s $launcher upgrades validate --json
  }?
  assert refused.status.shell_code()? == 2 and refused.stdout == ""
  assert refused.stderr == "repomod: REPOMOD_ENGINE must be xsh\n"
  assert ! (root / "curl-attempt").exists()?
}

test committed_fleet_snapshot_commands_run_from_disposable_copy [fs, process, env, time, error] { |ctx|
  let project = ctx.core_dir.parent()
  let fleet = ctx.temp_root / "fleet"
  fleet.mkdir()
  let _ = fs.copy_tree(project / "fleet/policy", fleet / "policy")?
  let _ = fs.copy_tree(project / "fleet/dependencies/v1", fleet / "dependencies/v1")?
  (fleet / "catalog.toml").write((project / "fleet/catalog.toml").read_text()?)
  (fleet / "upgrades.toml").write((project / "fleet/upgrades.toml").read_text()?)
  let arguments = [
    "--manifest",
    f"{fleet / "upgrades.toml"}",
    "--inventory",
    f"{fleet / "dependencies/v1"}",
    "--catalog",
    f"{fleet / "catalog.toml"}",
    "--json",
  ]
  for operation in ["validate", "graph", "plan"] {
    let result = command(ctx, [operation, @arguments])?
    assert result.code == 0, result.stderr
    let document = decoded(result)?
    if operation == "validate" {
      assert field(document, "ok") is true
    } else if operation == "graph" {
      assert ! field(document, "nodes").require(List[Any])?.is_empty() and ! field(document, "edges").require(List[Any])?.is_empty()
    } else {
      assert field(document, "id").require(Str)? != "" and field(document, "targets").require(List[Any])?.is_empty()
    }
  }
}
