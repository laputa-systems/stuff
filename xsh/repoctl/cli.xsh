##! Observe GitHub policy for managed repositories. No settings writes.
use fleet.api
use fleet.github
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

cli main plan(repository: Str, snapshot = "", human = false) [fs, env, net, process, time, error, io] with {
  name: "repoctl plan",
  help: "Compare queue policy with live evidence or an unexpired offline snapshot; never write settings.",
} {
  let catalog = fp"{env.get_or("REPOMOD_CATALOG", "fleet/catalog.toml")?}"
  let catalog_text = catalog.read_text()?
  let data = api.decode_catalog(catalog, catalog_text)?
  let inventory = views.inventory(data)?
  fail "repository is outside the fleet catalog" unless repository in inventory
  let file = p"fleet/policy/github/settings.json"
  let text = file.read_text()?
  let policy = json.decode(text)?.require_exact(plan.Policy)?
  let now = time.now()
  plan.validate(policy, inventory, now)
  let captured = if snapshot == "" {
    plan.Snapshot(schema: "stuff.repoctl.snapshot.v1", captured_at: now, expires_at: now + 900000,
      observation: queue.observe(github.client(), repository)?)
  } else {
    json.read(fp"{snapshot}")?.require_exact(plan.Snapshot)?
  }
  fail "snapshot repository does not match request" unless captured.observation.repository == repository
  let digest = hash.sha256(bytes.from_text(text)).hex()
  let catalog_digest = hash.sha256(bytes.from_text(catalog_text)).hex()
  let report = plan.resolve(policy, inventory, captured, time.now(), digest, catalog_digest)?
  if human {
    print f"{report.observation.repository} (ID {report.observation.id}, branch {report.observation.branch})"
    print f"policy {report.policy_digest}; catalog {report.catalog_digest}; observation {report.observation_digest}"
    print f"read-only; captured {report.captured_at}; expires {report.expires_at} (Unix milliseconds)"
    for finding in report.findings { print f"{finding.status}: {finding.resource}: {finding.detail}" }
    for gap in report.gaps { print f"gap: {gap}" }
  } else {
    print (json.encode(report)?)
  }
  exit 4 if ! [finding for finding in report.findings if finding.status == "unsupported"].is_empty()
  exit 1 if ! [finding for finding in report.findings if finding.status == "drift"].is_empty()
  exit 2 if ! report.gaps.is_empty() or ! [finding for finding in report.findings if finding.status == "unknown"].is_empty()
}
