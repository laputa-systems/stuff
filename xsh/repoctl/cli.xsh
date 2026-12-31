##! Observe GitHub policy for managed repositories. No settings writes.
use fleet.api
use fleet.github
use fleet.views
use queue
use settings

cli main observe(repository: Str) [fs, env, net, process, time, error, io] with {
  name: "repoctl observe",
  help: "Show merge queue and required check evidence on the current default branch.",
} {
  let data = api.load_catalog(fp"{env.get_or("REPOMOD_CATALOG", "fleet/catalog.toml")?}")?
  let repos = views.inventory(data)?
  guard let entry = repos.get(repository) else { fail "repository is outside the fleet catalog" }
  fail "repository is not managed" unless entry.get("management")? == "managed"
  let observation = queue.observe(github.client(), repository)?
  let text = json.encode(observation)?
  print $text
}

cli main settings(repository: Str) [fs, env, net, process, time, error, io] with {
  name: "repoctl settings",
  help: "Report gaps in effective merge queue and required check evidence.",
} {
  let data = api.load_catalog(fp"{env.get_or("REPOMOD_CATALOG", "fleet/catalog.toml")?}")?
  let repos = views.inventory(data)?
  guard let entry = repos.get(repository) else { fail "repository is outside the fleet catalog" }
  fail "repository is not managed" unless entry.get("management")? == "managed"
  let report = settings.resolve(queue.observe(github.client(), repository)?)
  print (json.encode(report)?)
}
