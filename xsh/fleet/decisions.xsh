##! Project reviewed public decision sources through the pinned usr work reader.
use api
use checkout
use decision_audit
use decision_sources
use intent
use views
use work_reader

const stuff = "laputa-systems/stuff"

enum DecisionStatus: Str { Answerable = "answerable-now", Action = "owner-action", Pending = "waiting-on-evidence", Held = "standing-hold", Resolved = "resolved" }
enum Filter { Inbox, All, EvidenceOnly, Holds }
enum DecisionKind: Str { Choice = "decision", OwnerAction = "action", StandingHold = "hold" }
enum EvidenceStatus: Str { Ready = "ready", Awaited = "pending", Stale = "stale", Unavailable = "unavailable" }
type Blocked = {repo: Str, id: Str}
type Option = {id: Str, label: Str}
type Evidence = {ref: Str, revision: Str, status: EvidenceStatus}
type Decision = {
  id: Str, repo: Str, question: Str, kind: DecisionKind, options: List[Option], reason: Str, risk: Str,
  recommendation: Str?, blocked: List[Blocked], evidence: List[Evidence], status: DecisionStatus,
  fingerprint: Str, prerequisites: List[Str], answers: List[Str], fulfillment: List[Evidence], version: Int,
}
type Source = {repo: Str, revision: Str, decisions: List[Decision], schema: Str}
type Input = {repo: Str, revision: Str}
enum Management: Str { Managed = "managed", PendingReview = "pending", Ignored = "ignored", Uncatalogued = "uncatalogued" }
enum Disposition: Str { Invalid = "unreadable-or-invalid-records", Empty = "no-records", Loaded = "loaded" }
type Observation = {repo: Str, catalog: Management, remote: Str?, local: Str?, dirty: Bool?, disposition: Disposition}
type Scope = {reader: Path, launcher: Path, scratch: Path}

proc git(dir: Path, argv: List[Str]) -> Result[Str, Error] {
  let response = checkout.git(dir, argv)?
  guard response.ok else { fail "unavailable Git input" }
  Ok(response.stdout)
}

proc tool(data: intent.Object, root: Path, scratch: Path) -> Result[Scope, Error] {
  let directory = if let Ok(location) = e"FLEET_WORK_READER_CHECKOUT" { fp"{location}" } else {
    checkout.location(data, "joshuarli/usr")?
  }
  let usr = checkout.validated(directory, "joshuarli/usr")?
  let code = git(usr, ["show", f"{work_reader.reader_commit}:tools/work/work.xsh"])?
  guard bytes.from_text(code).sha256().hex() == work_reader.reader_digest else { fail "usr work reader digest mismatch" }
  let reader = scratch / "work.xsh"
  reader.write(code)
  Ok({reader, launcher: root / "fleet/xsh", scratch})
}

proc invoke(scope: Scope, argv: List[Str]) -> Result[Str, Error] {
  let response = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off ${scope.launcher} ${scope.reader} "--" @argv
  guard response.status.ok else { fail "usr rejected the decision input or option" }
  Ok(response.stdout)
}

proc load(scope: Scope, directory: Path, name: Str, reference: Str) -> Result[Source, Error] {
  let revision = git(directory, ["rev-parse", "--verify", f"{reference}^{{commit}}"])?.trim()
  guard rx"^[0-9a-f]{40}$".matches(revision) else { fail "invalid input revision" }
  let location = scope.scratch / name
  location.mkdir()
  let manifest = git(directory, ["ls-tree", "-r", revision, "--", "work/decisions"])?
  if manifest == "" {
    return Ok(Source(repo: name, revision:, decisions: [], schema: "work-decisions/1"))
  }
  for entry in manifest.lines() {
    let fields = entry.split("\t")
    guard fields.len() == 2 and rx"^100644 blob [a-f0-9]{40}$".matches(fields[0])
      and rx"^work/decisions/[a-zA-Z0-9._-]+[.]json$".matches(fields[1]) else { fail "unexpected decision tree entry" }
    let contents = git(directory, ["cat-file", "blob", fields[0].words()[2]])?
    (location / fields[1].split("/")[2]).write(contents)
  }
  decode_source(scope, name, revision)
}

