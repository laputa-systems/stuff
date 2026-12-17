##! Deliberately rebuild the public dashboard preview from current fleet snapshots.
use fleet.api
use fleet.cache
use fleet.github
use fleet.intent
use fleet.views
use preview_freeze as freeze
use selection
use status

pure rounded_seconds(milliseconds: Int) -> Int {
  let whole = milliseconds / 1000
  let fraction = milliseconds % 1000
  if fraction > 500 or (fraction == 500 and whole % 2 != 0) { whole + 1 } else { whole }
}

cli main() [fs, net, process, env, time, error, io] {
  let root = p"."
  let catalog = api.load_catalog(fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}")?
  let inventory = views.inventory(catalog)?
  for name in freeze.REPOSITORIES { fail f"preview repository is absent from catalog: {name}" unless name in inventory }
  let remote = github.metadata(freeze.REPOSITORIES, github.client())?
  var visibility: Map[Str, Bool] = {}
  for name in freeze.REPOSITORIES {
    let entry = intent.object_at(remote, name)?
    guard let private = intent.field(entry, "private").require(Bool) else { fail f"visibility unavailable for {name}" }
    fail f"preview repository is private: {name}" when private
    visibility = visibility.set(name, private)
  }

  let filters = selection.Filters(repos: freeze.REPOSITORIES, owners: [], tags: [], rules: [], include_private: true)
  let report = status.collect(catalog, status.Options(filters:, offline: true, refresh: false, checkout_override: null))?
  var observed: Map[Str, List[status.StatusItem]] = {}
  for row in report.rows {
    let name = intent.field(row, "repository").require(Str)?
    observed = observed.set(name, status.dashboard_items(row))
  }

  let files = freeze.plan(
    root / "fleet/dependencies/v1",
    root / "fleet/loc/v1",
    cache.file("deps-enrichment.json"),
    freeze.REPOSITORIES,
    visibility,
    observed,
    rounded_seconds(time.now()),
  )?
  freeze.write(root / "tests/fixtures/dashboard", files)
  print f"froze {freeze.REPOSITORIES.len()} repositories into tests/fixtures/dashboard"
}
