##! Resolve owned tools and substitution policy.

use fleet.checkout
use fleet.intent
use fleet.views

const split_words = rx"[^a-z0-9]+"
const package_separators = rx"[-_.]+"
const action_ref = rx"^([a-z0-9_.-]+/[a-z0-9_.-]+)@[^/\s]+$"
const url_ref = rx"^(?:[a-z][a-z0-9+.-]*://|//)?(?:[^/@?#]+@)?([^/:?#]+)(?::[0-9]+)?([^?#]*)"
const trailing_slashes = rx"/+$"
const git_suffix = rx"\.git$"
const digest_line = rx"^([0-9a-f]{64})  (\S+)$"
const release_tag = rx"^release-[0-9a-f]{40}$"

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

pure first_match(source: Str, producer: Str, row: intent.Object, name: Str) -> Result[Match?] {
  let wanted = name.trim().lower()
  let packages = intent.object_at(row, "packages")?
  if ! packages.is_empty() {
    for manager in toml.declared_keys(source, path: ["producers", producer, "packages"])? {
      let kind = if manager == "apt-get" { "apt" } else if manager == "yum" { "dnf" } else { manager }
      for rule in strings(packages, manager)? {
        if let matched = package_match(rule.trim(), wanted) {
          return Ok({producer, kind: f"package:{kind}", matched})
        }
      }
    }
  }

  let action = if action_ref.matches(wanted) { action_ref.captures(wanted)[1] } else { wanted }
  for entry in strings(row, "actions")? {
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
    let matched = entry.trim()
    let prefix = trailing_slashes.replace(matched.lower(), with: "")
    return Ok({producer, kind: "url", matched}) when normalized == prefix or normalized.starts_with(prefix + "/")
      or form == prefix or form.starts_with(prefix + "/")
  }

  let manifests = intent.object_at(row, "manifests")?
  for item in manifests {
    for entry in strings(manifests, item.key)? {
      let matched = entry.trim()
      return Ok({producer, kind: f"manifest:{item.key}", matched}) when manifest_key(item.key, name) == manifest_key(
        item.key,
        matched,
      )
    }
  }

  let label = intent.field(row, "label").require(Str)?.trim()
  let wanted_words = words(wanted).to_list()
  let label_words = words(label)
  return Ok({producer, kind: "label", matched: label}) when ! wanted_words.is_empty() and [word for word in wanted_words if ! (word in label_words)].is_empty()
  Ok(null)
}

## Match the first applicable policy rule for each producer in declaration order.
export pure substitute(source: Str, name: Str) -> Result[List[Match], Error] {
  let doc = codec.decode("toml", source)?.require(intent.Object)?
  fail "unknown or missing owned-substitutes policy, or invalid version" unless intent.field(doc, "version") is 1
  let producers = intent.object_at(doc, "producers")?
  var result: List[Match] = []
  return Ok(result) when producers.is_empty()
  for producer in toml.declared_keys(source, path: ["producers"])? {
    let row = intent.object_at(producers, producer)?
    if let found = first_match(source, producer, row, name)? {
      result = [@result, found]
    }
  }

  Ok(result)
}

proc candidates(command: Str) -> List[Path] {
  let search = e"PATH" ?? ""
  var result = []
  for directory in search.split(":") {
    continue when directory == ""
    let candidate = fp"{directory}/{command}"
    if (candidate.is_file() ?? false) and (candidate.executable() ?? false) and ! (candidate in result) {
      result = [@result, candidate]
    }
  }

  result
}

type Evidence = {detail: Str, verified: Bool, revision: Str?}

proc install_record(record: Path, command: Str, resolved: Path) -> Result[Evidence] {
  let read = record.read_text()
  if let Err(_) = read {
    return Ok(Evidence(detail: f"no install record at {record}", verified: false, revision: null))
  }

  let source = read?
  let lines = source.split("\n")
  var digest = ""
  for line in lines[1..] {
    let fields = digest_line.captures(line)
    if fields.len() > 2 and fields[2] == command {
      digest = fields[1]
    }
  }

  return Ok(Evidence(detail: f"install record {record} lists no sha256 for {command}", verified: false, revision: null)) when digest == ""
  let file = resolved.read_bytes()
  if let Err(_) = file {
    return Ok(Evidence(detail: f"cannot read {resolved}", verified: false, revision: null))
  }

  return Ok(Evidence(detail: f"{resolved} does not match the sha256 in {record}", verified: false, revision: null)) when hash.sha256(
    file?,
  )
    .hex() != digest
  let revision = if release_tag.matches(lines[0]) { lines[0] } else { null }
  Ok(Evidence(detail: f"sha256 matches {record}", verified: true, revision:))
}

