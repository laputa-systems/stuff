##! Project reviewed public decision sources through the pinned usr work reader.
use api
use checkout
use intent
use views

const reader_commit = "c4a531fe0ca2fe6f5f85f17a26170f332034ea39"
const reader_digest = "06da827c7107a291ae93264f399615bcdebe76b828544c3b2865635a287fab02"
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
  let code = git(usr, ["show", f"{reader_commit}:tools/work/work.xsh"])?
  guard bytes.from_text(code).sha256().hex() == reader_digest else { fail "usr work reader digest mismatch" }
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
  for entry in manifest.lines() {
    let fields = entry.split("\t")
    guard fields.len() == 2 and rx"^100644 blob [a-f0-9]{40}$".matches(fields[0])
      and rx"^work/decisions/[a-zA-Z0-9._-]+[.]json$".matches(fields[1]) else { fail "unexpected decision tree entry" }
    let contents = git(directory, ["cat-file", "blob", fields[0].words()[2]])?
    (location / fields[1].split("/")[2]).write(contents)
  }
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

type Rank = {negative_impact: Int, id: Str}
type Policy = {version: Int, public: List[Str]}

pure rank(row: Decision) -> Rank {
  Rank(-row.blocked.len(), row.id)
}

proc render(row: Decision) {
  print f"\n{row.id} · {row.status} · {row.repo}"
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
  match row.status {
    Answerable => { print "The answer command prepares an unsigned proposal. The work stays blocked." }
    Action => { print "Record fulfillment separately after the owner acts." }
    Pending => { print "Collect the missing evidence or prerequisite before owner review." }
    Held => { print "This restriction remains in force until explicitly superseded." }
    Resolved => { print "Execution and qualification remain separate." }
  }
}

## The fleet consumes usr's statuses. A partial portfolio cannot grant work authority.
export proc show(repo: Str, all: Bool, holds: Bool, waiting: Bool, machine: Bool, id = "", option = "", brief = false) [fs, process, env, error, io] {
  fail "choose one output format" when brief and machine
  guard [value for value in [all, holds, waiting] if value].len() <= 1 else { fail "choose only one status filter" }
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let file = root / "fleet/catalog.toml"
  let data = api.load_catalog(file)?
  let inventory = views.inventory(data)?
  let policy = codec.read("toml", root / "fleet/policy/decision-sources.toml")?.require_exact(Policy)?
  guard policy.version == 1 else { fail "unknown owner inbox policy" }
  guard repo == "" or repo in policy.public else { fail "INCOMPLETE — repository unavailable in the public inbox" }
  let managed = [item.key for item in inventory if intent.field(item.value, "management") is "managed"]
  let scratch = fs.tempdir()?
  guard let scope = tool(data, root, scratch.host_path()?) else {
    fail f"INCOMPLETE — verified work reader unavailable. Fetch joshuarli/usr at {reader_commit}."
  }
  var rows: List[Decision] = []
  var inputs: List[Input] = []
  var missing = []
  var seen: Set[Str] = set.empty()
  var enrolled: Set[Str] = set.empty()
  for name in policy.public {
    guard name in managed else { fail f"unknown public decision source {name}" }
    guard name not in enrolled else { fail "duplicate decision source" }
    enrolled = enrolled.add(name)
    let directory = if name == stuff { root } else { checkout.location(data, name)? }
    let checked = checkout.validated(directory, name)
    guard let path = checked else { missing += [name]; continue }
    guard let source = load(scope, path, name, if name == stuff { "HEAD" } else { "refs/remotes/origin/HEAD" }) else {
      missing += [name]
      continue
    }
    inputs += [{repo: name, revision: source.revision}]
    for row in source.decisions {
      guard row.id not in seen and row.repo == name else { fail "duplicate or misdirected owner decision" }
      guard [item for item in row.blocked if item.repo not in policy.public].is_empty() else { fail "unverified visibility of blocked reference" }
      seen = seen.add(row.id)
      rows += [row]
    }
  }
  let filter: Filter = if all or id != "" { All } else if holds { Holds } else if waiting { EvidenceOnly } else { Inbox }
  let selected = [row for row in rows if (id == "" or id == row.id) and (repo == "" or row.repo == repo) and visible(row.status, filter)] |> sort-by(rank) |> collect()
  guard id == "" or selected.len() == 1 else { fail "unknown or unavailable decision" }
  if option != "" {
    let row = selected[0]
    let pin = [input for input in inputs if input.repo == row.repo][0]
    let request = ["decision", "answer", (scope.scratch / row.repo).display(), id, option, "--source", row.repo, pin.revision]
    print (invoke(scope, request)?.trim())
    return
  }
  let coverage = {complete: false, catalog: inventory.len(), managed: managed.len(), missing, enrolled: policy.public.len(), loaded: inputs.len(),
    unenrolled: managed.len() - policy.public.len(), freshness: "local Git snapshot, remote freshness and semantic coverage unverified"}
  if machine {
    print ${json.encode({schema: "stuff.fleet.decisions.v1", coverage, inputs, reader_commit, decisions: selected})?}
  } else {
    print f"INCOMPLETE · {inputs.len()} of {managed.len()} managed repositories loaded · {coverage.freshness}"
    for input in inputs { print f"  {input.repo} @ {input.revision}" }
    for name in missing { print f"Unavailable or invalid source — {name}" }
    print f"{selected.len()} shown · {rows.len()} recorded · use --all for holds and evidence gates"
    if brief {
      for row in selected { print f"{row.id} · {row.status} · {row.question}" }
      print f"End of public snapshot · {selected.len()} shown"
    } else {
      for row in selected { render(row) }
    }
  }
}
