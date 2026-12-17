##! Validate build repositories' Makefile targets and pinned inputs.

use finding
use fleet.intent

const required_targets = ["build", "verify", "lint", "clean"]
const sha256 = rx"^[0-9a-f]{64}$"

## Check that a public build repository defines its required Makefile targets.
export proc make_targets(root: Path, repository: Str, private: Bool) -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let id = "build-make-targets"
  var file = null
  for name in ["GNUmakefile", "makefile", "Makefile"] {
    let candidate = root / name
    if (candidate.is_symlink() ?? false) or (candidate.exists() ?? false) {
      file = candidate
      break
    }
  }

  if file == null {
    return Ok(
      [finding.finding(repository, id, "Makefile", "add a root Makefile that defines build, verify, lint, clean")],
    )
  }

  let relative = file.name()
  if file.is_symlink() ?? false {
    return Ok(
      [finding.finding(repository, id, relative, "root makefile is a symlink and was not inspected", "operational")],
    )
  }

  guard let source = file.read_text() else { |problem|
    return Ok(
      [finding.finding(repository, id, relative, f"cannot read root Makefile: {problem.message}", "operational")],
    )
  }
  var defined: Set[Str] = set.from([])
  let lines = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(source, with: "\n").split("\n")
  for line in lines {
    continue when line == "" or line.starts_with(" ") or line.starts_with("\t") or line.starts_with("#")
    continue unless rx"^[A-Za-z0-9_./%-][^:]*:[^=]*$".matches(line)
    let colon = line.find(":") ?? 0
    let left = line[..colon]
    let right = line[colon + 1..]
    continue when right.starts_with("/=") or right.trim().starts_with("=")
    let words = rx"(?u)\s+".replace(left, with: " ").trim().split(" ")
    let names = [name for name in words if name != "" and ! ("%" in name) and ! ("$" in name)]
    if ! names.is_empty() { defined = defined.add(names[0]) }
  }

  Ok(
    [
      finding.finding(
        repository,
        id,
        relative,
        f"root Makefile does not define a {name} target required of build repositories",
      )
      for name in required_targets
      if ! (name in defined)
    ],
  )
}

pure numeric_token(value: Str) -> Result[Str, Error] {
  return Ok("0.0") when value in ["NaN", "Infinity", "-Infinity"]
  return Ok(value) unless rx"^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$".matches(value)
  return Ok("0.0") when "." in value or "e" in value or "E" in value
  let digits = if value.starts_with("-") { value.count_chars() - 1 } else { value.count_chars() }
  fail f"integer exceeds Python JSON's 4300-digit conversion limit ({digits} digits)" when digits > 4300
  if value.parse_int() is Err(_) { return Ok(if value.starts_with("-") { "-2" } else { "2" }) }
  Ok(value)
}

pure json_for_validation(source: Str) -> Result[Str, Error] {
  let chars = [character for character in source]
  var index = 0
  var quoted = false
  var escaped = false
  let output: List[Str] = collect {
    while index < chars.len() {
      let c = chars[index]
      if quoted {
        yield c
        if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
        index += 1
      } else if c == "\"" {
        quoted = true
        yield c
        index += 1
      } else if c in "-0123456789NI" {
        let start = index
        while index < chars.len() {
          let next = chars[index]
          break when next in [" ", "\t", "\r", "\n", ",", ":", "[", "]", "{", "}"]
          index += 1
        }

        yield numeric_token(chars[start..index].join(""))?
      } else {
        yield c
        index += 1
      }
    }
  }
  Ok(output.join(""))
}

type Document = {value: intent.Object?, findings: List[finding.Finding]}

