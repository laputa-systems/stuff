##! Mirror the published TODO.md snapshot to GitHub issues.

use cache
use checkout
use claims
use github
use intent
use typed_mirrors
use work_gate

const marker = rx"<!-- fleet-todo: ([A-Z]{3,4}-[1-9][0-9]*) -->"
const work_marker = rx"<!-- fleet-work: ([A-Z]{3,4}-[1-9][0-9]*) -->"
const ticket_target = rx"^([^/\s#]+/[^/\s#]+)#([A-Z]{3,4}-[1-9][0-9]*)$"
const field_labels: Map[Str, Str] = {
  area: "Area",
  where: "Where",
  problem: "Problem",
  recommendation: "Recommendation",
  acceptance: "Acceptance",
  fix_with: "Fix with",
  effort: "Effort",
  design: "Design",
}
const field_order = ["area", "where", "problem", "recommendation", "acceptance", "fix_with", "effort", "design"]
const created_window = 86400

enum MirrorLabel: Str {
    Claimed = "claimed",
    Todo = "todo",
    P0 = "p0",
    P1 = "p1",
    P2 = "p2",
    P3 = "p3",
    P4 = "p4",
}

error SyncError = Interrupted

type Ticket = {id: Str, title: Str, body: Str, priority: MirrorLabel?, priority_text: Str, allow_unprioritized: Bool}

type Backlog = {prefix: Str, tickets: List[Ticket], allow_absent_closures: Bool, closed_typed: List[typed_mirrors.Row]}

type Issue = {number: Int, title: Str, body: Str, closed: Bool, ambiguous: Bool, priorities: List[Str]}

type Mirror = {ids: List[Str], issue: Issue}

type Labels = {add: List[MirrorLabel], remove: List[Str]}

type Action = {verb: Verb, id: Str, number: Int?, payload: intent.Object, labels: Labels?, note: Str?}

enum Verb: Str {
    Create = "create",
    Update = "update",
    Reopen = "reopen",
    Relabel = "relabel",
    Close = "close",
    Unchanged = "unchanged",
}

type Plan = {actions: List[Action], errors: List[Str]}

## Work confirmed by GitHub before a successful or interrupted apply.
export type Applied = {action: Str, id: Str?, issue: Int?}

## A repository plan and the writes confirmed during this run.
export type Report = {
  repository: Str,
  revision: Str?,
  skipped: Str?,
  create_labels: List[Str],
  create: List[Str],
  update: List[Str],
  reopen: List[Str],
  relabel: List[Str],
  close: List[Str],
  unchanged: List[Str],
  failed: List[Str],
  applied: List[Applied],
}

## A serial sync may stop before later repositories when GitHub refuses or limits access.
export type RunReport = {repositories: List[Report], stopped: Bool}

pure empty_report(repository: Str) -> Report {
  Report(
    repository:,
    revision: null,
    skipped: null,
    create_labels: [],
    create: [],
    update: [],
    reopen: [],
    relabel: [],
    close: [],
    unchanged: [],
    failed: [],
    applied: [],
  )
}

pure text_at(row: intent.Object, key: Str) -> Result[Str] {
  intent.field(row, key).require()
}

pure priority_label(priority: Str) -> MirrorLabel? {
  match priority {
    "P0" => .P0
    "P1" => .P1
    "P2" => .P2
    "P3" => .P3
    "P4" => .P4
    else => null
  }
}

# Ticket text must not carry a marker that sync would read as its own, or notify a GitHub account.
pure inert(text: Str) -> Str {
  let quiet = rx"(^|[^A-Za-z0-9_])@([A-Za-z0-9])".replace(text, with: r"${1}@" + "\u{200b}" + r"${2}")
  work_marker.replace(marker.replace(quiet, with: r"""&lt;!-- fleet-todo: ${1} -->"""), with: r"""&lt;!-- fleet-work: ${1} -->""")
}

