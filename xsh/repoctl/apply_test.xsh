use fleet.github
use plan
use queue

const name = "laputa-systems/repoctl-canary"
const secret = "admin-secret-never-print"
const server_source = r"""
  use test_support.fake_http as fake
  type State = {owned: Map[Str, Any]?, writes: Int, mode: Str}
  proc route(file: Path, request: fake.Request) [fs, error] -> Result[fake.Response?, Error] {
    let state = json.read(file)?.require(State)?
    let name = "laputa-systems/repoctl-canary"
    if request.method != "GET" {
      fail "mutation targeted foreign ruleset" unless (request.method == "POST" and request.path.ends_with("/rulesets")) or
        (request.method in ["PUT", "DELETE"] and request.path.ends_with("/rulesets/14"))
      var owned = state.owned
      let mode = state.mode
      if mode not in ["403", "422", "lost-miss"] {
        if request.method == "DELETE" {
          owned = null
        } else {
          owned = request.body.set("id", 14).set("source", name).set("source_type", "Repository")
        }
      }
      let next_mode = if mode == "deny-after-write" { "read-denied" } else { mode }
      file.write(json.encode(State(owned:, writes: state.writes + 1, mode: next_mode))?)
      if mode in ["lost-land", "lost-miss"] { return Ok(null) }
      let status = if mode == "403" { 403 } else if mode == "422" { 422 } else { 200 }
      return Ok(fake.json_response(status, {message: "admin-secret-never-print"})?)
    }
    if "/rules/branches/" in request.path {
      if state.mode == "read-denied" { return Ok(fake.json_response(403, {})?) }
      var rules: List[Any] = []
      if state.owned != null {
        for rule in state.owned.get("rules")?.require(List[Map[Str, Any]])? {
          rules += [rule.set("ruleset_id", 14).set("ruleset_source", name).set("ruleset_source_type", "Repository")]
        }
      }
      return Ok(fake.json_response(200, rules)?)
    }
    if request.path.ends_with("/protection") {
      return Ok(fake.json_response(200, {required_status_checks: {strict: false, checks: []}})?)
    }
    if "/rulesets?" in request.path {
      let rows: List[Any] = if state.mode == "duplicate" { [{id: 14, name: "repoctl"}, {id: 15, name: "repoctl"}] } else if state.owned == null { [] } else { [{id: 14, name: "repoctl"}] }
      if state.mode == "change-before-write" {
        let changed: Map[Str, Any] = {id: 14, name: "repoctl", source: name, source_type: "Repository", target: "branch", enforcement: "active",
          bypass_actors: [], conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}, rules: []}
        file.write(json.encode(State(owned: changed, writes: state.writes, mode: "ok"))?)
      }
      return Ok(fake.json_response(200, rows + [{id: 99, name: "human-owned"}])?)
    }
    if request.path.ends_with("/rulesets/14") {
      return Ok(fake.json_response(200, state.owned)?)
    }
    let repo = {id: 1520039032, name: "repoctl-canary", full_name: name,
      owner: {login: "laputa-systems", type: "Organization"}, private: false, visibility: "public",
      default_branch: "main", archived: state.mode == "archived", fork: false, html_url: "https://github.com/" + name}
    Ok(fake.json_response(200, repo)?)
  }
  cli main(port: Path, ready: Int, file: Path) {
    let listener = fake.listen(port)?
    net.connect("127.0.0.1", ready, timeout: 5s)?.close()
    loop {
      let connection = listener.accept()?
      let request = fake.receive(connection)?
      let response = route(file, request)?
      if response == null { connection.close() } else { fake.reply(connection, response) }
    }
  }
  """

type FakeState = {owned: Map[Str, Any]?, writes: Int, mode: Str}
type Run = {code: Int, stdout: Str, stderr: Str}

proc command(ctx: TestContext, port: Path, root: Path, argv: List[Str], token = secret) -> Result[Run, Error] {
  let origin = f"http://127.0.0.1:{port.read_text()?.trim()}"
  let cache = root / "cache"
  let output = run.capture --text --timeout=60s GITHUB_API_URL=$origin GH_TOKEN=read-token REPOCTL_ADMIN_TOKEN=$token XDG_CACHE_HOME=$cache ${ctx.xsh_bin} xsh/repoctl/cli.xsh @argv
  Ok(Run(code: output.status.exit_code()?, stdout: output.stdout, stderr: output.stderr))
}

proc plan_command(ctx: TestContext, port: Path, root: Path, policy: Path, catalog: Path, file: Path) -> Result[Run, Error] {
  let result = command(ctx, port, root, ["plan", name, "--policy", f"{policy}", "--catalog", f"{catalog}"])?
  if result.code in [0, 1, 2, 4] and result.stdout.starts_with("{") { file.write(result.stdout) }
  Ok(result)
}

