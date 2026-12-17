##! Dependency role policy parsing and banned-package matching.

use casefold
use fleet.intent
use ownedpolicy

## How a banned package matches a dependency name.
export enum BanMatch { Exact, Prefix }

## One banned option and its matching rule, in policy declaration order.
export type BanRule = {option: Str, mode: BanMatch}

## A curated dependency role.
export type Role = {
  name: Str,
  ecosystem: Str,
  preferred: Str?,
  options: Map[Str, Set[Str]],
  option_order: List[Str],
  complements: Set[Str],
  exceptions: Map[Str, Str],
  bans: List[BanRule],
}

## A matched ban and its suggested replacement.
export type Ban = {role: Role, option: Str, replacement: Str}

const ecosystems = [
  "cargo",
  "pypi",
  "npm",
  "golang",
  "swift",
  "github",
  "docker",
  "apk",
  "generic",
  "local",
  "toolchain",
  "system",
  "service",
  "artifact",
  "git",
  "command",
]
const keys = ["ecosystem", "preferred", "complements", "options", "exceptions", "ban"]

## Whether selected options satisfy the role's preferred and complementary choices.
export pure allows(role: Role, chosen: Set[Str]) -> Bool {
  guard let preferred = role.preferred else { return false }
  return false when preferred not in chosen
  [item for item in chosen if item != preferred and item not in role.complements].is_empty()
}

## Normalize a package name for role matching.
export pure normalize(ecosystem: Str, name: Str) -> Str {
  casefold.fold(if ecosystem == "cargo" { name.replace("_", with: "-") } else { name })
}

pure replacement(role: Role, ecosystem: Str, banned: Str) -> Str {
  let preferred = role.preferred ?? ""
  let fork = "laputa-" + banned
  let packages = role.options.get(preferred) ?? set.empty()
  for item in packages { return f"{fork} from {preferred}" when normalize(ecosystem, item) == fork }
  preferred
}

## Find the first role ban that applies to a package.
export pure find_ban(roles: List[Role], ecosystem: Str, name: Str) -> Ban? {
  let wanted = normalize(ecosystem, name)
  for role in roles {
    continue unless role.ecosystem == ecosystem
    for rule in role.bans {
      let packages = role.options.get(rule.option) ?? set.empty()
      for item in packages {
        let listed = normalize(ecosystem, item)
        if wanted == listed or (rule.mode == .Prefix and wanted.starts_with(listed + "-")) {
          return Ban(role:, option: rule.option, replacement: replacement(role, ecosystem, wanted))
        }
      }
    }
  }

  null
}

pure ordered_keys(table: intent.Object, document: Str?, path: List[Str]) -> Result[List[Str], Error] {
  guard document == null else {
    let declared = toml.declared_keys(document, path:)?
    fail "TOML declaration keys do not match decoded table" when set.from(declared) != set.from(table.keys())
    return Ok(declared)
  }
  Ok(table.keys() |> sort |> collect())
}

type Options = {options: Map[Str, Set[Str]], option_order: List[Str]}

pure parse_options(raw: Any, role: Str, source: Str, preferred: Str?, document: Str?) -> Result[Options, Error] {
  guard let options = raw.require(intent.Object) else {
    fail f"{source} [{role}.options] must name at least two options"
  }
  fail f"{source} [{role}.options] must name at least two options" when options.len() < 2
  let names = ordered_keys(options, document, [role, "options"])?
  var output: Map[Str, Set[Str]] = {}
  var seen: Map[Str, Str] = {}
  for option in names {
    guard let packages = intent.field(options, option).require(List[Str]) else {
      fail f"{source} [{role}.options] {option} must list package names"
    }
    fail f"{source} [{role}.options] {option} must list package names" when "" in packages
    fail f"{source} [{role}.options] {option} is empty; only the preferred option may stand for the standard library" when packages.is_empty() and option != preferred
    for package in packages {
      if let Ok(previous) = seen.get(package) {
        fail f"{source} [{role}] lists {package} under both {previous} and {option}"
      }

      seen = seen.set(package, option)
    }

    output = output.set(option, set.from(packages))
  }

  Ok(Options(output, names))
}