proc from_remote(scope: Scope, name: Str, source: decision_sources.Remote) -> Result[Source, Error] {
  guard let revision = source.revision else { fail "missing remote revision" }
  guard let files = source.files else { fail "missing remote decision tree" }
  if files.is_empty() {
    return Ok(Source(repo: name, revision:, decisions: [], schema: "work-decisions/1"))
  }
  let location = scope.scratch / name
  location.mkdir()
  for entry in files { (location / entry.key).write(entry.value) }
  decode_source(scope, name, revision)
}

proc decode_source(scope: Scope, name: Str, revision: Str) -> Result[Source, Error] {
  let location = scope.scratch / name
  let raw = invoke(scope, ["decisions", location.display(), "--source", name, revision])?
  let source = json.decode(raw)?.require_exact(Source)?
  guard source.repo == name and source.revision == revision and source.schema == "work-decisions/1" else { fail "unexpected decision source" }
  Ok(source)
}

pure visible(status: DecisionStatus, filter: Filter) -> Bool {
  match filter {
    Inbox => status == Answerable or status == Action,
    All => true,
    EvidenceOnly => status == Pending,
    Holds => status == Held,
  }
}

## Keep decisions shared with an active project in the default inbox.
export pure active_inbox_scope(repository: Str, blocked: List[Str], tiers: Map[Int]) -> Bool {
  ! [name for name in [repository, @blocked] if (tiers.get(name) ?? 4) <= 2].is_empty()
}

type Rank = {negative_impact: Int, id: Str}
type Policy = {version: Int, public: List[Str]}

pure rank(row: Decision) -> Rank {
  Rank(-row.blocked.len(), row.id)
}

## Only these fields can affect a nonbinding review label.
export type ReviewInput = {id: Str, repo: Str, fingerprint: Str, kind: DecisionKind, status: DecisionStatus, prerequisites: List[Str]}

## Preserve holds, actions and evidence gates even if a classification exists.
export pure review_label(row: ReviewInput, classes: Map[Str, decision_audit.Classification]) -> Str {
  return "" unless row.kind == .Choice and row.status == .Answerable and row.prerequisites.is_empty()
  guard let review = decision_audit.route(classes, repo: row.repo, id: row.id, fingerprint: row.fingerprint) else { return "" }
  f" · maintainer review ({review}, no authority)"
}

pure summary(row: Decision, classes: Map[Str, decision_audit.Classification]) -> Str {
  let blocks = [if item.repo == row.repo { item.id } else { f"{item.repo}#{item.id}" } for item in row.blocked]
  let choice = if let option = row.recommendation {
    f" · recommend {option}"
  } else if row.status == .Action {
    " · action"
  } else if row.status != .Answerable {
    f" · {row.status}"
  } else { "" }
  f"{row.id}{review_label(row, classes)}{choice} · {row.question} · blocks {blocks.join(", ")}"
}

proc render(row: Decision, classes: Map[Str, decision_audit.Classification]) {
  print f"\n{row.id} · {row.status} · {row.repo}{review_label(row, classes)}"
  print $row.question
  print $row.reason
  print f"Blocks { [f"{item.repo} · {item.id}" for item in row.blocked].join(", ") }"
  for option in row.options {
    let label = if row.recommendation == option.id { " (recommended)" } else { "" }
    print f"  {option.id} — {option.label}{label}"
  }
  print f"Risk — {row.risk}"
  for id in row.prerequisites { print f"  Requires decision {id}" }
  for source in row.evidence { print f"  {source.ref} @ {source.revision} ({source.status})" }
  for source in row.fulfillment { print f"  Fulfillment · {source.ref} @ {source.revision} ({source.status})" }
  match row.status {
    Answerable => { print "The answer command prepares an unsigned proposal. The work stays blocked." }
    Action => { print "Record fulfillment separately after the owner acts." }
    Pending => { print "Collect the missing evidence or prerequisite before owner review." }
    Held => { print "This restriction remains in force until explicitly superseded." }
    Resolved => { print "Execution and qualification remain separate." }
  }
}

