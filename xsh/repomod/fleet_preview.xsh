##! Load the preview's frozen fleet authority through the same projection the live dashboard uses.
use dependency_loc_view as loc
use dependency_model as model
use fleet.api
use fleet.intent
use fleet.views
use fleet_data
use fleet_evidence as evidence
use fleet_history as history
use fleet_portfolio as portfolio
use fleet_text as text

proc past(fixture: Path, recorded: intent.Object, current: intent.Object, shown: Set[Str]) -> Result[history.History, Error] {
  let ci = codec.read("json", fixture / "fleet/ci/v1/index.json")?.require(intent.Object)?
  let window = intent.object_at(ci, "window")?
  let before = intent.object_at(recorded, "ci")?
  let date = intent.field(recorded, "date").require(Str)?
  let known = views.inventory(current)?
  let rule = text.visibility(shown.to_list(), known.keys())
  let sized: List[loc.Repository] = collect {
    for row in loc.load(fixture / "loc")?.repositories {
      continue when row.name not in shown
      yield row unless "fork" in intent.field(known.get(row.name)?, "tags").require(List[Str])?
    }
  }
  let counted = "2026-11-15"
  Ok(
    history.History(
      orchestration: [],
      orchestration_from: "",
      events: history.transitions(recorded, current, date, shown, rule)?,
      comparisons: [@history.pipelines(
        evidence.pipelines(before, shown)?,
        evidence.pipelines(ci, shown)?,
        f"{intent.field(before, "since").require(Str)?} to {intent.field(before, "until").require(Str)?}",
        f"{intent.field(window, "since").require(Str)?} to {intent.field(window, "until").require(Str)?}",
      ), @history.code_sizes(sized, counted)],
      gaps: [history.Gap(metric: "XSH migration", reason: "The language inventory has one snapshot.")],
      dates: {
        "Dependency inventory": "2026-11-12",
        "Language inventory": "2026-11-10",
        "CI aggregates": "2026-11-11",
        "Line counts": counted,
      },
    ),
  )
}

## Load the fixture's authority. Only repositories its metadata marks public are shown.
export proc load(
  fixture: Path,
  repositories: Map[Str, model.RepositoryData],
) [fs, process, env, time, error] -> Result[fleet_data.Fleet, Error] {
  let data = env ({REPOMOD_ROOT: "/fleet-preview"}) { api.load_catalog(fixture / "fleet/catalog.toml")? }?
  let frozen = codec.read("json", fixture / "fleet.json")?.require(intent.Object)?
  let facts = intent.object_at(frozen, "facts")?
  let shown = set.from([
    entry.key
    for entry in intent.object_at(facts, "metadata")?
    if intent.field(entry.value.require()?, "private") is false
  ])
  let request = views.normalize_snapshot({views: ["repositories", "campaigns"]}, views.inventory(data)?)?
  let response = views.project(
    data,
    intent.intent_revision(data)?,
    facts,
    request,
    intent.field(frozen, "as_of").require()?,
  )?
  let loaded = fleet_data.load(
    fixture,
    fixture / "inventory",
    response,
    intent.object_at(facts, "metadata")?,
    shown,
    true,
    repositories,
    past(fixture, intent.object_at(frozen, "past")?, data, shown)?,
  )?
  let languages = [row for row in loaded.evidence.languages if ! portfolio.upstream(loaded.portfolio, row.name)]
  Ok({...loaded, history: {...loaded.history, orchestration: history.orchestration_progress([], languages, false)}})
}
