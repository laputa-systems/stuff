##! Classify inventory ownership and command substitutions.

use casefold
use dependency_graph as graph
use dependency_model as model
use tools

## Package ownership counts.
export type Counts = {owned: Int, mirrored: Int, substitutable: Int, upstream: Int}

## Command ownership counts.
export type CommandCounts = {owned: Int, substitutable: Int, baseline: Int, external: Int}

## Excluded ecosystem coverage counts.
export type Excluded = {components: Int, instances: Int}

## Substitutable package and the repositories using it.
export type Substitutable = {ecosystem: Str, name: Str, producer: Str?, repositories: List[Str]}

## A frequently used upstream package.
export type Upstream = {ecosystem: Str, name: Str, repositories: Int}

## Per-repository command usage.
export type Usage = {instances: Int, kinds: List[Str]}

## Classification of one command and its repositories.
export type CommandRow = {class: Str, producer: Str?, repository_count: Int, repositories: Map[Str, Usage]}

## A frequently used external command.
export type External = {name: Str, repositories: Int}

## Command ownership report.
export type Commands = {
  totals: CommandCounts,
  instances: CommandCounts,
  repositories: Map[Str, CommandCounts],
  names: Map[Str, CommandRow],
  external_top: List[External],
}

## Package and command ownership report.
export type Ownership = {
  totals: Counts,
  ecosystems: Map[Str, Counts],
  repositories: Map[Str, Counts],
  excluded: Map[Str, Excluded],
  substitutable: List[Substitutable],
  upstream_top: List[Upstream],
  commands: Commands,
}

type Class = {name: Str, producer: Str?}

type Aggregate = {ecosystem: Str, name: Str, class: Str, repositories: Set[Str], producer: Str?}

type MutableUsage = {instances: Int, kinds: Set[Str]}

type Rank = {negative: Int, name: Str, ecosystem: Str}

pure fold(value: Str) -> Str { casefold.fold(value) }

pure up_rank(item: Upstream) -> Rank { {negative: 0 - item.repositories, name: item.name, ecosystem: item.ecosystem} }

pure external_rank(item: External) -> Rank { {negative: 0 - item.repositories, name: item.name, ecosystem: ""} }

pure zero() -> Counts { {owned: 0, mirrored: 0, substitutable: 0, upstream: 0} }

pure command_zero() -> CommandCounts { {owned: 0, substitutable: 0, baseline: 0, external: 0} }

pure add(value: Counts, name: Str, amount: Int) -> Counts {
  {
    owned: value.owned + (if name == "owned" { amount } else { 0 }),
    mirrored: value.mirrored + (if name == "mirrored" { amount } else { 0 }),
    substitutable: value.substitutable + (if name == "substitutable" { amount } else { 0 }),
    upstream: value.upstream + (if name == "upstream" { amount } else { 0 }),
  }
}

pure command_add(value: CommandCounts, name: Str, amount: Int) -> CommandCounts {
  {
    owned: value.owned + (if name == "owned" { amount } else { 0 }),
    substitutable: value.substitutable + (if name == "substitutable" { amount } else { 0 }),
    baseline: value.baseline + (if name == "baseline" { amount } else { 0 }),
    external: value.external + (if name == "external" { amount } else { 0 }),
  }
}

pure priority(name: Str) -> Int {
  if name == "owned" { 0 } else if name == "mirrored" { 1 } else if name == "substitutable" { 2 } else { 3 }
}

pure producer(source: List[tools.Producer], ecosystem: Str, name: Str) -> Result[Str?, Error] {
  var wanted = name
  var accepted = []
  if ecosystem == "system" and "/" in name {
    let parts = name.split("/")
    wanted = parts[1..].join("/")
    accepted = ["package:" + parts[0]]
  } else if ecosystem == "apk" {
    accepted = ["package:apk"]
  } else if ecosystem in ["cargo", "pypi", "npm"] {
    accepted = ["manifest:" + ecosystem]
  } else if ecosystem == "github" {
    accepted = ["action"]
  } else if ecosystem == "artifact" {
    accepted = ["url"]
  } else if ecosystem in ["docker", "toolchain"] {
    accepted = ["label", "package:*"]
  } else {
    return Ok(null)
  }

  let matches = tools.lookup(source, wanted, kinds: accepted)?
  Ok(if matches.is_empty() { null } else { matches[0].producer })
}