proc apply_command(ctx: TestContext, port: Path, root: Path, policy: Path, catalog: Path, file: Path, token = secret) -> Result[Run, Error] {
  command(ctx, port, root, ["apply", name, "--policy", f"{policy}", "--catalog", f"{catalog}", "--plan", f"{file}"], token:)
}

proc state(file: Path) -> Result[FakeState, Error] { json.read(file)?.require() }
proc save(file: Path, owned: Map[Str, Any]?, writes: Int, mode: Str) {
  file.write(json.encode(FakeState(owned:, writes:, mode:))?)
}

test lifecycle_errors_and_ambiguous_responses [fs, net, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  let source = root / "server.xsh"
  source.write(server_source)
  let statefile = root / "state.json"
  save(statefile, null, 0, "ok")
  let port = root / "port"
  let ready = net.listen("127.0.0.1", 0)?
  defer { ready.close() }
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $source $port ${ready.port} $statefile ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  ready.accept(timeout: 10s)?.close()
  let policy = p"xsh/repoctl/canary/settings.json"
  let empty = p"xsh/repoctl/canary/empty.json"
  let catalog = p"xsh/repoctl/canary/catalog.toml"
  let file = root / "plan.json"
  let planned = plan_command(ctx, port, root, policy, catalog, file)?
  assert planned.code == 1 and "\"operation\":\"create\"" in planned.stdout, planned.stderr
  let missing = apply_command(ctx, port, root, policy, catalog, file, token: "")?
  assert missing.code != 0 and "REPOCTL_ADMIN_TOKEN is unset" in missing.stderr
  for mode in ["403", "422", "lost-miss"] {
    save(statefile, null, 0, mode)
    let refused = apply_command(ctx, port, root, policy, catalog, file)?
    assert refused.code == 1 and "\"outcome\":\"unchanged\"" in refused.stdout, refused.stdout + refused.stderr
    assert secret not in refused.stdout and secret not in refused.stderr
    assert state(statefile)?.writes == 1
  }
  save(statefile, null, 0, "deny-after-write")
  let unresolved = apply_command(ctx, port, root, policy, catalog, file)?
  assert unresolved.code != 0 and "\"outcome\":\"unresolved\"" in unresolved.stdout, unresolved.stdout + unresolved.stderr
  assert state(statefile)?.writes == 1
  save(statefile, null, 0, "lost-land")
  let applied = apply_command(ctx, port, root, policy, catalog, file)?
  assert applied.code == 0 and "\"outcome\":\"applied\"" in applied.stdout, applied.stdout + applied.stderr
  assert secret not in applied.stdout and secret not in applied.stderr
  assert state(statefile)?.writes == 1
  let repeated = apply_command(ctx, port, root, policy, catalog, file)?
  assert repeated.code != 0 and "stale observation" in repeated.stderr
  assert state(statefile)?.writes == 1
  let fresh = plan_command(ctx, port, root, policy, catalog, file)?
  assert "\"changes\":[]" in fresh.stdout, fresh.stdout + fresh.stderr
  let noop = apply_command(ctx, port, root, policy, catalog, file)?
  assert noop.code == 0 and "\"outcome\":\"unchanged\"" in noop.stdout
  assert state(statefile)?.writes == 1
  # An empty required-checks rule is still a rule and must be removed when undeclared.
  let current = state(statefile)?
  guard let original_owned = current.owned else { fail "missing owned ruleset" }
  let old_rules = original_owned.get("rules")?.require(List[Any])?
  let checkless_policy = root / "checkless.json"
  let raw = json.read(policy)?.require(Map[Str, Any])?
  let entries = raw.get("repositories")?.require(Map[Str, Any])?
  let checkless = entries.get(name)?.require(Map[Str, Any])?.set("required_checks", [])
  checkless_policy.write(json.encode(raw.set("repositories", {[name]: checkless}))?)
  let empty_checks: Map[Str, Any] = {type: "required_status_checks", parameters: {strict_required_status_checks_policy: false, required_status_checks: []}}
  save(statefile, original_owned.set("rules", [old_rules[0], empty_checks]), 0, "ok")
  let remove_empty = plan_command(ctx, port, root, checkless_policy, catalog, file)?
  assert "\"operation\":\"update\"" in remove_empty.stdout, remove_empty.stderr
  let removed_empty = apply_command(ctx, port, root, checkless_policy, catalog, file)?
  assert removed_empty.code == 0, removed_empty.stdout + removed_empty.stderr
  let changed = state(statefile)?.owned?.set("rules", [])
  save(statefile, changed, 0, "ok")
  let update = plan_command(ctx, port, root, policy, catalog, file)?
  assert "\"operation\":\"update\"" in update.stdout, update.stdout + update.stderr
  let updated = apply_command(ctx, port, root, policy, catalog, file)?
  assert updated.code == 0 and "\"outcome\":\"applied\"" in updated.stdout, updated.stdout + updated.stderr
  let deletion = plan_command(ctx, port, root, empty, catalog, file)?
  assert "\"operation\":\"delete\"" in deletion.stdout, deletion.stdout + deletion.stderr
  let deleted = apply_command(ctx, port, root, empty, catalog, file)?
  assert deleted.code == 0 and "\"outcome\":\"applied\"" in deleted.stdout, deleted.stdout + deleted.stderr
  assert state(statefile)?.owned == null
}