pure render_ticket(repository: Str, branch: Str, id: Str, row: intent.Object) -> Result[Ticket] {
  fail f"todo show returned a different ID for {id}" unless text_at(row, "id")? == id
  let priority_text = text_at(row, "priority") ?? ""
  let title = f"{id} · {priority_text} · {text_at(row, "title")?}"
  var fields = [
    f"- **{field_labels.get(key)?}:** {text_at(row, key)?}"
    for key in field_order
    if key in row
  ]
  if "blocked_by" in row {
    let blockers = intent.field(row, "blocked_by").require(List[Str])?
    fields = [@fields, "- **Blocked by:** " + blockers.join(", ")]
  }

  let anchor = rx"[!-,./:;<=>?@\[\\\]\^`{|}~·‘’“”–—…]".replace(title.lower(), with: "").replace(" ", with: "-")
  let source = f"https://github.com/{repository}/blob/{branch}/TODO.md#{anchor}"
  let body = inert(fields.join("\n")) + f"\n\n[TODO.md]({source})\n\n"
    + "Edit TODO.md, not this issue; fleet todo sync overwrites it.\n\n"
    + f"<!-- fleet-todo: {id} -->"
  Ok(Ticket(id:, title:, body:, priority: priority_label(priority_text), priority_text:, allow_unprioritized: false))
}

proc read_todo(args: List[Str]) -> Result[intent.Object] {
  let result = run.capture --text --timeout=30s todo --file TODO.md @args
  fail f"todo {args[0]}: {result.stderr.trim()}" unless result.status.ok
  Ok(codec.decode("json", result.stdout)?.require()?)
}

proc backlog(repository: Str, branch: Str, source: Str) -> Result[Backlog] {
  let scratch = fs.tempdir()?
  scratch.write(p"TODO.md", source)
  let copy = scratch.host_path()?
  cd (copy) {
    let listed = read_todo(["list", "--json"])?
    let prefix = text_at(listed, "prefix")?
    fail "todo list returned an invalid Prefix" unless rx"^[A-Z]{3,4}$".matches(prefix)
    let rows = intent.field(listed, "tickets").require(List[intent.Object])?
    let ids = [text_at(row, "id")? for row in rows]
    let unique_ids = ids |> unique-by .
    fail "duplicate mutable ticket ID" unless unique_ids.len() == ids.len()
    let tickets = [render_ticket(repository, branch, id, read_todo(["show", "--json", id])?)? for id in ids]
    Backlog(prefix, tickets, allow_absent_closures: true, closed_typed: [])
  }
}

pure typed_ticket(repository: Str, branch: Str, row: typed_mirrors.Row) -> Ticket {
  let {ticket, notes, ..} = row
  let id = ticket.ref.id
  let priority_text = if let value = ticket.priority { f"{value}" } else { "" }
  let title = if priority_text == "" { f"{id} · {ticket.title}" } else { f"{id} · {priority_text} · {ticket.title}" }
  let source = f"https://github.com/{repository}/blob/{branch}/work/tickets"
  let blockers = [f"{ref.repo}#{ref.id}" for ref in ticket.depends_on] + (notes.decision_ids ?? [])
  let fields = [
    {label: "Problem", value: notes.problem ?? ""},
    {label: "Recommendation", value: notes.recommendation ?? ""},
    {label: "Done when", value: (notes.done_when ?? []).join(" ")},
    {label: "Where", value: ticket.scope.join(", ")},
    {label: "Blocked by", value: blockers.join(", ")},
  ]
  let text = [f"- **{label}:** {value}" for {label, value} in fields if value != ""]
  let shown = if text.is_empty() { "" } else { inert(text.join("\n")) + "\n\n" }
  let body = shown + f"Canonical ticket: {id}\n\n[Work record]({source}/{id}.json)\n\nEdit the canonical work record, not this issue; fleet todo sync overwrites it.\n\n<!-- fleet-work: {id} -->\n<!-- fleet-todo: {id} -->"
  Ticket(id:, title:, body:, priority: priority_label(priority_text), priority_text:, allow_unprioritized: true)
}

