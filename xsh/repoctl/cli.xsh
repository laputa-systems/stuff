##! Observe GitHub policy for managed repositories. No settings writes.
use fleet.api
use fleet.github
use fleet.views
use queue
use settings

proc managed_observation(repository: Str) [fs, env, net, process, time, error] -> Result[queue.Observation, Error] {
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
