##! `repomod sync` against a fake GitHub and local Git remotes.

use fleet.intent

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

type Ran = {code: Int, stdout: Str, stderr: Str}

const server_source = r"""
  use test_support.fake_http as fake

  type Context = {body: Path}

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let current = context.require(Context)?
    Ok(fake.Reply(context:, response: fake.json_response(200, codec.decode("json", current.body.read_text()?)?)?))
  }

  cli main(port_file: Path, body: Path) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, Context(body:), route)?
  }
  """

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let output = run.capture --text --timeout=30s GIT_TERMINAL_PROMPT=0 git -c user.name=test -c \
    "user.email=test@example.invalid" -C $directory @arguments
  fail f"git {arguments.join(" ")}: {output.stderr}" unless output.status.ok
  Ok(output.stdout.trim())
}

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fake GitHub did not start"
}

# A bare remote with one commit, cloned as the catalogued checkout, and the commit it holds.
proc seeded(root: Path, name: Str) -> Result[Str] {
  let bare = root / f"remotes/{name}.git"
  let work = root / f"workspace/{name}"
  bare.mkdir()
  let _ = git(root, ["init", "--bare", "--initial-branch=main", f"{bare}"])?
  let _ = git(root, ["clone", "--quiet", f"{bare}", f"{work}"])?
  (work / "README").write("base\n")
  let _ = git(work, ["add", "README"])?
  let _ = git(work, ["commit", "-m", "base"])?
  let _ = git(work, ["push", "--quiet", "origin", "HEAD:main"])?
  let _ = git(work, ["remote", "set-url", "origin", f"https://github.com/acme/{name}.git"])?
  git(work, ["rev-parse", "HEAD"])
}

proc advanced(root: Path, name: Str) -> Result[Str] {
  let copy = root / f"seed-{name}"
  let _ = git(root, ["clone", "--quiet", f"{root}/remotes/{name}.git", f"{copy}"])?
  (copy / "README").write("advanced\n")
  let _ = git(copy, ["commit", "-am", "advance"])?
  let _ = git(copy, ["push", "--quiet", "origin", "main"])?
  git(copy, ["rev-parse", "HEAD"])
}

pure described(sha: Str, archived: Bool) -> intent.Object {
  {
    isArchived: archived,
    isPrivate: false,
    defaultBranchRef: {name: "main", target: {oid: sha, committedDate: "2026-01-01T00:00:00Z"}},
    parent: null,
  }
}

proc sync(ctx: Ctx, catalog: Path, port: Str, flags: List[Str]) -> Result[Ran] {
  let cli = ctx.file.parent() / "cli.xsh"
  let variables = {
    GITHUB_API_URL: f"http://127.0.0.1:{port}",
    GH_ENTERPRISE_TOKEN: "test-token",
    GIT_CONFIG_COUNT: "1",
    GIT_CONFIG_KEY_0: f"url.file://{ctx.temp_root}/remotes/.insteadOf",
    GIT_CONFIG_VALUE_0: "https://github.com/acme/",
  }
  env (variables) {
    let ran = run.capture --text --timeout=60s ${ctx.xsh_bin} $cli sync --catalog $catalog @flags
    {code: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr}
  }?
}

pure actions(document: Str) -> Result[Map[Str, Str]] {
  let report = codec.decode("json", document)?.require(intent.Object)?
  fail "unexpected schema" unless intent.field(report, "schema") is 1
  let rows = intent.field(report, "repositories").require(List[intent.Object])?
  Ok({[intent.field(row, "repository").require(Str)?]: intent.field(row, "action").require(Str)? for row in rows})
}