pure combine(repository: Str, branch: Str, legacy: Backlog?, typed: List[typed_mirrors.Row]) -> Result[Backlog] {
  let prefixes = [row.ticket.ref.id.split("-")[0] for row in typed] |> unique-by .
  fail "ambiguous typed ticket prefixes" when prefixes.len() > 1
  fail "typed work has no ticket prefix" when legacy == null and prefixes.is_empty()
  let prefix = if let found = legacy { found.prefix } else { prefixes[0] }
  fail "typed and TODO prefixes differ" when ! prefixes.is_empty() and prefixes[0] != prefix
  let old = if let found = legacy { found.tickets } else { [] }
  let ids = [ticket.id for ticket in old]
  fail "duplicate mutable ticket ID" unless [row for row in typed if row.ticket.ref.id in ids].is_empty()
  let open = [typed_ticket(repository, branch, row) for row in typed if row.ticket.state == .Open]
  let closed = [row for row in typed if row.ticket.state == .Closed]
  Ok(Backlog(prefix:, tickets: old + open, allow_absent_closures: legacy != null, closed_typed: closed))
}

pure blocked(reply: github.Reply) -> Bool {
  reply.status in [403, 429]
}

pure checked(reply: github.Reply) -> Result[Any] {
  if let problem = reply.problem {
    return Err(SyncError.Interrupted(problem)) when blocked(reply)
    fail problem
  }

  Ok(reply.value)
}

proc viewer(connection: github.Client) -> Result[Str] {
  text_at(checked(github.send_serial(connection, "GET", "user")?)?.require()?, "login")
}

proc list_rows(connection: github.Client, route: Str) -> Result[List[intent.Object]] {
  let replies = github.fetch_pages(connection, [route], respect_limits: true)?
  Ok(checked(replies[0])?.require()?)
}

# Read one GitHub issue as a mirror: a trusted, `todo`-labelled issue that carries a ticket marker.
pure mirror_issue(row: intent.Object, login: Str) -> Result[Mirror?] {
  return Ok(null) when "pull_request" in row or ! claims.trusted_row(row, login)
  let labels = intent.field(row, "labels").require(List[intent.Object])?
  let names = [intent.field(label, "name").require(Str) ?? "" for label in labels]
  return Ok(null) unless "todo" in [name.lower() for name in names]
  let body = intent.field(row, "body").require(Str) ?? ""
  let ids = intent.sorted([marker.captures(hit.text)[1] for hit in marker.find(body)])
  return Ok(null) when ids.is_empty()
  let state = text_at(row, "state")?
  fail f"unexpected GitHub issue state {state}" unless state in ["open", "closed"]
  let issue = Issue(
    number: intent.field(row, "number").require()?,
    title: text_at(row, "title")?,
    body:,
    closed: state == "closed",
    ambiguous: ids.len() > 1,
    priorities: [
      name
      for name in names
      if priority_label(name.upper()) != null
    ],
  )
  Ok(Mirror(ids:, issue:))
}

proc mirrored(connection: github.Client, repository: Str, login: Str) -> Result[Map[Str, List[Issue]]] {
  let rows = list_rows(connection, f"repos/{repository}/issues?state=all&labels=todo&per_page=100")?
  var found: Map[Str, List[Issue]] = {}
  for row in rows {
    guard let mirror = mirror_issue(row, login)? else { continue }
    for id in mirror.ids {
      let previous = found.get(id) ?? []
      found = found.set(id, [@previous, mirror.issue]) unless mirror.issue in previous
    }
  }

  Ok(found)
}

proc created_file(connection: github.Client) -> Path {
  cache.forge_file(connection.base, "fleet-todo-created.json")
}

proc clock_seconds() -> Int {
  time.now() / 1000
}

# Record a mirror this host created. GitHub's issue list can lag a create by many seconds, so a
# run started straight after an apply would otherwise plan the same create again (STUF-215).
proc remember_created(connection: github.Client, repository: Str, id: Str, number: Int) {
  let location = created_file(connection)
  let now = clock_seconds()
  var entries: intent.Object = {}
  for entry in cache.read(location).entries {
    if let Ok(row) = entry.value.require(intent.Object) {
      let at = intent.field(row, "created_at").require(Int) ?? 0
      entries = entries.set(entry.key, row) when now - at < created_window
    }
  }

  let record: intent.Object = {number, created_at: now}
  cache.write(location, entries.set(f"{repository.lower()}#{id}", record))
}

