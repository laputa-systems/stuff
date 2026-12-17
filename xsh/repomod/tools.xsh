##! Resolve owned tools and substitution policy.

use fleet.intent
use jsonout
use ownedpolicy
use pyscan
use which

const split_words = rx"[^a-z0-9]+"
const package_separators = rx"[-_.]+"
const action_ref = rx"^([a-z0-9_.-]+/[a-z0-9_.-]+)@[^/\s]+$"
const url_ref = rx"^(?:[a-z][a-z0-9+.-]*://|//)?(?:[^/@?#]+@)?([^/:?#]+)(?::[0-9]+)?([^?#]*)"
const trailing_slashes = rx"/+$"
const git_suffix = rx"\.git$"
const executable_tags = ["app", "build", "cloudflare", "config", "extension", "system", "tool"]

## The first policy rule matching an input for one producer.
export type Match = {producer: Str, kind: Str, matched: Str}

pure strings(row: intent.Object, key: Str) -> Result[List[Str]] {
  let empty: List[Str] = []
  (row.get(key) ?? empty).require()
}

pure words(text: Str) -> Set[Str] {
  set.from(
    [
      word
      for word in split_words.replace(text.lower(), with: " ").split(" ")
      if ! (word in ["", "a", "and", "an", "for", "of", "or", "the"])
    ],
  )
}

pure package_match(rule: Str, wanted: Str) -> Str? {
  guard rule.starts_with("^") else {
    return rule when rule.lower() == wanted
    return null
  }

  if let Ok(pattern) = regex.compile("(?i)(?:" + rule + ")$") {
    return wanted when pattern.matches(wanted)
  }

  null
}

pure manifest_key(kind: Str, name: Str) -> Str {
  if kind == "npm" {
    name.trim()
  } else if kind == "cargo" {
    name.trim().lower().replace("_", with: "-")
  } else {
    package_separators.replace(name.trim().lower(), with: "-")
  }
}

pure accepts(kinds: List[Str]?, kind: Str) -> Bool {
  guard let selected = kinds else { return true }
  kind in selected or (kind.starts_with("package:") and "package:*" in selected)
}

## Declaration order is significant for both producers and package managers.
export type Producer = {name: Str, row: intent.Object, managers: List[Str]}

pure first_match(policy: Producer, name: Str, kinds: List[Str]?) -> Result[Match?] {
  let producer = policy.name
  let wanted = name.trim().lower()
  let row = policy.row
  let packages = intent.object_at(row, "packages")?
  if ! packages.is_empty() {
    for manager in policy.managers {
      let kind = if manager == "apt-get" { "apt" } else if manager == "yum" { "dnf" } else { manager }
      continue unless accepts(kinds, f"package:{kind}")
      for rule in strings(packages, manager)? {
        if let matched = package_match(rule.trim(), wanted) {
          return Ok({producer, kind: f"package:{kind}", matched})
        }
      }
    }
  }

  let action = if action_ref.matches(wanted) { action_ref.captures(wanted)[1] } else { wanted }
  for entry in strings(row, "actions")? {
    continue unless accepts(kinds, "action")
    let matched = entry.trim()
    return Ok({producer, kind: "action", matched}) when matched.lower() == action
  }

  let normalized = trailing_slashes.replace(wanted, with: "")
  let captures = url_ref.captures(normalized)
  let form = if captures.is_empty() {
    normalized
  } else {
    git_suffix.replace(trailing_slashes.replace(captures[1] + captures[2], with: ""), with: "")
  }
  for entry in strings(row, "urls")? {
    continue unless accepts(kinds, "url")
    let matched = entry.trim()
    let prefix = trailing_slashes.replace(matched.lower(), with: "")
    return Ok({producer, kind: "url", matched}) when normalized == prefix or normalized.starts_with(prefix + "/")
      or form == prefix or form.starts_with(prefix + "/")
  }

  let manifests = intent.object_at(row, "manifests")?
  for item in manifests {
    continue unless accepts(kinds, f"manifest:{item.key}")
    for entry in strings(manifests, item.key)? {
      let matched = entry.trim()
      return Ok({producer, kind: f"manifest:{item.key}", matched}) when manifest_key(item.key, name) == manifest_key(
        item.key,
        matched,
      )
    }
  }

  return Ok(null) unless accepts(kinds, "label")
  let label = intent.field(row, "label").require(Str)?.trim()
  let wanted_words = words(wanted).to_list()
  let label_words = words(label)
  return Ok({producer, kind: "label", matched: label}) when ! wanted_words.is_empty() and [word for word in wanted_words if ! (word in label_words)].is_empty()
  Ok(null)
}

