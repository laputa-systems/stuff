##! Audit visible declarations and coverage without changing grants or release policy.
use dependency_graph as graph
use dependency_license_evidence as evidence
use dependency_links as links
use dependency_model as model
use dependency_ui as ui
use fleet_data
use fleet_markup as markup
use fleet_text
use licensing

type Entry = {row: markup.Row, kind: licensing.Assessment, reach: Int, subject: Str}

pure badge(kind: licensing.Assessment) -> Str {
  match kind {
    licensing.Copyleft => ui.badge("Copyleft", .ToneBad)
    licensing.Review => ui.badge("Review", .ToneWarn)
    licensing.Unresolved => ui.badge("Unresolved", .ToneWarn)
    licensing.CheckGrant => ui.badge("Check grant", .ToneWarn)
    licensing.Permissive => ui.badge("Permissive", .ToneNeutral)
    licensing.Upstream => ui.badge("Upstream", .ToneNeutral)
    licensing.Apache => ui.badge("Apache-2.0", .ToneNeutral)
  }
}

pure terms(declared: Str, choice: licensing.Choice) -> Str {
  return markup.unrecorded when declared == ""
  let candidate = if choice.terms == "" or choice.terms == declared { "" } else {
    "<br>" + ui.note("Candidate · " + ui.escape(choice.terms))
  }
  ui.escape(declared) + candidate
}

pure entry(subject: Str, kind: licensing.Assessment, declared: Str, choice: licensing.Choice, source: Str, consumers: Str, tiers: List[Int], reach: Int) -> Entry {
  let cells = [subject, badge(kind), terms(declared, choice), source, consumers]
  Entry(row: markup.Row(cells:, tiers:, id: "", href: ""), kind:, reach:, subject:)
}

pure panel(title: Str, id: Str, rows: List[Entry], meta: Str, limit: Int) -> Result[Str, Error] {
  let columns = [markup.column(label) for label in ["Subject", "Assessment", "Declared terms", "Evidence", "Used by"]]
  let body = if rows.is_empty() {
    ui.empty_state("No recorded matches", "Unknown terms and incomplete inventories remain open.")
  } else {
    let table = markup.table(columns, [item.row for item in rows], title)?
    ui.scope(table, search: "Filter records", limit:, total: rows.len())
  }
  Ok(ui.panel(title, body, meta: f"{rows.len()} · {meta}", panel_id: id, flush: true))
}

pure repository_rows(data: graph.Graph, fleet: fleet_data.Fleet, policy: licensing.Policy, forks: Set[Str]) -> List[Entry] {
  let rows: List[Entry] = collect {
    for name in (data.repositories.keys() |> sort |> collect()) {
      let project = policy.projects.get(name) ?? null
      let root = project?.root?.canonical ?? ""
      let choice = licensing.audit_choice(root)
      let note = if project?.unresolved != null { "<br>" + ui.note("Provenance review open") } else { "" }
      let kind = licensing.root_assessment(project?.root, choice, name in forks)
      let tiers = [fleet_data.tier(fleet, name)]
      let repo = markup.repository(fleet, name)
      let coverage = model.state(data.repositories[name].issues)
      let source = if project == null { "No policy entry" } else { "Policy · root" }
      yield entry(repo + note, kind, root, choice, source, ui.note("Inventory · " + ui.escape(coverage)), tiers, 1)
      for scope in project?.scopes ?? [] {
        let selected = licensing.audit_choice(scope.canonical)
        let path = if fleet_text.names_hidden(scope.path, fleet.rule) {
          "Hidden subtree"
        } else {
          ui.escape(scope.path)
        }
        yield entry(path, selected.classification, scope.canonical, selected, "Policy · subtree", repo, tiers, 1)
      }
    }
  }
  rows
}

