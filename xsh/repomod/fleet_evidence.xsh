##! Measured fleet evidence for the dashboard: relationships, languages, CI and owned replacements.
use casefold
use fleet.intent
use fleet_text as text
use language_policy
use upgrades.graph as upgrade_graph
use upgrades.inventory as upgrade_inventory
use upgrades.manifest as upgrade_manifest

## How one repository uses another, by the file that records it.
export enum Tie { Toolchain, Foundation, Action, Image, Bootstrap, Testing, Qualification, Unadopted }

## A provider-to-consumer relationship and the products and files that establish it.
export type Link = {provider: Str, consumer: Str, tie: Tie, products: List[Str], paths: List[Str]}

## A remaining eligible file and its measured lines.
export type EligibleFile = {path: Str, language: Str, lines: Int}

## The source of an eligible embedded command.
export enum EntryKind { CiRun, MakeRecipe }

## A remaining CI run block or Make recipe at its source line.
export type EligibleEntry = {path: Str, line: Int, kind: EntryKind, name: Str, command: Str}
type RawEntry = {path: Str, line: Int, kind: Str, name: Str, command: Str}

## A default-branch head observed by the GitHub metadata source.
export type DefaultHead = {sha: Str, observed_at: Str, age_seconds: Int}

## Accept only timestamped, successful remote metadata, never checkout fallback data.
export pure default_head(row: intent.Object) -> DefaultHead? {
  guard let sha = intent.field(row, "sha").require(Str) else { return null }
  guard let at = intent.field(row, "observed_at").require(Str) else { return null }
  guard let age = intent.field(row, "age_seconds").require(Int) else { return null }
  return null unless rx"^[0-9a-f]{40}$".matches(sha) and at != "" and age >= 0 and intent.field(row, "error") is null
  DefaultHead(sha:, observed_at: at, age_seconds: age)
}

pure eligible_entry(row: RawEntry) -> Result[EligibleEntry, Error] {
  let kind: EntryKind = match row.kind {
    "ci-run" => .CiRun
    "make-recipe" => .MakeRecipe
    else => { fail f"unknown eligible entry kind: {row.kind}" }
  }
  Ok(EligibleEntry(path: row.path, line: row.line, kind:, name: row.name, command: row.command))
}

## Render the source of an eligible embedded command.
export pure entry_kind(kind: EntryKind) -> Str {
  match kind {
    CiRun => "CI run"
    MakeRecipe => "Make recipe"
  }
}

## Orchestration measured in one repository at a commit.
export type Language = {
  name: Str,
  commit: Str,
  orchestration: Map[Str, Int],
  roles: Map[Str, Int],
  runs: Map[Str, Int],
  recipes: Map[Str, Int],
  eligible_files: List[EligibleFile],
  eligible_entries: List[EligibleEntry],
  eligible_files_by_language: Map[Str, Int],
  eligible_lines_by_language: Map[Str, Int],
  eligible_ci_runs: Int,
  eligible_make_recipes: Int,
  comparison_commit: Str?,
  default_head: DefaultHead?,
  files_left: Int,
  entries_left: Int,
  bootstrap: Int,
  legacy_runtimes: List[Str]?,
  native_builds: Int?,
}

## A repository's CI aggregates over its own observation window.
export type Pipeline = {
  name: Str,
  sufficient: Bool,
  window_days: Int,
  job: Str,
  job_p90: Float?,
  green_p50: Float?,
  green_p90: Float?,
  success: Float?,
  flakes: Float?,
  queue_p90: Float?,
  minutes: Float?,
}

## An owned tool release approved for consumers.
export type Release = {tool: Str, version: Str, tag: Str}

## An accepted exception to an owned replacement.
export type Exemption = {consumer: Str, reason: Str, reassess: Str}

## A consumer that still declares the upstream product.
export type Incumbent = {consumer: Str, names: List[Str]}