## Prepare the policy once for a batch of dependency lookups.
export pure producers(source: Str) -> Result[List[Producer], Error] {
  let doc = codec.decode("toml", source)?.require(intent.Object)?
  fail "unknown or missing owned-substitutes policy, or invalid version" unless intent.field(doc, "version") is 1
  let rows = intent.object_at(doc, "producers")?
  var result: List[Producer] = []
  return Ok(result) when rows.is_empty()
  for name in toml.declared_keys(source, path: ["producers"])? {
    let row = intent.object_at(rows, name)?
    let packages = intent.object_at(row, "packages")?
    let managers = if packages.is_empty() {
      []
    } else {
      toml.declared_keys(source, path: ["producers", name, "packages"])?
    }
    result += [Producer(name:, row:, managers:)]
  }

  Ok(result)
}

## Match the first applicable rule per producer. "package:*" accepts every package manager.
export pure lookup(policy: List[Producer], name: Str, kinds: List[Str]? = null) -> Result[List[Match], Error] {
  var result: List[Match] = []
  for producer in policy {
    if let found = first_match(producer, name, kinds)? {
      result = [@result, found]
    }
  }

  Ok(result)
}

## Resolve one name against the substitute policy.
export pure substitute(source: Str, name: Str, kinds: List[Str]? = null) -> Result[List[Match], Error] {
  lookup(producers(source)?, name, kinds)
}

## A repository's static support coverage.
export type Coverage = {repository: Str, state: Str, detail: Str, commands: List[Str]}

## What the installer inventory yielded: repositories, or why there are none.
export type Installed = {repositories: List[pyscan.Reference], problem: Str?}

pure report_row(repository: Str, state: Str, detail: Str, commands: List[Str]) -> Coverage {
  {repository, state, detail, commands}
}

pure coverage_key(item: Coverage) -> Str { item.repository.lower() }

pure exemption_name(item: ownedpolicy.Exemption) -> Str {
  let parts = item.repo.split("/")
  parts[0] + "\0" + parts[1] + "\0" + item.reason
}

pure reference_name(item: pyscan.Reference) -> Str { f"{item.owner}/{item.name}" }

proc installer_error(problem: Error, file: Path) -> Str {
  let text = problem.message
  if ! (file.exists() ?? false) {
    return f"[Errno 2] No such file or directory: {ownedpolicy.repr(f"{file}")}"
  }

  if file.is_dir() ?? false {
    return f"[Errno 21] Is a directory: {ownedpolicy.repr(f"{file}")}"
  }

  text
}

## Read the repositories usr's installer names, as the Python inventory did.
export proc installed(data: intent.Object, policy: ownedpolicy.Policy) [fs, env, error] -> Result[Installed, Error] {
  let rows = which.catalogued(data)?
  for producer in policy.producers {
    guard let installer = producer.installer else { continue }
    guard let entry = rows.get(producer.repo.lower()) else {
      return Ok({repositories: [], problem: f"{producer.repo} is not catalogued"})
    }

    let located = try { which.repository_path(data, entry.id)? }
    guard let directory = located else { |problem|
      return Ok({repositories: [], problem: f"cannot read {producer.repo} installer: {problem.message}"})
    }

    let file = fp"{directory}/{installer}"
    let source = file.read_text()
    guard let text = source else { |problem|
      return Ok({repositories: [], problem: f"cannot read {producer.repo} installer: {installer_error(problem, file)}"})
    }

    return Ok({repositories: pyscan.repositories(text, policy.owners), problem: null})
  }

  Ok({repositories: [], problem: null})
}

