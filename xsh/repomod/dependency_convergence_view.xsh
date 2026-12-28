##! Show adoption targets, actual provider paths and evidence of retirement.
use dependency_convergence as audit
use dependency_graph as graph
use dependency_links as links
use dependency_model as model
use dependency_ownership as ownership
use dependency_roles as roles
use dependency_store
use dependency_ui as ui
use fleet_data
use fleet_evidence
use fleet_history as history
use fleet_markup as markup
use fleet_migration_view as migration
use fleet_portfolio as portfolio
use fleet_progress_view as progress
use fleet_text as text

type Target = {producer: Str, consumers: List[Str], proof: Str}
type Artifact = {
  repository: Str, binary: Str, revision: Str, target: Str, sha256: Str, linkage: Str, runtime: Str?, crypto: Str?, source: Str,
  build_class: Str?, runtime_revision: Str?, sysroot_sha256: Str?, job: Str?,
}
type Policy = {targets: List[Target], artifacts: List[Artifact]}
type Platforms = {platform_pairs: List[Str]}

## Check all observations before applying repository visibility. Provider labels are display data.
export pure decode_policy(source: Str, platforms: List[Str]) -> Result[Policy, Error] {
  let file = "fleet/policy/convergence.toml"
  let document = toml.decode(source) ?? { fail f"{file}: {.message}" }
  let policy = document.require(Policy) ?? { fail f"{file}: {.message}" }
  for item in policy.artifacts {
    let context = f"{file}: {item.repository} {item.binary} ({item.target})"
    fail f"{context}: invalid binary" when item.binary.trim() == ""
    fail f"{context}: invalid target" unless item.target.replace("-", with: "/") in platforms
    fail f"{context}: invalid sha256" unless rx"^[0-9a-f]{64}$".matches(item.sha256)
    fail f"{context}: invalid revision" unless rx"^[0-9a-f]{40}$".matches(item.revision)
    fail f"{context}: invalid source" unless rx"^https://github[.]com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/(blob|commit)/[a-f0-9]{40}([/#].*)?$".matches(item.source)
    fail f"{context}: invalid linkage" unless item.linkage in ["dynamic", "static", "static PIE"]
    if let runtime = item.runtime {
      fail f"{context}: invalid runtime" unless runtime in ["musl", "Crabc", "glibc", "libSystem"]
    }
    if let kind = item.build_class {
      fail f"{context}: invalid build class" unless kind in ["local", "agent", "ci", "release"]
    }
    if item.runtime == "Crabc" or item.runtime_revision != null or item.sysroot_sha256 != null or item.job != null {
      fail f"{context}: incomplete Linux provider observation" unless item.runtime != null and item.build_class != null and item.target.starts_with("linux-")
      fail f"{context}: invalid provider revision" unless rx"^[0-9a-f]{40}$".matches(item.runtime_revision ?? "")
      fail f"{context}: invalid sysroot digest" unless rx"^[0-9a-f]{64}$".matches(item.sysroot_sha256 ?? "")
      let job = item.job ?? ""
      fail f"{context}: invalid producer job" unless job.starts_with(f"https://github.com/{item.repository}/actions/runs/") and rx"^https://github[.]com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/actions/runs/[1-9][0-9]*/job/[1-9][0-9]*$".matches(job)
    }
    if let crypto = item.crypto {
      fail f"{context}: invalid crypto" unless crypto in ["Graviola", "OpenSSL", "AWS-LC", "ring", "RustCrypto", "BoringSSL"]
    }
  }
  Ok(policy)
}

pure row(cells: List[Str], fleet: fleet_data.Fleet, names: List[Str]) -> markup.Row {
  let tiers = set.from([fleet_data.tier(fleet, name) for name in names]).to_list() |> sort |> collect()
  markup.Row(cells:, tiers:, id: "", href: "")
}

pure panel(id: Str, title: Str, labels: List[Str], rows: List[markup.Row], meta: Str) -> Result[Str, Error] {
  let body = if rows.is_empty() {
    ui.empty_state("No visible records", "Missing evidence leaves this question open.")
  } else {
    let table = markup.table([markup.column(label) for label in labels], rows, title)?
    ui.scope(table, search: "Filter records", limit: 15, total: rows.len())
  }
  Ok(ui.panel(title, body, panel_id: id, meta:, flush: true))
}