## An owned replacement and the evidence for each stage of retiring its incumbent.
export type Replacement = {
  producer: Str,
  label: Str,
  releases: List[Release],
  adopters: List[Str],
  canaries: List[Str],
  incumbents: List[Incumbent],
  exempt: List[Exemption],
  detectable: Bool,
}

## A repository's build orchestration disposition.
export type Build = {consumer: Str, entrypoints: List[Str], tasks: Bool, python: Bool}

## Measured evidence limited to visible repositories.
export type Evidence = {
  links: List[Link],
  languages: List[Language],
  desktop: Set[Str]?,
  desktop_revision: Str?,
  unmeasured: List[Str],
  surfaces: List[Str],
  pipelines: List[Pipeline],
  ci_since: Str,
  ci_until: Str,
  replacements: List[Replacement],
  builds: List[Build],
  build_exempt: Map[Str, Str],
}

## The readable name of a relationship.
export pure tie_label(tie: Tie) -> Str {
  match tie {
    Toolchain => "Pinned tool release"
    Foundation => "Shared library"
    Action => "CI action"
    Image => "Container image"
    Bootstrap => "Bootstrap"
    Testing => "Test only"
    Qualification => "Qualification workload"
    Unadopted => "Replacement not adopted"
  }
}

## The stable identifier of a relationship in markup and filters.
export pure tie_key(tie: Tie) -> Str {
  match tie {
    Toolchain => "toolchain"
    Foundation => "foundation"
    Action => "action"
    Image => "image"
    Bootstrap => "bootstrap"
    Testing => "testing"
    Qualification => "qualification"
    Unadopted => "replacement"
  }
}

## Every relationship, in legend order.
export const ties = [
  Toolchain,
  Foundation,
  Action,
  Image,
  Bootstrap,
  Testing,
  Qualification,
  Unadopted,
]

pure repository(node: Str) -> Str { node.split("#")[0] }

pure tie_of(edge: upgrade_graph.Edge) -> Tie {
  let file = edge.path.split("/")[-1]
  if edge.kind == "canary" {
    .Qualification
  } else if edge.kind == "bootstrap" {
    .Bootstrap
  } else if edge.kind == "test" {
    .Testing
  } else if edge.path.starts_with(".github/workflows/") or file == "action.yml" {
    .Action
  } else if "Dockerfile" in file or "Containerfile" in file {
    .Image
  } else if edge.kind == "runtime" {
    .Foundation
  } else {
    .Toolchain
  }
}

pure merged(rows: List[Link]) -> List[Link] {
  var found: Map[Str, Link] = {}
  for row in rows {
    let key = [row.provider, row.consumer, tie_key(row.tie)].join("\u{1}")
    if let Ok(prior) = found.get(key) {
      let products = set.from(prior.products + row.products).to_list() |> sort |> collect()
      let paths = set.from(prior.paths + row.paths).to_list() |> sort |> collect()
      found = found.set(key, {...prior, products: products, paths: paths})
    } else {
      found = found.set(key, row)
    }
  }

  found.values()
}

pure links(graph: upgrade_graph.Graph, shown: Set[Str], exempt: Set[Str]) -> Result[List[Link], Error] {
  let observed: List[Link] = collect {
    for edge in graph.edges {
      let provider = repository(edge.provider)
      let consumer = repository(edge.consumer)
      continue when provider == consumer or provider not in shown or consumer not in shown
      let product = edge.product
      yield Link(
        provider:,
        consumer:,
        tie: tie_of(edge),
        products: if product == null { [] } else { [product] },
        paths: [edge.path],
      )
    }

    for row in graph.substitutions {
      let consumer = intent.field(row, "consumer").require(Str)?
      let provider = intent.field(row, "producer").require(Str)?
      continue when provider not in shown or consumer not in shown or consumer + "\u{1}" + provider in exempt
      yield Link(
        provider:,
        consumer:,
        tie: .Unadopted,
        products: [intent.field(row, "name").require()?],
        paths: [],
      )
    }
  }
  Ok(merged(observed))
}

pure counts(row: intent.Object, key: Str) -> Result[Map[Str, Int], Error] {
  Ok({entry.key: entry.value.require(Int)? for entry in intent.object_at(row, key)?})
}