pure command_class(
  source: List[tools.Producer],
  name: Str,
  owned: Map[Str, Str],
  baseline: Set[Str],
) -> Result[Class, Error] {
  if let Ok(found) = owned.get(name) { return Ok({name: "owned", producer: found}) }
  let matches = tools.lookup(source, name, kinds: ["label", "package:*"])?
  if ! matches.is_empty() { return Ok({name: "substitutable", producer: matches[0].producer}) }
  return Ok({name: "baseline", producer: null}) when name in baseline
  Ok({name: "external", producer: null})
}

pure fleet_host(value: Str) -> Bool {
  let rest = if "://" in value { value.split("://")[1..].join("://") } else { value }
  let host = rest.split("/")[0].split("?")[0].split("#")[0].split("@")[-1].split(":")[0]
  let normalized = rx"\.+$".replace(casefold.fold(host), with: "")
  normalized == "17166969.xyz" or normalized.ends_with(".17166969.xyz")
}

## A fleet registry supplies the bytes. This alone cannot establish code ownership.
export pure mirrored(item: model.Instance) -> Bool {
  guard let value = item.registry_url else { return false }
  fleet_host(value)
}

pure owned_name(value: Str) -> Bool {
  let decoded = value.percent_decode() ?? value
  let parts = [part for part in decoded.trim().split("/") if part != ""]
  return false when parts.len() < 2
  let owner = if "." in parts[0] or ":" in parts[0] { parts[1] } else { parts[0] }
  let clean = rx"^@+".replace(owner, with: "")
  casefold.fold(clean) in ["joshuarli", "laputa-systems"]
}

pure names_owned(value: Str) -> Bool {
  let text = value.trim()
  return false when text == ""
  let captures = rx"(?i)github\.com[:/]([A-Za-z0-9][A-Za-z0-9_.-]*)/".captures(text)
  if ! captures.is_empty() and casefold.fold(captures[1]) in ["joshuarli", "laputa-systems"] { return true }
  let candidate = if "://" in text {
    text.split("://")[1..].join("://")
  } else if text.starts_with("//") {
    text[2..]
  } else {
    text
  }
  let path = candidate.split("/")[1..].join("/").split("?")[0].split("#")[0]
  let segments = [item for item in path.split("/") if item != ""]
  ! segments.is_empty() and casefold.fold(segments[0]) in ["joshuarli", "laputa-systems"]
}

pure qualifiers(purl: Str) -> List[Str] {
  let query = purl.split("#")[0].split("?")
  return [] when query.len() < 2
  let content = query[1..].join("?").split("#")[0]
  [pair.split("=")[1..].join("=").replace("+", with: " ").percent_decode() ?? "" for pair in content.split("&") if pair != ""]
}

## Whether a component is an image published to the fleet's own registry.
export pure owned_image(component: model.Component) -> Bool {
  component.ecosystem == "docker" and ! [value for value in qualifiers(component.purl) if fleet_host(value)].is_empty()
}

pure owned_reference(component: model.Component, item: model.Instance) -> Bool {
  for value in [
    item.vcs_url ?? "",
    item.repository_url ?? "",
    item.registry_url ?? "",
    @qualifiers(item.purl),
    @qualifiers(component.purl),
  ] {
    return true when names_owned(value)
  }

  component.ecosystem in ["github", "docker", "npm", "golang"] and (owned_name(component.name) or owned_name(
    component.display_name,
  ))
}