pure safe(value: Str, fleet: fleet_data.Fleet) -> Str {
  if text.names_hidden(value, fleet.rule) { "Hidden" } else { ui.escape(value) }
}

pure provider_path(item: audit.Use, fleet: fleet_data.Fleet) -> Str {
  let dep = item.instance
  let label = if text.names_hidden(dep.component, fleet.rule) or text.names_hidden(dep.purl, fleet.rule) {
    "Hidden dependency"
  } else { links.package_link(dep.component, "", dep.purl) }
  let origin = if dep.source_kind == "vendored" { "vendored" } else if ownership.mirrored(dep) {
    "fleet registry"
  } else if dep.first_party { "fleet reference" } else { dep.source_kind }
  let commit = if let pin = dep.commit { " · " + safe(pin, fleet) } else { "" }
  let details = [safe(hit.path + " · " + hit.locator, fleet) for hit in item.edge.evidence]
  markup.repository(fleet, item.repository) + " · " + label + "<br>" + ui.note(ui.escape(origin + " · " + item.edge.scope) + commit + " · " + details.join(", "))
}

pure providers(policy: List[roles.Role], census: audit.Census, pending: List[audit.Choice], fleet: fleet_data.Fleet) -> Result[Str, Error] {
  let rows: List[markup.Row] = collect {
    for role in policy {
      let records = census.uses.get(role.name) ?? []
      for option in role.option_order {
        let items = [item for item in records if item.option == option]
        continue when items.is_empty()
        let consumers = set.from([item.repository for item in items]).to_list() |> sort |> collect()
        let exempt = [name for name in consumers if name in role.exceptions]
        let paths = [provider_path(item, fleet) for item in items] |> sort |> collect()
        let reasons = [markup.repository(fleet, name) + " · " + safe(role.exceptions[name], fleet) for name in exempt]
        let needs_review = set.from([
          use_item.repository
          for use_item in pending
          if use_item.role == role.name and use_item.option == option
        ])
        let status = if ! needs_review.is_empty() {
          let note = if option in role.complements {
            "<br>Complement only with " + ui.escape(role.preferred ?? "") + ". Review " +
              markup.repositories(fleet, needs_review.to_list() |> sort |> collect())
          } else { "" }
          ui.badge("Review", .ToneWarn) + note
        } else if option == role.preferred {
          ui.badge("Preferred")
        } else if option in role.complements {
          ui.badge("Complement")
        } else if role.preferred == null {
          ui.badge("Compare")
        } else {
          ui.badge("Exception")
        }
        let evidence = f"<details><summary>{markup.plural(consumers.len(), "consumer", "consumers")} · {markup.plural(paths.len(), "path", "paths")}</summary>{paths.join("<hr>")}</details>"
        let summary = if reasons.is_empty() { status } else { status + "<br>" + reasons.join("<br>") }
        yield row(
          [ui.escape(role.name), ui.escape(role.preferred ?? "Open"), ui.escape(option), summary, evidence],
          fleet,
          consumers,
        )
      }
    }
  }
  panel("providers", "Provider choices", ["Capability", "Preferred", "Observed", "Disposition", "Consumers and paths"], rows, "Direct declarations · includes build and test")
}

pure targets(policy: Policy, data: graph.Graph, fleet: fleet_data.Fleet) -> Result[Str, Error] {
  let rows: List[markup.Row] = collect {
    for target in policy.targets {
      continue unless target.producer in data.repositories
      let names = [name for name in target.consumers if name in data.repositories and name != target.producer]
      continue when names.is_empty()
      let links = set.from(
        [
          link.consumer
          for link in fleet.evidence.links
          if link.provider == target.producer and link.consumer in names and (link.tie == .Foundation or link.tie == .Toolchain)
        ],
      )
      let observed = if links.is_empty() {
        markup.unrecorded
      } else {
        markup.repositories(fleet, links.to_list() |> sort |> collect())
      }
      let gates = [
        markup.campaign(c.id) + " " + markup.disposition(c) + " " + markup.readiness(c)
        for c in fleet.portfolio.campaigns
        if target.producer in c.repositories
      ]
      yield row(
        [
          markup.repository(fleet, target.producer),
          markup.repositories(fleet, names),
          observed,
          safe(target.proof, fleet),
          if gates.is_empty() { markup.unrecorded } else { gates.join("<br>") },
        ],
        fleet,
        [target.producer, @names],
      )
    }
  }
  panel("targets", "Consumer qualification", ["Producer", "First consumers", "Observed use", "Required proof", "Campaigns"], rows, "A dependency link alone cannot prove retirement")
}