proc load(root: Path, repository: Str, name: Str, required: Bool) -> Result[Document, Error] {
  let id = "build-locks"
  let file = root / name
  if file.is_symlink() ?? false {
    return Ok({
      value: null,
      findings: [finding.finding(repository, id, name, f"{name} is a symlink and was not inspected", "operational")],
    })
  }

  if ! (file.exists() ?? false) {
    let rows = if required { [finding.finding(repository, id, name, f"build repositories require {name}")] } else { [] }
    return Ok({value: null, findings: rows})
  }

  let read = file.read_text()
  guard let source = read else { |problem|
    return Ok({
      value: null,
      findings: [finding.finding(repository, id, name, f"{name} is not a valid JSON object: {problem.message}")],
    })
  }
  let direct = codec.decode("json", source)
  let decoded = if let Ok(value) = direct {
    value
  } else {
    let normalized = json_for_validation(source)?
    guard let value = codec.decode("json", normalized) else { |problem|
      return Ok({
        value: null,
        findings: [finding.finding(repository, id, name, f"{name} is not a valid JSON object: {problem.message}")],
      })
    }
    value
  }
  guard let document = decoded.require(intent.Object) else {
    return Ok(
      {
        value: null,
        findings: [
          finding.finding(repository, id, name, f"{name} is not a valid JSON object: top-level value must be an object"),
        ],
      },
    )
  }
  let version = intent.field(document, "schema_version").require(Int) ?? 0
  let rows = if version != 1 {
    [finding.finding(repository, id, name, f"{name} schema_version must be the integer 1")]
  } else {
    []
  }
  Ok({value: document, findings: rows})
}

## Validate public build repositories' required and optional lock documents.
export proc locks(root: Path, repository: Str, private: Bool) -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let id = "build-locks"
  let file = "sources.lock.json"
  let sources = load(root, repository, file, true)?
  var rows = sources.findings
  if let document = sources.value {
    let entries = intent.field(document, "inputs").require(List[Any])
    if entries is Err(_) or (entries ?? []).is_empty() {
      rows += [finding.finding(repository, id, file, f"{file} inputs must be a non-empty list")]
    } else {
      var seen: Set[Str] = set.from([])
      for index, raw in entries ?? [] {
        guard let entry = raw.require(intent.Object) else {
          rows += [finding.finding(repository, id, file, f"{file}: inputs[{index}] must be an object")]
          continue
        }
        let name = intent.field(entry, "name").require(Str) ?? ""
        var label = f"inputs[{index}]"
        var issues = []
        if name == "" {
          issues += [f"{label} needs a non-empty string name"]
        } else {
          label = f"input {name}"
          if name in seen { issues += [f"{label} duplicates an earlier input name"] }
          seen = seen.add(name)
        }

        if ! (intent.field(entry, "version") is Str) { issues += [f"{label} needs a string version"] }
        let digest = intent.field(entry, "sha256").require(Str) ?? ""
        if ! sha256.matches(digest) { issues += [f"{label} needs a sha256 of 64 lowercase hex digits"] }
        let url = intent.field(entry, "url")
        let urls = intent.field(entry, "urls")
        if (url == null and urls == null) or (url != null and urls != null) {
          issues += [f"{label} needs exactly one of url and urls"]
        } else if url != null and ! (url is Str) {
          issues += [f"{label} url must be a string"]
        } else if urls != null {
          let values = urls.require(List[Any])
          if values is Err(_) or (values ?? []).is_empty() or ! [value for value in values ?? [] if ! (value is Str)].is_empty() {
            issues += [f"{label} urls must be a non-empty list of strings"]
          }
        }

        if "size" in entry {
          let size = intent.field(entry, "size").require(Int) ?? 0
          if size <= 0 { issues += [f"{label} size must be a positive integer"] }
        }

        rows += [finding.finding(repository, id, file, f"{file}: {problem}") for problem in issues]
      }
    }
  }

  let budgets = load(root, repository, "release-budgets.json", false)?
  rows += budgets.findings
  if let value = budgets.value {
    if ! (intent.field(value, "targets") is intent.Object) {
      rows += [finding.finding(repository, id, "release-budgets.json", "release-budgets.json needs a targets object")]
    }
  }

  let bootstrap = load(root, repository, "bootstrap.lock.json", false)?
  rows += bootstrap.findings
  Ok(rows)
}