pure commands_section(
  g: graph.Graph,
  selected: List[Str],
  source: List[tools.Producer],
  owned: Map[Str, Str],
  baseline: Set[Str],
) -> Result[Commands, Error] {
  var per_name: Map[Str, Map[Str, MutableUsage]] = {}
  for repository in selected {
    let data = g.repositories.get(repository)?
    for item in data.instances {
      guard let component = g.components.get(item.component) else { continue }
      continue unless component.ecosystem == "command"
      var repositories = per_name.get(component.name) ?? {}
      let usage = repositories.get(repository) ?? {instances: 0, kinds: set.empty()}
      repositories = repositories.set(
        repository,
        {instances: usage.instances + 1, kinds: usage.kinds.add(item.context)},
      )
      per_name = per_name.set(component.name, repositories)
    }
  }

  var totals = command_zero()
  var instances = command_zero()
  var repositories: Map[Str, CommandCounts] = {}
  var names: Map[Str, CommandRow] = {}
  var external: List[External] = []
  for {key: name, value: by_repo} in per_name {
    let found = command_class(source, name, owned, baseline)?
    totals = command_add(totals, found.name, 1)
    var rows: Map[Str, Usage] = {}
    var count = 0
    for {key: repo, value: item} in by_repo {
      count += item.instances
      let kinds = item.kinds |> sort |> collect()
      rows = rows.set(repo, {instances: item.instances, kinds})
      repositories = repositories.set(
        repo,
        command_add(repositories.get(repo) ?? command_zero(), found.name, item.instances),
      )
    }

    instances = command_add(instances, found.name, count)
    names = names.set(
      name,
      {class: found.name, producer: found.producer, repository_count: rows.len(), repositories: rows},
    )
    if found.name == "external" { external += [{name, repositories: rows.len()}] }
  }

  let ordered = external |> sort-by(external_rank) |> collect()
  Ok(
    {totals, instances, repositories, names, external_top: ordered[..if ordered.len() > 40 { 40 } else { ordered.len() }]},
  )
}

## Classify package and command ownership for selected repositories.
export pure ownership(
  g: graph.Graph,
  substitute_source: Str,
  owned: Map[Str, Str],
  baseline: Set[Str],
  repositories: List[Str]? = null,
) -> Result[Ownership, Error] {
  let policy = tools.producers(substitute_source)?
  let filter = if let selected = repositories {
    set.from([casefold.fold(item) for item in selected])
  } else {
    set.empty()
  }
  let names = [key for {key, value: _} in g.repositories if repositories == null or casefold.fold(key) in filter]
    |> sort-by(fold)
    |> collect()
  var aggregates: Map[Str, Aggregate] = {}
  var producers: Map[Str, Str] = {}
  var per_repository: Map[Str, Counts] = {}
  var excluded_components: Map[Str, Set[Str]] = {}
  var excluded_instances: Map[Str, Int] = {}
  for repo in names {
    let data = g.repositories.get(repo)?
    for item in data.instances {
      guard let component = g.components.get(item.component) else { continue }
      let ecosystem = component.ecosystem
      let key = ecosystem + "\0" + component.name
      if ecosystem in ["local", "service", "command"] {
        excluded_components = excluded_components.set(
          ecosystem,
          (excluded_components.get(ecosystem) ?? set.empty()).add(key),
        )
        excluded_instances = excluded_instances.set(ecosystem, (excluded_instances.get(ecosystem) ?? 0) + 1)
        continue
      }

      var found: Class = Class(name: "upstream", producer: null)
      if graph.is_first_party(g, item) or owned_reference(component, item) {
        found = {name: "owned", producer: null}
      } else if mirrored(item) {
        found = {name: "mirrored", producer: null}
      } else {
        if key not in producers { producers = producers.set(key, producer(policy, ecosystem, component.name)? ?? "") }
        let selected = producers.get(key) ?? ""
        if selected != "" { found = {name: "substitutable", producer: selected} }
      }

      per_repository = per_repository.set(repo, add(per_repository.get(repo) ?? zero(), found.name, 1))
      let current = aggregates.get(key) ?? Aggregate(
        ecosystem:,
        name: component.name,
        class: found.name,
        repositories: set.empty(),
        producer: found.producer,
      )
      let selected_class = if priority(found.name) < priority(current.class) { found.name } else { current.class }
      let selected_producer = if found.producer != null { found.producer } else { current.producer }
      aggregates = aggregates.set(
        key,
        {
          ecosystem,
          name: component.name,
          class: selected_class,
          repositories: current.repositories.add(repo),
          producer: selected_producer,
        },
      )
    }
  }

  var totals = zero()
  var ecosystems: Map[Str, Counts] = {}
  var substitutable: List[Substitutable] = []
  var upstream: List[Upstream] = []
  for {key: _, value: item} in aggregates {
    totals = add(totals, item.class, 1)
    ecosystems = ecosystems.set(item.ecosystem, add(ecosystems.get(item.ecosystem) ?? zero(), item.class, 1))
    if item.class == "substitutable" {
      let repos = item.repositories |> sort-by(fold) |> collect()
      substitutable += [{ecosystem: item.ecosystem, name: item.name, producer: item.producer, repositories: repos}]
    }

    if item.class == "upstream" {
      upstream += [{ecosystem: item.ecosystem, name: item.name, repositories: item.repositories.len()}]
    }
  }

  var excluded: Map[Str, Excluded] = {}
  for {key, value} in excluded_components {
    excluded = excluded.set(key, {components: value.len(), instances: excluded_instances.get(key) ?? 0})
  }

  let ordered = upstream |> sort-by(up_rank) |> collect()
  let commands = commands_section(g, names, policy, owned, baseline)?
  Ok({
    totals,
    ecosystems,
    repositories: per_repository,
    excluded,
    substitutable,
    upstream_top: ordered[..if ordered.len() > 50 { 50 } else { ordered.len() }],
    commands,
  })
}