test refusals_precede_writes [fs, net, process, env, time, error] { |ctx|
  let root = ctx.temp_root
  let source = root / "server.xsh"
  source.write(server_source)
  let statefile = root / "state.json"
  save(statefile, null, 0, "ok")
  let port = root / "port"
  let ready = net.listen("127.0.0.1", 0)?
  defer { ready.close() }
  let server = spawn run XSH_MODULE_PATH=${ctx.core_dir} ${ctx.xsh_bin} $source $port ${ready.port} $statefile ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  ready.accept(timeout: 10s)?.close()
  let policy = root / "policy.json"
  let catalog = root / "catalog.toml"
  let original_policy = p"xsh/repoctl/canary/settings.json".read_text()?
  let original_catalog = p"xsh/repoctl/canary/catalog.toml".read_text()?
  policy.write(original_policy)
  catalog.write(original_catalog)
  let file = root / "plan.json"
  let result = plan_command(ctx, port, root, policy, catalog, file)?
  assert result.code == 1, result.stdout + result.stderr
  let original = file.read_text()?
  let document = json.decode(original)?.require(Map[Str, Any])?
  let observed = document.get("observation")?.require(Map[Str, Any])?
  let cases: List[Map[Str, Any]] = [
    document.set("schema", "stuff.repoctl.plan.v1"),
    document.set("expires_at", 1),
    document.set("observation", observed.set("id", 99)),
    document.set("observation", observed.set("repository", "other/repo")),
    document.set("policy_digest", "different"),
    document.set("catalog_digest", "different"),
    document.set("changes", []),
    document.set("observation_digest", "different"),
  ]
  for bad in cases {
    file.write(json.encode(bad)?)
    let refused = apply_command(ctx, port, root, policy, catalog, file)?
    assert refused.code != 0, refused.stdout + refused.stderr
    assert secret not in refused.stdout and secret not in refused.stderr
    assert state(statefile)?.writes == 0
  }
  file.write("not json")
  assert apply_command(ctx, port, root, policy, catalog, file)?.code != 0
  file.write(original)
  policy.write(original_policy + " ")
  let changed_policy = apply_command(ctx, port, root, policy, catalog, file)?
  assert changed_policy.code != 0 and "policy digest changed" in changed_policy.stderr
  policy.write(original_policy)
  catalog.write(original_catalog + "\n")
  let changed_catalog = apply_command(ctx, port, root, policy, catalog, file)?
  assert changed_catalog.code != 0 and "catalog digest changed" in changed_catalog.stderr
  catalog.write(original_catalog)
  let lockfile = root / "cache/repomod/repoctl/locks/1520039032.lock"
  lockfile.parent().mkdir()
  let lock = fs.lock(lockfile)?
  let locked = apply_command(ctx, port, root, policy, catalog, file)?
  assert locked.code != 0 and "lock is held" in locked.stderr
  fs.unlock(lock)
  let mutated: Map[Str, Any] = {id: 14, name: "repoctl", source: name, source_type: "Repository", target: "branch", enforcement: "active",
    bypass_actors: [], conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}}, rules: []}
  save(statefile, mutated, 0, "ok")
  let stale = apply_command(ctx, port, root, policy, catalog, file)?
  assert stale.code != 0 and "stale observation" in stale.stderr
  assert state(statefile)?.writes == 0
  save(statefile, null, 0, "change-before-write")
  let concurrent = apply_command(ctx, port, root, policy, catalog, file)?
  assert concurrent.code != 0 and "stale observation immediately before write" in concurrent.stderr, concurrent.stderr
  assert state(statefile)?.writes == 0
  save(statefile, null, 0, "archived")
  let archived_plan = plan_command(ctx, port, root, policy, catalog, file)?
  assert archived_plan.stdout.starts_with("{"), archived_plan.stderr
  let archived = apply_command(ctx, port, root, policy, catalog, file)?
  assert archived.code != 0 and "archived, forked or unverified" in archived.stderr
  save(statefile, null, 0, "ok")
  let reserved_policy = original_policy.replace("\"allowed\"", with: "\"reserved\"")
  policy.write(reserved_policy)
  let reserved_plan = plan_command(ctx, port, root, policy, catalog, file)?
  assert reserved_plan.stdout.starts_with("{"), reserved_plan.stderr
  let reserved = apply_command(ctx, port, root, policy, catalog, file)?
  assert reserved.code != 0 and "policy is reserved" in reserved.stderr
  let parsed = json.decode(original_policy)?.require(Map[Str, Any])?
  let desired = parsed.get("repositories")?.require(Map[Str, Any])?
  let missing_parameters = desired.get(name)?.require(Map[Str, Any])?.set("queue_settings", null)
  policy.write(json.encode(parsed.set("repositories", {[name]: missing_parameters}))?)
  let incomplete = plan_command(ctx, port, root, policy, catalog, file)?
  assert "\"changes\":[]" in incomplete.stdout and "desired_queue_parameters_unspecified" in incomplete.stdout
  let refused_incomplete = apply_command(ctx, port, root, policy, catalog, file)?
  assert refused_incomplete.code != 0 and "queue settings unspecified" in refused_incomplete.stderr
  policy.write(original_policy)
  catalog.write(original_catalog + "pause = { scope = 'all', reason = 'hold', source = 'test', resume = 'review' }\n")
  let held_plan = plan_command(ctx, port, root, policy, catalog, file)?
  assert held_plan.stdout.starts_with("{"), held_plan.stderr
  let held = apply_command(ctx, port, root, policy, catalog, file)?
  assert held.code != 0 and "catalog hold" in held.stderr, held.stderr
  catalog.write(original_catalog + "\n[archived]\n\"laputa-systems/repoctl-canary\" = true\n")
  let archived_catalog_plan = plan_command(ctx, port, root, policy, catalog, file)?
  assert archived_catalog_plan.stdout.starts_with("{"), archived_catalog_plan.stderr
  let archived_catalog = apply_command(ctx, port, root, policy, catalog, file)?
  assert archived_catalog.code != 0 and "catalog unmanaged or archived" in archived_catalog.stderr, archived_catalog.stderr
  catalog.write(original_catalog.replace("repoctl-canary = [\"tool\"]", with: "repoctl-canary = [\"IGNORE\"]"))
  let unmanaged_plan = plan_command(ctx, port, root, policy, catalog, file)?
  assert unmanaged_plan.stdout.starts_with("{"), unmanaged_plan.stderr
  let unmanaged = apply_command(ctx, port, root, policy, catalog, file)?
  assert unmanaged.code != 0 and "catalog unmanaged or archived" in unmanaged.stderr, unmanaged.stderr
  catalog.write(original_catalog)
  save(statefile, mutated.set("conditions", {ref_name: {include: ["refs/heads/main"], exclude: []}}), 0, "ok")
  let foreign_target = plan_command(ctx, port, root, policy, catalog, file)?
  assert foreign_target.code != 0 and "foreign repoctl ruleset conditions" in foreign_target.stderr, foreign_target.stderr
  save(statefile, mutated.set("rules", [{type: "deletion"}]), 0, "ok")
  let foreign = plan_command(ctx, port, root, policy, catalog, file)?
  assert foreign.code != 0 and "foreign repoctl rule" in foreign.stderr, foreign.stderr
  assert state(statefile)?.writes == 0
  save(statefile, null, 0, "duplicate")
  let duplicate = plan_command(ctx, port, root, policy, catalog, file)?
  assert duplicate.code != 0 and "multiple repoctl rulesets" in duplicate.stderr
  assert state(statefile)?.writes == 0
  # An alternate policy cannot grant authority over Stuff's production reservation.
  let decoded = json.decode(original_policy)?.require(Map[Str, Any])?
  let repositories = decoded.get("repositories")?.require(Map[Str, Any])?
  let entry = repositories.get(name)?.require(Map[Str, Any])?.set("id", 1439859326)
  let shadow = json.encode(decoded.set("repositories", {"laputa-systems/stuff": entry}))?
  policy.write(shadow)
  let shadow_catalog = original_catalog.replace("repoctl-canary = [\"tool\"]", with: "repoctl-canary = [\"tool\"]\nstuff = [\"tool\"]")
  catalog.write(shadow_catalog)
  let fake_saved = document.set("observation", observed.set("repository", "laputa-systems/stuff").set("id", 1439859326))
    .set("policy_digest", hash.sha256(bytes.from_text(shadow)).hex())
    .set("catalog_digest", hash.sha256(bytes.from_text(shadow_catalog)).hex())
  file.write(json.encode(fake_saved)?)
  let guarded = command(ctx, port, root, ["apply", "laputa-systems/stuff", "--policy", f"{policy}",
    "--catalog", f"{catalog}", "--plan", f"{file}"])?
  assert guarded.code != 0 and "production policy reserves repository" in guarded.stderr, guarded.stderr
  assert state(statefile)?.writes == 0
}