pure packages(data: graph.Graph, fleet: fleet_data.Fleet, declarations: Map[Str, evidence.Evidence]) -> List[Entry] {
  let rows: List[Entry] = collect {
    for id in (data.instances.keys() |> sort |> collect()) {
      let item = data.instances[id]
      let names = data.instance_repositories[id].to_list() |> sort |> collect()
      var tiers: Set[Int] = set.empty()
      var scopes: Set[Str] = set.empty()
      for name in names {
        tiers = tiers.add(fleet_data.tier(fleet, name))
        for edge in data.incoming[name].get(id) ?? [] { scopes = scopes.add(edge.scope) }
      }

      let found = if evidence.eligible(item) { declarations.get(item.purl) ?? null } else { null }
      let declared = found?.license ?? ""
      let choice = licensing.audit_choice(declared)
      let source = if let manifest = found {
        f"<details><summary>Cargo.toml</summary>{ui.note("SHA-256 " + manifest.sha256)}</details>"
      } else {
        markup.unrecorded
      }
      let scope = (scopes.to_list() |> sort |> collect()).join(", ")
      let origin = if graph.is_first_party(data, item) { "Fleet · " } else { "" }
      let subject = if fleet_text.names_hidden(item.purl, fleet.rule) or fleet_text.names_hidden(
        item.component,
        fleet.rule,
      ) {
        "Hidden dependency"
      } else {
        links.package_link(item.component, "", item.purl)
      }
      let detail = "<br>" + ui.note(
        ui.escape(origin + item.source_kind + " · " + (if scope == "" { "scope unknown" } else { scope })),
      )
      let consumers = markup.repositories(fleet, names) + (if names.len() > 1 {
        "<br>" + ui.note(f"{names.len()} repositories")
      } else {
        ""
      })
      yield entry(
        subject + detail,
        choice.classification,
        declared,
        choice,
        source,
        consumers,
        tiers.to_list() |> sort |> collect(),
        names.len(),
      )
    }
  }
  rows
}

## Report one row for each visible repository, policy subtree and source-aware dependency.
export proc page(root: Path, data: graph.Graph, fleet: fleet_data.Fleet, forks: Set[Str]) [fs, error] -> Result[Str, Error] {
  let policy = licensing.load(root / licensing.policy_name)?
  let evidence_index = evidence.load(root / "fleet/policy/cargo-licenses.json")?
  let projects = repository_rows(data, fleet, policy, forks)
  let deps = packages(data, fleet, evidence_index) |> sort-by { {a: -.reach, b: .subject} } |> collect()
  let blockers = [item for item in [@projects, @deps] if item.kind == .Copyleft] |> sort-by { {a: -.reach, b: .subject} } |> collect()
  let unknown = [item for item in deps if item.kind == .Unresolved].len()
  let incomplete = [repo for {value: repo, key: _} in data.repositories if ! repo.issues.is_empty()].len()
  let grants = [item for item in projects if item.kind == .CheckGrant].len()
  let tiles: List[ui.Tile] = [
    {value: f"{blockers.len()}", label: "Copyleft", note: "Roots, subtrees and packages", href: "#blockers", tone: .ToneBad},
    {value: f"{grants}", label: "Check grant", note: "Other declared root terms", href: "#projects", tone: .ToneWarn},
    {value: f"{unknown}", label: "Unresolved", note: f"of {deps.len()} dependencies", href: "#dependencies", tone: .ToneWarn},
    {value: f"{incomplete}", label: "Incomplete", note: f"of {data.repositories.len()} inventories", href: "#projects", tone: null},
  ]
  let header = ui.page_header("Licenses", "Audit only · Apache-2.0 for owned software and no third-party copyleft.")
  let caveat = ui.notice("Declarations do not establish rights or what shipped. Candidates are possible alternatives. Missing evidence remains unresolved.")
  let top = panel("Copyleft blockers", "blockers", blockers, "Most visible consumers first", 25)?
  let repos = panel("Repository grants and subtrees", "projects", projects, "Declared in fleet/policy/licensing.toml", 20)?
  let components = panel("Dependency inventory", "dependencies", deps, "By consumer count · crates.io manifest evidence where available", 25)?
  Ok(header + ui.status_strip(tiles) + caveat + top + repos + components)
}