pure left(value: Str, width: Int) -> Str {
  value + [" " for _ in range(if width > value.count_chars() { width - value.count_chars() } else { 0 })].join("")
}

pure right(value: Str, width: Int) -> Str {
  [" " for _ in range(if width > value.count_chars() { width - value.count_chars() } else { 0 })].join("") + value
}

pure counts_line(name: Str, counts: Counts) -> Str {
  left(name, 12) + " " + right(f"{counts.owned}", 7) + " " + right(f"{counts.mirrored}", 9) + " " + right(
    f"{counts.substitutable}",
    14,
  ) + " " + right(f"{counts.upstream}", 8)
}

pure command_count(counts: CommandCounts, name: Str) -> Int {
  if name == "owned" {
    counts.owned
  } else if name == "substitutable" {
    counts.substitutable
  } else if name == "baseline" {
    counts.baseline
  } else {
    counts.external
  }
}

## Render the ownership report in its established text format.
export pure ownership_text(value: Ownership) -> List[Str] {
  var lines = [
    "ownership (unique package names per ecosystem)",
    "",
    "ecosystem      owned  mirrored  substitutable upstream",
  ]
  let ecosystems = [key for {key, value: _} in value.ecosystems] |> sort-by(fold) |> collect()
  for ecosystem in ecosystems { lines += [counts_line(ecosystem, value.ecosystems.get(ecosystem) ?? zero())] }
  lines += [counts_line("total", value.totals)]
  if ! value.excluded.is_empty() {
    let keys = [key for {key, value: _} in value.excluded] |> sort-by(fold) |> collect()
    let items = collect {
      for key in keys {
        let count = value.excluded.get(key) ?? Excluded(components: 0, instances: 0)
        yield f"{key} {count.components} components ({count.instances} instances)"
      }
    }
    lines += ["", "excluded: " + items.join(", ")]
  }

  lines += [
    "",
    "commands (unique command names / instances)",
    left("class", 14) + " " + right("names", 7) + " " + right("instances", 10),
  ]
  for name in ["owned", "substitutable", "baseline", "external"] {
    let total = command_count(value.commands.totals, name)
    let instances = command_count(value.commands.instances, name)
    lines += [left(name, 14) + " " + right(f"{total}", 7) + " " + right(f"{instances}", 10)]
  }

  if ! value.commands.external_top.is_empty() {
    lines += ["", "top external commands (by repository count):"]
    for row in value.commands.external_top[..if value.commands.external_top.len() > 15 { 15 } else { value.commands.external_top.len() }] {
      lines += [f"  {row.name} ({row.repositories} repositories)"]
    }
  }

  let count = value.substitutable.len()
  lines += ["", f"substitutable ({count}):"]
  for row in value.substitutable {
    let length = row.repositories.len()
    let producer_name = row.producer ?? "None"
    lines += [f"  {row.ecosystem} {row.name} -> {producer_name} ({length} repositories)"]
  }

  lines
}