## Resolve ownership without running the named executable.
export proc which(
  data: intent.Object,
  policy: intent.Object,
  command: Str,
) [fs, process, env, error] -> Result[intent.Object, Error] {
  let inventory = views.inventory(data)?
  let producers = intent.object_at(policy, "producers")?
  let names = [
    entry.key
    for entry in producers
    if command in intent.object_at(entry.value.require()?, "commands")?
  ]
  return Ok({command, status: "unknown", detail: "no owned producer declares this command"}) when names.is_empty()
  return Ok({command, status: "ambiguous", producers: names}) when names.len() > 1
  let repository = names[0]
  let producer = intent.object_at(producers, repository)?
  let entry = intent.object_at(intent.object_at(producer, "commands")?, command)?
  let help = if "help" in entry { "help" } else if "gap" in entry { "gap" } else { "exempt" }
  let url = f"https://github.com/{repository}"
  let catalogue = [
    item.key
    for item in inventory
    if item.key.lower() == repository.lower() and intent.field(item.value, "management") != "pending"
  ]
  var checkout_state = "uncatalogued"
  var observed: intent.Object = {state: checkout_state, path: null}
  if ! catalogue.is_empty() {
    let local = checkout.read(data, catalogue[0], null, 0)?
    let local_state = intent.field(local.row, "local").require(Str)?
    checkout_state = if local_state in ["missing", "invalid"] {
      "missing"
    } else if local.valid_origin {
      "present"
    } else {
      "origin-mismatch"
    }
    observed = {state: checkout_state, path: f"{local.directory}"}
    if checkout_state != "missing" {
      let origin = run.capture --text --timeout=5s git -C ${local.directory} config --get remote.origin.url
      observed = observed.set("origin", if origin.status.ok { origin.stdout.trim() } else { null })
    }
  }

  let found = candidates(command)
  var executable_state = "not-installed"
  var executable: intent.Object = {state: executable_state}
  if ! found.is_empty() {
    let home = e"HOME" ?? ""
    let bin = intent.field(entry, "launcher_dir").require(Str) ?? ".local/bin"
    let managed = fp"{home}/{bin}"
    let first = found[0]
    let resolved = first.resolve()?
    let shadowed = first.parent() != managed and ! [candidate for candidate in found if candidate.parent() == managed].is_empty()
    executable_state = if shadowed { "shadowed" } else { "unverified" }
    var detail = null
    var evidence = null
    var revision = null
    if ! shadowed {
      if first.parent() != managed {
        detail = f"{first} is outside the managed {managed}"
      } else if let Ok(record) = intent.field(entry, "record").require(Str) {
        let result = install_record(fp"{home}/{record}", command, resolved)?
        detail = result.detail
        revision = result.revision
        if result.verified {
          evidence = "install-record"
          executable_state = if intent.field(entry, "installed_from") == null { "verified" } else { "upstream-install" }
        }
      } else {
        let manifest = intent.field(policy, "install_manifest").require(Str)?
        let filename = fp"{home}/{manifest}"
        detail = if filename.exists() ?? false {
          "installation manifest fingerprint was not verified"
        } else {
          f"no install manifest at {filename}"
        }
      }
    }

    executable = {
      state: executable_state,
      path: f"{first}",
      resolved: f"{resolved}",
      candidates: [f"{candidate}" for candidate in found],
      detail,
      evidence,
      work_tree: null,
      revision,
      revision_source: if revision == null { null } else { "install-record" },
      installed_from: intent.field(entry, "installed_from"),
    }
  }

  let status = if checkout_state == "missing" {
    "missing-checkout"
  } else if checkout_state != "present" {
    checkout_state
  } else if executable_state == "verified" {
    "owned"
  } else {
    executable_state
  }
  Ok({
    command,
    status,
    repository,
    url,
    help,
    executable,
    checkout: observed,
    upstream: intent.field(producer, "upstream"),
    sources: strings(producer, "sources")?,
    backlog: f"{url}/blob/HEAD/TODO.md",
    agents: f"{url}/blob/HEAD/AGENTS.md",
    procedure: intent.field(policy, "procedure"),
  })
}

## A repository's static support coverage.
export type Coverage = {repository: Str, state: Str, detail: Str, commands: List[Str]}

pure coverage_row(repository: Str, state: Str, detail: Str, commands: List[Str]) -> Coverage {
  {repository, state, detail, commands}
}

pure coverage_key(row: Coverage) -> Str { row.repository.lower() }

