##! Inspect Stuff's fleet intent using offline or cached observations.

use api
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