## Parse one complete inventory observation.
export pure language(name: Str, row: intent.Object) -> Result[Language, Error] {
  var orchestration: Map[Str, Int] = {}
  var roles: Map[Str, Int] = {}
  for entry in intent.object_at(row, "files")? {
    for role in entry.value.require(Map[Str, Int])? {
      if role.key == "orchestration" {
        orchestration = orchestration.set(entry.key, role.value)
      } else {
        roles = roles.set(role.key, (roles.get(role.key) ?? 0) + role.value)
      }
    }
  }

  let shapes = intent.object_at(row, "shapes")?
  let totals = intent.object_at(row, "totals")?
  let eligible = intent.object_at(row, "eligible")?
  let files = intent.field(eligible, "files").require(List[EligibleFile])?
  let entries = [eligible_entry(item)? for item in intent.field(eligible, "entries").require(List[RawEntry])?]
  var file_counts: Map[Str, Int] = {}
  var line_counts: Map[Str, Int] = {}
  for file in files {
    file_counts = file_counts.set(file.language, (file_counts.get(file.language) ?? 0) + 1)
    line_counts = line_counts.set(file.language, (line_counts.get(file.language) ?? 0) + file.lines)
  }
  Ok(
    Language(
      name:,
      commit: intent.field(row, "commit").require()?,
      orchestration:,
      roles:,
      runs: counts(shapes, "ci_runs")?,
      recipes: counts(shapes, "make_recipes")?,
      eligible_files: files,
      eligible_entries: entries,
      eligible_files_by_language: file_counts,
      eligible_lines_by_language: line_counts,
      eligible_ci_runs: intent.field(totals, "ci_runs").require()?,
      eligible_make_recipes: intent.field(totals, "make_recipes").require()?,
      comparison_commit: null,
      default_head: null,
      files_left: intent.field(totals, "eligible_files").require()?,
      entries_left: intent.field(totals, "ci_runs").require(Int)? + intent.field(totals, "make_recipes").require()?,
      bootstrap: roles.get("bootstrap") ?? 0,
      legacy_runtimes: intent.field(totals, "legacy_runtimes").require()?,
      native_builds: if let Ok(found) = intent.field(row, "compiled").require(List[Any]) { found.len() } else { null },
    ),
  )
}

## Read the language inventory below a root for the visible repositories.
export proc languages(root: Path, shown: Set[Str]) [fs, error] -> Result[List[Language], Error] {
  let base = root / "fleet/languages/v1"
  let index = codec.read("json", base / "index.json")?.require(intent.Object)?
  let rows: List[Language] = collect {
    for entry in intent.object_at(index, "repositories")? {
      continue unless entry.key in shown
      continue unless intent.field(entry.value.require()?, "state") is "complete"
      let source = fp"{base}/repos/{entry.key}.json"
      yield language(entry.key, codec.read("json", source)?.require()?)?
    }
  }
  Ok(rows)
}

pure number(row: intent.Object, key: Str) -> Float? {
  let value = intent.field(row, key)
  if let Ok(found) = value.require(Float) { return found }
  if let Ok(found) = value.require(Int) { return found.float() }
  null
}

proc unmeasured(root: Path, shown: Set[Str]) -> Result[List[Str], Error] {
  let index = codec.read("json", root / "fleet/languages/v1/index.json")?.require(intent.Object)?
  let recorded = intent.object_at(index, "repositories")?
  let missing: List[Str] = collect {
    for name in intent.sorted(shown.to_list()) {
      yield name unless intent.field(intent.object_at(recorded, name)?, "state") is "complete"
    }
  }
  Ok(missing)
}