# Add mirrors this host created recently that the issue list does not show yet, read one by one.
proc with_created(
  connection: github.Client,
  repository: Str,
  login: Str,
  found: Map[Str, List[Issue]],
) -> Result[Map[Str, List[Issue]]] {
  let now = clock_seconds()
  let prefix = repository.lower() + "#"
  var merged = found
  for entry in cache.read(created_file(connection)).entries {
    continue unless entry.key.starts_with(prefix)
    let id = entry.key[prefix.count_chars()..]
    continue unless (merged.get(id) ?? []).is_empty()
    guard let row = entry.value.require(intent.Object) else { continue }
    guard let number = intent.field(row, "number").require(Int) else { continue }
    continue when now - (intent.field(row, "created_at").require(Int) ?? 0) >= created_window
    let reply = github.send_serial(connection, "GET", f"repos/{repository}/issues/{number}")?
    continue when reply.status == 404 or reply.status == 410
    guard let mirror = mirror_issue(checked(reply)?.require()?, login)? else { continue }
    merged = merged.set(id, [mirror.issue]) when id in mirror.ids
  }

  Ok(merged)
}

pure conflict(id: Str, issues: List[Issue]) -> Str? {
  if issues.len() > 1 {
    let numbers = [f"#{issue.number}" for issue in issues].join(", ")
    return f"{id}: duplicate fleet-todo issues {numbers}"
  }

  if ! issues.is_empty() and issues[0].ambiguous {
    return f"{id}: issue #{issues[0].number} has multiple fleet-todo markers"
  }

  null
}

## A ticket ID qualified by its GitHub repository.
export type TicketTarget = {repository: Str, id: Str}

## Parse a repository-qualified ticket target, leaving numeric and URL targets to claims.
export pure parse_target(value: Str) -> Result[TicketTarget?, Error] {
  let parts = ticket_target.captures(value)
  return Ok(null) when parts.is_empty()
  Ok(TicketTarget(repository: claims.repository_name(parts[1])?, id: parts[2]))
}

## Resolve exactly one trusted mirrored issue as the numeric target for the claim protocol.
export proc resolve(connection: github.Client, catalog: Result[intent.Object, Error], repository: Str, id: Str) -> Result[claims.Target, Error] {
  let typed_reply = github.send_serial(connection, "GET", f"repos/{repository}/contents/work/tickets")?
  if typed_reply.status != 404 {
    let _ = checked(typed_reply)?.require(List[intent.Object])?
    let data = catalog?
    let repo = checked(github.send_serial(connection, "GET", f"repos/{repository}")?)?.require(intent.Object)?
    let branch = text_at(repo, "default_branch")?
    let directory = checkout.validated(checkout.location(data, repository)?, repository)?
    let revision = published_revision(connection, directory, repository, branch)?
    let rows = typed_mirrors.load(data, directory, repository, revision)?
    guard let typed = rows else { fail "typed work source differs from GitHub" }
    let legacy = legacy_at(directory, repository, branch, revision)?
    let source = combine(repository, branch, legacy, typed)?
    fail f"{id}: no open ticket" unless [row for row in source.tickets if row.id == id].len() == 1
    let issues = mirrored(connection, repository, viewer(connection)?)?.get(id) ?? []
    if let problem = conflict(id, issues) { fail problem }
    fail f"{repository}#{id} has no mirrored issue" when issues.is_empty()
    fail f"{repository}#{id} is mirrored by closed issue #{issues[0].number}" when issues[0].closed
    return Ok(claims.Target(repository, issues[0].number))
  }
  let document = checked(github.send_serial(connection, "GET", f"repos/{repository}/contents/TODO.md")?)?.require(intent.Object)?
  fail "TODO.md has an unsupported encoding" unless text_at(document, "encoding")? == "base64"
  let source = text_at(document, "content")?.replace("\n", with: "").base64_decode()?.utf8()?
  let scratch = fs.tempdir()?
  scratch.write(p"TODO.md", source)
  let prefix = cd (scratch.host_path()?) {
    text_at(read_todo(["list", "--json"])?, "prefix")?
  }?
  fail "todo list returned an invalid Prefix" unless rx"^[A-Z]{3,4}$".matches(prefix)
  fail f"{id}: fleet-todo marker is outside backlog Prefix {prefix}" unless id.starts_with(prefix + "-")
  let issues = mirrored(connection, repository, viewer(connection)?)?.get(id) ?? []
  if let problem = conflict(id, issues) {
    fail problem
  }

  fail f"{repository}#{id} has no mirrored issue; run fleet todo sync --repo {repository} --apply" when issues.is_empty()
  fail f"{repository}#{id} is mirrored by closed issue #{issues[0].number}" when issues[0].closed
  Ok(claims.Target(repository, issues[0].number))
}

