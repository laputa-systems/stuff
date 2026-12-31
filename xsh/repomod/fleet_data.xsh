##! The fleet facts every dashboard page draws from.
use dependency_model as model
use fleet.intent
use fleet_docs as docs
use fleet_evidence as evidence
use fleet_history as history
use fleet_portfolio as portfolio
use fleet_text as text

## Authority, strategy documents, measured evidence and progress for visible repositories.
export type Fleet = {
  portfolio: portfolio.Portfolio,
  docs: docs.Docs,
  evidence: evidence.Evidence,
  history: history.History,
  rule: text.Visibility,
  pages: Set[Str],
}

## Assemble fleet facts from the repository that holds the catalog, with an inventory that may live elsewhere. `response` is a fleet snapshot with repositories and campaigns.
export proc load(
  root: Path,
  index: Path,
  response: intent.Object,
  metadata: intent.Object,
  shown: Set[Str],
  observed: Bool,
  repositories: Map[Str, model.RepositoryData],
  past: history.History?,
) [fs, process, env, time, error] -> Result[Fleet, Error] {
  let rows = intent.object_at(intent.object_at(response, "results")?, "repositories")?
  let catalogued = [
    intent.field(row, "id").require(Str)?
    for row in intent.field(rows, "items").require(List[intent.Object])?
  ]
  let rule = text.visibility(shown.to_list(), catalogued)
  let raw_evidence = evidence.load(root, index, shown, rule)?
  let languages = [
    {...row, default_head: evidence.default_head(intent.object_at(metadata, row.name)?)}
    for row in raw_evidence.languages
  ]
  let measured = {...raw_evidence, languages: languages}
  let authority = portfolio.build(response, shown, observed)?
  let listed = set.from([row.id for row in authority.campaigns])
  let ported = set.from([row.name for row in measured.languages if ! portfolio.upstream(authority, row.name)])
  let owned = set.from([name for name in shown.to_list() if ! portfolio.upstream(authority, name)])
  let record = past ?? history.load(root, shown, ported, owned, rule, measured, repositories)?
  Ok(
    Fleet(
      portfolio: authority,
      docs: docs.visible(docs.load(root)?, rule),
      evidence: measured,
      history: history.limited(record, listed),
      rule:,
      pages: set.from(repositories.keys()),
    ),
  )
}

## A repository's tier, or 4 when the catalog does not manage it.
export pure tier(data: Fleet, name: Str) -> Int {
  if let Ok(repo) = data.portfolio.repositories.get(name) { repo.tier } else { 4 }
}