pure artifacts(policy: Policy, data: graph.Graph, fleet: fleet_data.Fleet, entries: Map[Str, model.IndexEntry]) -> Result[Str, Error] {
  let rows: List[markup.Row] = collect {
    for item in policy.artifacts {
      continue unless item.repository in data.repositories
      let proof = if text.names_hidden(item.source, fleet.rule) {
        "Hidden evidence"
      } else {
        text.link("Evidence", item.source)
      }
      let matched = if let Ok(entry) = entries.get(item.repository) { entry.commit == item.revision } else { false }
      let identity = f"<details><summary>{safe(item.binary, fleet)}</summary>Revision {item.revision}<br>SHA-256 {item.sha256}</details>"
      let runtime = safe(item.runtime ?? "Unknown", fleet)
      let provider = if let pin = item.runtime_revision {
        f"<details><summary>{runtime} {pin[..8]}</summary>Revision {pin}<br>Sysroot SHA-256 {item.sysroot_sha256 ?? ""}</details>"
      } else { runtime }
      let job = if let url = item.job {
        if text.names_hidden(url, fleet.rule) { "" } else { "<br>" + text.link("Build job", url) }
      } else { "" }
      yield row(
        [
          markup.repository(fleet, item.repository),
          identity,
          safe(item.target, fleet),
          item.build_class ?? "Unknown",
          if matched { "Same revision" } else { "Unmatched" },
          safe(item.linkage, fleet),
          provider,
          safe(item.crypto ?? "Unknown", fleet),
          proof + job,
        ],
        fleet,
        [item.repository],
      )
    }
  }
  panel("artifacts", "Linked providers", ["Repository", "Executable", "Target", "Build class", "Inventory", "Linkage", "Runtime", "Crypto", "Proof"], rows, "Historical observations · exact binaries only")
}

pure comparison(metric: Str, before: Int, after: Int, n: Int) -> history.Comparison {
  history.Comparison(group: "Dependencies", metric:, unit: "count", before: before.float(), after: after.float(), from: "Baseline", to: "Current", compared: n, better: .Lower)
}

pure trend(policy: List[roles.Role], data: graph.Graph, previous: Map[Str, model.RepositoryData], names: List[Str], fleet: fleet_data.Fleet) -> Result[Str, Error] {
  let both = audit.comparable(previous, data.repositories, names)
  let full = [name for name in fleet.portfolio.repositories.keys() if name not in data.repositories].is_empty()
  var rows = [item for item in fleet.history.comparisons if item.group == "Dependencies" and full]
  let n = both.len()
  var changes = ""
  if n > 0 {
    let before = audit.scan(policy, previous, both)
    let after = audit.scan(policy, data.repositories, both)
    let old = audit.debt(policy, before)
    let current = audit.debt(policy, after)
    let added = [audit.describe(item) for item in current if item not in old] |> sort |> collect()
    let removed = [audit.describe(item) for item in old if item not in current] |> sort |> collect()
    rows += [
      comparison("External package identities", before.identities, after.identities, n),
      comparison("Package versions", before.versions, after.versions, n),
      comparison("Direct package uses", before.direct, after.direct, n),
      comparison("Command references", before.commands, after.commands, n),
      comparison("Nonpreferred provider uses", old.len(), current.len(), n),
    ]
    let delta = [f"Added · {safe(item, fleet)}" for item in added] + [f"Absent · {safe(item, fleet)}" for item in removed]
    if ! delta.is_empty() {
      changes = f"<details><summary>{added.len()} added · {removed.len()} no longer observed</summary>{delta.join("<br>")}</details>"
    }
  }
  Ok(ui.panel("Change over time", progress.comparisons(rows)? + changes, panel_id: "history", meta: "Baseline from Changes · complete pairs only for provider counts", flush: true))
}

