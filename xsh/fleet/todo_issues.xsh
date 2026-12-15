##! Mirror the published TODO.md snapshot to GitHub issues.

use checkout
use claims
use github
use intent

const marker = rx"<!-- fleet-todo: ([A-Z]{3,4}-[1-9][0-9]*) -->"
const ticket_target = rx"^([^/\s#]+/[^/\s#]+)#([A-Z]{3,4}-[1-9][0-9]*)$"
const field_labels: Map[Str, Str] = {
  area: "Area",
  where: "Where",
  problem: "Problem",
  recommendation: "Recommendation",
  fix_with: "Fix with",
  effort: "Effort",
  design: "Design",
}
const field_order = ["area", "where", "problem", "recommendation", "fix_with", "effort", "design"]

error SyncError = Interrupted

type Ticket = {id: Str, title: Str, body: Str}

type Backlog = {revision: Str, tickets: List[Ticket]}

type Issue = {number: Int, title: Str, body: Str, closed: Bool, ambiguous: Bool}

type Action = {verb: Verb, id: Str, number: Int?, payload: intent.Object}

enum Verb: Str {
    Create = "create",
    Update = "update",
    Reopen = "reopen",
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
  create: List[Str],
  update: List[Str],
  reopen: List[Str],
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
    create: [],
    update: [],
    reopen: [],
    close: [],
    unchanged: [],
    failed: [],
    applied: [],
  )
}

pure text_at(row: intent.Object, key: Str) -> Result[Str] {
  intent.field(row, key).require()
}

pure render_ticket(repository: Str, revision: Str, id: Str, row: intent.Object) -> Result[Ticket] {
  fail f"todo show returned a different ID for {id}" unless text_at(row, "id")? == id
  let title = f"{id} · {text_at(row, "priority")?} · {text_at(row, "title")?}"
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
  let source = f"https://github.com/{repository}/blob/{revision}/TODO.md#{anchor}"
  let rendered = marker.replace(fields.join("\n"), with: r"""&lt;!-- fleet-todo: ${1} -->""")
  let body = rendered + f"\n\n[TODO.md]({source})\n\n"
    + "Edit TODO.md, not this issue; fleet todo sync overwrites it.\n\n"
    + f"<!-- fleet-todo: {id} -->"
  Ok(Ticket(id:, title:, body:))
}

proc read_todo(args: List[Str]) -> Result[intent.Object] {
  let result = run.capture --text --timeout=30s todo --file TODO.md @args
  fail f"todo {args[0]}: {result.stderr.trim()}" unless result.status.ok
  Ok(codec.decode("json", result.stdout)?.require()?)
}