## Report an unavailable installer inventory instead of treating the catalog as complete.
export proc missing_installer(
  data: intent.Object,
  policy: intent.Object,
) [fs, process, env, error] -> Result[Str?, Error] {
  let inventory = views.inventory(data)?
  for producer in intent.object_at(policy, "producers")? {
    let record = producer.value.require(intent.Object)?
    if let Ok(installer) = intent.field(record, "installer").require(Str) {
      guard producer.key in inventory else {
        return Ok(f"{producer.key} is not catalogued")
      }

      let local = checkout.read(data, producer.key, null, 0)?
      let source = fp"{local.directory}/{installer}"
      if ! (source.exists() ?? false) {
        return Ok(f"cannot read {producer.key} installer: [Errno 2] No such file or directory: '{source}'")
      }
    }
  }

  Ok(null)
}

## Check catalog and command declarations for static support coverage.
export pure coverage(data: intent.Object, policy: intent.Object) -> Result[List[Coverage], Error] {
  let catalog = views.inventory(data)?
  let inventory = {
    [row.key.lower()]: row.value
    for row in catalog
    if ! (intent.field(row.value, "management") is "pending")
      and (! (intent.field(row.value, "recorded_archived") is true) or intent.field(row.value, "management") is "ignored")
  }
  let producers = intent.object_at(policy, "producers")?
  let exempt = intent.object_at(policy, "not_applicable")?
  let owners = [owner.lower() for owner in strings(policy, "owners")?]
  let declared = [name.lower() for name in producers.keys() + exempt.keys()]
  let commands = {row.key: intent.object_at(row.value.require()?, "commands")? for row in producers}
  let all = [
    name
    for row in commands
    for name in row.value.keys()
  ]
  let empty: intent.Object = {}
  var result: List[Coverage] = []
  for row in commands {
    let name = row.key
    let keys = row.value.keys() |> sort |> collect()
    let duplicate = [item for item in keys if [candidate for candidate in all if item == candidate].len() > 1]
    let repo = inventory.get(name.lower()) ?? empty
    let override = intent.object_at(repo, "overrides")?
    let ignored = strings(override, "ignore")?
    let gaps = [
      f"{item.key}: {intent.field(item.value.require()?, "gap").require(Str)?}"
      for item in row.value
      if "gap" in item.value.require(intent.Object)?
    ]
    let helped = [item.key for item in row.value if "help" in item.value.require(intent.Object)?]
    let exemptions = [item.key for item in row.value if "exempt" in item.value.require(intent.Object)?]
    let entry = if repo.is_empty() {
      coverage_row(name, "error", "producer is not in fleet/catalog.toml", keys)
    } else if ! duplicate.is_empty() {
      coverage_row(name, "error", "ambiguous commands: " + duplicate.join(", "), keys)
    } else if "owned-tool-support" in ignored {
      coverage_row(name, "error", "catalog override ignores owned-tool-support", keys)
    } else if ! gaps.is_empty() {
      coverage_row(name, "gap", gaps.join("; "), keys)
    } else {
      let supported = if helped.is_empty() { "no commands" } else { helped.join(", ") }
      let suffix = if exemptions.is_empty() { "" } else { "; exempt: " + exemptions.join(", ") }
      coverage_row(
        name,
        "implemented",
        f"help declared for {supported}{suffix} (static; built help is proven by the tool's tests)",
        keys,
      )
    }
    result = [@result, entry]
  }

  for row in exempt {
    let known = row.key.lower() in inventory
    let reason = row.value.require(Str)?
    let entry = if known {
      coverage_row(row.key, "not-applicable", reason, [])
    } else {
      coverage_row(row.key, "error", "not-applicable entry is not in fleet/catalog.toml", [])
    }
    result = [@result, entry]
  }

  for row in inventory {
    continue when row.key in declared or ! (row.key.split("/")[0] in owners)
    let name = intent.field(row.value, "id").require(Str)?
    let tags = strings(row.value, "tags")?
    let primary = ["app", "build", "cloudflare", "config", "extension", "system", "tool"]
    let required = ! [tag for tag in tags if tag in primary].is_empty()
    let entry = if intent.field(row.value, "management") is "ignored" {
      coverage_row(name, "not-applicable", "ignored in the catalog and not installed by usr", [])
    } else if ! required {
      coverage_row(name, "not-applicable", "library without an executable", [])
    } else {
      coverage_row(name, "missing", "declare its commands or a not_applicable reason", [])
    }
    result = [@result, entry]
  }

  Ok(result |> sort-by(coverage_key) |> collect())
}