## Account for every owned repository's help and support coverage.
export pure coverage(
  data: intent.Object,
  policy: ownedpolicy.Policy,
  installed: List[pyscan.Reference],
) -> Result[List[Coverage], Error] {
  let rows = which.catalogued(data)?
  let nothing: which.Catalogued = which.Catalogued(id: "", managed: false, tags: [], ignores: [])
  let installed_keys = [reference_name(item).lower() for item in installed]
  var owners: Map[List[Str]] = {}
  for producer in policy.producers {
    for entry in producer.commands {
      owners = owners.set(entry.name, [@owners.get(entry.name) ?? [], producer.repo])
    }
  }

  var handled = []
  var result: List[Coverage] = []
  for producer in policy.producers {
    let key = producer.repo.lower()
    handled += [key]
    let names = [entry.name for entry in producer.commands]
    let duplicates = [name for name in names if (owners.get(name) ?? []).len() > 1] |> sort |> collect()
    let gaps = [f"{entry.name}: {entry.support}" for entry in producer.commands if entry.status == "gap"]
    let helped = [entry.name for entry in producer.commands if entry.status == "help"]
    let exempt = [entry.name for entry in producer.commands if entry.status == "exempt"]
    let known = key in rows
    let catalog = rows.get(key) ?? nothing
    let blanket = catalog.managed and "owned-tool-support" in catalog.ignores
    let item = if ! known {
      report_row(producer.repo, "error", "producer is not in fleet/catalog.toml", names)
    } else if ! duplicates.is_empty() {
      report_row(producer.repo, "error", "ambiguous commands: " + duplicates.join(", "), names)
    } else if blanket {
      report_row(producer.repo, "error", "catalog override ignores owned-tool-support", names)
    } else if ! gaps.is_empty() {
      report_row(producer.repo, "gap", gaps.join("; "), names)
    } else {
      let supported = if helped.is_empty() { "no commands" } else { helped.join(", ") }
      let suffix = if exempt.is_empty() { "" } else { "; exempt: " + exempt.join(", ") }
      report_row(
        producer.repo,
        "implemented",
        f"help declared for {supported}{suffix} (static; built help is proven by the tool's tests)",
        names,
      )
    }
    result += [item]
  }

  for exemption in (policy.not_applicable |> sort-by(exemption_name) |> collect()) {
    let key = exemption.repo.lower()
    handled += [key]
    let item = if ! (key in rows) {
      report_row(exemption.repo, "error", "not-applicable entry is not in fleet/catalog.toml", [])
    } else if key in installed_keys {
      report_row(exemption.repo, "error", "usr installs it, so it cannot be not applicable", [])
    } else {
      report_row(exemption.repo, "not-applicable", exemption.reason, [])
    }
    result += [item]
  }

  let keys = rows.keys() |> sort |> collect()
  for key in keys {
    let entry = rows.get(key)?
    continue when key in handled or ! (entry.id.split("/")[0].lower() in policy.owners)
    let needs = ! [tag for tag in entry.tags if tag in executable_tags].is_empty()
    let item = if key in installed_keys {
      report_row(entry.id, "missing", "usr installs it but owned-tools.toml has no producer entry", [])
    } else if ! entry.managed {
      report_row(entry.id, "not-applicable", "ignored in the catalog and not installed by usr", [])
    } else if ! needs {
      report_row(entry.id, "not-applicable", "library without an executable", [])
    } else {
      report_row(entry.id, "missing", "declare its commands or a not_applicable reason", [])
    }
    result += [item]
  }

  for item in installed {
    let name = reference_name(item)
    if ! (name.lower() in rows) and ! (name.lower() in handled) {
      result += [report_row(name, "missing", "usr installs it but it is not in fleet/catalog.toml", [])]
    }
  }

  Ok(result |> sort-by(coverage_key) |> collect())
}

pure covered(item: Coverage) -> Bool {
  item.state == "implemented" or item.state == "not-applicable"
}

## Render the coverage like Python's json.dumps(indent=2).
export pure coverage_json(items: List[Coverage]) -> Str {
  jsonout.array(
    0,
    [
      jsonout.object(
        1,
        [
          jsonout.Member(key: "repository", value: jsonout.string(item.repository)),
          jsonout.Member(key: "state", value: jsonout.string(item.state)),
          jsonout.Member(key: "detail", value: jsonout.string(item.detail)),
          jsonout.Member(key: "commands", value: jsonout.strings(2, item.commands)),
        ],
      )
      for item in items
    ],
  )
}

## Whether every entry is implemented or not applicable.
export pure all_covered(items: List[Coverage]) -> Bool {
  [item for item in items if ! covered(item)].is_empty()
}