test unattended_sync_keeps_archived_checkouts_and_local_work { |ctx|
  let root = ctx.temp_root
  (root / "remotes").mkdir()
  (root / "workspace").mkdir()
  let catalog = root / "catalog.toml"
  catalog.write(
    f"version = 4\n[workspace]\nroot = \"{root}/workspace\"\npersonal_owner = \"acme\"\n[repos.acme]\n"
      + "behind = [\"tool\"]\ndirty = [\"tool\"]\nfrozen = [\"tool\"]\nold = [\"tool\"]\nsame = [\"tool\"]\n"
      + "[policy.'acme/behind']\nstanding = 'continuous'\ntier = 1\n[policy.'acme/dirty']\nstanding = 'continuous'\ntier = 2\n[policy.'acme/frozen']\nstanding = 'continuous'\ntier = 3\n[policy.'acme/old']\nstanding = 'continuous'\ntier = 1\n[policy.'acme/same']\nstanding = 'continuous'\ntier = 1\n",
  )
  let tracked = catalog.read_text()?
  let start = {name: seeded(root, name)? for name in ["behind", "dirty", "frozen", "old", "same"]}
  let tips = {name: advanced(root, name)? for name in ["behind", "dirty", "frozen"]}
  (root / "workspace/dirty/README").write("local edit\n")
  # Sync asks for repositories in catalog order, so the aliases follow the sorted names.
  let body = root / "github.json"
  body.write(
    codec.encode(
      "json",
      {
        data: {
          r0: described(tips.get("behind")?, false),
          r1: described(tips.get("dirty")?, false),
          r2: described(start.get("old")?, true),
          r3: described(start.get("same")?, false),
        },
      },
    )?,
  )
  let script = root / "github.xsh"
  script.write(server_source)
  let port_file = root / "port"
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $script $port_file $body ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?

  let kept = sync(ctx, catalog, port, ["--keep-archived", "--json"])?
  assert kept.code == 0, kept.stdout + kept.stderr
  let expected: Map[Str, Str] = {
    "acme/behind": "updated",
    "acme/dirty": "fetched",
    "acme/old": "skipped",
    "acme/same": "current",
  }
  assert actions(kept.stdout)? == expected
  assert git(root / "workspace/behind", ["rev-parse", "HEAD"])? == tips.get("behind")?
  assert git(root / "workspace/dirty", ["rev-parse", "HEAD"])? == start.get("dirty")?
  assert (root / "workspace/dirty/README").read_text()? == "local edit\n"
  assert (root / "workspace/old/README").read_text()? == "base\n"
  assert (root / "workspace/frozen/README").read_text()? == "base\n"
  assert git(root / "workspace/frozen", ["rev-parse", "HEAD"])? == start.get("frozen")?
  assert start.get("frozen")? != tips.get("frozen")?
  assert catalog.read_text()? == tracked

  let cli = ctx.file.parent() / "cli.xsh"
  let default_fix = run.capture --text --timeout=60s ${ctx.xsh_bin} $cli fix --catalog $catalog --dry-run
  assert default_fix.status.ok, default_fix.stderr
  assert "selected repositories: acme/behind, acme/old, acme/same" in default_fix.stdout
  let bounded = run.capture --text --timeout=60s ${ctx.xsh_bin} $cli fix --catalog $catalog --dry-run --repo acme/dirty
  assert bounded.status.ok and "selected repositories: acme/dirty" in bounded.stdout
  let frozen = run.capture --text --timeout=60s ${ctx.xsh_bin} $cli fix --catalog $catalog --dry-run --repo acme/frozen
  assert ! frozen.status.ok and "outside the permitted maintenance scope" in frozen.stderr
  env ({GITHUB_API_URL: f"http://127.0.0.1:{port}", GH_ENTERPRISE_TOKEN: "test-token"}) {
    let inspected = run.capture --text --timeout=60s ${ctx.xsh_bin} $cli lint --catalog $catalog --repo acme/frozen --rule make-test-target
    assert "acme/frozen" in inspected.stdout, inspected.stdout + inspected.stderr
    let ordinary = run.capture --text --timeout=60s ${ctx.xsh_bin} $cli lint --catalog $catalog --rule make-test-target
    assert "acme/behind" in ordinary.stdout, ordinary.stdout + ordinary.stderr
    assert ! ("acme/dirty" in ordinary.stdout) and ! ("acme/frozen" in ordinary.stdout)
  }

  let plain = sync(ctx, catalog, port, ["--json"])?
  assert plain.code == 0, plain.stdout + plain.stderr
  assert ! ((root / "workspace/old").exists() ?? true)
  assert (root / "workspace/frozen/README").read_text()? == "base\n"
  assert catalog.read_text()? != tracked
  body.write(codec.encode("json", {data: {r0: described(tips.get("frozen")?, false)}})?)
  env ({GITHUB_API_URL: f"http://127.0.0.1:{port}", GH_ENTERPRISE_TOKEN: "test-token", GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: f"url.file://{root}/remotes/.insteadOf", GIT_CONFIG_VALUE_0: "https://github.com/acme/"}) {
    let requested = run.capture --text --timeout=60s ${ctx.xsh_bin} $cli checkouts --catalog $catalog acme/frozen
    assert requested.status.ok, requested.stderr
  }
  assert git(root / "workspace/frozen", ["rev-parse", "HEAD"])? == tips.get("frozen")?
}
