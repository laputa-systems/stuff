##! Observe, plan and apply scoped GitHub repository rulesets.
use fleet.api
use fleet.cache
use fleet.github
use fleet.intent
use fleet.views
use plan
use queue
use settings

proc managed_observation(repository: Str) -> Result[queue.Observation, Error] {
  let data = api.load_catalog(fp"{env.get_or("REPOMOD_CATALOG", "fleet/catalog.toml")?}")?
  let repos = views.inventory(data)?
  guard let entry = repos.get(repository) else { fail "repository is outside the fleet catalog" }
  fail "repository is not managed" unless entry.get("management")? == "managed"
  queue.observe(github.client(), repository)
}

cli main observe(repository: Str) [fs, env, net, process, time, error, io] with {
  name: "repoctl observe",
  help: "Show merge queue and required check evidence on the current default branch.",
} {
  print (json.encode(managed_observation(repository)?)?)
}

cli main settings(repository: Str) [fs, env, net, process, time, error, io] with {
  name: "repoctl settings",
  help: "Report gaps in effective merge queue and required check evidence.",
} {
  let report = settings.resolve(managed_observation(repository)?)
  print (json.encode(report)?)
}

cli main plan(repository: Str, snapshot = "", human = false, policy = "fleet/policy/github/settings.json", catalog = "") [fs, env, net, process, time, error, io] with {
  name: "repoctl plan",
  help: "Compare queue policy with live evidence or an unexpired offline snapshot; never write settings.",
} {
  let selected_catalog = if catalog == "" { env.get_or("REPOMOD_CATALOG", "fleet/catalog.toml")? } else { catalog }
  let catalog_file = fp"{selected_catalog}"
  let catalog_text = catalog_file.read_text()?
  let data = api.decode_catalog(catalog_file, catalog_text)?
  let inventory = views.inventory(data)?
  fail "repository is outside the fleet catalog" unless repository in inventory
  let text = fp"{policy}".read_text()?
  let declaration = json.decode(text)?.require_exact(plan.Policy)?
  let now = time.now()
  plan.validate(declaration, inventory, now)
  let captured = if snapshot == "" {
    let client = github.client()
    plan.Snapshot(schema: .SnapshotV1, captured_at: now, expires_at: now + 900000,
      observation: queue.observe(client, repository)?, owned: plan.observe_owned(client, repository)?)
  } else {
    json.read(fp"{snapshot}")?.require_exact(plan.Snapshot)?
  }
  fail "snapshot repository does not match request" unless captured.observation.repository == repository
  let policy_digest = hash.sha256(bytes.from_text(text)).hex()
  let catalog_digest = hash.sha256(bytes.from_text(catalog_text)).hex()
  let report = plan.resolve(declaration, inventory, captured, time.now(), policy_digest, catalog_digest)?
  if human {
    print f"{report.observation.repository} (ID {report.observation.id}, branch {report.observation.branch})"
    print f"policy {report.policy_digest}; catalog {report.catalog_digest}; observation {report.observation_digest}"
    print f"read-only; captured {report.captured_at}; expires {report.expires_at} (Unix milliseconds)"
    for finding in report.findings { print f"{finding.status}: {finding.resource}: {finding.detail}" }
    for gap in report.gaps { print f"gap: {gap}" }
    for change in report.changes { print f"change: {change.operation}" }
  } else {
    print (json.encode(report)?)
  }
  exit 4 if ! [finding for finding in report.findings if finding.status == .Unsupported].is_empty()
  exit 1 if ! [finding for finding in report.findings if finding.status == .Drift].is_empty()
  exit 2 if ! report.gaps.is_empty() or ! [finding for finding in report.findings if finding.status == .Unknown].is_empty()
}

enum ReceiptSchema: Str { ReceiptV1 = "stuff.repoctl.receipt.v1" }
enum ResultKind: Str { Applied = "applied", Unchanged = "unchanged", Unresolved = "unresolved" }
type Receipt = {schema: ReceiptSchema, repository: Str, operation: plan.Operation?, before: Str, after: Str?,
  outcome: ResultKind, policy_path: Str, catalog_path: Str, http_status: Int?}

proc digest(file: Path) -> Result[Str, Error] {
  Ok(hash.sha256(bytes.from_text(file.read_text()?)).hex())
}

