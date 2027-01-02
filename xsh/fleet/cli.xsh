##! Inspect Stuff's fleet intent using offline or cached observations, and claim GitHub work.

use api
use changes
use claims
use decisions
use github
use intent
use pulls
use repomod.version
use todo_check
use todo_issues
use views
use work_packet

const json_token = rx"\x22(?:\\.|[^\\\x22])*\x22|[,:]|[^\x22,:]+"
const overview = """
  usage: fleet COMMAND [OPTIONS]

  api       Read one JSON snapshot or apply request from stdin
  validate  Validate local intent
  brief     Summarize the fleet
  show      Display complete fleet views
  ready     Display ready campaigns and blockers
  work      Resolve typed Git records or resume a claimed work packet
  decisions Show the owner inbox with its coverage limits
  decision  Inspect an owner decision or prepare an answer
  prs       List open pull requests and what each needs (fleet prs --help)
  changes   Report fleet changes since a cursor (fleet changes --help)
  claim     Claim GitHub issues and pull requests (fleet claim --help)
  todo      Check TODO.md, or mirror its tickets to GitHub issues (fleet todo check|sync --help)

  Run fleet COMMAND --help for options, or fleet --version. --catalog PATH overrides
  REPOMOD_CATALOG (default: fleet/catalog.toml).

  Exit 0: response, possibly with incomplete observations; inspect sources.
  Exit 1: catalog error; check the catalog path and contents.
  Exit 2: invalid request; correct the request or command arguments.
  Exit 3: revision conflict; re-read the catalog and reconsider the plan.

  fleet changes: exit 10 when --check finds unacknowledged changes.
  Exit 4: --ack refused; the cursor is unchanged.
  """
const help_text = overview + "\n\n" + version.footer

const changes_help = r"""
  usage: fleet changes --as CLAIMANT [REPO... | --owner OWNER | --tag TAG] [OPTIONS]

  Read a delta feed of external fleet activity since the cursor: pull requests and issues
  opened, merged, closed or marked ready; default-branch commits touching coordination
  files (docs/roadmap.md, TODO.md, AGENTS.md, ROADMAP.md, docs/**/roadmap*.md, work/tickets/,
  work/decisions/); releases; and claims acquired, taken over, released or expired.

  --as ID           <harness>:<host>:<session> naming the claimant; required
  --since RFC3339   Override the window for this read only
  --ack AS_OF       Acknowledge the reviewed pending read with this exact as_of; no API read
  --check           Exit 10 for changes, 0 for none, 1 when the read had errors
  --json            Machine-readable output (stuff.fleet.changes.v1)

  Every read writes a pending record. Review its output, then run
  `fleet changes --as NAME --ack AS_OF` with the printed as_of and the same filter to
  advance the cursor. The cursor is stored at
  ${XDG_STATE_HOME:-~/.local/state}/stuff/fleet-changes/<claimant>.json with its scope,
  repository heads and claim comment baseline. The pending record is beside it as
  <claimant>.pending.json. --since is
  refused with --ack, and --ack refuses a pending read whose window starts after the stored
  cursor, even when that cursor's scope differs from the pending read. A cursor whose scope
  differs from the selection is ignored for the read window and the read uses the last 24
  hours, with a note. To recover, delete the cursor, or pass --since no later than the old
  cursor's as_of. Read-only: GitHub and the catalog are never written.
  Exit 0: report, possibly with incomplete observations; or ack done.
  Exit 1: local or API failure; --check saw a read error.
  Exit 2: usage. Exit 4: --ack refused. Exit 10: --check found changes.
  """

proc catalog_file() -> Path {
  let name = e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"
  fp"{name}"
}

pure snapshot(
  names: List[Str],
  repos: List[Str],
  inventory: Str,
  owners: List[Str],
  tags: List[Str],
  freshness: Str,
  limit: Int?,
  offset: Int,
  tiers: List[Int] = [],
) -> intent.Object {
  {
    schema: views.schema,
    op: "snapshot",
    views: names,
    freshness,
    limit,
    offset,
    select: {inventory, repos, owners, tags, tiers},
  }
}

proc read_request() -> Result[intent.Object, Error] {
  let text = io.stdin_text()?
  let value = codec.decode("json", text)?
  let request = intent.record(value, "request")?
  let op = intent.field(request, "op")
  fail "api supports snapshot and apply" unless op is "snapshot" or op is "apply"
  Ok(request)
}

pure summary(brief: intent.Object, key: Str) -> Result[Str] {
  let rows = intent.object_at(brief, key)?
  let entries = [f"{item.key} {item.value.require(Int)?}" for item in rows]
  Ok(if entries.is_empty() { "none" } else { entries.join(", ") })
}

pure spaced(wire: Str) -> Str {
  let parts = [
    if found.text == "," or found.text == ":" { found.text + " " } else { found.text }
    for found in json_token.find(wire)
  ]
  parts.join("")
}

proc render(body: intent.Object, names: List[Str]) [error, io] {
  if intent.field(body, "op") is "validate" {
    let revision = intent.field(body, "intent_revision").require(Str)?
    print f"valid catalog ({revision})"
    return
  }

  let results = intent.object_at(body, "results")?
  for name in names {
    let result = intent.object_at(results, name)?
    if name == "brief" {
      let as_of = intent.field(body, "as_of").require(Str)?
      print f"Fleet brief · {as_of}"
      let counted = if "pull_requests" in result { ["pull_requests"] } else { [] }
      for key in ["management", "standing", "repositories", "campaigns", @counted] {
        let line = summary(result, key)?
        print f"{key}: {line}"
      }

      let ready = intent.field(result, "ready").require(List[Str])?
      let available = if ready.is_empty() { "none" } else { ready.join(", ") }
      let blocked = intent.field(result, "blocked").require(Int)?
      let conflicts = intent.field(result, "conflicts").require(Int)?
      print f"ready: {available}; blocked: {blocked}; conflicts: {conflicts}"
      let staffed = intent.field(result, "staffed").require(List[Str])?
      if ! staffed.is_empty() {
        print f"staffed: {staffed.join(", ")}"
      }
    } else {
      let total = intent.field(result, "total").require(Int)?
      if total == 0 {
        print f"{name}: none"
        continue
      }

      print f"{name} ({total}):"
      for row in intent.field(result, "items").require(List[Any])? {
        let wire = spaced(codec.encode("json", row)?)
        print f"  {wire}"
      }

      let next = intent.field(result, "next_offset").require(Int?)?
      if next != null {
        print f"  next offset: {next}"
      }
    }
  }

  let sources = intent.object_at(body, "sources")?
  let incomplete = [
    item.key
    for item in sources
    if intent.field(item.value.require()?, "complete") is false
  ]
  if ! incomplete.is_empty() {
    print f"incomplete: {incomplete.join(", ")}; see fleet show --json"
  }

  Ok()
}