proc backlog(catalog: intent.Object, repository: Str, branch: Str) -> Result[Backlog] {
  let directory = checkout.validated(checkout.location(catalog, repository)?, repository)?
  let reference = f"refs/remotes/origin/{branch}"
  let head = checkout.git(directory, ["rev-parse", "--verify", "--end-of-options", reference + "^{commit}"])?
  fail f"cannot read {reference}: {head.stderr.trim()}" unless head.ok
  let revision = head.stdout.trim()
  let source = checkout.git(directory, ["show", f"{revision}:TODO.md"])?
  fail f"cannot read TODO.md at {revision}: {source.stderr.trim()}" unless source.ok

  let scratch = fs.tempdir()?
  scratch.write(p"TODO.md", source.stdout)
  let copy = scratch.host_path()?
  let tickets = cd (copy) {
    let listed = read_todo(["list", "--json"])?
    let rows = intent.field(listed, "tickets").require(List[intent.Object])?
    let ids = [text_at(row, "id")? for row in rows]
    [render_ticket(repository, revision, id, read_todo(["show", "--json", id])?)? for id in ids]
  }?
  Ok(Backlog(revision, tickets))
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

proc mirrored(connection: github.Client, repository: Str, login: Str) -> Result[Map[Str, List[Issue]]] {
  let rows = list_rows(connection, f"repos/{repository}/issues?state=all&labels=todo&per_page=100")?
  var found: Map[Str, List[Issue]] = {}
  for row in rows {
    continue when "pull_request" in row or ! claims.trusted_row(row, login)
    let labels = intent.field(row, "labels").require(List[intent.Object])?
    continue unless "todo" in [intent.field(label, "name").require(Str) ?? "" for label in labels]
    let body = intent.field(row, "body").require(Str) ?? ""
    let ids = intent.sorted([marker.captures(hit.text)[1] for hit in marker.find(body)])
    continue when ids.is_empty()
    let state = text_at(row, "state")?
    fail f"unexpected GitHub issue state {state}" unless state in ["open", "closed"]
    let issue = Issue(
      number: intent.field(row, "number").require()?,
      title: text_at(row, "title")?,
      body:,
      closed: state == "closed",
      ambiguous: ids.len() > 1,
    )
    for id in ids {
      let previous = found.get(id) ?? []
      found = found.set(id, [@previous, issue]) unless issue in previous
    }
  }

  Ok(found)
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
export proc resolve(connection: github.Client, repository: Str, id: Str) -> Result[claims.Target, Error] {
  let issues = mirrored(connection, repository, viewer(connection)?)?.get(id) ?? []
  if let problem = conflict(id, issues) {
    fail problem
  }

  fail f"{repository}#{id} has no mirrored issue; run fleet todo sync --repo {repository} --apply" when issues.is_empty()
  Ok(claims.Target(repository, issues[0].number))
}

pure plan(source: Backlog, issues: Map[Str, List[Issue]]) -> Plan {
  var errors = []
  for entry in issues {
    if let problem = conflict(entry.key, entry.value) {
      errors = [@errors, problem]
    }
  }

  var actions: List[Action] = []
  for ticket in source.tickets {
    let existing = issues.get(ticket.id) ?? []
    let content: intent.Object = {title: ticket.title, body: ticket.body}
    if existing.is_empty() {
      actions = [@actions, Action(.Create, ticket.id, null, content.set("labels", ["todo"]))]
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
      actions = [@actions, Action(.Update, ticket.id, current.number, changes)]
    }

    if current.closed {
      actions = [@actions, Action(.Reopen, ticket.id, current.number, {state: "open"})]
    }

    if changes.is_empty() and ! current.closed {
      actions = [@actions, Action(.Unchanged, ticket.id, current.number, {})]
    }
  }

  let ids = [ticket.id for ticket in source.tickets]
  for entry in issues {
    continue when entry.key in ids or conflict(entry.key, entry.value) != null
    let issue = entry.value[0]
    if ! issue.closed {
      actions = [@actions, Action(.Close, entry.key, issue.number, {state: "closed", state_reason: "completed"})]
    }
  }

  Plan(actions:, errors:)
}

proc ensure_label(connection: github.Client, route: Str) -> Result[Bool] {
  let label = github.send_serial(connection, "GET", route + "/todo")?
  return Ok(false) when label.problem == null
  if label.status != 404 {
    let _ = checked(label)?
  }

  let payload: intent.Object = {name: "todo", color: "ededed"}
  let made = github.send_serial(connection, "POST", route, payload)?
  if made.status == 422 {
    let _ = checked(github.send_serial(connection, "GET", route + "/todo")?)?
    return Ok(false)
  }

  let _ = checked(made)?
  Ok(true)
}

proc record_removal(connection: github.Client, route: Str, revision: Str, login: Str) -> Result[Bool] {
  let body = f"Ticket removed from TODO.md at `{revision}`."
  let comments = list_rows(connection, route + "?per_page=100")?
  for comment in comments {
    return Ok(false) when claims.trusted_row(comment, login) and (intent.field(comment, "body").require(Str) ?? "") == body
  }

  let payload: intent.Object = {body}
  let _ = checked(github.send_serial(connection, "POST", route, payload)?)?
  Ok(true)
}

proc change(connection: github.Client, route: Str, action: Action) -> Result[Int] {
  if action.verb == .Create {
    let made = checked(github.send_serial(connection, "POST", route, action.payload)?)?.require(intent.Object)?
    return Ok(intent.field(made, "number").require()?)
  }

  guard let number = action.number else { fail f"{action.id}: missing issue number" }
  let _ = checked(github.send_serial(connection, "PATCH", f"{route}/{number}", action.payload)?)?
  Ok(number)
}

pure halted(problem: Error) -> Bool {
  match problem {
    SyncError.Interrupted => true
    else => false
  }
}

type RepoRun = {report: Report, stopped: Bool}

proc apply_plan(
  connection: github.Client,
  report: Report,
  actions: List[Action],
  revision: Str,
  login: Str,
) -> RepoRun {
  var result = report
  let issues = f"repos/{report.repository}/issues"
  if ! report.create.is_empty() {
    let ready = ensure_label(connection, f"repos/{report.repository}/labels")
    guard let created = ready else { |problem|
      result.failed = [@result.failed, problem.message]
      return RepoRun(result, halted(problem))
    }
    if created {
      result.applied = [@result.applied, Applied(action: "create todo label", id: null, issue: null)]
    }
  }

  for action in actions {
    continue when action.verb == .Unchanged
    if action.verb == .Close and action.number != null {
      let number = action.number
      let recorded = record_removal(connection, f"{issues}/{number}/comments", revision, login)
      guard let wrote = recorded else { |problem|
        result.failed = [@result.failed, f"{action.id}: {problem.message}"]
        return RepoRun(result, halted(problem))
      }
      if wrote {
        result.applied = [@result.applied, Applied(action: "record removal", id: action.id, issue: number)]
      }
    }

    let changed = change(connection, issues, action)
    guard let number = changed else { |problem|
      result.failed = [@result.failed, f"{action.id}: {problem.message}"]
      return RepoRun(result, halted(problem))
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
) -> Result[RepoRun] {
  var report = empty_report(repository)
  let repo = checked(github.send_serial(connection, "GET", f"repos/{repository}")?)?.require(intent.Object)?
  if intent.field(repo, "archived").require(Bool) {
    report.skipped = "archived"
    return Ok(RepoRun(report, false))
  }

  if ! intent.field(repo, "has_issues").require(Bool) {
    report.skipped = "issues disabled"
    return Ok(RepoRun(report, false))
  }

  let source = backlog(catalog, repository, text_at(repo, "default_branch")?)?
  let found = plan(source, mirrored(connection, repository, login)?)
  report.revision = source.revision
  report.create = [action.id for action in found.actions if action.verb == .Create]
  report.update = [action.id for action in found.actions if action.verb == .Update]
  report.reopen = [action.id for action in found.actions if action.verb == .Reopen]
  report.close = [action.id for action in found.actions if action.verb == .Close]
  report.unchanged = [action.id for action in found.actions if action.verb == .Unchanged]
  report.failed = found.errors
  Ok(if apply { apply_plan(connection, report, found.actions, source.revision, login) } else { RepoRun(report, false) })
}

## Run the requested plans serially. An unreadable backlog is never used to infer removals.
export proc sync(
  connection: github.Client,
  catalog: intent.Object,
  repositories: List[Str],
  archived: List[Str],
  apply: Bool,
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
      let fetched = repository_report(connection, catalog, repository, login, apply)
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