proc published_revision(connection: github.Client, directory: Path, repository: Str, branch: Str) -> Result[Str] {
  let reference = f"refs/remotes/origin/{branch}"
  let head = env ({GIT_NO_REPLACE_OBJECTS: "1"}) { checkout.git(directory, ["rev-parse", "--verify", "--end-of-options", reference + "^{commit}"])? }?
  fail f"cannot read {reference}: {head.stderr.trim()}" unless head.ok
  let revision = head.stdout.trim()
  fail "invalid published revision" unless rx"^[0-9a-f]{40}$".matches(revision)
  let branch_path = branch.replace("%", with: "%25").replace("#", with: "%23")
  let remote = checked(github.send_serial(connection, "GET", f"repos/{repository}/git/ref/heads/{branch_path}")?)?
  let target = intent.object_at(remote.require()?, "object")?
  let remote_sha = text_at(target, "sha")?
  fail f"origin/{branch} at {revision} does not match GitHub branch head {remote_sha}" unless revision == remote_sha
  Ok(revision)
}

proc legacy_at(directory: Path, repository: Str, branch: Str, revision: Str) -> Result[Backlog?] {
  let entry = env ({GIT_NO_REPLACE_OBJECTS: "1"}) { checkout.git(directory, ["ls-tree", "--name-only", "-z", revision, "--", "TODO.md"])? }?
  fail f"cannot inspect TODO.md at {revision}: {entry.stderr.trim()}" unless entry.ok
  return Ok(null) when entry.stdout == ""
  let contents = env ({GIT_NO_REPLACE_OBJECTS: "1"}) { checkout.git(directory, ["show", f"{revision}:TODO.md"])? }?
  fail f"cannot read TODO.md at {revision}: {contents.stderr.trim()}" unless contents.ok
  Ok(backlog(repository, branch, contents.stdout)?)
}

