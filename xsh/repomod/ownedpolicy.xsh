##! Validated owned-tools policy with the diagnostics of the retired Python loader.

use fleet.intent

const command_name = rx"^[A-Za-z0-9][A-Za-z0-9_.+-]*$"
const command_keys = ["exempt", "gap", "help", "installed_from", "launcher_dir", "record"]
const producer_keys = ["bin", "commands", "installer", "sources", "upstream"]
const policy_keys = ["install_manifest", "maintainer", "not_applicable", "owners", "procedure", "producers", "version"]

## Source and regression coverage for a producer's help text.
export type Help = {source: Str, test: Str}

## One command declared by a producer.
export type Declared = {
  name: Str,
  status: Str,
  support: Str,
  help: Help?,
  record: Str?,
  launcher_dir: Str,
  installed_from: Str?,
}

## An owned repository and the commands it produces.
export type Producer = {
  repo: Str,
  commands: List[Declared],
  bin: List[Str],
  upstream: Str?,
  sources: List[Str],
  installer: Str?,
}

## A repository that has no owned command, with the reason.
export type Exemption = {repo: Str, reason: Str}

## The owned-tools policy after validation.
export type Policy = {
  procedure: Str,
  maintainer: Str,
  owners: List[Str],
  install_manifest: Str,
  producers: List[Producer],
  not_applicable: List[Exemption],
}

## Python's repr for a string.
export pure repr(text: Str) -> Str {
  let quote = if text.find("'") != null and text.find("\"") == null { "\"" } else { "'" }
  var result = quote
  for character in text {
    result += if character == quote {
      "\\" + quote
    } else if character == "\\" {
      "\\\\"
    } else if character == "\n" {
      "\\n"
    } else if character == "\r" {
      "\\r"
    } else if character == "\t" {
      "\\t"
    } else {
      character
    }
  }

  result + quote
}

pure text_of(value: Any) -> Str? {
  if let Ok(text) = value.require(Str) { text } else { null }
}

pure table_of(value: Any) -> intent.Object? {
  if let Ok(table) = value.require(intent.Object) { table } else { null }
}

pure check_text(value: Any, label: Str) -> Result[Str] {
  let text = text_of(value)
  if text == null or text.trim() == "" or text.find("\n") != null {
    fail f"owned-tools.toml {label} must be a nonempty single-line string"
  }

  Ok(text)
}

pure parse_repo(value: Any, label: Str) -> Result[Str] {
  let text = try { check_text(value, label)? }
  guard let valid = text else { |problem|
    fail f"owned-tools.toml {label}: {problem.message}"
  }

  fail f"owned-tools.toml {label}: expected OWNER/REPO, got {repr(valid)}" unless valid.split("/").len() == 2
  Ok(valid)
}

pure normalized(text: Str) -> Str {
  let parts = [part for part in text.split("/") if part != "" and part != "."]
  if text.starts_with("/") {
    "/" + parts.join("/")
  } else if parts.is_empty() {
    "."
  } else {
    parts.join("/")
  }
}

pure check_relative(value: Any, label: Str) -> Result[Str] {
  let text = check_text(value, label)?
  fail f"owned-tools.toml {label} must be a normalized repository-relative path" when text.starts_with("/") or ".." in text.split(
    "/",
  )
    or text != normalized(text)
  Ok(text)
}

pure sorted_keys(table: intent.Object) -> List[Str] {
  table.keys() |> sort |> collect()
}

pure check_command(repo: Str, name: Str, raw: Any) -> Result[Declared] {
  let label = f"producers.{repo}.commands.{name}"
  fail f"owned-tools.toml {label} is not a valid command name" unless command_name.matches(name)
  let table = table_of(raw)
  if table == null or ! [key for key in (table ?? {}).keys() if ! (key in command_keys)].is_empty() {
    fail f"owned-tools.toml {label} accepts only {command_keys.join(", ")}"
  }

  let entry: intent.Object = table ?? {}
  let chosen = [key for key in ["help", "gap", "exempt"] if key in entry]
  fail f"owned-tools.toml {label} must declare exactly one of help, gap, or exempt" unless chosen.len() == 1
  let record = if "record" in entry { check_relative(intent.field(entry, "record"), f"{label}.record")? } else { null }
  let launcher_dir = check_relative(
    if "launcher_dir" in entry {
      intent.field(entry, "launcher_dir")
    } else {
      ".local/bin"
    },
    f"{label}.launcher_dir",
  )?
  let installed_from = if "installed_from" in entry {
    parse_repo(intent.field(entry, "installed_from"), f"{label}.installed_from")?
  } else {
    null
  }
  let status = chosen[0]
  var support = ""
  var integration: Help? = null
  if status == "help" {
    let value = table_of(intent.field(entry, "help"))
    if value == null or sorted_keys(value ?? {}) != ["source", "test"] {
      fail f"owned-tools.toml {label}.help must contain exactly source and test"
    }

    let help: intent.Object = value ?? {}
    let source = check_relative(intent.field(help, "source"), f"{label}.help.source")?
    let test_path = check_relative(intent.field(help, "test"), f"{label}.help.test")?
    integration = Help(source:, test: test_path)
  } else {
    support = check_text(intent.field(entry, status), f"{label}.{status}")?
  }

  Ok({name, status, support, help: integration, record, launcher_dir, installed_from})
}

