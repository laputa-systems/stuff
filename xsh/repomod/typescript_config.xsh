##! TypeScript JSONC configuration and local strict-mode inheritance.

use finding
use fleet.intent

## Remove JSONC comments and trailing commas while retaining string contents.
export pure jsonc(source: Str) -> Result[Str, Error] {
  let chars = [ch for ch in source]
  var index = 0
  var quoted = false
  var escaped = false
  var output = ""
  while index < chars.len() {
    let ch = chars[index]
    if quoted {
      output += ch
      if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { quoted = false }
      index += 1
      continue
    }

    if ch == "\"" {
      quoted = true
      output += ch
      index += 1
      continue
    }

    if ch == "/" and index + 1 < chars.len() and chars[index + 1] == "/" {
      while index < chars.len() and chars[index] not in ["\r", "\n"] {
        output += " "
        index += 1
      }

      continue
    }

    if ch == "/" and index + 1 < chars.len() and chars[index + 1] == "*" {
      let start = index
      output += "  "
      index += 2
      while index + 1 < chars.len() and ! (chars[index] == "*" and chars[index + 1] == "/") {
        output += if chars[index] in ["\r", "\n"] { chars[index] } else { " " }
        index += 1
      }

      fail f"unterminated block comment at offset {start}" when index + 1 >= chars.len()
      output += "  "
      index += 2
      continue
    }

    output += ch
    index += 1
  }

  let cleaned = [ch for ch in output]
  var result = ""
  quoted = false
  escaped = false
  for pos, ch in cleaned {
    if quoted {
      result += ch
      if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { quoted = false }
    } else if ch == "\"" {
      quoted = true
      result += ch
    } else if ch == "," {
      var next = pos + 1
      while next < cleaned.len() and rx"(?u)^\s$".matches(cleaned[next]) { next += 1 }
      result += if next < cleaned.len() and cleaned[next] in ["]", "}"] { " " } else { ch }
    } else {
      result += ch
    }
  }

  Ok(result)
}

## Read an object with optional JSONC syntax.
export proc read(file: Path, comments = false) [fs, error] -> Result[intent.Object, Error] {
  let text = file.read_text()?
  let content = if comments { jsonc(text)? } else { text }
  let data = codec.decode("json", content)?
  guard let object = data.require(intent.Object) else { fail "top-level value must be an object" }
  Ok(object)
}

## Reject symlink components and lexical escapes from the repository.
export proc safe(root: Path, file: Path) [fs, error] -> Bool {
  let original = f"{file.relative_to(root)}"
  return false when original.starts_with("/") or original == ".." or original.starts_with("../")
  var probe = root
  for part in original.split("/") {
    probe = probe / part
    return false when probe.kind()? == "symlink"
  }

  let base = root.normalize()
  let candidate = file.normalize()
  let relative = f"{candidate.relative_to(base)}"
  return false when relative.starts_with("/") or relative == ".." or relative.starts_with("../")
  var current = base
  for part in relative.split("/") {
    current = current / part
    return false when current.kind()? == "symlink"
  }

  if candidate.kind(follow_symlinks: true)? != null {
    guard let resolved = candidate.resolve() else { return false }
    guard let resolved_root = base.resolve() else { return false }
    return f"{resolved}" == f"{resolved_root}" or f"{resolved}".starts_with(f"{resolved_root}/")
  }

  true
}

proc strict(root: Path, initial: Path) -> Bool? {
  var file = initial
  var seen: Set[Str] = set.empty()
  while true {
    return null unless safe(root, file)
    file = file.normalize()
    return null when f"{file}" in seen
    seen = seen.add(f"{file}")
    guard let data = read(file, true) else { return null }
    let options = intent.field(data, "compilerOptions").require(intent.Object) ?? {}
    if let Ok(value) = intent.field(options, "strict").require(Bool) { return value }
    let parent = intent.field(data, "extends")
    return false when parent == null
    guard let name = parent.require(Str) else { return null }
    return null unless name.starts_with("./") or name.starts_with("../")
    var target = file.parent() / name
    if target.ext() != "json" {
      let ext = target.ext()
      let raw = f"{target}"
      target = fp"{if ext == "" { raw } else { raw[..raw.count_chars() - ext.count_chars() - 1] }}.json"
    }

    return null unless safe(root, target)
    if target.kind(follow_symlinks: true)? == null {
      let raw = f"{target}"
      let dir = fp"{raw[..raw.count_chars() - 5]}"
      if safe(root, dir) and dir.kind()? == "dir" { target = dir / "tsconfig.json" }
    }

    return null unless safe(root, target) and target.kind()? == "file"
    file = target
  }
}

## Diagnose a package tsconfig and its local inheritance chain.
export proc check(root: Path, directory: Path, repository: Str) [fs, error] -> Result[List[finding.Finding], Error] {
  let file = directory / "tsconfig.json"
  let relative = f"{file.relative_to(root)}"
  if file.kind()? == "symlink" {
    return Ok(
      [finding.finding(repository, "typescript-stack", relative, "TypeScript configuration is a symlink and is not followed")],
    )
  }

  if file.kind()? != "file" {
    return Ok(
      [finding.finding(repository, "typescript-stack", relative, "commit a tsconfig.json with strict type checking enabled")],
    )
  }

  guard let data = read(file, true) else { |problem|
    return Ok(
      [
        finding.finding(
          repository,
          "typescript-stack",
          relative,
          f"TypeScript configuration is invalid JSON: {problem.message}",
          "operational",
        ),
      ],
    )
  }
  guard let setting = strict(root, file) else {
    if let Ok(_) = intent.field(data, "extends").require(Str) {
      return Ok(
        [
          finding.finding(
            repository,
            "typescript-stack",
            relative,
            "cannot verify strict mode inherited from an external tsconfig",
            "operational",
          ),
        ],
      )
    }

    return Ok([finding.finding(repository, "typescript-stack", relative, "set compilerOptions.strict to true")])
  }
  return Ok([]) when setting
  Ok([finding.finding(repository, "typescript-stack", relative, "set compilerOptions.strict to true")])
}
