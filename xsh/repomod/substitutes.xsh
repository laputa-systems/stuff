##! Validated owned-substitution policy and ordered matching.
use casefold
use fleet.intent
use ownedpolicy

## Rules for one owned producer.
export type ProducerSub = {
  packages: Map[Str, List[Str]],
  actions: Set[Str],
  urls: List[Str],
  manifests: Map[Str, List[Str]],
  label: Str,
}

## One repository's exemption from a producer's substitution rule.
export type Exemption = {producer: Str, reason: Str, reassess: Str}

## Parsed policy; order preserves producer declaration priority.
export type Policy = {producers: Map[Str, ProducerSub], order: List[Str], exempt: Map[Str, List[Exemption]]}

## A matching producer and its declared package name.
export type Match = {producer: Str, matched: Str}

## Normalize supported package-manager aliases.
export pure normalize_manager(manager: Str) -> Str {
  if manager == "apt-get" { "apt" } else if manager == "yum" { "dnf" } else { manager }
}

pure whitespace(character: Str) -> Bool { rx"(?u)^[\s\x1c-\x1f]$".matches(character) }

pure strip(value: Str) -> Str {
  var start = 0
  var end = value.count_chars()
  while start < end and whitespace(value[start..start + 1]) { start += 1 }
  while end > start and whitespace(value[end - 1..end]) { end -= 1 }
  value[start..end]
}

pure list(value: Any, label: Str) -> Result[List[Str], Error] {
  guard let raw = value.require(List[Str]) else { fail f"{label} must be a list of non-empty strings" }
  let result: List[Str] = collect {
    for item in raw {
      fail f"{label} must be a list of non-empty strings" when strip(item) == ""
      yield strip(item)
    }
  }
  Ok(result)
}

pure unknown(table: intent.Object, allowed: List[Str]) -> List[Str] {
  [key for key in table.keys() if key not in allowed] |> sort |> collect()
}

pure producer(name: Str, raw: Any, source: Str) -> Result[ProducerSub, Error] {
  let prefix = f"producers.{name}"
  guard let table = raw.require(intent.Object) else { fail f"{prefix} must be a table" }
  let extra = unknown(table, ["label", "packages", "actions", "urls", "manifests"])
  fail f"{prefix} has unknown keys: {extra.join(", ")}" unless extra.is_empty()
  guard let display = intent.field(table, "label").require(Str) else {
    fail f"{prefix}.label must be a non-empty string"
  }
  let label = strip(display)
  fail f"{prefix}.label must be a non-empty string" when label == ""
  fail f"{prefix}.label must be a single-line table label" when "\r" in label or "\n" in label or "|" in label
  let empty: intent.Object = {}
  guard let raw_packages = (table.get("packages") ?? empty).require(intent.Object) else {
    fail f"{prefix}.packages must be a table of manager package lists"
  }
  var packages: Map[Str, List[Str]] = {}
  let managers = if raw_packages.is_empty() {
    []
  } else {
    toml.declared_keys(source, path: ["producers", name, "packages"])?
  }
  for manager in managers {
    fail f"{prefix}.packages names an unknown manager {ownedpolicy.repr(manager)}" when manager not in [
      "apk",
      "apt",
      "apt-get",
      "brew",
      "dnf",
      "yum",
      "pacman",
    ]
    let normalized = normalize_manager(manager)
    fail f"{prefix}.packages lists manager {normalized} more than once" when normalized in packages
    packages = packages.set(normalized, list(intent.field(raw_packages, manager), f"{prefix}.packages.{manager}")?)
  }

  let default_list: List[Str] = []
  let actions = set.from(list(table.get("actions") ?? default_list, f"{prefix}.actions")?)
  for action in actions {
    fail f"{prefix}.actions entry {ownedpolicy.repr(action)} is not OWNER/REPO" when action.split("/").len() != 2
  }

  let urls = list(table.get("urls") ?? default_list, f"{prefix}.urls")?
  for url in urls {
    let host = url.split("/")[0]
    fail f"{prefix}.urls entry {ownedpolicy.repr(url)} must name a host or host/path prefix" when "://" in url or host == "" or "." not in host
  }

  guard let raw_manifests = (table.get("manifests") ?? empty).require(intent.Object) else {
    fail f"{prefix}.manifests must be a table of ecosystem package lists"
  }
  var manifests: Map[Str, List[Str]] = {}
  let ecosystems = if raw_manifests.is_empty() {
    []
  } else {
    toml.declared_keys(source, path: ["producers", name, "manifests"])?
  }
  for ecosystem in ecosystems {
    fail f"{prefix}.manifests names an unknown ecosystem {ownedpolicy.repr(ecosystem)}" when ecosystem not in [
      "cargo",
      "npm",
      "pypi",
    ]
    let names = list(intent.field(raw_manifests, ecosystem), f"{prefix}.manifests.{ecosystem}")?
    for item in names {
      fail f"{prefix}.manifests.{ecosystem} entry {ownedpolicy.repr(item)} must not contain whitespace" when rx"(?u)[\s\x1c-\x1f]".matches(
        item,
      )
    }

    manifests = manifests.set(ecosystem, names)
  }

  fail f"{prefix} must declare packages, actions, urls, or manifests" when packages.is_empty() and actions.is_empty() and urls.is_empty() and manifests.is_empty()
  Ok({packages, actions, urls, manifests, label})
}