pure plan(source: Backlog, issues: Map[Str, List[Issue]], unproven: Map[Str]) -> Plan {
  var errors = []
  for entry in issues {
    if ! entry.key.starts_with(source.prefix + "-") {
      errors = [@errors, f"{entry.key}: fleet-todo marker is outside backlog Prefix {source.prefix}"]
    }

    if let problem = conflict(entry.key, entry.value) {
      errors = [@errors, problem]
    }
  }

  var actions: List[Action] = []
  for ticket in source.tickets {
    if ticket.priority == null and (ticket.priority_text != "" or ! ticket.allow_unprioritized) {
      errors = [@errors, f"{ticket.id}: invalid priority {ticket.priority_text}; expected P0–P4"]
      continue
    }

    let existing = issues.get(ticket.id) ?? []
    let content: intent.Object = {title: ticket.title, body: ticket.body}
    if existing.is_empty() {
      let add = if let label = ticket.priority { [Todo, label] } else { [Todo] }
      let labels = Labels(add:, remove: [])
      actions = [@actions, Action(.Create, ticket.id, null, content, labels:, note: null)]
      continue
    }

    continue when conflict(ticket.id, existing) != null
    let current = existing[0]
    var changes: intent.Object = {}
    if ticket.title != current.title {
      changes = changes.set("title", ticket.title)
    }

    if ticket.body != current.body {
      changes = changes.set("body", ticket.body)
    }

    if ! changes.is_empty() {
      actions = [@actions, Action(.Update, ticket.id, current.number, changes, labels: null, note: null)]
    }

    if current.closed {
      let reopen: intent.Object = {state: "open"}
      actions = [@actions, Action(.Reopen, ticket.id, current.number, reopen, labels: null, note: null)]
    }

    let remove = [name for name in current.priorities if priority_label(name.upper()) != ticket.priority]
    let add = if let label = ticket.priority { if remove.len() == current.priorities.len() { [label] } else { [] } } else { [] }
    if ! add.is_empty() or ! remove.is_empty() {
      let labels = Labels(add:, remove:)
      actions = [@actions, Action(.Relabel, ticket.id, current.number, {}, labels:, note: null)]
    } else if changes.is_empty() and ! current.closed {
      actions = [@actions, Action(.Unchanged, ticket.id, current.number, {}, labels: null, note: null)]
    }
  }

  let ids = [ticket.id for ticket in source.tickets]
  for entry in issues {
    continue when entry.key in ids or ! entry.key.starts_with(source.prefix + "-") or conflict(entry.key, entry.value) != null
    let issue = entry.value[0]
    continue when issue.closed
    let ended = [row for row in source.closed_typed if row.ticket.ref.id == entry.key]
    if let Ok(problem) = unproven.get(entry.key) {
      errors += [f"{entry.key}: closure not verified, issue left open: {problem}"]
      continue
    }
    if !ended.is_empty() {
      let {resolution, completion, ..} = ended[0].notes
      let close: intent.Object = {state: "closed", state_reason: if resolution == .Cancelled { "not_planned" } else { "completed" }}
      let note = if let work = completion { f"Done in {work.revision}. Checked: {inert(work.verified)}" } else if resolution == .Cancelled { "Ticket cancelled." } else { "Ticket accepted through its registered gate." }
      actions = [@actions, Action(.Close, entry.key, issue.number, close, labels: null, note:)]
      continue
    }
    if f"<!-- fleet-work: {entry.key} -->" in issue.body {
      errors += [f"{entry.key}: work record is missing, issue left open"]
      continue
    }
    continue unless source.allow_absent_closures
    let close: intent.Object = {state: "closed", state_reason: "completed"}
    actions = [@actions, Action(.Close, entry.key, issue.number, close, labels: null, note: null)]
  }

  Plan(actions:, errors:)
}

proc repository_labels(connection: github.Client, route: Str) -> Result[Map[Str, Str]] {
  let rows = list_rows(connection, route + "?per_page=100")?
  var labels: Map[Str, Str] = {}
  for row in rows {
    let name = text_at(row, "name")?
    labels = labels.set(name.lower(), name)
  }

  Ok(labels)
}

type Label = {name: Str, created: Bool}

proc create_label(connection: github.Client, route: Str, label: MirrorLabel) -> Result[Label] {
  let name = f"{label}"
  let color = match label {
    Todo => "ededed",
    P0 => "b60205",
    Claimed => "d93f0b",
    P1 => "d93f0b",
    P2 => "fbca04",
    P3 => "fef2c0",
    P4 => "fff9e6",
  }
  var payload: intent.Object = {name, color}
  if label == .Claimed {
    payload = payload.set("description", "Held by a fleet claim")
  }
  let made = github.send_serial(connection, "POST", route, payload)?
  if made.status != 422 {
    let _ = checked(made)?
    return Ok(Label(name, true)) unless label == .Claimed
  }

  let found = checked(github.send_serial(connection, "GET", f"{route}/{name}")?)?
  let existing = text_at(found.require()?, "name")?
  fail f"cannot confirm {name} label" unless existing.lower() == name
  Ok(Label(existing, made.status != 422))
}

proc record_closure(connection: github.Client, route: Str, body: Str, login: Str) -> Result[Bool] {
  let comments = list_rows(connection, route + "?per_page=100")?
  for comment in comments {
    return Ok(false) when claims.trusted_row(comment, login) and (intent.field(comment, "body").require(Str) ?? "") == body
  }

  let payload: intent.Object = {body}
  let _ = checked(github.send_serial(connection, "POST", route, payload)?)?
  Ok(true)
}