proc output(reply: api.Reply, machine: Bool, names: List[Str]) [error, io] {
  if reply.status != 0 {
    let detail = intent.object_at(reply.body, "error")?
    let message = intent.field(detail, "message").require(Str)?
    io.write_stderr(f"fleet: {message}\n")
  }

  if machine {
    print (codec.encode("json", reply.body)?)
  } else if reply.status == 0 {
    render(reply.body, names)
  }

  exit reply.status when reply.status != 0
  Ok()
}

# The repositories whose pull requests are worth reading: the managed, unarchived part of a
# selection.
proc pull_scope(inventory: Map[Str, intent.Object], selected: List[Str]) -> Result[List[Str]] {
  var names = []
  for name in selected {
    let row = inventory.get(name)?
    if intent.field(row, "management") is "managed" and intent.field(row, "recorded_archived") is false {
      names = [@names, name]
    }
  }

  Ok(names)
}

# Add the pull request count to a brief. It is left out only when nothing is known: offline
# with no cached observation, or an empty selection.
proc with_pulls(file: Path, request: intent.Object, reply: api.Reply) -> Result[api.Reply] {
  let inventory = views.inventory(api.load_catalog(file)?)?
  let chosen = views.normalize_snapshot(request, inventory)?
  let names = pull_scope(inventory, chosen.repositories)?
  return Ok(reply) when names.is_empty()

  let report = pulls.report(names, chosen.freshness, pulls.default_stale_hours)?
  return Ok(reply) when chosen.freshness == "offline" and report.observed == 0

  var counts = report.counts
  let incomplete = [name for name in names if name in report.errors].len()
  if incomplete > 0 {
    counts = counts.set("incomplete", incomplete)
  }

  var results = intent.object_at(reply.body, "results")?
  let brief = intent.object_at(results, "brief")?
  results = results.set("brief", brief.set("pull_requests", counts))
  Ok({status: reply.status, body: reply.body.set("results", results)})
}

# The count is an addition to the brief, so failing to read it must not lose the rest.
proc brief_with_pulls(file: Path, request: intent.Object, reply: api.Reply) -> api.Reply {
  let added = with_pulls(file, request, reply)
  if let Ok(found) = added {
    return found
  } else if let Err(problem) = added {
    io.write_stderr(f"fleet brief: pull requests unread: {printable(problem.message)}\n")
  }

  reply
}

proc execute(file: Path, request: Result[intent.Object, Error], machine: Bool, names: List[Str], count_pulls = false) {
  let result = try {
    let value = request?
    let answered = api.dispatch(file, p"fleet", value)?
    if count_pulls and answered.status == 0 { brief_with_pulls(file, value, answered) } else { answered }
  }
  let reply = if let Ok(response) = result {
    response
  } else if let Err(problem) = result {
    api.rejected(2, "invalid_request", problem.message)
  } else {
    api.rejected(2, "invalid_request", "invalid request")
  }
  output(reply, machine, names)
}

cli main(...unknown: List[Str]) [error, io] with {name: "fleet", help: help_text} {
  if unknown == ["--version"] or unknown == ["version"] {
    io.write_stdout(version.text("fleet", unix.isatty(fd: 1)))
    return
  }

  io.write_stderr(help_text + "\n")
  if ! unknown.is_empty() {
    io.write_stderr(f"fleet: unknown command {unknown[0]}\n")
  }

  exit 2
}

cli main api(catalog = catalog_file()) [fs, net, process, env, time, error, io] with {
  name: "fleet api",
  help: "Read one fleet request on stdin and emit one JSON response.",
} {
  execute(catalog, read_request(), true, [])
}

cli main work(sources = "", verify = "", packet = "", claimant = "") with {
  name: "fleet work",
  help: "Resolve committed work in Stuff or --sources FILE. --verify REPORT rejects stale or changed output. --packet ID --as CLAIMANT requires --verify and a current claim on the ticket's issue.",
  parameters: {claimant: {form: "--as CLAIMANT"}},
} {
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  fail "run from the Stuff checkout root" unless p".".resolve()? == root
  fail "use --packet ID and --as CLAIMANT together" when packet.is_empty() != claimant.is_empty()
  fail "work packet needs a verified local report" when packet != "" and (sources != "" or verify == "")
  let inputs = if sources == "" { [] } else { ["--sources", sources] }
  let prior = if verify == "" { [] } else { ["--verify", verify] }
  let result = run.capture --text fleet/xsh xsh/work-pilot/replay_cli.xsh "--" @inputs @prior
  fail f"work replay failed: {result.stderr}" unless result.status.ok
  if packet == "" {
    print result.stdout.trim()
  } else {
    let number = work_packet.campaign_issue(packet)? ?? todo_issues.resolve(github.client(), api.load_catalog(catalog_file()), "laputa-systems/stuff", packet)?.number
    print ${json.encode(work_packet.current(result.stdout, packet, claimant, number)?)?}
  }
}

cli main decisions(repo = "", all = false, holds = false, waiting = false, machine = false, brief = false, owner = false) [fs, process, env, error, io, net, time] with {
  name: "fleet decisions",
  help: "Show public decisions. --owner queries GitHub and includes private records. Never forward owner output.",
  parameters: {machine: {form: "--json"}, waiting: {form: "--waiting-on-evidence"}},
} {
  decisions.show(repo, all, holds, waiting, machine, brief:, owner:)
}

cli main decision show(id: Str, machine = false, owner = false) [fs, process, env, error, io, net, time] with {
  name: "fleet decision show",
  help: "Read one decision including its prerequisites.",
  parameters: {machine: {form: "--json"}},
} {
  decisions.show("", false, false, false, machine, id:, owner:)
}

cli main decision answer(id: Str, option: Str) [fs, process, env, error, io, net, time] with {
  name: "fleet decision answer",
  help: "Prepare an unsigned owner answer proposal. This grants no authority.",
} {
  decisions.show("", false, false, false, true, id:, option:)
}