proc apply_locked(repository: Str, saved: plan.Report, policy_file: Path, catalog_file: Path,
  policy_path: Str, catalog_path: Str, token: Str) -> Result[Receipt, Error] {
  let policy_text = policy_file.read_text()?
  let declaration = json.decode(policy_text)?.require_exact(plan.Policy)?
  let catalog_text = catalog_file.read_text()?
  let inventory = views.inventory(api.decode_catalog(catalog_file, catalog_text)?)?
  let policy_digest = hash.sha256(bytes.from_text(policy_text)).hex()
  let catalog_digest = hash.sha256(bytes.from_text(catalog_text)).hex()
  fail "policy digest changed" unless saved.policy_digest == policy_digest
  fail "catalog digest changed" unless saved.catalog_digest == catalog_digest
  let production_file = p"fleet/policy/github/settings.json"
  let production_text = production_file.read_text()?
  let production_digest = hash.sha256(bytes.from_text(production_text)).hex()
  let production = json.decode(production_text)?.require_exact(plan.Policy)?
  let target = declaration.repositories.get(repository)?
  fail "policy is reserved" when target.apply == .Reserved
  for row in production.repositories {
    fail "production policy reserves repository" when row.value.apply == .Reserved and
      (row.key == repository or row.value.id == target.id)
  }
  fail "apply is limited to the disposable canary" unless repository == "laputa-systems/repoctl-canary" and target.id == 1520039032
  let entry = inventory.get(repository)?
  fail "catalog unmanaged or archived" when ! (intent.field(entry, "management") is "managed") or
    intent.field(entry, "recorded_archived") is true
  fail "catalog hold" when intent.field(entry, "pause") != null
  fail "policy exception requires review" unless target.exceptions.is_empty()
  fail "queue settings unspecified" when target.merge_queue == .Required and target.queue_settings == null
  fail "plan belongs to another repository" unless saved.observation.repository == repository and saved.observation.id == target.id
  let snapshot = plan.Snapshot(schema: .SnapshotV1, captured_at: saved.captured_at, expires_at: saved.expires_at,
    observation: saved.observation, owned: saved.owned)
  fail "plan has no owned ruleset observation" when saved.owned == null
  let recalculated = plan.resolve(declaration, inventory, snapshot, time.now(), policy_digest, catalog_digest)?
  fail "plan contents or changes differ from current policy" unless recalculated == saved
  let reader = github.client()
  let observation = queue.observe(reader, repository)?
  fail "repository archived, forked or unverified" when observation.archived != false or observation.fork != false
  fail "effective rules unavailable" when observation.rules_status != 200
  let owned = plan.observe_owned(reader, repository)?
  let before = plan.observation_digest(observation, owned)?
  fail "stale observation" unless before == saved.observation_digest
  let changes = plan.intended(target, owned)
  fail "recomputed changes differ" unless changes == saved.changes
  var operation: plan.Operation? = null
  var status = null
  if ! changes.is_empty() {
    let again = queue.observe(reader, repository)?
    let again_owned = plan.observe_owned(reader, repository)?
    fail "stale observation immediately before write" unless plan.observation_digest(again, again_owned)? == before
    fail "policy digest changed immediately before write" unless digest(policy_file)? == policy_digest
    fail "catalog digest changed immediately before write" unless digest(catalog_file)? == catalog_digest
    fail "production policy changed immediately before write" unless digest(production_file)? == production_digest
    fail "plan expired immediately before write" when time.now() >= saved.expires_at
    let change = changes[0]
    operation = change.operation
    let route = f"repos/{repository}/rulesets"
    let writer = github.Client(base: reader.base, token:)
    let reply = if change.operation == .Create {
      github.send(writer, "POST", route, plan.body(change))?
    } else if change.operation == .Update {
      github.send(writer, "PUT", f"{route}/{change.id ?? 0}", plan.body(change))?
    } else {
      github.send(writer, "DELETE", f"{route}/{change.id ?? 0}")?
    }
    status = reply.status
  }
  let after_observation = queue.observe(reader, repository)
  let after_owned = plan.observe_owned(reader, repository)
  if after_observation is Err(_) or after_owned is Err(_) {
    return Ok(Receipt(schema: .ReceiptV1, repository:, operation:, before:, after: null, outcome: .Unresolved,
      policy_path:, catalog_path:, http_status: status))
  }
  let after = after_observation?
  let current = after_owned?
  let after_digest = plan.observation_digest(after, current)?
  let outcome: ResultKind = if after.id != target.id or after.archived != false or after.fork != false or after.rules_status != 200 {
    .Unresolved
  } else if plan.intended(target, current).is_empty() and plan.effective_matches(after, current,
    if operation == .Delete { owned.id } else { null }) {
    if changes.is_empty() { .Unchanged } else { .Applied }
  } else if after_digest == before and ! changes.is_empty() {
    .Unchanged
  } else {
    .Unresolved
  }
  Ok(Receipt(schema: .ReceiptV1, repository:, operation:, before:, after: after_digest, outcome:,
    policy_path:, catalog_path:, http_status: status))
}

cli main apply(repository: Str, plan = "", policy = "fleet/policy/github/settings.json", catalog = "") [fs, env, net, process, time, error, io] with {
  name: "repoctl apply",
  help: "Apply a verified plan using REPOCTL_ADMIN_TOKEN, then read it back."
} {
  fail "--plan is required" when plan == ""
  let token = env.get_or("REPOCTL_ADMIN_TOKEN", "")?
  fail "REPOCTL_ADMIN_TOKEN is unset" when token.trim() == ""
  let saved = json.read(fp"{plan}")?.require_exact(plan.Report)?
  fail "plan belongs to another repository" unless saved.observation.repository == repository
  let selected_catalog = if catalog == "" { env.get_or("REPOMOD_CATALOG", "fleet/catalog.toml")? } else { catalog }
  let lockfile = cache.file(f"repoctl/locks/{saved.observation.id}.lock")
  lockfile.parent().mkdir()
  guard let lock = fs.lock(lockfile, nonblocking: true) else { fail "repository apply lock is held" }
  let receipt = with held = lock {
    apply_locked(repository, saved, fp"{policy}", fp"{selected_catalog}", policy, selected_catalog, token)?
  }?
  print (json.encode(receipt)?)
  exit 1 if receipt.outcome == .Unresolved or (receipt.operation != null and receipt.outcome == .Unchanged)
}