proc source_checkout(data: intent.Object, root: Path, name: Str) -> Result[Path, Error] {
  let directory = if name == stuff { root } else { checkout.location(data, name)? }
  checkout.validated(directory, name)
}

proc dirty_checkout(directory: Path) -> Bool? {
  guard let status = git(directory, ["status", "--porcelain", "--untracked-files=normal"]) else { return null }
  status != ""
}

# Managed repositories whose decision records the public view does not read. Some are private, so callers
# may show the count but not the names.
proc outside_view(data: intent.Object, names: List[Str]) -> Int {
  let found = collect {
    for name in names {
      guard let directory = checkout.location(data, name) else { continue }
      guard let records = git(directory, ["ls-tree", "--name-only", "refs/remotes/origin/HEAD", "--", "work/decisions"]) else { continue }
      yield name when records != ""
    }
  }
  found.len()
}

## The fleet consumes usr's statuses. A partial portfolio cannot grant work authority.
export proc show(repo: Str, all: Bool, holds: Bool, waiting: Bool, machine: Bool, id = "", option = "", brief = false, owner = false) [fs, process, env, error, io, net, time] {
  fail "restricted records cannot be used for provider briefs or proposals" when owner and (brief or option != "")
  fail "choose one output format" when brief and machine
  guard [value for value in [all, holds, waiting] if value].len() <= 1 else { fail "choose only one status filter" }
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let file = root / "fleet/catalog.toml"
  let data = api.load_catalog(file)?
  let inventory = views.inventory(data)?
  let policy = codec.read("toml", root / "fleet/policy/decision-sources.toml")?.require_exact(Policy)?
  guard policy.version == 1 else { fail "unknown owner inbox policy" }
  let heads: Map[Str, decision_sources.Remote] = if owner { decision_sources.discover(inventory)? } else { {} }
  let names = if owner { intent.sorted(heads.keys()) } else { policy.public }
  guard repo == "" or repo in names else { fail "INCOMPLETE — repository unavailable in this inbox" }
  let managed = [item.key for item in inventory if intent.field(item.value, "management") is "managed"]
  let scratch = fs.tempdir()?
  guard let scope = tool(data, root, scratch.host_path()?) else {
    fail f"INCOMPLETE — verified work reader unavailable. Fetch joshuarli/usr at {work_reader.reader_commit}."
  }
  var rows: List[Decision] = []
  var inputs: List[Input] = []
  var missing = []
  var seen: Set[Str] = set.empty()
  var enrolled: Set[Str] = set.empty()
  var observations: List[Observation] = []
  for name in names {
    guard owner or name in managed else { fail "unknown public decision source" }
    guard name not in enrolled else { fail "duplicate decision source" }
    enrolled = enrolled.add(name)
    let catalog = if let Ok(item) = inventory.get(name) { intent.field(item, "management").require(Management)? } else { Uncatalogued }
    let remote = if owner { heads.get(name)?.revision } else { null }
    let checked = source_checkout(data, root, name)
    let dirty = if let Ok(path) = checked { dirty_checkout(path) } else { null }
    let reference = if name == stuff { "HEAD" } else { "refs/remotes/origin/HEAD" }
    var local = null
    if let Ok(path) = checked {
      if let Ok(resolved) = git(path, ["rev-parse", "--verify", reference]) { local = resolved.trim() }
    }
    let result = if owner { from_remote(scope, name, heads.get(name)?) } else if let Ok(path) = checked {
      load(scope, path, name, local ?? reference)
    } else {
      observations += [Observation(repo: name, catalog:, remote:, local:, dirty:, disposition: .Invalid)]
      missing += [name]
      continue
    }
    guard let source = result else {
      observations += [Observation(repo: name, catalog:, remote:, local:, dirty:, disposition: .Invalid)]
      missing += [name]
      continue
    }
    if source.decisions.is_empty() {
      observations += [Observation(repo: name, catalog:, remote:, local:, dirty:, disposition: .Empty)]
      missing += [name]
      continue
    }
    observations += [Observation(repo: name, catalog:, remote:, local:, dirty:, disposition: .Loaded)]
    inputs += [{repo: name, revision: source.revision}]
    for row in source.decisions {
      guard row.id not in seen and row.repo == name else { fail "duplicate or misdirected owner decision" }
      guard [item for item in row.blocked if item.repo not in names].is_empty() else { fail "unverified visibility of blocked reference" }
      seen = seen.add(row.id)
      rows += [row]
    }
  }
  let filter: Filter = if all or id != "" { All } else if holds { Holds } else if waiting { EvidenceOnly } else { Inbox }
  let tiers = {item.key: intent.field(item.value, "tier").require(Int)? for item in inventory}
  let matching = [row for row in rows if (id == "" or id == row.id) and (repo == "" or row.repo == repo) and visible(row.status, filter)]
  let default_scope = filter == .Inbox and repo == "" and id == ""
  let selected = [row for row in matching if !default_scope or active_inbox_scope(row.repo, [item.repo for item in row.blocked], tiers)] |> sort-by(rank) |> collect()
  let suppressed = matching.len() - selected.len()
  guard id == "" or selected.len() == 1 else { fail "unknown or unavailable decision" }
  if option != "" {
    let row = selected[0]
    let pin = [input for input in inputs if input.repo == row.repo][0]
    let request = ["decision", "answer", (scope.scratch / row.repo).display(), id, option, "--source", row.repo, pin.revision]
    print (invoke(scope, request)?.trim())
    return
  }
  let visibility = if owner { "restricted" } else { "public" }
  let freshness = if owner { "GitHub default revisions checked, semantic coverage unverified" } else { "local Git snapshot, remote freshness and semantic coverage unverified" }
  let unreadable = [item.repo for item in observations if item.disposition == .Invalid]
  let no_records = [item.repo for item in observations if item.disposition == .Empty]
  let local_changes = [item.repo for item in observations if item.dirty == true]
  let checkout_unknown = [item.repo for item in observations if item.dirty == null or item.local == null]
  let divergent = [item.repo for item in observations if item.remote != null and item.local != null and item.remote != item.local]
  let outside = if owner { 0 } else { outside_view(data, [name for name in managed if name not in enrolled]) }
  let coverage = {complete: false, catalog: inventory.len(), managed: managed.len(), missing, enrolled: names.len(), loaded: inputs.len(),
    unreadable, no_records, local_changes, checkout_unknown, divergent,
    unenrolled: [name for name in managed if name not in enrolled].len(), outside_view: outside, suppressed, freshness, visibility, observations}
  if machine {
    print ${json.encode({schema: "stuff.fleet.decisions.v1", coverage, inputs, reader_commit: work_reader.reader_commit, decisions: selected})?}
  } else {
    let classes = codec.read("toml", root / "fleet/policy/decision-review.toml")?.require(Map[Str, decision_audit.Classification])?
    print f"INCOMPLETE · {visibility} · {inputs.len()} of {names.len()} sources loaded · {coverage.freshness}"
    if all {
      for input in inputs { print f"  {input.repo} @ {input.revision}" }
      for item in observations { print f"{item.repo} · {item.disposition}" when item.disposition != .Loaded }
    }
    print f"{selected.len()} shown · {rows.len()} recorded · {unreadable.len()} unreadable · {no_records.len()} without records · use --all for holds and evidence gates"
    if suppressed > 0 { print f"{suppressed} frozen or excluded project decisions hidden · use --all or --repo to inspect" }
    if outside > 0 { print f"Managed repositories with decision records outside this view: {outside} · use --owner in a private session" }
    if brief {
      for row in selected { print f"{row.id} · {row.status} · {row.question}" }
      print f"End of public snapshot · {selected.len()} shown"
    } else if id == "" and filter == .Inbox {
      let detail = if owner { " --owner" } else { "" }
      print f"Read-only · fleet/fleet decision show ID{detail} for options, risks and evidence"
      for row in selected { print (summary(row, classes)) }
    } else {
      for row in selected { render(row, classes) }
    }
  }
}
