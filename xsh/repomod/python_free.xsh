##! Exercise the pinned fleet launchers without Python or uv.

use fleet.cache
use python_requirements

const fake_curl = r"""
  #!/bin/sh
  set -eu
  [ "${STUF_DENY_DOWNLOAD:-}" != 1 ] || exit 91
  output=
  url=
  while [ "$#" -gt 0 ]; do
    if [ "$1" = --output ]; then shift; output=$1; else url=$1; fi
    shift
  done
  [ -n "$output" ] && [ "$url" = "$STUF_EXPECT_URL" ]
  printf 'download\n' >> "$STUF_DOWNLOAD_LOG"
  exec /bin/cp "$STUF_XSH_SEED" "$output"
  """

const fake_server = r"""
  use test_support.fake_http as fake

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let _ = request
    let data: Any = {data: {r0: {isArchived: false, isPrivate: false, defaultBranchRef: {name: "main", target: {oid: "ffffffffffffffffffffffffffffffffffffffff", committedDate: "2026-01-01T00:00:00Z"}}, parent: null}}}
    Ok(fake.Reply(context:, response: fake.json_response(200, data)?))
  }

  cli main(port_file: Path) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, {}, route)?
  }
  """

type Captured = {status: Int, stdout: Str, stderr: Str}

proc command(launcher: Path, args: List[Str], variables: Map[Str, Str]) -> Result[Captured] {
  let execution = env (variables) { run.capture --text --timeout=60s sh $launcher @args }?
  Ok({status: execution.status.shell_code()?, stdout: execution.stdout, stderr: execution.stderr})
}

proc expect(result: Captured, status: Int, label: Str) {
  fail f"{label}: exit {result.status}, expected {status}: {result.stderr}" unless result.status == status
  Ok()
}

proc port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "offline GitHub fixture did not start"
}