proc change(connection: github.Client, route: Str, action: Action, labels: Map[Str, Str]) -> Result[Int] {
  let label_change = action.labels ?? Labels(add: [], remove: [])
  let add = [labels.get(f"{label}")? for label in label_change.add]
  if action.verb == .Create {
    let payload = action.payload.set("labels", add)
    let made = checked(github.send_serial(connection, "POST", route, payload)?)?.require(intent.Object)?
    return Ok(intent.field(made, "number").require()?)
  }

  guard let number = action.number else { fail f"{action.id}: missing issue number" }
  if action.verb == .Relabel {
    let issue_labels = f"{route}/{number}/labels"
    if ! add.is_empty() {
      let payload: intent.Object = {labels: add}
      let _ = checked(github.send_serial(connection, "POST", issue_labels, payload)?)?
    }

    for label in label_change.remove {
      let removed = github.send_serial(connection, "DELETE", f"{issue_labels}/{label}")?
      continue when removed.status == 404
      let _ = checked(removed)?
    }
  } else {
    let _ = checked(github.send_serial(connection, "PATCH", f"{route}/{number}", action.payload)?)?
  }

  Ok(number)
}

pure halted(problem: Error) -> Bool {
  match problem {
    SyncError.Interrupted => true
    else => false
  }
}

type RepoRun = {report: Report, stopped: Bool}

proc reconcile(
  connection: github.Client,
  report: Report,
  login: Str,
  apply: Bool,
  managed: Bool,
  actions: List[Action] = [],
) -> RepoRun {
  var result = report
  let issues = f"repos/{report.repository}/issues"
  var needed: List[MirrorLabel] = if managed { [.Claimed] } else { [] }
  for action in actions {
    if let labels = action.labels {
      needed = [@needed, @labels.add]
    }
  }

  var labels: Map[Str, Str] = {}
  if ! needed.is_empty() {
    let route = f"repos/{report.repository}/labels"
    guard let existing = repository_labels(connection, route) else { |problem|
      result.failed = [@result.failed, problem.message]
      return RepoRun(result, halted(problem))
    }
    labels = existing
    let missing = [label for label in needed if f"{label}" not in labels] |> unique-by .
    result.create_labels = [f"{label}" for label in missing]
    return RepoRun(result, false) unless apply
    for label in missing {
      let name = f"{label}"
      guard let ensured = create_label(connection, route, label) else { |problem|
        result.failed = [@result.failed, problem.message]
        return RepoRun(result, halted(problem))
      }
      labels = labels.set(name, ensured.name)
      if ensured.created {
        result.applied = [@result.applied, Applied(action: f"create {name} label", id: null, issue: null)]
      }
    }
  }

  return RepoRun(result, false) unless apply
  for action in actions {
    continue when action.verb == .Unchanged
    if action.verb == .Close and action.number != null {
      let number = action.number
      guard let revision = report.revision else {
        result.failed = [@result.failed, "missing TODO revision"]
        return RepoRun(result, false)
      }
      let note = action.note ?? f"Ticket removed from TODO.md at `{revision}`."
      let recorded = record_closure(connection, f"{issues}/{number}/comments", note, login)
      guard let wrote = recorded else { |problem|
        result.failed = [@result.failed, f"{action.id}: {problem.message}"]
        return RepoRun(result, halted(problem))
      }
      if wrote {
        result.applied = [@result.applied, Applied(action: "record removal", id: action.id, issue: number)]
      }
    }

    let changed = change(connection, issues, action, labels)
    guard let number = changed else { |problem|
      result.failed = [@result.failed, f"{action.id}: {problem.message}"]
      return RepoRun(result, halted(problem))
    }

    if action.verb == .Create {
      if let Err(problem) = remember_created(connection, report.repository, action.id, number) {
        result.failed = [@result.failed, f"{action.id}: created #{number} but could not record it: {problem.message}"]
      }
    }

    result.applied = [@result.applied, Applied(action: f"{action.verb}", id: action.id, issue: number)]
  }

  RepoRun(result, false)
}