pure check_producer(owners: List[Str], key: Str, raw: Any) -> Result[Producer] {
  let repo = parse_repo(key, f"producer {repr(key)}")?
  fail f"owned-tools.toml producer {repo} is outside the owned namespaces" unless repo.split("/")[0].lower() in owners
  let table = table_of(raw)
  if table == null or ! [item for item in (table ?? {}).keys() if ! (item in producer_keys)].is_empty() or ! ("commands" in (table ?? {})) {
    fail f"owned-tools.toml producers.{repo} needs commands and accepts only {producer_keys.join(", ")}"
  }

  let entry: intent.Object = table ?? {}
  let declared = table_of(intent.field(entry, "commands"))
  if declared == null or (declared ?? {}).is_empty() {
    fail f"owned-tools.toml producers.{repo}.commands must be a nonempty table"
  }

  let commands_table: intent.Object = declared ?? {}
  let empty = []
  let sources_raw = if "sources" in entry { intent.field(entry, "sources").require(List[Any]) } else { Ok(empty) }
  guard let sources_list = sources_raw else { fail f"owned-tools.toml producers.{repo}.sources must be a list" }
  let bin_raw = if "bin" in entry { intent.field(entry, "bin").require(List[Any]) } else { Ok(empty) }
  guard let bin_list = bin_raw else { fail f"owned-tools.toml producers.{repo}.bin must be a list" }
  var commands: List[Declared] = []
  for name in sorted_keys(commands_table) {
    commands = [@commands, check_command(repo, name, intent.field(commands_table, name))?]
  }

  let upstream = if "upstream" in entry {
    parse_repo(intent.field(entry, "upstream"), f"producers.{repo}.upstream")?
  } else {
    null
  }
  var sources = []
  for source in sources_list {
    sources = [@sources, parse_repo(source, f"producers.{repo}.sources")?]
  }

  let installer = if "installer" in entry {
    check_relative(intent.field(entry, "installer"), f"producers.{repo}.installer")?
  } else {
    null
  }
  let bin: List[Str] = collect {
    for item in bin_list { yield check_relative(item, f"producers.{repo}.bin")? }
  }

  Ok({repo, commands, bin, upstream, sources, installer})
}

## Validate decoded policy data and read it into typed form.
export pure check(source: Str) -> Result[Policy, Error] {
  let decoded = codec.decode("toml", source)?
  let parsed = decoded.require(intent.Object)?
  fail f"owned-tools.toml must contain exactly {policy_keys.join(", ")}" unless sorted_keys(parsed) == policy_keys
  fail "owned-tools.toml version must be 1" unless intent.field(parsed, "version") is 1
  guard let owners_raw = intent.field(parsed, "owners").require(List[Str]) else {
    fail "owned-tools.toml owners must be a nonempty list of strings"
  }
  fail "owned-tools.toml owners must be a nonempty list of strings" when owners_raw.is_empty()
  let owners = [item.lower() for item in owners_raw]
  let producers_table = table_of(intent.field(parsed, "producers"))
  fail "owned-tools.toml [producers] must be a table" when producers_table == null
  let all: intent.Object = producers_table ?? {}
  var producers: List[Producer] = []
  for key in sorted_keys(all) {
    producers = [@producers, check_producer(owners, key, intent.field(all, key))?]
  }

  let exempt_table = table_of(intent.field(parsed, "not_applicable"))
  fail "owned-tools.toml [not_applicable] must be a table" when exempt_table == null
  let exempt: intent.Object = exempt_table ?? {}
  var exemptions: List[Exemption] = []
  for key in toml.declared_keys(source, path: ["not_applicable"])? {
    let repo = parse_repo(key, f"not_applicable {repr(key)}")?
    exemptions = [@exemptions, {repo, reason: check_text(intent.field(exempt, key), f"not_applicable.{key}")?}]
  }

  let overlap = [item.repo for item in producers if item.repo in [row.repo for row in exemptions]] |> sort |> collect()
  fail f"owned-tools.toml lists producers as not applicable: {overlap.join(", ")}" unless overlap.is_empty()
  let maintainer = check_text(intent.field(parsed, "maintainer"), "maintainer")?
  let procedure = check_text(intent.field(parsed, "procedure"), "procedure")?
  let install_manifest = check_relative(intent.field(parsed, "install_manifest"), "install_manifest")?
  let ordered = exemptions |> sort-by(exemption_key) |> collect()
  Ok({procedure, maintainer, owners, install_manifest, producers, not_applicable: ordered})
}

pure exemption_key(row: Exemption) -> Str { row.repo + "\0" + row.reason }

## Read the policy file as the Python loader did.
export proc load(file: Path) [fs, error] -> Result[Policy, Error] {
  if file.is_symlink() ?? false {
    fail f"owned-tools policy is a symlink: {file}"
  }

  guard let source = file.read_text() else { |problem|
    fail f"cannot read owned-tools policy at {file}: {problem.message}"
  }
  guard let policy = check(source) else { |problem|
    if problem.message.starts_with("owned-tools.toml ") {
      fail problem.message
    }

    fail f"cannot read owned-tools policy at {file}: {problem.message}"
  }

  Ok(policy)
}