cli main(root: Path, seed: Path) [fs, net, process, env, time, error, io] {
  let base = fp"{e"TMPDIR" ?? f"{root}/.work/tmp"}"
  base.mkdir()
  let temp = fs.tempdir_in(base)?
  defer { temp.close() }
  let scratch = temp.host_path()?
  let bin = scratch / "bin"
  let runtime_cache = scratch / "runtime"
  let home = scratch / "home"
  let workspace = scratch / "workspace"
  bin.mkdir()
  home.mkdir()
  workspace.mkdir()
  (bin / "sh").symlink(to: p"/bin/sh")
  (bin / "git").symlink(to: p"/usr/bin/git")
  for name in ["id", "uname", "dirname", "mkdir", "ls", "sha256sum", "mktemp", "rm", "chmod", "mv"] {
    let source = process.which(name)?
    (bin / name).symlink(to: source)
  }

  let curl = bin / "curl"
  curl.write(fake_curl, mode: 0o755)
  let server = scratch / "server.xsh"
  server.write(fake_server)
  let modules = root / "xsh"
  let port_file = scratch / "port"
  let fake = spawn run XSH_MODULE_PATH=$modules $seed $server $port_file ?
  defer { fake.cancel(signal: "KILL", kill_after: 0ms) }
  let address = port(port_file)?
  let config = scratch / "fleet"
  config.mkdir()
  for name in ["registries.toml", "dependency-roles.toml"] {
    (config / name).write((root / "fleet" / name).read_text()?)
  }
  for name in ["policy", "ci", "languages"] { (config / name).symlink(to: root / "fleet" / name) }
  (config / "upgrades.toml").write("version = 1\n[defaults]\nconcurrency = 1\nfoundational_consumers = 1\n")
  (scratch / "docs").symlink(to: root / "docs")

  let catalog = config / "catalog.toml"
  catalog.write(
    f"version = 4\n[workspace]\nroot = \"{workspace}\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\", \"rust\"]\n[policy.'acme/tool']\nstanding = 'continuous'\ntier = 1\n",
  )
  let xdg = scratch / "xdg"
  let origin = f"http://127.0.0.1:{address}"
  env ({XDG_CACHE_HOME: f"{xdg}"}) {
    cache.write(cache.forge_file(origin, "visibility.json"), {"acme/tool": {private: false, fetched_at: 1}})
  }
  let machine = (run.text uname -m).trim()
  let target = match machine {
    "x86_64" => "x86_64-linux-musl",
    "aarch64" | "arm64" => "aarch64-linux-musl",
    else => { fail f"unsupported host architecture {machine}" },
  }
  let pin = toml.decode((root / "fleet" / "xsh-runtime.toml").read_text()?)?.require(Map[Str, Any])?
  let targets = pin.get("targets")?.require(Map[Str, Any])?
  let asset = targets.get(target)?.require(Map[Str, Any])?
  let pinned_url = asset.get("url")?.require(Str)?
  let pinned_digest = asset.get("sha256")?.require(Str)?
  let downloads = scratch / "downloads"
  let variables: Map[Str, Str] = {
    PATH: f"{bin}",
    HOME: f"{home}",
    TMPDIR: f"{scratch}",
    XDG_CACHE_HOME: f"{xdg}",
    REPOMOD_ROOT: f"{workspace}",
    REPOMOD_XSH_CACHE: f"{runtime_cache}",
    STUF_XSH_SEED: f"{seed}",
    STUF_EXPECT_URL: pinned_url,
    STUF_DOWNLOAD_LOG: f"{downloads}",
    GITHUB_API_URL: origin,
    GH_ENTERPRISE_TOKEN: "fixture",
    REPOMOD_ENGINE: "",
    REPOMOD_FLEET_ENGINE: "",
    XSH_PREPARED_CACHE: "off",
    REPOMOD_UV: f"{bin}/uv",
  }
  for name in ["python", "python3", "uv"] {
    let resolved = env (variables) { process.which(name) }?
    fail f"isolated PATH unexpectedly contains {name}" when resolved is Ok(_)
  }

  let cli = root / "fleet" / "repomod"
  let fleet = root / "fleet" / "fleet"
  let rollback = command(cli, ["fix", "--dry-run"], variables.set("REPOMOD_ENGINE", "python"))?
  expect(rollback, 2, "retired engine")
  fail "rollback reached runtime acquisition" when downloads.exists()
  let cold = command(cli, ["rule", "list"], variables)?
  expect(cold, 0, "cold launcher")
  let registry = json.decode(cold.stdout)?.require(List[Any])?
  let rule_ids = [row.require(Map[Str, Any])?.get("id")?.require(Str)? for row in registry]
  fail "rule list omitted repo-integrity" unless "repo-integrity" in rule_ids
  fail "cold launcher did not acquire the pinned runtime" unless downloads.read_text()? == "download\n"
  let bad_seed = scratch / "bad-seed"
  bad_seed.write("invalid runtime")
  let bad_cache = scratch / "bad-runtime"
  let bad_log = scratch / "bad-downloads"
  let bad_variables = variables.set("REPOMOD_XSH_CACHE", f"{bad_cache}")
    .set("STUF_XSH_SEED", f"{bad_seed}")
    .set("STUF_DOWNLOAD_LOG", f"{bad_log}")
  let rejected = command(cli, ["rule", "list"], bad_variables)?
  expect(rejected, 1, "corrupt runtime refusal")
  fail "corrupt runtime was not rejected by its pin" unless "does not match its pinned size and SHA-256" in rejected.stderr
  fail "corrupt runtime was installed" when (bad_cache / pinned_digest / "xsh").exists()
  bad_seed.write(bytes.concat([bytes.from_text("!"), seed.read_bytes()?[1..]]))
  let tampered = command(cli, ["rule", "list"], bad_variables)?
  expect(tampered, 1, "same-size runtime refusal")
  fail "runtime digest was not checked" unless "does not match its pinned size and SHA-256" in tampered.stderr
  fail "tampered runtime was installed" when (bad_cache / pinned_digest / "xsh").exists()
  let warm_variables = variables.set("STUF_DENY_DOWNLOAD", "1")
  let warm = command(cli, ["rule", "list"], warm_variables)?
  expect(warm, 0, "warm launcher")
  fail "warm launcher changed the rule registry" unless warm.stdout == cold.stdout
  fail "warm launcher downloaded a runtime" unless downloads.read_text()? == "download\n"
  let script = scratch / "args.xsh"
  script.write("cli main(value: Str) { print (value) }\n")
  let direct = command(root / "fleet/xsh", [f"{script}", "a b"], warm_variables)?
  expect(direct, 0, "pinned script runner")
  fail "script arguments changed" unless direct.stdout == "a b\n"
  let fleet_result = command(fleet, ["validate", "--catalog", f"{catalog}", "--json"], warm_variables)?
  expect(fleet_result, 0, "fleet validate")
  let _ = json.decode(fleet_result.stdout)?
  let request = scratch / "request.json"
  request.write(
    json.encode({schema: "stuff.fleet.request.v1", op: "snapshot", views: ["repositories"], freshness: "offline"})?,
  )
  let response_api = env (warm_variables) {
    run.capture --text --timeout=60s sh $fleet api --catalog $catalog < $request
  }?
  fail f"offline API snapshot: {response_api.stderr}" unless response_api.status.ok and "acme/tool" in response_api.stdout
  for view in ["brief", "ready", "show", "prs"] {
    let response = command(fleet, [view, "--catalog", f"{catalog}", "--freshness", "offline", "--json"], warm_variables)?
    expect(response, 0, view)
    let _ = json.decode(response.stdout)?
  }

  let claimant = command(fleet, ["claim", "name", "--json"], warm_variables)?
  expect(claimant, 0, "claim name")
  fail "claimant was missing" unless "claimant" in claimant.stdout
  let changes = command(fleet, ["changes", "--catalog", f"{catalog}"], warm_variables)?
  expect(changes, 2, "missing claimant")
  fail "changes accepted a missing claimant" unless "pass --as" in changes.stderr
  let todo = command(fleet, ["todo", "sync", "--catalog", f"{catalog}"], warm_variables)?
  expect(todo, 2, "missing todo selector")
  fail "todo accepted a missing selector" unless "pass --repo" in todo.stderr
  let tools = command(cli, ["tools", "substitute", "ninja", "--json"], warm_variables)?
  expect(tools, 0, "tools substitute")
  fail "wrong Ninja producer" unless "laputa-systems/gluon" in tools.stdout
  let dataset = scratch / "ci"
  dataset.mkdir()
  (dataset / "manifest.json").write(json.encode({since: "2026-11-01", until: "2026-12-01", repositories: []})?)
  let ranked = command(cli, ["ci", "rank", "--data", f"{dataset}", "--json"], warm_variables)?
  expect(ranked, 0, "empty CI dataset")
  let _ = json.decode(ranked.stdout)?
  for refusal in [
    {argv: ["checkouts", "--workers", "0"], message: "--workers must be at least one"},
    {argv: ["topics", "diff", "--workers", "0"], message: "jobs must be at least one"},
    {argv: ["discover", "--owner", ".."], message: "invalid owner"},
    {argv: ["loc", "snapshot"], message: "is required"},
  ] {
    let refused = command(cli, [@refusal.argv, "--catalog", f"{catalog}"], warm_variables)?
    expect(refused, 2, refusal.argv[0])
    fail f"{refusal.argv[0]}: {refused.stderr}" unless refusal.message in refused.stderr
  }

  let status = command(
    cli,
    ["status", "--offline", "--repo", "acme/tool", "--json", "--catalog", f"{catalog}"],
    warm_variables,
  )?
  expect(status, 0, "offline status")
  let _ = json.decode(status.stdout)?
  fail "offline status omitted the selected repository" unless "acme/tool" in status.stdout
  let capture = scratch / "status.json"
  capture.write(status.stdout)
  let baseline = command(cli, ["upgrades", "baseline", "--status", f"{capture}"], warm_variables)?
  expect(baseline, 0, "upgrade baseline")
  let snapshot = json.decode(baseline.stdout)?.require(Map[Str, Any])?
  let repos = snapshot.get("repositories")?.require(Map[Str, Any])?
  fail "upgrade baseline changed the repository selection" unless repos.len() == 1 and "acme/tool" in repos
  let repo = scratch / "inventory"
  run git init -q $repo
  run git -C $repo -c user.name=test -c "user.email=test@example.invalid" commit -qm initial --allow-empty
  let snapshots = repo / "fleet/dependencies/v1"
  (snapshots / "repos/acme").mkdir()
  (snapshots / "index.json").write(
    json.encode({schema: 1, repositories: {"acme/tool": {state: "complete", inputs_fingerprint: "f"}}})?,
  )
  (snapshots / "repos/acme/tool.json").write(
    json.encode({repository: "acme/tool", tags: ["tool"], inputs: [], inputs_fingerprint: "f"})?,
  )
  let diff = command(cli, ["deps", "diff", "--root", f"{repo}"], warm_variables)?
  expect(diff, 0, "dependency diff")
  fail "dependency diff missed the empty baseline" unless diff.stdout.trim() == "no baseline"
  let why = command(
    cli,
    ["deps", "why", "absent", "--root", f"{repo}", "--catalog", f"{catalog}", "--repo", "acme/tool"],
    warm_variables,
  )?
  expect(why, 1, "dependency query")
  fail "dependency query missed the absent package" unless why.stdout.trim() == "no matching package: absent"
  let deps_root = scratch / "snapshot"
  let args = ["--root", f"{deps_root}", "--catalog", f"{catalog}"]
  let generate = command(cli, ["deps", "snapshot", @args], warm_variables)?
  expect(generate, 0, "dependency snapshot")
  fail "snapshot missed unavailable checkout" unless "unavailable 1" in generate.stdout
  let verify = command(cli, ["deps", "check", @args], warm_variables)?
  expect(verify, 0, "dependency check")
  let strict = command(cli, ["deps", "check", "--strict", @args], warm_variables)?
  expect(strict, 1, "strict dependency check")
  fail "missing strict coverage diagnostic" unless "failed or unavailable" in strict.stderr
  let ownership = command(cli, ["deps", "ownership", @args, "--repo", "acme/tool", "--json"], warm_variables)?
  expect(ownership, 0, "dependency ownership")
  let report = json.decode(ownership.stdout)?.require(Map[Str, Any])?
  let totals = report.get("totals")?.require(Map[Str, Int])?
  fail "unavailable checkout contributed dependencies" unless totals.get("owned")? == 0 and totals.get("upstream")? == 0
  let enriched = command(cli, ["deps", "enrich", @args, "--offline", "--json"], warm_variables)?
  expect(enriched, 0, "offline enrichment")
  let observed = json.decode(enriched.stdout)?.require(Map[Str, Any])?
  fail "unexpected offline enrichment" unless observed.get("total")? == 0 and observed.get("fetched")? == 0
  let output = scratch / "dashboard"
  let rendered = command(cli, ["deps", "render", @args, "--repo", "acme/tool", "--output", f"{output}"], warm_variables)?
  expect(rendered, 0, "dependency render")
  fail "dashboard missed unavailable checkout" unless (output / "repos/acme/tool/index.html").is_file()
  let bad_workers = command(cli, ["deps", "mirror", "--dry-run", "--workers", "0"], warm_variables)?
  expect(bad_workers, 2, "mirror input validation")
  fail "unexpected mirror error" unless "workers must be positive" in bad_workers.stderr
  let apks = command(cli, ["deps", "apks", "--help"], warm_variables)?
  expect(apks, 0, "Alpine command help")
  fail "missing manifest write option" unless "--write" in apks.stdout
  let analysis = command(cli, ["deps", "report", @args, "--repo", "acme/tool", "--json"], warm_variables)?
  expect(analysis, 0, "dependency report")
  let summary = json.decode(analysis.stdout)?.require(Map[Str, Any])?
  fail "report lost unavailable repository" unless summary.get("repositories")?.require(List[Str])? == ["acme/tool"]
  let sync = command(cli, ["sync", "--dry-run", "--catalog", f"{catalog}"], warm_variables)?
  expect(sync, 0, "offline sync")
  fail "sync did not plan the missing checkout" unless "acme/tool: planned:" in sync.stdout
  fail "dry-run sync created a checkout" when (workspace / "tool").exists() ?? false
  let push = command(cli, ["push", "--repo", "acme/tool", "--catalog", f"{catalog}"], warm_variables)?
  expect(push, 0, "push missing checkout")
  fail "push did not skip the missing checkout" unless "acme/tool: skipped:" in push.stdout
  let clean = command(cli, ["clean", "--dry-run", "--repo", "acme/tool", "--catalog", f"{catalog}"], warm_variables)?
  expect(clean, 0, "clean dry run")
  fail "clean did not report the empty workspace" unless "no cached build artifacts" in clean.stdout
  let gc = command(cli, ["gc", "--dry-run", "--catalog", f"{catalog}"], warm_variables)?
  expect(gc, 0, "gc dry run")
  fail "gc did not report the empty workspace" unless "no unreferenced checkouts" in gc.stdout
  let checkout = workspace / "tool"
  checkout.mkdir()
  let rule = command(
    cli,
    ["rule", "check", "--rule", "repo-integrity", "--repository", "acme/tool", "--checkout", f"{checkout}", "--tag", "tool"],
    warm_variables,
  )?
  expect(rule, 0, "rule check")
  let findings = json.decode(rule.stdout)?.require(List[Any])?
  fail "rule check missed the absent Git checkout" when findings.is_empty()
  fail "rule JSON omitted the selected rule" unless "repo-integrity" in rule.stdout
  let plan = command(
    cli,
    [
      "rule",
      "plan",
      "--rule",
      "rust-release-profiles",
      "--repository",
      "acme/tool",
      "--checkout",
      f"{checkout}",
      "--tag",
      "rust",
    ],
    warm_variables,
  )?
  expect(plan, 0, "rule plan")
  fail "rule plan was not empty" unless (json.decode(plan.stdout)?.require(Map[Str, Any])?).is_empty()
  let validation = command(
    cli,
    [
      "rule",
      "validate",
      "--rule",
      "rust-release-profiles",
      "--repository",
      "acme/tool",
      "--checkout",
      f"{checkout}",
      "--tag",
      "rust",
      "--changed",
      "Cargo.toml",
    ],
    warm_variables,
  )?
  expect(validation, 0, "rule validate")
  fail "rule validation missed the absent manifest" unless "Cargo.toml is missing" in validation.stdout
  let lint = command(
    cli,
    ["lint", "--repo", "acme/tool", "--rule", "repo-integrity", "--json", "--catalog", f"{catalog}"],
    warm_variables,
  )?
  expect(lint, 1, "lint")
  let _ = json.decode(lint.stdout)?
  fail "lint JSON omitted the selected rule" unless "repo-integrity" in lint.stdout
  let denied = command(
    cli,
    ["fix", "--dry-run", "--repo", "acme/tool", "--rule", "repo-integrity", "--catalog", f"{catalog}"],
    warm_variables,
  )?
  expect(denied, 2, "fix refusal")
  fail "fix did not explain its refusal" unless "selected rules have no automatic fixer" in denied.stderr
  let ported = command(
    cli,
    ["fix", "--dry-run", "--repo", "acme/tool", "--rule", "gha-ubuntu", "--catalog", f"{catalog}"],
    warm_variables,
  )?
  expect(ported, 0, "fix selection")
  fail "missing selected fixer" unless "selected fixers: gha-ubuntu" in ported.stdout
  let capped = command(cli, ["fix", "--max-pull-requests", "9", "--catalog", f"{catalog}"], warm_variables)?
  expect(capped, 2, "fix publication refusal")
  fail "publication cap was not enforced" unless "between 1 and 8" in capped.stderr
  fail "fix changed the fixture checkout" unless (fs.children(checkout)? |> collect()).is_empty()
  let py = scratch / "python-fixture"
  py.mkdir()
  (py / "pyproject.toml").write("[project]\nname = 'tool'\nrequires-python = '>=3.12'\n")
  let options = ["--rule", "python-standard", "--repository", "acme/tool", "--checkout", f"{py}", "--tag", "python"]
  let reported = command(cli, ["rule", "check", @options], warm_variables)?
  expect(reported, 0, "Python metadata check")
  fail "missing Python floor diagnostic" unless f"project.requires-python must be >={python_requirements.floor}" in reported.stdout
  let unavailable = command(cli, ["rule", "plan", @options], warm_variables)?
  fail f"unexpected lock repair result: {unavailable.stderr}" unless unavailable.status != 0 and "REPOMOD_UV is not an executable file" in unavailable.stderr
  let registry_options = ["--rule", "registry-sources", "--repository", "acme/tool", "--checkout", f"{py}"]
  let sources = command(cli, ["rule", "check", @registry_options], warm_variables)?
  expect(sources, 0, "registry sources")
  fail "missing registry diagnostic" unless "no default index points at stuff" in sources.stdout
  let relock = command(cli, ["rule", "plan", @registry_options], warm_variables)?
  fail f"unexpected registry repair result: {relock.stderr}" unless relock.status != 0 and "REPOMOD_UV is not an executable file" in relock.stderr
  let bad_platform = command(cli, ["musl", "build", "--platform", "invalid"], warm_variables)?
  expect(bad_platform, 2, "musl platform refusal")
  fail "musl did not reject an unsupported platform" unless "--platform must be" in bad_platform.stderr
  let blocked = command(cli, ["release", "--propagate", "--catalog", f"{catalog}"], warm_variables)?
  expect(blocked, 2, "handoff refusal")
  fail "release accepted propagation without a producer" unless "--propagate requires --repo" in blocked.stderr
  let release = command(
    cli,
    ["release", "--dry-run", "--repo", "acme/tool", "--json", "--catalog", f"{catalog}"],
    warm_variables,
  )?
  expect(release, 0, "release preflight")
  let preflight = json.decode(release.stdout)?.require(Map[Str, Any])?
  let releases = preflight.get("targets")?.require(List[Map[Str, Any]])?
  fail "release preflight missed the absent workflow" unless releases.len() == 1 and releases[0].get("state")? is "skipped" and releases[0].get(
    "repository",
  )? is "acme/tool"
  let bad_release = command(cli, ["release", "--workers", "0", "--catalog", f"{catalog}"], warm_variables)?
  expect(bad_release, 2, "release worker refusal")
  fail "release did not reject zero workers" unless "--workers must be at least one" in bad_release.stderr
  let bad_merge = command(cli, ["merge", "--workers", "0", "--catalog", f"{catalog}"], warm_variables)?
  expect(bad_merge, 2, "merge worker refusal")
  fail "merge did not reject zero workers" unless "--workers must be at least one" in bad_merge.stderr
  let bad_pin = command(cli, ["pins", "refresh", "--only", "not-a-group", "--catalog", f"{catalog}"], warm_variables)?
  expect(bad_pin, 2, "pin group refusal")
  fail "pins did not reject an unknown group" unless "unknown pin group" in bad_pin.stderr
  print "python-free cold and warm bootstrap, fleet, sync, status, upgrades, dependency queries, release, push, clean, gc, lint, rules and fix checks passed"
}
