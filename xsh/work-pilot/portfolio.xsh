##! Curated views of the existing projection's verified ticket rows.

use projection

type Object = Map[Str, Any]

type Report = {body: Object, exit_code: Int}

enum ViewKind: Str {
    Ready = "ready",
    Blocked = "blocked",
    Campaign = "campaign",
    Triage = "triage",
}

type View = {kind: ViewKind, repo: Str?, campaign: Str?}

type Row = {repo: Str, campaign: Str?, state: Str, readiness: Str, source: Object}

type Counts = {repo: Str, campaign: Str, readiness: Map[Str, Int], lifecycle: Map[Str, Int]}

pure verify_keys(row: Object, allowed: List[Str]) -> Result[Unit] {
  fail "unknown definition field" when ! [key for key in row.keys() if key not in allowed].is_empty()
  Ok()
}

pure optional_filter(row: Object, key: Str) -> Result[Str?] {
  return Ok(null) when key not in row
  let text = row.get(key)?.require(Str)?
  fail "expected a nonempty filter" when text.trim() == ""
  Ok(text)
}

proc read_views(file: Path) -> Result[Map[Str, View]] {
  fail "expected a local definition file" unless fs.stat(file, follow_symlinks: false)?.kind == "file"
  let root = codec.read("json", file)?.require(Object)?
  verify_keys(root, ["schema", "views"])
  fail "unknown view schema" unless root.get("schema")? is "work-view-definitions/1"
  let definitions = root.get("views")?.require(List[Object])?
  fail "expected at least one view" when definitions.is_empty()
  var views: Map[Str, View] = {}
  for item in definitions {
    verify_keys(item, ["id", "kind", "repo", "campaign"])
    let id = item.get("id")?.require(Str)?
    fail "invalid view ID" unless rx"^[a-z][a-z0-9-]*$".matches(id)
    fail "duplicate view ID" when id in views
    let kind = item.get("kind")?.require(ViewKind)?
    let repo = optional_filter(item, "repo")?
    let campaign = optional_filter(item, "campaign")?
    views = views.set(id, View(kind:, repo:, campaign:))
  }

  Ok(views)
}

pure describe(source: Object) -> Result[Row] {
  let ref = source.get("ref")?.require(Object)?
  let readiness = source.get("readiness")?.require(Object)?
  Ok(
    Row(
      repo: ref.get("repo")?.require()?,
      campaign: source.get("campaign")?.require()?,
      state: source.get("state")?.require()?,
      readiness: readiness.get("status")?.require()?,
      source:,
    ),
  )
}

pure includes(view: View, row: Row) -> Bool {
  (view.repo == null or view.repo == row.repo) and (view.campaign == null or view.campaign == row.campaign)
}

pure campaign_counts(rows: List[Row]) -> Result[List[Object]] {
  var groups: Map[Str, Counts] = {}
  for row in rows {
    guard let campaign = row.campaign else { continue }
    let key = f"{row.repo}\0{campaign}"
    let empty: Map[Str, Int] = {}
    let readiness: Map[Str, Int] = {ready: 0, blocked: 0, "not-eligible": 0}
    let counts = groups.get(key) ?? Counts(
      repo: row.repo,
      campaign:,
      readiness:,
      lifecycle: empty,
    )
    let statuses = counts.readiness.set(row.readiness, (counts.readiness.get(row.readiness) ?? 0) + 1)
    let lifecycle = counts.lifecycle.set(row.state, (counts.lifecycle.get(row.state) ?? 0) + 1)
    groups = groups.set(key, Counts(repo: row.repo, campaign:, readiness: statuses, lifecycle:))
  }

  Ok(
    collect {
      for key in groups.keys() |> sort {
        let counts = groups.get(key)?
        yield {
          repo: counts.repo,
          campaign: counts.campaign,
          disposition: null,
          accepted_count: null,
          readiness_counts: counts.readiness,
          lifecycle_counts: counts.lifecycle,
        }
      }
    },
  )
}

pure unavailable(exit_code: Int, projects: List[Object], errors: List[Object]) -> Report {
  Report(
    exit_code:,
    body: {
      schema: "work-portfolio-pilot/1",
      status: "incomplete",
      projects: projects,
      errors: errors,
      views: null,
      query_packet: null,
      dispatch_authorized: false,
    },
  )
}

pure select_packet(packets: List[Object], selected: View) -> Result[Object?] {
  for packet in packets {
    let row = describe(packet.get("ticket")?.require()?)?
    return Ok(packet) when includes(selected, row)
  }

  Ok(null)
}

## Render named views and optionally select the first matching verified packet.
export proc render(manifest: Path, definitions: Path, query_view: Str) [fs, error] -> Result[Report, Error] {
  guard let views = read_views(definitions) else {
    return Ok(unavailable(2, [], [{code: "invalid_view_definitions"}]))
  }

  let chosen: View? = if let Ok(view) = views.get(query_view) {
    if view.kind == Ready { view } else { null }
  } else {
    null
  }
  if query_view != "" and chosen == null {
    return Ok(unavailable(2, [], [{code: "invalid_query_view", view: query_view}]))
  }

  let upstream = projection.project_manifest(manifest)?
  let projects = upstream.body.get("projects")?.require(List[Object])?
  if upstream.exit_code != 0 {
    return Ok(unavailable(upstream.exit_code, projects, upstream.body.get("errors")?.require()?))
  }

  let known = [project.get("repo")?.require(Str)? for project in projects]
  let ids = [item.key for item in views if item.value.kind != Triage or upstream.triage != null] |> sort |> collect()
  let missing: List[Object] = collect {
    for id in ids {
      let view = views.get(id)?
      if let repo = view.repo {
        yield {view: id, repo: repo, code: "undeclared_view_repo"} when repo not in known
      }
    }
  }
  return Ok(unavailable(1, projects, missing)) unless missing.is_empty()

  let ready = [describe(row)? for row in upstream.body.get("ready")?.require(List[Object])?]
  let blocked = [describe(row)? for row in upstream.body.get("blocked")?.require(List[Object])?]
  let triage = [describe(row)? for row in upstream.triage ?? []]
  var rendered: Object = {}
  for id in ids {
    let view = views.get(id)?
    let rows = match view.kind {
      Ready => [row.source for row in ready if includes(view, row)],
      Blocked => [row.source for row in blocked if includes(view, row)],
      Campaign => campaign_counts([row for row in ready + blocked if includes(view, row)])?,
      Triage => [row.source for row in triage if includes(view, row)],
    }
    rendered = rendered.set(id, {kind: view.kind, rows: rows})
  }

  let packet = if let selected = chosen {
    select_packet(upstream.body.get("packets")?.require()?, selected)?
  } else {
    null
  }
  Ok(
    Report(
      exit_code: 0,
      body: {
        schema: "work-portfolio-pilot/1",
        status: "complete",
        projects: projects,
        errors: [],
        views: rendered,
        query_packet: packet,
        dispatch_authorized: false,
      },
    ),
  )
}