cli main validate(catalog = catalog_file(), machine = false) [fs, net, process, env, time, error, io] with {
  name: "fleet validate",
  help: "Validate local fleet intent without remote requests.",
  parameters: {machine: {form: "--json"}},
} {
  let request: intent.Object = {schema: views.schema, op: "validate"}
  execute(catalog, Ok(request), machine, [])
}

cli main brief(
  catalog = catalog_file(),
  inventory = "all",
  owners: List[Str] = [],
  tags: List[Str] = [],
  tiers: List[Int] = [],
  freshness = "cached",
  limits: List[Int] = [],
  offset = 0,
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet brief",
  help: "Show a compact fleet briefing.",
  parameters: {
    machine: {
      form: "--json",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    tiers: {
      form: "--tier N",
    },
    limits: {
      form: "--limit N",
    },
  },
} {
  let names = ["brief"]
  let limit: Int? = if limits.is_empty() { null } else { limits[-1] }
  execute(
    catalog,
    Ok(snapshot(names, repos, inventory, owners, tags, freshness, limit, offset, tiers)),
    machine,
    names,
    true,
  )
}

cli main show(
  catalog = catalog_file(),
  inventory = "all",
  owners: List[Str] = [],
  tags: List[Str] = [],
  tiers: List[Int] = [],
  freshness = "cached",
  limits: List[Int] = [],
  offset = 0,
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet show",
  help: "Show all fleet views, including planning and source coverage.",
  parameters: {
    machine: {
      form: "--json",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    tiers: {
      form: "--tier N",
    },
    limits: {
      form: "--limit N",
    },
  },
} {
  let names = views.views + views.extra_views
  let limit: Int? = if limits.is_empty() { null } else { limits[-1] }
  execute(catalog, Ok(snapshot(names, repos, inventory, owners, tags, freshness, limit, offset, tiers)), machine, names)
}

cli main ready(
  catalog = catalog_file(),
  inventory = "all",
  owners: List[Str] = [],
  tags: List[Str] = [],
  tiers: List[Int] = [],
  freshness = "cached",
  limits: List[Int] = [],
  offset = 0,
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet ready",
  help: "Show eligible campaigns and reasons remaining work is blocked.",
  parameters: {
    machine: {
      form: "--json",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    tiers: {
      form: "--tier N",
    },
    limits: {
      form: "--limit N",
    },
  },
} {
  let names = ["ready", "blockers"]
  let limit: Int? = if limits.is_empty() { null } else { limits[-1] }
  execute(catalog, Ok(snapshot(names, repos, inventory, owners, tags, freshness, limit, offset, tiers)), machine, names)
}

pure elapsed(seconds: Int?) -> Str {
  return "unknown" when seconds == null
  return f"{seconds / 60}m" when seconds < 3600
  return f"{seconds / 3600}h" when seconds < 172800
  f"{seconds / 86400}d"
}

# Titles, branches and claimant names are written by others; control and direction
# characters must not reach a terminal.
pure printable(value: Str) -> Str {
  rx"[\x00-\x1f\x7f-\x9f\u200e\u200f\u202a-\u202e\u2066-\u2069]".replace(value, with: " ")
}

pure pull_line(row: intent.Object) -> Result[Str] {
  let repository = intent.field(row, "repository").require(Str)?
  let number = intent.field(row, "number").require(Int)?
  let reasons = intent.field(row, "needs").require(List[Str])?
  let action = if reasons.is_empty() { "-" } else { reasons.join(",") }
  let ci = intent.field(row, "ci").require(Str)?
  let mergeable = intent.field(row, "mergeable").require(Str)?.lower()
  let age = elapsed(intent.field(row, "age_seconds").require()?)
  let pushed = if intent.field(row, "push_source") is "commit" { "committed" } else { "pushed" }
  let idle = elapsed(intent.field(row, "since_push_seconds").require()?)
  let draft = if intent.field(row, "draft") is true { "draft  " } else { "" }
  var claimed = if intent.field(row, "claim_unread") is true { "claim unread" } else { "unclaimed" }
  if let Ok(claim) = intent.field(row, "claim").require(intent.Object) {
    let claimant = printable(intent.field(claim, "claimant").require()?)
    let expired = if intent.field(claim, "live") is false { " (expired)" } else { "" }
    claimed = f"claimed by {claimant}{expired}"
  }

  let title = printable(intent.field(row, "title").require()?)
  let state = f"ci {ci}  {mergeable}  open {age}  {pushed} {idle} ago"
  Ok(f"{action}  {repository}#{number}  {state}  {claimed}  {draft}{title}")
}

type Gathered = {report: pulls.Report, as_of: Str, repositories: Int, incomplete: Int}

proc select_repositories(data: intent.Object, request: intent.Object) -> Result[List[Str]] {
  let inventory = views.inventory(data)?
  let chosen = views.normalize_snapshot(request, inventory)?
  let names = pull_scope(inventory, chosen.repositories)?
  let named = intent.field(intent.object_at(request, "select")?, "repos").require(List[Str])?
  let unmanaged = [name for name in chosen.repositories if ! named.is_empty() and ! (name in names)]
  fail f"not a managed repository: {unmanaged.join(", ")}" when ! unmanaged.is_empty()
  Ok(names)
}

proc gather_pulls(data: intent.Object, request: intent.Object, stale_hours: Int) -> Result[Gathered] {
  fail "--stale-hours must be at least 1" when stale_hours < 1
  let names = select_repositories(data, request)
  guard let selected = names else { |problem|
    fail printable(problem.message)
  }
  let chosen = views.normalize_snapshot(request, views.inventory(data)?)?
  let report = pulls.report(selected, chosen.freshness, stale_hours)?
  let incomplete = [name for name in selected if name in report.errors].len()
  Ok({report, as_of: claims.stamp(time.now() / 1000)?, repositories: selected.len(), incomplete})
}

proc prs_report(file: Path, request: intent.Object, stale_hours: Int, machine: Bool) {
  guard let data = api.load_catalog(file) else { |problem|
    io.write_stderr(f"fleet prs: {printable(problem.message)}\n")
    exit 1
  }
  let gathered = gather_pulls(data, request, stale_hours)
  guard let done = gathered else { |problem|
    io.write_stderr(f"fleet prs: {printable(problem.message)}\n")
    exit 2
  }

  let report = done.report
  if machine {
    let body: intent.Object = {
      schema: pulls.schema,
      as_of: done.as_of,
      stale_hours,
      repositories: done.repositories,
      observed: report.observed,
      counts: report.counts,
      pulls: report.rows,
      errors: report.errors,
    }
    print (codec.encode("json", body)?)
    return
  }

  for failure in report.errors {
    io.write_stderr(f"fleet prs: {failure.key}: {printable(failure.value)}\n")
  }

  let total = report.rows.len()
  print f"Open pull requests · {done.as_of} · {total} in {report.observed} of {done.repositories} repositories read"
  for row in report.rows {
    print (pull_line(row)?)
  }

  if done.incomplete > 0 {
    print f"incomplete: {done.incomplete} of {done.repositories} repositories not fully read; causes on stderr"
  }

  Ok()
}

pure change_line(row: intent.Object) -> Result[Str] {
  let stamp_value = intent.field(row, "time").require(Str)?
  let kind = intent.field(row, "kind").require(Str)?
  let ref = intent.field(row, "ref").require(Str)?
  let title = printable(pulls.text(row, "title") ?? "")
  let url = printable(pulls.text(row, "url") ?? "")
  var extra = ""
  if let Ok(files) = intent.field(row, "coordination_files").require(List[Str]) {
    let shown = [printable(name) for name in files]
    extra = f"  [{shown.join(", ")}]"
  }

  Ok(f"  {stamp_value}  {kind}  {printable(ref)}  {title}{extra}  {url}")
}

proc usage_error(message: Str) {
  io.write_stderr(f"fleet changes: {message}\n")
  exit 2
}

proc changes_ack(name: Str, wanted: changes.Scope, state: Str, ack: Str, machine: Bool) {
  let pending_path = changes.pending_file(name, state)
  let read = changes.read_pending(pending_path)
  guard let pending = read else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  if pending == null {
    io.write_stderr(f"fleet changes: --ack refused: no pending read for {name}\n")
    exit 4
  }

  let record = pending
  if record.as_of != ack {
    io.write_stderr(f"fleet changes: --ack refused: pending read is {record.as_of}, not {ack}\n")
    exit 4
  }

  if ! changes.same_scope(record.scope, wanted) {
    io.write_stderr("fleet changes: --ack refused: the filter differs from the pending scope\n")
    exit 4
  }

  let location = changes.cursor_file(name, state)
  let loaded = changes.read_cursor(location, name)
  guard let cursor = loaded else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  if cursor != null {
    let started_result = changes.parse_stamp(record.since)
    guard let started = started_result else { |problem|
      io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
      exit 1
    }
    let ended_result = changes.parse_stamp(cursor.as_of)
    guard let ended = ended_result else { |problem|
      io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
      exit 1
    }
    if started > ended {
      io.write_stderr(
        f"fleet changes: --ack refused: the pending read starts at {record.since}, after the cursor at {cursor.as_of}\n",
      )
      exit 4
    }
  }

  if ! record.complete {
    io.write_stderr("fleet changes: --ack refused: the pending read was incomplete\n")
    exit 4
  }

  let next = changes.Cursor(
    schema: changes.cursor_schema,
    claimant: name,
    scope: record.scope,
    as_of: record.as_of,
    heads: record.heads,
    claims: record.claims,
  )
  let written = changes.write_cursor(location, next)
  guard let _ = written else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  if machine {
    print (codec.encode("json", next)?)
  } else {
    print f"acknowledged {record.as_of}"
  }

  Ok()
}

proc changes_report(
  file: Path,
  claimant: Str,
  repos: List[Str],
  owners: List[Str],
  tags: List[Str],
  since: Str,
  ack: Str,
  check: Bool,
  machine: Bool,
) {
  if claimant == "" {
    usage_error("pass --as to name yourself; `fleet claim name` prints a new name to keep")
  }

  if ack != "" and (since != "" or check) {
    usage_error("--ack cannot be combined with --since or --check")
  }

  let named = claims.claimant_name(claimant)
  guard let name = named else { |problem|
    usage_error(printable(problem.message))
    return
  }
  let since_override: Str? = if since == "" { null } else { since }
  if let provided = since_override {
    let parsed = changes.parse_stamp(provided)
    guard let _ = parsed else { |problem|
      usage_error(printable(problem.message))
      return
    }
  }

  let data_result = try { api.load_catalog(file)? }
  guard let data = data_result else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let request = snapshot(["brief"], repos, "all", owners, tags, "cached", null, 0)
  let selected = select_repositories(data, request)
  guard let selection = selected else { |problem|
    usage_error(printable(problem.message))
    return
  }

  let wanted = changes.scope(repos, owners, tags)
  let root = claims.state_root()
  guard let state = root else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  if ack != "" {
    changes_ack(name, wanted, state, ack, machine)
    return
  }

  let location = changes.cursor_file(name, state)
  let loaded = changes.read_cursor(location, name)
  guard let cursor = loaded else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let now = time.now() / 1000
  let local_epoch = now - changes.settling_margin
  let local_as_of_result = claims.stamp(local_epoch)
  guard let local_as_of = local_as_of_result else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let local_bounds = changes.read_window(cursor, wanted, since_override, local_epoch)
  guard let local_window = local_bounds else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let local_since_result = claims.stamp(local_window.since)
  guard let local_since = local_since_result else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let pending_path = changes.pending_file(name, state)
  let connection = github.client()
  let opened_result = changes.repository_states(connection, selection)
  guard let opened = opened_result else { |problem|
    let failed = changes.write_pending(
      pending_path,
      changes.Pending(as_of: local_as_of, since: local_since, scope: wanted, complete: false, heads: {}, claims: {}),
    )
    let _ = failed
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let server_now = opened.date ?? now
  let as_of_epoch = server_now - changes.settling_margin
  let as_of_result = claims.stamp(as_of_epoch)
  guard let as_of = as_of_result else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let bounds = changes.read_window(cursor, wanted, since_override, as_of_epoch)
  guard let window = bounds else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let since_result = claims.stamp(window.since)
  guard let since_stamp = since_result else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let result = changes.report(
    connection,
    selection,
    opened.reads,
    window.since,
    as_of_epoch,
    window.heads,
    window.claims,
  )
  guard let found = result else { |problem|
    let failed = changes.write_pending(
      pending_path,
      changes.Pending(as_of:, since: since_stamp, scope: wanted, complete: false, heads: {}, claims: {}),
    )
    let _ = failed
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  let pending = changes.Pending(
    as_of:,
    since: found.since,
    scope: wanted,
    complete: found.errors.is_empty(),
    heads: found.heads,
    claims: found.claims,
  )
  let saved = changes.write_pending(pending_path, pending)
  guard let _ = saved else { |problem|
    io.write_stderr(f"fleet changes: {printable(problem.message)}\n")
    exit 1
  }
  var before = null
  if cursor != null {
    before = cursor.as_of
  }

  if machine {
    let body: intent.Object = {
      schema: changes.schema,
      as_of: found.as_of,
      since: found.since,
      cursor: {before, after: before},
      repositories: found.repositories,
      counts: found.counts,
      errors: found.errors,
      changes: found.changes,
      notes: window.notes,
    }
    print (codec.encode("json", body)?)
  } else {
    for note in window.notes {
      io.write_stderr(f"fleet changes: {printable(note)}\n")
    }

    for failure in found.errors {
      io.write_stderr(f"fleet changes: {failure.key}: {printable(failure.value)}\n")
    }

    let total = found.changes.len()
    print f"Fleet changes · {found.as_of} · since {found.since} · {total} changes in {found.repositories.len()} repositories"
    var groups: Map[Str, List[intent.Object]] = {}
    var order = []
    for row in found.changes {
      let repository = intent.field(row, "repository").require(Str) ?? ""
      if ! (repository in groups) {
        order = [@order, repository]
      }

      let prior = groups.get(repository) ?? []
      groups = groups.set(repository, [@prior, row])
    }

    for repository in order {
      let rows = groups.get(repository)?
      print f"{printable(repository)} ({rows.len()}):"
      for row in rows {
        print (change_line(row)?)
      }
    }
  }

  if check {
    guard found.errors.is_empty() else { exit 1 }
    guard found.changes.is_empty() else { exit 10 }
  }

  Ok()
}

cli main changes(
  catalog = catalog_file(),
  claimant = "",
  owners: List[Str] = [],
  tags: List[Str] = [],
  since = "",
  ack = "",
  check = false,
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet changes",
  help: changes_help,
  parameters: {
    claimant: {
      form: "--as CLAIMANT",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    since: {
      form: "--since RFC3339",
    },
    ack: {
      form: "--ack AS_OF",
    },
    check: {
      form: "--check",
    },
    machine: {
      form: "--json",
    },
  },
} {
  changes_report(catalog, claimant, repos, owners, tags, since, ack, check, machine)
}

const claim_help = """
  usage: fleet claim COMMAND [OPTIONS]

  acquire TARGET  Claim a free, released or expired issue or pull request
  renew TARGET    Extend your claim
  release TARGET  Give up your claim
  show TARGET     Report who holds a target
  list [REPO...]  List claims; default: every managed catalog repository
  gc [REPO...]    Delete long-expired claim comments and remove stale labels
  migrate [REPO...] [--dry-run]  Convert legacy claim refs to v2 claim comments
  name            Print a new claimant name for --as

  TARGET is OWNER/REPO#NUMBER, OWNER/REPO#TICKET-ID or an issue or pull request URL.

  --as ID            <harness>:<host>:<session> naming you; required by acquire,
                     renew and release. Keep one per worker.
  --lease DURATION   such as 90m or 6h (default 6h, maximum 24h)
  --branch NAME      lane branch shown to others
  --summary TEXT     one line shown to others
  --dry-run          with migrate, print the plan and write nothing
  --json             machine-readable output

  Needs GH_TOKEN or GITHUB_TOKEN to write, or GH_ENTERPRISE_TOKEN or
  GITHUB_ENTERPRISE_TOKEN when GITHUB_API_URL names another host.
  Exit 0: done. Exit 1: local or API failure; retry. Exit 2: usage.
  Exit 3: held by another live claimant.
  Exit 5: you hold no claim to renew or release.
  """

enum Operation { Acquire, Renew, Release, Show }

enum ClaimTarget { GitHubTarget(claims.Target), TicketIssue(todo_issues.TicketTarget) }

type Request = {target: ClaimTarget, claimant: Str?, lease: Int, lane: claims.Lane}

pure claim_target(target: Str) -> Result[ClaimTarget] {
  let ticket = todo_issues.parse_target(target)?
  return Ok(TicketIssue(ticket)) when ticket != null
  Ok(GitHubTarget(claims.parse_target(target)?))
}

proc claim_abort(status: Int, message: Str, machine: Bool) {
  io.write_stderr(f"fleet claim: {message}\n")
  if machine {
    let body: intent.Object = {schema: claims.result_schema, result: "error", error: message}
    print (codec.encode("json", body)?)
  }

  exit status
}

pure given(text: Str, name: Str) -> Result[Str?] {
  return Ok(null) when text == ""
  Ok(claims.lane_text(text, name)?)
}

proc claim_request(
  operation: Operation,
  target: Str,
  claimant: Str,
  lease: Str,
  branch: Str,
  note: Str,
) -> Result[Request] {
  var chosen = null
  if claimant != "" {
    chosen = claims.claimant_name(claimant)?
  } else {
    # Sessions and subagents share their environment, so no name is inferred from it.
    fail "pass --as to name yourself; `fleet claim name` prints a new name to keep" unless operation == Show
  }

  Ok(
    Request(
      claim_target(target)?,
      chosen,
      claims.parse_lease(lease)?,
      claims.Lane(branch: given(branch, "--branch")?, summary: given(note, "--summary")?),
    ),
  )
}

proc token_client() -> Result[github.Client] {
  let connection = github.client()
  fail f"{github.token_advice(connection)} to write claims" when connection.token == ""
  Ok(connection)
}

proc clock() -> Int {
  time.now() / 1000
}

proc perform(operation: Operation, request: Request) -> Result[claims.Outcome] {
  if operation == Acquire {
    let repository = match request.target {
      GitHubTarget(numeric) => numeric.repository,
      TicketIssue(ticket) => ticket.repository,
    }
    let inventory = views.inventory(api.load_catalog(catalog_file())?)?
    let folded = {[row.key.lower()]: row.value for row in inventory}
    guard let row = folded.get(repository.lower()) else { fail f"repository is not in the fleet catalog: {repository}" }
    let tier = intent.field(row, "tier").require(Int)?
    fail f"autonomous claims are excluded for tier {tier}: {repository}" unless tier in [1, 2]
    fail f"tier 2 claims require --summary naming the consumer, outcome and stop condition: {repository}" when tier == 2 and (request.lane.summary ?? "").trim() == ""
  }
  let connection = if operation == Show { github.client() } else { token_client()? }
  let target = match request.target {
    GitHubTarget(numeric) => numeric,
    TicketIssue(ticket) => todo_issues.resolve(connection, api.load_catalog(catalog_file()), ticket.repository, ticket.id)?,
  }
  if operation == Show {
    return Ok(claims.show(connection, target, request.claimant, clock())?)
  }

  let claimant = request.claimant ?? ""
  if operation == Acquire {
    return Ok(claims.acquire(connection, target, claimant, request.lease, request.lane, clock())?)
  }

  if operation == Renew {
    return Ok(claims.renew(connection, target, claimant, request.lease, request.lane, clock())?)
  }

  Ok(claims.release(connection, target, claimant, clock())?)
}

pure holder_line(claim: claims.Claim) -> Str {
  let branch = if claim.branch == null { "" } else { f" on {claim.branch}" }
  f"{claim.claimant} until {claim.expires_at}{branch}"
}

pure sentence(outcome: claims.Outcome) -> Str {
  let target = f"{outcome.subject.repository}#{outcome.subject.number}"
  let holder = if outcome.claim == null { "nobody" } else { holder_line(outcome.claim) }
  match outcome.result {
    claims.Acquired => f"acquired {target}: {holder}"
    claims.Renewed => f"renewed {target}: {holder}"
    claims.TakenOver => f"took over {target}: {holder}"
    claims.Yours => f"{target} is yours: {holder}"
    claims.Busy => f"{target} is held by {holder}"
    claims.NotHolder => f"you do not hold {target}; acquire it first"
    claims.GaveUp => f"{target} is released"
    claims.Free => f"{target} is not claimed"
    claims.Expired => f"{target} has an expired claim: {holder}"
    claims.Collected => f"collected the claim on {target}"
  }
}

pure outcome_body(outcome: claims.Outcome) -> intent.Object {
  {
    schema: claims.result_schema,
    result: outcome.result,
    target: outcome.subject,
    live: outcome.live,
    claim: outcome.claim,
    mirror_error: outcome.mirror_error,
  }
}

proc warn_mirror(outcome: claims.Outcome) {
  if outcome.mirror_error != null {
    io.write_stderr(
      f"fleet claim: the claim comment is authoritative, but the label or cleanup on {outcome.subject.repository}#{outcome.subject.number} failed: {outcome.mirror_error}\n",
    )
  }
}

proc run_claim(operation: Operation, target: Str, claimant: Str, lease: Str, branch: Str, note: Str, machine: Bool) {
  let parsed = claim_request(operation, target, claimant, lease, branch, note)
  guard let request = parsed else { |problem|
    claim_abort(2, problem.message, machine)
    return
  }

  let performed = perform(operation, request)
  guard let outcome = performed else { |problem|
    claim_abort(1, problem.message, machine)
    return
  }

  warn_mirror(outcome)
  if machine {
    print (codec.encode("json", outcome_body(outcome))?)
  } else {
    print sentence(outcome)
  }

  exit outcome.status
}

proc check_names(named: List[Str], machine: Bool) {
  for name in named {
    if let Err(problem) = claims.repository_name(name) {
      claim_abort(2, problem.message, machine)
    }
  }
}

proc claim_repositories(file: Path, named: List[Str]) -> Result[List[Str]] {
  return Ok(named) when ! named.is_empty()
  let inventory = views.inventory(api.load_catalog(file)?)?
  Ok(
    [
      row.key
      for row in inventory
      if intent.field(row.value, "management") is "managed" and intent.field(row.value, "recorded_archived") is false
    ],
  )
}

# The last stdout line of a claim command that could not read or finish everything. Without it an
# unread claim would look like a free one to a caller who drops stderr or the exit status.
pure claim_gaps(what: Str, errors: Map[Str, Str], selected: Int) -> Str {
  let failed = {[item.key.split("#")[0]]: true for item in errors}
  let causes = {[printable(item.value)]: true for item in errors}
  f"incomplete: {what} in {failed.len()} of {selected} repositories ({causes.keys().join("; ")})"
}

proc run_list(file: Path, named: List[Str], machine: Bool) {
  check_names(named, machine)
  let attempt = try {
    let selected = claim_repositories(file, named)?
    let listing = claims.list(github.client(), selected)?
    var rows: List[intent.Object] = []
    var lines = []
    let now = clock()
    for tip in listing.tips {
      let claim = tip.claim
      let live = claims.is_live(claim, now)?
      let status = if claim.state == .Released { "released" } else if live { "live" } else { "expired" }
      rows = [@rows, {live, claim}]
      lines = [
        @lines,
        f"{claim.target.repository}#{claim.target.number}  {claim.target.kind}  {status}  {holder_line(claim)}",
      ]
    }

    {rows, lines, errors: listing.errors, selected: selected.len()}
  }
  guard let report = attempt else { |problem|
    claim_abort(1, problem.message, machine)
    return
  }

  for failure in report.errors {
    io.write_stderr(f"fleet claim: {failure.key}: {failure.value}\n")
  }

  if machine {
    let body: intent.Object = {
      schema: claims.result_schema,
      complete: report.errors.is_empty(),
      claims: report.rows,
      errors: report.errors,
    }
    print (codec.encode("json", body)?)
  } else {
    for line in report.lines {
      print $line
    }

    if ! report.errors.is_empty() {
      print claim_gaps("claims unread", report.errors, report.selected)
    } else if report.lines.is_empty() {
      print "no claims"
    }
  }

  exit 1 when ! report.errors.is_empty()
}

proc run_gc(file: Path, named: List[Str], machine: Bool) {
  check_names(named, machine)
  let attempt = try {
    let connection = token_client()?
    let selected = claim_repositories(file, named)?
    let listing = claims.list(connection, selected)?
    let sweep = claims.gc(connection, listing, clock())?
    var errors = listing.errors
    for failure in sweep.errors {
      errors = errors.set(failure.key, failure.value)
    }

    {outcomes: sweep.outcomes, errors, selected: selected.len()}
  }
  guard let report = attempt else { |problem|
    claim_abort(1, problem.message, machine)
    return
  }

  for failure in report.errors {
    io.write_stderr(f"fleet claim: {failure.key}: {failure.value}\n")
  }

  for outcome in report.outcomes {
    warn_mirror(outcome)
  }

  if machine {
    let rows = [outcome_body(outcome) for outcome in report.outcomes]
    let body: intent.Object = {
      schema: claims.result_schema,
      complete: report.errors.is_empty(),
      outcomes: rows,
      errors: report.errors,
    }
    print (codec.encode("json", body)?)
  } else {
    for outcome in report.outcomes {
      print sentence(outcome)
    }

    if ! report.errors.is_empty() {
      print claim_gaps("collection unfinished", report.errors, report.selected)
    } else if report.outcomes.is_empty() {
      print "nothing to collect"
    }
  }

  exit 1 when ! report.errors.is_empty()
}

proc run_migrate(file: Path, named: List[Str], dry_run: Bool, machine: Bool) {
  check_names(named, machine)
  let attempt = try {
    let connection = token_client()?
    let selected = claim_repositories(file, named)?
    let plan = claims.plan_migration(connection, selected)?
    let result = claims.run_migration(connection, plan, clock(), dry_run)?
    {result, errors: result.errors, selected: selected.len()}
  }
  guard let report = attempt else { |problem|
    claim_abort(1, problem.message, machine)
    return
  }

  for failure in report.errors {
    io.write_stderr(f"fleet claim: {failure.key}: {failure.value}\n")
  }

  if machine {
    let rows = [
      {
        target: outcome.subject,
        sha: outcome.sha,
        live: outcome.live,
        claim: outcome.claim,
        migrated: outcome.migrated,
        deleted: outcome.deleted,
        error: outcome.error,
      }
      for outcome in report.result.outcomes
    ]
    let body: intent.Object = {
      schema: claims.result_schema,
      complete: report.errors.is_empty(),
      dry_run,
      outcomes: rows,
      errors: report.errors,
    }
    print (codec.encode("json", body)?)
  } else {
    for outcome in report.result.outcomes {
      let target = f"{outcome.subject.repository}#{outcome.subject.number}"
      let kind = if outcome.subject.kind == .Pull { "pull" } else { "issue" }
      if dry_run {
        if outcome.live {
          print f"would migrate {target} {kind} ({outcome.claim.claimant} until {outcome.claim.expires_at})"
        } else {
          print f"would delete the claim ref for {target} {kind}"
        }
      } else if outcome.error != null {
        print f"kept the claim ref for {target} {kind}: {outcome.error ?? ""}"
      } else if outcome.migrated and outcome.deleted {
        print f"migrated {target} {kind} and deleted its claim ref"
      } else if outcome.deleted {
        print f"deleted the claim ref for {target} {kind}"
      }
    }

    if ! report.errors.is_empty() {
      print claim_gaps("migration unfinished", report.errors, report.selected)
    } else if report.result.outcomes.is_empty() {
      print "nothing to migrate"
    }
  }

  exit 1 when ! report.errors.is_empty()
}

proc run_name(machine: Bool) {
  let made = claims.new_claimant()
  guard let claimant = made else { |problem|
    claim_abort(1, problem.message, machine)
    return
  }

  if machine {
    let body: intent.Object = {schema: claims.result_schema, claimant}
    print (codec.encode("json", body)?)
  } else {
    print $claimant
  }
}

cli main prs(
  catalog = catalog_file(),
  owners: List[Str] = [],
  tags: List[Str] = [],
  tiers: List[Int] = [],
  freshness = "cached",
  stale_hours = pulls.default_stale_hours,
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet prs",
  help: "List open pull requests in managed repositories and what each one needs next. Read-only.",
  parameters: {
    machine: {
      form: "--json",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    tiers: {
      form: "--tier N",
    },
    stale_hours: {
      form: "--stale-hours HOURS",
    },
  },
} {
  let request = snapshot(["brief"], repos, "all", owners, tags, freshness, null, 0, tiers)
  prs_report(catalog, request, stale_hours, machine)
}

cli main claim(...unknown: List[Str]) [error, io] with {name: "fleet claim", help: claim_help} {
  io.write_stderr(claim_help + "\n")
  if ! unknown.is_empty() {
    io.write_stderr(f"fleet claim: unknown command {unknown[0]}\n")
  }

  exit 2
}

cli main claim acquire(
  target: Str,
  claimant = "",
  lease = "6h",
  branch = "",
  note = "",
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "fleet claim acquire",
  help: "Claim a free, released or expired issue or pull request.",
  parameters: {
    claimant: {
      form: "--as CLAIMANT",
    },
    lease: {
      form: "--lease DURATION",
    },
    branch: {
      form: "--branch NAME",
    },
    note: {
      form: "--summary TEXT",
    },
    machine: {
      form: "--json",
    },
  },
} {
  run_claim(Acquire, target, claimant, lease, branch, note, machine)
}

cli main claim renew(
  target: Str,
  claimant = "",
  lease = "6h",
  branch = "",
  note = "",
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "fleet claim renew",
  help: "Extend your claim.",
  parameters: {
    claimant: {
      form: "--as CLAIMANT",
    },
    lease: {
      form: "--lease DURATION",
    },
    branch: {
      form: "--branch NAME",
    },
    note: {
      form: "--summary TEXT",
    },
    machine: {
      form: "--json",
    },
  },
} {
  run_claim(Renew, target, claimant, lease, branch, note, machine)
}

cli main claim release(target: Str, claimant = "", machine = false) [fs, net, process, env, time, error, io] with {
  name: "fleet claim release",
  help: "Give up your claim.",
  parameters: {
    claimant: {
      form: "--as CLAIMANT",
    },
    machine: {
      form: "--json",
    },
  },
} {
  run_claim(Release, target, claimant, "6h", "", "", machine)
}

cli main claim show(target: Str, claimant = "", machine = false) [fs, net, process, env, time, error, io] with {
  name: "fleet claim show",
  help: "Report who holds an issue or pull request.",
  parameters: {
    claimant: {
      form: "--as CLAIMANT",
    },
    machine: {
      form: "--json",
    },
  },
} {
  run_claim(Show, target, claimant, "6h", "", "", machine)
}

cli main claim list(
  catalog = catalog_file(),
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet claim list",
  help: "List claims in the named repositories or in every managed catalog repository.",
  parameters: {machine: {form: "--json"}},
} {
  run_list(catalog, repos, machine)
}

cli main claim gc(
  catalog = catalog_file(),
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet claim gc",
  help: "Delete released and long-expired claims and mark expired ones on their issues.",
  parameters: {machine: {form: "--json"}},
} {
  run_gc(catalog, repos, machine)
}

cli main claim migrate(
  catalog = catalog_file(),
  dry_run = false,
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "fleet claim migrate",
  help: "Convert legacy claim refs to v2 claim comments and delete them; --dry-run prints the plan.",
  parameters: {
    dry_run: {
      form: "--dry-run",
    },
    machine: {
      form: "--json",
    },
  },
} {
  run_migrate(catalog, repos, dry_run, machine)
}

cli main claim name(machine = false) [fs, env, error, io] with {
  name: "fleet claim name",
  help: "Print a new claimant name for --as.",
  parameters: {machine: {form: "--json"}},
} {
  run_name(machine)
}

proc todo_sync(
  catalog: Path,
  repos: List[Str],
  all_repos: Bool,
  apply: Bool,
  claim_label_only: Bool,
  note: Str,
) -> Result[todo_issues.RunReport] {
  let _ = claims.lane_text(note, "--summary")?
  let data = api.load_catalog(catalog)?
  let inventory = views.inventory(data)?
  let archived = [row.key.lower() for row in inventory if intent.field(row.value, "recorded_archived") is true]
  let all_names = [row.key for row in inventory]
  let eligible = pull_scope(inventory, all_names)?
  let managed = [name.lower() for name in eligible]
  let automatic = [row.key for row in inventory if intent.field(row.value, "tier") is 1]
  let tiers = {[row.key.lower()]: intent.field(row.value, "tier").require(Int)? for row in inventory}
  let selected = if ! all_repos { repos } else { automatic }
  var names = []
  var folded = []
  for repo in selected {
    let name = claims.repository_name(repo)?
    let key = name.lower()
    fail f"not a managed, unarchived repository: {name}" when claim_label_only and key not in managed
    if apply {
      let tier = tiers.get(key) ?? 4
      fail f"automatic todo sync is excluded for tier {tier}: {name}" unless tier in [1, 2]
      fail f"tier 2 todo sync requires --summary naming the consumer, outcome and stop condition: {name}" when tier == 2 and note.trim() == ""
    }
    if key not in folded {
      names = [@names, name]
      folded = [@folded, key]
    }
  }

  return Ok(todo_issues.RunReport([], false)) when names.is_empty()
  let connection = github.client()
  fail github.token_advice(connection) when connection.token == ""
  todo_issues.sync(connection, data, names, archived, apply, managed, claim_label_only)
}

proc todo_line(name: Str, ids: List[Str]) {
  let detail = if ids.is_empty() { "" } else { "  " + ids.join(", ") }
  print f"  {name} {ids.len()}{detail}"
}

proc render_todo(report: todo_issues.RunReport, apply: Bool, claim_label_only: Bool) {
  let title = if claim_label_only { "Claim label sync" } else { "TODO issue sync" }
  print (if apply { title } else { title + " dry run" })
  for row in report.repositories {
    if let reason = row.skipped {
      print f"{row.repository} skipped: {reason}"
    } else {
      let revision = row.revision ?? ""
      print f"{row.repository} {revision}"
    }

    if ! row.create_labels.is_empty() {
      todo_line("create labels", row.create_labels)
    }
    if ! claim_label_only and row.skipped == null {
      todo_line("create", row.create)
      todo_line("update", row.update)
      todo_line("reopen", row.reopen)
      todo_line("relabel", row.relabel)
      todo_line("close", row.close)
      todo_line("unchanged", row.unchanged)
    }

    print f"  failed {row.failed.len()}"
    for problem in row.failed {
      print f"    {problem}"
    }

    for written in row.applied {
      let id = written.id ?? ""
      let number = if let issue = written.issue { f"#{issue}" } else { "" }
      print f"  applied {written.action} {id} {number}"
    }
  }
}

cli main todo check(onto = "") [fs, process, env, error, io] with {
  name: "fleet todo check",
  help: "Validate the TODO.md of the checkout you are in with the owned todo tool. --onto REV also validates the TODO.md that merging HEAD into REV would produce.",
  parameters: {
    onto: {
      form: "--onto REV",
    },
  },
} {
  let top = run.text git rev-parse --show-toplevel
  let root = fp"{top.trim_end()}"
  let found = todo_check.problems(root, if onto == "" { null } else { onto })
  guard let problems = found else { |problem|
    io.write_stderr(f"fleet todo check: {problem.message}\n")
    exit 2
  }

  for problem in problems { io.write_stderr(problem + "\n") }
  exit 1 unless problems.is_empty()
}

cli main todo sync(
  catalog = catalog_file(),
  repos: List[Str] = [],
  all_repos = false,
  claim_label_only = false,
  note = "",
  apply = false,
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "fleet todo sync",
  help: "Mirror the published TODO.md to GitHub issues and provision claimed in managed repositories. --claim-label-only skips TODO mirroring. Use --repo OWNER/NAME (repeatable) or --all. Tier 2 apply requires --summary naming the consumer, outcome and stop condition. Dry run unless --apply.",
  parameters: {
    repos: {
      form: "--repo REPO",
    },
    all_repos: {
      form: "--all",
    },
    note: {
      form: "--summary TEXT",
    },
    machine: {
      form: "--json",
    },
  },
} {
  if all_repos == ! repos.is_empty() {
    io.write_stderr("fleet todo sync: pass --repo OWNER/NAME or --all\n")
    exit 2
  }

  let synced = todo_sync(catalog, repos, all_repos, apply, claim_label_only, note)
  guard let report = synced else { |problem|
    if machine {
      print (codec.encode("json", {error: problem.message})?)
    } else {
      io.write_stderr(f"fleet todo sync: {problem.message}\n")
    }

    exit 1
  }

  if machine {
    print (codec.encode("json", {dry_run: ! apply, repositories: report.repositories, stopped: report.stopped})?)
  } else {
    render_todo(report, apply, claim_label_only)
  }

  exit 1 when report.stopped or ! [row for row in report.repositories if ! row.failed.is_empty()].is_empty()
}