pure declarations(items: List[model.Component], fleet: fleet_data.Fleet) -> Str {
  return "0" when items.is_empty()
  let names: List[Str] = collect {
    for item in items {
      yield if text.names_hidden(item.purl, fleet.rule) or text.names_hidden(item.name, fleet.rule) {
        "Hidden"
      } else { links.package_link(item.purl, "", item.name) }
    }
  }
  f"<details><summary>{items.len()}</summary>{names.join("<br>")}</details>"
}

pure distribution(data: graph.Graph, fleet: fleet_data.Fleet, entries: Map[Str, model.IndexEntry]) -> Result[Str, Error] {
  let rows: List[markup.Row] = collect {
    for name in data.repositories.keys() |> sort |> collect() {
      let groups = audit.distribution(data.repositories[name])
      let status = if let Ok(index) = entries.get(name) {
        let revision = if let id = index.commit { " · " + safe(id[..10], fleet) } else { "" }
        safe(index.state, fleet) + revision
      } else { "Unknown" }
      yield row([
        markup.repository(fleet, name) + "<br>" + ui.note(status),
        declarations(groups.apk, fleet),
        declarations(groups.packages, fleet),
        declarations(groups.images, fleet),
        declarations(groups.libraries, fleet),
        f"{groups.commands}",
      ], fleet, [name])
    }
  }
  let labels = ["Repository and inventory", "APK", "Other packages", "Images", "Library lookups", "Commands"]
  panel("distribution", "Distribution independence", labels, rows, "Declarations including forks and tests · zero means none recorded · runtime unverified")
}

## Show only the selected graph and its matched baseline.
export proc page(root: Path, data: graph.Graph, fleet: fleet_data.Fleet, policy: List[roles.Role], previous: Map[Str, model.RepositoryData], entries: Map[Str, model.IndexEntry]) [fs, error] -> Result[Str, Error] {
  let file = root / "fleet/policy/convergence.toml"
  let targets_file = root / "fleet/policy/platforms.toml"
  dependency_store.refuse_symlinks(file)
  dependency_store.refuse_symlinks(targets_file)
  let platforms = toml.decode(targets_file.read_text()?)?.require(Platforms)?
  let config = decode_policy(file.read_text()?, platforms.platform_pairs)?
  let names = [name for name in data.repositories.keys() if "fork" not in (data.tags.get(name) ?? []) and ! portfolio.upstream(fleet.portfolio, name)] |> sort |> collect()
  let current = audit.scan(policy, data.repositories, names)
  let pending = audit.debt(policy, current)
  let tiles: List[ui.Tile] = [
    {value: markup.thousands(pending.len()), label: "Review", note: "Consumer · provider · scope", href: "#providers", tone: .ToneWarn},
    {value: markup.thousands(current.identities), label: "External packages", note: f"{current.versions} identity and version pairs", href: "#history", tone: null},
    {value: markup.thousands(current.direct), label: "Direct uses", note: "Repository and package pairs", href: "#providers", tone: null},
    {value: f"{current.partial}", label: "Incomplete", note: f"of {names.len()} non-fork inventories", href: "coverage.html", tone: .ToneWarn},
  ]
  let header = ui.page_header("Convergence", "Follow each provider from declaration through consumer adoption to removal of the old backend.")
  let caveat = ui.notice("Package counts cover Cargo, npm and PyPI using inventory first-party flags. Mirrors, forks and wrappers do not prove independent implementation. Command references include tests and build tools.")
  let replacements = [item for item in fleet.evidence.replacements if item.producer in data.repositories]
  let tools = if replacements.is_empty() or ! [name for name in fleet.portfolio.repositories.keys() if name not in data.repositories].is_empty() { "" } else {
    ui.panel("Adoption and retirement", ui.scope(migration.replacements(fleet, replacements)?), meta: "Release, consumers, incumbents and exceptions", flush: true)
  }
  Ok(header + ui.status_strip(tiles) + caveat + distribution(data, fleet, entries)? + providers(policy, current, pending, fleet)? + trend(policy, data, previous, names, fleet)? + targets(config, data, fleet)? + artifacts(config, data, fleet, entries)? + tools)
}