## Read public CI aggregates without the fleet block, which covers every measured repository.
export pure pipelines(document: intent.Object, shown: Set[Str]) -> Result[List[Pipeline], Error] {
  fail "fleet/ci/v1/index.json: expected schema 3" unless intent.field(document, "schema") is 3
  let rows: List[Pipeline] = collect {
    for entry in intent.object_at(document, "repositories")? {
      continue unless entry.key in shown
      let row = entry.value.require(intent.Object)?
      let branch = intent.object_at(row, "default_branch")?
      let critical = intent.field(row, "critical_job").require(intent.Object) ?? {}
      yield Pipeline(
        name: entry.key,
        sufficient: intent.field(row, "sufficient") is true,
        window_days: intent.field(row, "window_days").require()?,
        job: intent.field(critical, "name").require(Str) ?? "",
        job_p90: number(critical, "p90_seconds"),
        green_p50: number(branch, "time_to_green_p50_seconds"),
        green_p90: number(branch, "time_to_green_p90_seconds"),
        success: number(branch, "success_rate"),
        flakes: number(branch, "flake_rate"),
        queue_p90: number(row, "queue_p90_seconds"),
        minutes: number(row, "runner_minutes"),
      )
    }
  }
  Ok(rows)
}

type Policy = {producers: intent.Object, exempt: Map[Str, List[Exemption]]}

pure substitutes(source: intent.Object, shown: Set[Str], rule: text.Visibility) -> Result[Policy, Error] {
  var exempt: Map[Str, List[Exemption]] = {}
  for entry in intent.object_at(source, "exempt")? {
    continue unless entry.key in shown
    for item in intent.object_at(entry.value.require()?, "producers")? {
      let row = item.value.require(intent.Object)?
      let found = Exemption(
        consumer: entry.key,
        reason: text.redact(intent.field(row, "reason").require()?, rule),
        reassess: text.redact(intent.field(row, "reassess").require(Str) ?? "", rule),
      )
      exempt = exempt.set(item.key, (exempt.get(item.key) ?? []) + [found])
    }
  }

  Ok(Policy(producers: intent.object_at(source, "producers")?, exempt:))
}

pure releases(source: intent.Object) -> Result[Map[Str, List[Release]], Error] {
  var found: Map[Str, List[Release]] = {}
  for entry in intent.object_at(source, "tools")? {
    let row = entry.value.require(intent.Object)?
    let owner = intent.field(row, "repository").require(Str)?
    let release = Release(
      tool: entry.key,
      version: intent.field(row, "version").require(Str) ?? "",
      tag: intent.field(row, "tag").require()?,
    )
    found = found.set(owner, (found.get(owner) ?? []) + [release])
  }

  Ok(found)
}

pure distinct(names: List[Str]) -> List[Str] { set.from(names).to_list() |> sort-by(casefold.fold) |> collect() }

pure replacements(
  policy: Policy,
  approved: Map[Str, List[Release]],
  graph: List[Link],
  shown: Set[Str],
  rule: text.Visibility,
) -> Result[List[Replacement], Error] {
  let rows: List[Replacement] = collect {
    for entry in policy.producers {
      continue unless entry.key in shown
      let provided = [row for row in graph if row.provider == entry.key]
      let recorded = entry.value.require(intent.Object)?
      yield Replacement(
        producer: entry.key,
        label: text.redact(intent.field(recorded, "label").require()?, rule),
        releases: approved.get(entry.key) ?? [],
        adopters: distinct([row.consumer for row in provided if row.tie != .Unadopted and row.tie != .Qualification]),
        canaries: distinct([row.consumer for row in provided if row.tie == .Qualification]),
        incumbents: [Incumbent(row.consumer, row.products) for row in provided if row.tie == .Unadopted],
        exempt: policy.exempt.get(entry.key) ?? [],
        detectable: "packages" in recorded or "urls" in recorded or "actions" in recorded or "manifests" in recorded,
      )
    }
  }
  Ok(rows |> sort-by { {a_left: -.incumbents.len(), b_name: .producer} } |> collect())
}