pure parse_bans(
  raw: Any,
  name: Str,
  source: Str,
  options: Map[Str, Set[Str]],
  preferred: Str?,
  document: Str?,
) -> Result[List[BanRule], Error] {
  guard let bans = raw.require(intent.Object) else { fail f"{source} [{name}.ban] must map options to exact or prefix" }
  fail f"{source} [{name}] bans need a preferred option to name as the replacement" when ! bans.is_empty() and preferred == null
  let names = if bans.is_empty() { [] } else { ordered_keys(bans, document, [name, "ban"])? }
  var result: List[BanRule] = []
  for option in names {
    fail f"{source} [{name}.ban] {option} must be another option of the role" when option not in options or option == preferred
    let value = intent.field(bans, option)
    let mode: BanMatch = if value is "exact" {
      .Exact
    } else if value is "prefix" {
      .Prefix
    } else {
      fail f"{source} [{name}.ban] {option} must be exact or prefix"
    }
    result = [@result, BanRule(option:, mode:)]
  }

  Ok(result)
}

pure parse(data: intent.Object, source: Str, text: Str?) -> Result[List[Role], Error] {
  let names = ordered_keys(data, text, [])?
  var roles: List[Role] = []
  for name in names {
    guard let table = intent.field(data, name).require(intent.Object) else { fail f"{source} [{name}] must be a table" }
    let unknown = [key for key in table.keys() if key not in keys] |> sort |> collect()
    fail f"{source} [{name}] has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
    let ecosystem = intent.field(table, "ecosystem").require(Str) ?? ""
    fail f"{source} [{name}] has an unknown ecosystem" when ecosystem not in ecosystems
    let raw_preferred = intent.field(table, "preferred")
    let preferred = if raw_preferred == null { null } else { raw_preferred.require(Str)? }
    let {options, option_order} = parse_options(intent.field(table, "options"), name, source, preferred, text)?
    if preferred != null and preferred not in options {
      fail f"{source} [{name}] prefers {ownedpolicy.repr(preferred)}, which is not an option"
    }

    let complements = (table.get("complements") ?? []).require(List[Str]) ?? { |_|
      fail f"{source} [{name}] complements must list option names"
    }
    fail f"{source} [{name}] complements need a preferred option" when ! complements.is_empty() and preferred == null
    fail f"{source} [{name}] complements must be other options of the role" when ! [item for item in complements if item == preferred or item not in options].is_empty()
    let raw_exceptions: Any = table.get("exceptions") ?? {}
    guard let exceptions = raw_exceptions.require(Map[Str, Str]) else {
      fail f"{source} [{name}] exceptions must map repositories to reasons"
    }
    fail f"{source} [{name}] exceptions must map repositories to reasons" when ! [item.key for item in exceptions if item.value.trim() == ""].is_empty()
    let bans = parse_bans(table.get("ban") ?? {}, name, source, options, preferred, text)?
    roles = [
      @roles,
      Role(
        name:,
        ecosystem:,
        preferred:,
        options:,
        option_order:,
        complements: set.from(complements),
        exceptions:,
        bans:,
      ),
    ]
  }

  Ok(roles)
}

## Parse roles using TOML declaration order for first-match priority.
export pure parse_roles_ordered(data: intent.Object, source: Str, text: Str) -> Result[List[Role], Error] {
  parse(data, source, text)
}

## Load and validate role policy from a TOML file.
export proc load_roles(path: Path) [fs, error] -> Result[List[Role], Error] {
  let result = path.read_text()
  guard let text = result else { |problem| fail f"cannot read {path.name()}: {problem.message}" }
  let decoded = codec.decode("toml", text)
  guard let raw = decoded else { |problem| fail f"cannot read {path.name()}: {problem.message}" }
  let data: intent.Object = raw.require()?
  parse_roles_ordered(data, path.name(), text)
}