proc repository_report(
  connection: github.Client,
  catalog: intent.Object,
  repository: Str,
  login: Str,
  apply: Bool,
  managed: Bool,
  claim_label_only: Bool,
) -> Result[RepoRun] {
  var report = empty_report(repository)
  let reply = github.send_serial(connection, "GET", f"repos/{repository}")?
  if reply.status == 404 {
    fail github.inaccessible when claim_label_only
    report.skipped = github.inaccessible
    return Ok(RepoRun(report, false))
  }

  let repo = checked(reply)?.require(intent.Object)?
  if intent.field(repo, "archived").require(Bool) {
    report.skipped = "archived"
    return Ok(RepoRun(report, false))
  }

  return Ok(reconcile(connection, report, login, apply, managed)) when claim_label_only
  if ! intent.field(repo, "has_issues").require(Bool) {
    report.skipped = "issues disabled"
    return Ok(reconcile(connection, report, login, apply, managed))
  }

  let branch = text_at(repo, "default_branch")?
  let location = checkout.location(catalog, repository)?
  if ! (location.exists() ?? false) {
    report.skipped = f"no local checkout at {location}"
    return Ok(reconcile(connection, report, login, apply, managed))
  }

  let directory = checkout.validated(location, repository)?
  let revision = published_revision(connection, directory, repository, branch)?
  report.revision = revision
  let branch_path = branch.replace("%", with: "%25").replace("#", with: "%23")
  let typed = typed_mirrors.load(catalog, directory, repository, revision)?
  let legacy = legacy_at(directory, repository, branch_path, revision)?
  if legacy == null and typed == null {
    report.skipped = "no TODO.md"
    return Ok(reconcile(connection, report, login, apply, managed))
  }

  let source = if let rows = typed { combine(repository, branch_path, legacy, rows)? } else if let found = legacy { found } else { fail "missing backlog" }
  let issues = with_created(connection, repository, login, mirrored(connection, repository, login)?)?
  let closing = [row for row in source.closed_typed if ! [issue for issue in issues.get(row.ticket.ref.id) ?? [] if !issue.closed].is_empty()]
  let found = plan(source, issues, typed_mirrors.unproven(directory, repository, revision, closing)?)
  report.failed = found.errors
  report.create = [action.id for action in found.actions if action.verb == .Create]
  report.update = [action.id for action in found.actions if action.verb == .Update]
  report.reopen = [action.id for action in found.actions if action.verb == .Reopen]
  report.relabel = [action.id for action in found.actions if action.verb == .Relabel]
  report.close = [action.id for action in found.actions if action.verb == .Close]
  report.unchanged = [action.id for action in found.actions if action.verb == .Unchanged]
  Ok(reconcile(connection, report, login, apply, managed, found.actions))
}

## Run the requested plans serially. An unreadable backlog is never used to infer removals.
export proc sync(
  connection: github.Client,
  catalog: intent.Object,
  repositories: List[Str],
  archived: List[Str],
  apply: Bool,
  managed: List[Str],
  claim_label_only: Bool,
) -> Result[RunReport, Error] {
  return sync_repositories(connection, catalog, repositories, archived, false, managed, claim_label_only) unless apply
  let location = cache.forge_file(connection.base, "fleet-todo-sync.lock")
  location.parent().mkdir()
  guard let lock = fs.lock(location, nonblocking: true) else { |problem|
    fail f"cannot take fleet todo sync apply lock at {location}: {problem.message}"
  }
  defer { fs.unlock(lock) }
  sync_repositories(connection, catalog, repositories, archived, true, managed, claim_label_only)
}

proc sync_repositories(
  connection: github.Client,
  catalog: intent.Object,
  repositories: List[Str],
  archived: List[Str],
  apply: Bool,
  managed: List[Str],
  claim_label_only: Bool,
) -> Result[RunReport, Error] {
  let login = viewer(connection)?
  var reports = []
  var stopped = false
  for repository in repositories {
    var report = empty_report(repository)
    if repository.lower() in archived {
      report.skipped = "archived"
    } else if stopped {
      report.skipped = "run stopped after a GitHub refusal"
    } else {
      let fetched = repository_report(connection, catalog, repository, login, apply, repository.lower() in managed, claim_label_only)
      if let Ok(result) = fetched {
        report = result.report
        stopped = result.stopped
      } else if let Err(problem) = fetched {
        report.failed = [problem.message]
        stopped = halted(problem)
      }
    }

    reports = [@reports, report]
  }

  Ok(RunReport(reports, stopped))
}