pure builds(source: intent.Object, shown: Set[Str]) -> Result[List[Build], Error] {
  let empty: List[Str] = []
  let rows: List[Build] = collect {
    for entry in intent.object_at(source, "enrolled")? {
      continue unless entry.key in shown
      let row = entry.value.require(intent.Object)?
      let entrypoints = (row.get("entrypoints") ?? empty).require(List[Str])?
      yield Build(
        consumer: entry.key,
        entrypoints:,
        tasks: intent.field(row, "tasks") is true,
        python: ! [name for name in entrypoints if ! name.ends_with(".xsh")].is_empty(),
      )
    }
  }
  Ok(rows)
}

proc document(root: Path, name: Str) -> Result[intent.Object, Error] {
  codec.read(if name.ends_with(".json") { "json" } else { "toml" }, root / name)?.require()
}

## Read relationships from an inventory with the current catalog, manifest and replacement policy.
export proc relationships(
  root: Path,
  index: Path,
  shown: Set[Str],
  rule: text.Visibility,
) [fs, process, env, time, error] -> Result[List[Link], Error] {
  let manifest_file = root / "fleet/upgrades.toml"
  let graph = upgrade_inventory.load(
    root / "fleet/catalog.toml",
    index,
    manifest_file,
    upgrade_manifest.load(manifest_file)?,
  )?
  let policy = substitutes(document(root, "fleet/policy/owned-substitutes.toml")?, shown, rule)?
  let exempt = set.from([item.consumer + "\u{1}" + entry.key for entry in policy.exempt for item in entry.value])
  links(graph, shown, exempt)
}

## Load every measured input for the visible repositories.
export proc load(
  root: Path,
  index: Path,
  shown: Set[Str],
  rule: text.Visibility,
) [fs, process, env, time, error] -> Result[Evidence, Error] {
  let policy = substitutes(document(root, "fleet/policy/owned-substitutes.toml")?, shown, rule)?
  let related = relationships(root, index, shown, rule)?
  let ci = document(root, "fleet/ci/v1/index.json")?
  let window = intent.object_at(ci, "window")?
  let buildlib = document(root, "fleet/policy/buildlib.toml")?
  let surfaces = language_policy.load(root / "fleet/policy/language-policy.toml")?.migrated
  let comparison = intent.object_at(codec.read("json", index / "index.json")?.require()?, "repositories")?
  let raw_languages = languages(root, shown)?
  let measured = [
    {...row, comparison_commit: if let Ok(commit) = intent.field(intent.object_at(comparison, row.name)?, "commit").require(Str) { commit } else { null }}
    for row in raw_languages
  ]
  let closure_file = root / "fleet/laputa-closures.json"
  let closure = if closure_file.exists() { codec.read("json", closure_file)?.require(intent.Object)? } else { {} }
  let desktop = if closure.is_empty() { null } else { set.from(intent.object_at(closure, "desktop")?.keys()) }
  let desktop_revision = if let Ok(revision) = intent.field(closure, "revision").require(Str) { revision } else { null }
  Ok(
    Evidence(
      links: related,
      languages: measured,
      desktop:,
      desktop_revision:,
      unmeasured: unmeasured(root, shown)?,
      surfaces: distinct([row.repository for row in surfaces if row.repository in shown]),
      pipelines: pipelines(ci, shown)?,
      ci_since: intent.field(window, "since").require()?,
      ci_until: intent.field(window, "until").require()?,
      replacements: replacements(policy, releases(document(root, "fleet/policy/tools-lock.toml")?)?, related, shown, rule)?,
      builds: builds(buildlib, shown)?,
      build_exempt: {
        entry.key: text.redact(intent.field(entry.value.require()?, "reason").require(Str) ?? "", rule)
        for entry in intent.object_at(buildlib, "exempt")?
        if entry.key in shown
      },
    ),
  )
}

## Sum a count across measurements, by key.
export pure tally(rows: List[Map[Str, Int]]) -> Map[Str, Int] {
  var total: Map[Str, Int] = {}
  for row in rows {
    for entry in row { total = total.set(entry.key, (total.get(entry.key) ?? 0) + entry.value) }
  }

  total
}

## Add every value of a count.
export pure sum(row: Map[Str, Int]) -> Int {
  var total = 0
  for entry in row { total += entry.value }
  total
}
