##! Python and JavaScript package metadata and lockfile checks.

use finding
use fleet.intent
use language_sources

const locks: Map[Str, Str] = {
  "bun.lock": "bun",
  "bun.lockb": "bun",
  "npm-shrinkwrap.json": "npm",
  "package-lock.json": "npm",
  "pnpm-lock.yaml": "pnpm",
  "yarn.lock": "yarn",
}

pure jsonc(source: Str) -> Result[Str] {
  let chars = [c for c in source]
  var i = 0
  var quoted = false
  var comma = false
  var result = ""
  while i < chars.len() {
    let c = chars[i]
    i += 1
    if quoted {
      result += c
      if c == "\"" { quoted = false }
      if c == "\\" and i < chars.len() {
        result += chars[i]
        i += 1
      }

      continue
    }

    if c == "/" and i < chars.len() {
      if chars[i] == "/" {
        while i < chars.len() and chars[i] not in ["\r", "\n"] { i += 1 }
        continue
      }

      if chars[i] == "*" {
        let start = i - 1
        i += 1
        while i + 1 < chars.len() and ! (chars[i] == "*" and chars[i + 1] == "/") { i += 1 }
        fail f"unterminated block comment at offset {start}" when i + 1 >= chars.len()
        i += 2
        result += " "
        continue
      }
    }

    if comma and c not in [" ", "\t", "\n", "\r"] {
      if c not in ["}", "]"] { result += "," }
      comma = false
    }

    if c == "," {
      comma = true
      continue
    }

    quoted = c == "\""
    result += c
  }

  if comma { result += "," }
  Ok(result)
}

proc json_object(file: Path, comments: Bool) -> Result[intent.Object] {
  let text = file.read_text()?
  let source = if comments { jsonc(text)? } else { text }
  let value = json.decode(source)?
  guard let data = value.require(intent.Object) else { fail "top-level value must be an object" }
  Ok(data)
}

## Check JavaScript manifests, TypeScript config files and package-manager selection.
export proc javascript(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  let rule = "javascript-project"
  let packages = language_sources.packages(root)?
  var rows: List[finding.Finding] = []
  if packages.is_empty() {
    if "javascript" in tags or "typescript" in tags {
      rows += [finding.finding(repository, rule, null, "JavaScript or TypeScript tag has no package.json")]
    }

    return Ok(rows)
  }

  var manager = null
  for file in packages {
    guard let data = json_object(file, false) else { |problem|
      rows += [
        finding.finding(
          repository,
          rule,
          f"{file.relative_to(root)}",
          f"package manifest is invalid JSON: {problem.message}",
        ),
      ]
      continue
    }
    if file == root / "package.json" {
      if let Ok(value) = intent.field(data, "packageManager").require(Str) { manager = value }
    }

    let config = file.parent() / "tsconfig.json"
    let name = f"{config.relative_to(root)}"
    if config.is_symlink() ?? false {
      rows += [finding.finding(repository, rule, name, "TypeScript configuration is a symlink")]
    } else if config.is_file() ?? false {
      if let Err(problem) = json_object(config, true) {
        rows += [
          finding.finding(repository, rule, name, f"TypeScript configuration is invalid JSON: {problem.message}"),
        ]
      }
    }
  }

  var managers: Set[Str] = set.empty()
  let names: List[Str] = collect {
    for entry in locks {
      let file = root / entry.key
      if (file.is_symlink() ?? false) or (file.is_file() ?? false) {
        yield entry.key
        managers = managers.add(entry.value)
      }
    }
  }
  if names.len() > 1 {
    let sorted = names |> sort |> collect()
    rows += [
      finding.finding(repository, rule, null, "multiple package-manager lockfiles are present: " + sorted.join(", ")),
    ]
  }

  if manager != null {
    if managers.len() == 1 and manager.split("@")[0] not in managers {
      rows += [
        finding.finding(
          repository,
          rule,
          "package.json",
          f"packageManager {manager} conflicts with lockfile manager {managers.to_list()[0]}",
        ),
      ]
    } else if managers.is_empty() {
      rows += [
        finding.finding(
          repository,
          rule,
          "package.json",
          f"packageManager {manager} is declared without a matching lockfile",
        ),
      ]
    }
  }

  Ok(rows)
}

## Check pyproject metadata against the uv lock without executing Python.
export proc python(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  let rule = "python-project"
  var version = null
  for name in ["pyproject.toml", "uv.lock"] {
    let file = root / name
    if file.is_symlink() ?? false {
      return Ok([finding.finding(repository, rule, name, f"{name} is a symlink and is not followed")])
    }

    if ! (file.is_file() ?? false) {
      if name == "pyproject.toml" and "python" in tags and ! language_sources.python_project(root) {
        return Ok([finding.finding(repository, rule, null, "python language tag has no pyproject.toml")])
      }

      return Ok([])
    }

    guard let data = codec.read("toml", file) else { |problem|
      return Ok([finding.finding(repository, rule, name, f"{name} is invalid TOML: {problem.message}")])
    }
    let document = data.require(intent.Object)?
    if name == "pyproject.toml" {
      if let Ok(project) = intent.field(document, "project").require(intent.Object) {
        if let Ok(value) = intent.field(project, "requires-python").require(Str) { version = value }
      }
    } else if let Ok(value) = intent.field(document, "requires-python").require(Str) {
      if version != null and value != version {
        return Ok(
          [finding.finding(repository, rule, name, "uv.lock requires-python differs from project.requires-python; run uv lock")],
        )
      }
    }
  }

  Ok([])
}
