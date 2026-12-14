##! Inspect Stuff's fleet intent using offline or cached observations, and claim GitHub work.

use api
use claims
use github
use intent
use views

const json_token = rx"\x22(?:\\.|[^\\\x22])*\x22|[,:]|[^\x22,:]+"
const help_text = """
  usage: fleet COMMAND [OPTIONS]

  api       Read one JSON snapshot or apply request from stdin
  validate  Validate local intent
  brief     Summarize the fleet
  show      Display complete fleet views
  ready     Display ready campaigns and blockers
  claim     Claim GitHub issues and pull requests (fleet claim --help)

  Run fleet COMMAND --help for options. --catalog PATH overrides
  REPOMOD_CATALOG (default: fleet/catalog.toml).

  Exit 0: response, possibly with incomplete observations; inspect sources.
  Exit 1: catalog error; check the catalog path and contents.
  Exit 2: invalid request; correct the request or command arguments.
  Exit 3: revision conflict; re-read the catalog and reconsider the plan.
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
) -> intent.Object {
  {
    schema: views.schema,
    op: "snapshot",
    views: names,
    freshness,
    limit,
    offset,
    select: {inventory, repos, owners, tags},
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
      for key in ["management", "standing", "repositories", "campaigns"] {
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

      let sources = intent.object_at(body, "sources")?
      let incomplete = [
        item.key
        for item in sources
        if intent.field(item.value.require()?, "complete") is false
      ]
      if ! incomplete.is_empty() {
        print f"incomplete: {incomplete.join(", ")}; see fleet show --json"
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

proc execute(file: Path, request: Result[intent.Object, Error], machine: Bool, names: List[Str]) {
  let result = try {
    let value = request?
    api.dispatch(file, p"fleet", value)?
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
    limits: {
      form: "--limit N",
    },
  },
} {
  let names = ["brief"]
  let limit: Int? = if limits.is_empty() { null } else { limits[-1] }
  execute(catalog, Ok(snapshot(names, repos, inventory, owners, tags, freshness, limit, offset)), machine, names)
}

cli main show(
  catalog = catalog_file(),
  inventory = "all",
  owners: List[Str] = [],
  tags: List[Str] = [],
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
    limits: {
      form: "--limit N",
    },
  },
} {
  let names = views.views + views.extra_views
  let limit: Int? = if limits.is_empty() { null } else { limits[-1] }
  execute(catalog, Ok(snapshot(names, repos, inventory, owners, tags, freshness, limit, offset)), machine, names)
}

cli main ready(
  catalog = catalog_file(),
  inventory = "all",
  owners: List[Str] = [],
  tags: List[Str] = [],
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
    limits: {
      form: "--limit N",
    },
  },
} {
  let names = ["ready", "blockers"]
  let limit: Int? = if limits.is_empty() { null } else { limits[-1] }
  execute(catalog, Ok(snapshot(names, repos, inventory, owners, tags, freshness, limit, offset)), machine, names)
}

const claim_help = """
  usage: fleet claim COMMAND [OPTIONS]

  acquire TARGET  Claim a free, released or expired issue or pull request
  renew TARGET    Extend your claim
  release TARGET  Give up your claim
  show TARGET     Report who holds a target
  list [REPO...]  List claims; default: every managed catalog repository
  gc [REPO...]    Delete dead claims and mark expired ones
  name            Print a new claimant name for --as

  TARGET is OWNER/REPO#NUMBER or an issue or pull request URL.

  --as ID            <harness>:<host>:<session> naming you; required by acquire,
                     renew and release. Keep one per worker.
  --lease DURATION   such as 90m or 6h (default 6h, maximum 24h)
  --branch NAME      lane branch shown to others
  --summary TEXT     one line shown to others
  --json             machine-readable output

  Needs GH_TOKEN or GITHUB_TOKEN to write.
  Exit 0: done. Exit 1: local or API failure; retry. Exit 2: usage.
  Exit 3: held by another live claimant. Exit 4: lost a race.
  Exit 5: you hold no claim to renew or release.
  """

enum Operation { Acquire, Renew, Release, Show }

type Request = {target: claims.Target, claimant: Str?, lease: Int, lane: claims.Lane}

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
      target: claims.parse_target(target)?,
      claimant: chosen,
      lease: claims.parse_lease(lease)?,
      lane: claims.Lane(branch: given(branch, "--branch")?, summary: given(note, "--summary")?),
    ),
  )
}

proc token_client() -> Result[github.Client] {
  let connection = github.client()
  fail "set GH_TOKEN or GITHUB_TOKEN to write claims" when connection.token == ""
  Ok(connection)
}

proc clock() -> Int {
  time.now() / 1000
}

proc perform(operation: Operation, request: Request) -> Result[claims.Outcome] {
  let target = request.target
  if operation == Show {
    return Ok(claims.show(github.client(), target, request.claimant, clock())?)
  }

  let connection = token_client()?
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
    claims.LostRace => f"lost the race for {target}: {holder}"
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
      f"fleet claim: the ref is authoritative, but the label or comment on {outcome.subject.repository}#{outcome.subject.number} was not updated: {outcome.mirror_error}\n",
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

proc run_list(file: Path, named: List[Str], machine: Bool) {
  check_names(named, machine)
  let attempt = try {
    let listing = claims.list(github.client(), claim_repositories(file, named)?)?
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

    {rows, lines, errors: listing.errors}
  }
  guard let report = attempt else { |problem|
    claim_abort(1, problem.message, machine)
    return
  }

  for failure in report.errors {
    io.write_stderr(f"fleet claim: {failure.key}: {failure.value}\n")
  }

  if machine {
    let body: intent.Object = {schema: claims.result_schema, claims: report.rows, errors: report.errors}
    print (codec.encode("json", body)?)
  } else if report.lines.is_empty() {
    print "no claims"
  } else {
    for line in report.lines {
      print $line
    }
  }

  exit 1 when ! report.errors.is_empty()
}

proc run_gc(file: Path, named: List[Str], machine: Bool) {
  check_names(named, machine)
  let attempt = try {
    let connection = token_client()?
    let listing = claims.list(connection, claim_repositories(file, named)?)?
    let sweep = claims.gc(connection, listing.tips, clock())?
    var errors = listing.errors
    for failure in sweep.errors {
      errors = errors.set(failure.key, failure.value)
    }

    {outcomes: sweep.outcomes, errors}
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
    let body: intent.Object = {schema: claims.result_schema, outcomes: rows, errors: report.errors}
    print (codec.encode("json", body)?)
  } else if report.outcomes.is_empty() {
    print "nothing to collect"
  } else {
    for outcome in report.outcomes {
      print sentence(outcome)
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

cli main claim name(machine = false) [fs, env, error, io] with {
  name: "fleet claim name",
  help: "Print a new claimant name for --as.",
  parameters: {machine: {form: "--json"}},
} {
  run_name(machine)
}