pure exemption(repo: Str, name: Str, raw: Any) -> Result[Exemption, Error] {
  let label = f"exempt.{repo}.producers.{name}"
  guard let table = raw.require(intent.Object) else { fail f"{label} must be a table" }
  let extra = unknown(table, ["reason", "reassess"])
  fail f"{label} has unknown keys: {extra.join(", ")}" unless extra.is_empty()
  guard let reason = intent.field(table, "reason").require(Str) else { fail f"{label} needs a non-empty reason" }
  fail f"{label} needs a non-empty reason" when strip(reason) == ""
  guard let reassess = intent.field(table, "reassess").require(Str) else {
    fail f"{label} needs a non-empty reassessment condition"
  }
  fail f"{label} needs a non-empty reassessment condition" when strip(reassess) == ""
  Ok({producer: name, reason: strip(reason), reassess: strip(reassess)})
}

pure parse_data(data: intent.Object, source: Str) -> Result[Policy, Error] {
  fail "unknown or missing owned-substitutes policy, or invalid version" when ! unknown(
    data,
    ["version", "producers", "exempt"],
  ).is_empty() or ! (intent.field(data, "version") is 1)
  let empty: intent.Object = {}
  guard let raw_producers = (data.get("producers") ?? empty).require(intent.Object) else {
    fail "[producers] must be a table"
  }
  let order = if raw_producers.is_empty() { [] } else { toml.declared_keys(source, path: ["producers"])? }
  var producers: Map[Str, ProducerSub] = {}
  for name in order { producers = producers.set(name, producer(name, intent.field(raw_producers, name), source)?) }
  guard let raw_exempt = (data.get("exempt") ?? empty).require(intent.Object) else { fail "[exempt] must be a table" }
  let repos = if raw_exempt.is_empty() { [] } else { toml.declared_keys(source, path: ["exempt"])? }
  var exempt: Map[Str, List[Exemption]] = {}
  for repo in repos {
    guard let row = intent.field(raw_exempt, repo).require(intent.Object) else {
      fail f"exempt.{repo} must be a table containing only [exempt.{repo}.producers]"
    }
    fail f"exempt.{repo} must be a table containing only [exempt.{repo}.producers]" unless unknown(row, ["producers"]).is_empty()
    guard let producer_map = (row.get("producers") ?? empty).require(intent.Object) else {
      fail f"exempt.{repo}.producers must be a table"
    }
    let names = if producer_map.is_empty() {
      []
    } else {
      toml.declared_keys(source, path: ["exempt", repo, "producers"])?
    }
    var entries: List[Exemption] = [exemption(repo, name, intent.field(producer_map, name))? for name in names]
    exempt = exempt.set(repo, entries)
  }

  Ok({producers, order, exempt})
}

## Decode a policy using the original TOML's declaration order.
export pure parse(source: Str) -> Result[Policy, Error] {
  let decoded = codec.decode("toml", source)?
  let data: intent.Object = decoded.require()?
  parse_data(data, source)
}

## Load and validate an owned-substitution policy, refusing a symlink.
export proc load(policy_file: Path) [fs, error] -> Result[Policy, Error] {
  fail "owned-substitutes policy is a symlink" when policy_file.is_symlink()
  guard let source = policy_file.read_text() else { |problem|
    fail f"cannot load owned-substitutes policy: {problem.message}"
  }
  guard let decoded = codec.decode("toml", source) else { |problem|
    fail f"cannot load owned-substitutes policy: {problem.message}"
  }
  let data: intent.Object = decoded.require()?
  parse_data(data, source)
}

## Normalize a manifest package identity with ecosystem-specific rules.
export pure manifest_key(ecosystem: Str, name: Str) -> Str {
  let text = strip(name)
  return text when ecosystem == "npm"
  return casefold.fold(text.replace("_", with: "-")) when ecosystem == "cargo"
  casefold.fold(rx"[-_.]+".replace(text, with: "-"))
}

## Match one producer's declared manifest package, returning its spelling.
export pure manifest_match(name: Str, ecosystem: Str, sub: ProducerSub) -> Str? {
  let wanted = manifest_key(ecosystem, name)
  for item in sub.manifests.get(ecosystem) ?? [] { return item when manifest_key(ecosystem, item) == wanted }
  null
}

## Find the first matching manifest producer in declaration order.
export pure manifest_producer(name: Str, ecosystem: Str, policy: Policy) -> Match? {
  for id in policy.order {
    if let Ok(sub) = policy.producers.get(id) {
      if let matched = manifest_match(name, ecosystem, sub) { return {producer: id, matched} }
    }
  }

  null
}

## Match a package against an already case-folded lookup name; invalid patterns do not match.
export pure package_match(entry: Str, wanted: Str) -> Str? {
  guard entry.starts_with("^") else { return if casefold.fold(entry) == wanted { entry } else { null } }
  if let Ok(expression) = regex.compile("(?ui)\\A(?:" + entry + ")\\z") {
    return wanted when expression.matches(wanted)
  }

  null
}

## Match installed package names case-sensitively, propagating malformed regexes.
export pure package_producer(name: Str, manager: Str, policy: Policy) -> Result[Str?, Error] {
  for id in policy.order {
    guard let sub = policy.producers.get(id) else { continue }
    for entry in sub.packages.get(manager) ?? [] {
      if entry.starts_with("^") {
        let expression = regex.compile("(?u)\\A(?:" + entry + ")\\z")?
        return Ok(id) when expression.matches(name)
      } else if entry == name {
        return Ok(id)
      }
    }
  }

  Ok(null)
}
