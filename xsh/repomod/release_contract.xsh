##! Classify existing native prerelease workflows and executable Cargo packages.

use checkout_tree
use finding
use language_sources
use workflows

type Object = Map[Str, Any]

pure field(data: Object, key: Str) -> Any { data.get(key) ?? null }

proc inside(root: Path, file: Path) -> Bool {
  guard let base = root.resolve() else { return false }
  guard let resolved = file.resolve() else { return false }
  f"{resolved}" == f"{base}" or f"{resolved}".starts_with(if f"{base}" == "/" { "/" } else { f"{base}/" })
}

pure normalized(text: Str) -> Str {
  text.replace("\r\n", with: "\n").replace("\r", with: "\n")
}

pure split_lines(text: Str) -> List[Str] {
  let chars = [character for character in text]
  var start = 0
  let rows = collect {
    for index, character in chars {
      if character in ["\n", "\u{b}", "\u{c}", "\u{1c}", "\u{1d}", "\u{1e}", "\u{85}", "\u{2028}", "\u{2029}"] {
        yield chars[start..index].join("")
        start = index + 1
      }
    }

    yield chars[start..].join("") when start < chars.len()
  }
  rows
}

proc safe_text(file: Path) -> Str? {
  return null when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
  if let Ok(text) = file.read_text() { normalized(text) } else { null }
}

proc executable_package(root: Path, manifest: Path, data: Object) -> Result[Bool] {
  guard let package = field(data, "package").require(Object) else { return Ok(false) }
  if let Ok(bins) = field(data, "bin").require(List[Any]) { return Ok(true) unless bins.is_empty() }
  return Ok(false) when field(package, "autobins") is false
  let directory = manifest.parent()
  let main = directory / "src/main.rs"
  return Ok(true) when (main.is_file() ?? false) and inside(root, main)
  let bin = directory / "src/bin"
  return Ok(false) when (bin.is_symlink() ?? false) or ! (bin.is_dir() ?? false)
  for file in checkout_tree.paths(root, bin)? {
    return Ok(true) when file.name().ends_with(".rs") and ! (file.is_symlink() ?? false) and (file.is_file() ?? false)
  }

  Ok(false)
}

## Test root and workspace Cargo packages for an executable target.
export proc cargo_has_executable(root: Path) [fs, error] -> Result[Bool, Error] {
  let manifest = root / "Cargo.toml"
  guard let text = safe_text(manifest) else { return Ok(false) }
  guard let parsed = toml.decode(text) else { return Ok(false) }
  guard let data = parsed.require(Object) else { return Ok(false) }
  return Ok(true) when executable_package(root, manifest, data)
  let workspace = field(data, "workspace").require(Object) ?? {}
  let members = field(workspace, "members").require(List[Any]) ?? []
  for member in members {
    guard let pattern = member.require(Str) else { continue }
    let glob_pattern = [if segment == "**" { "*" } else { segment } for segment in pattern.split("/")].join("/")
    let entries = if glob_pattern.starts_with("/") {
      checkout_tree.matching(p"/", p"/", f"{glob_pattern[1..]}/Cargo.toml")?
    } else {
      checkout_tree.matching(root, root, f"{glob_pattern}/Cargo.toml")?
    }
    for file in entries {
      continue unless (file.is_file() ?? false) and inside(root, file)
      guard let member_text = file.read_text() else { continue }
      let source = normalized(member_text)
      guard let document = toml.decode(source) else { continue }
      guard let package = document.require(Object) else { continue }
      return Ok(true) when executable_package(root, file, package)
    }
  }

  Ok(false)
}

proc go_executable(root: Path, source: Str) -> Result[Bool] {
  let manifest = root / "go.mod"
  return Ok(false) unless rx"(?u)\bgo\s+build\b".matches(source) and (manifest.is_file() ?? false) and ! (manifest.is_symlink() ?? false)
  var files = checkout_tree.matching(root, root, "*.go")?
  let commands = root / "cmd"
  if (commands.is_dir() ?? false) and ! (commands.is_symlink() ?? false) {
    for directory in checkout_tree.paths(root, commands)? {
      if (directory.is_dir() ?? false) and ! (directory.is_symlink() ?? false) {
        files += checkout_tree.matching(root, directory, "*.go")?
      }
    }
  }

  for file in files {
    continue when file.name().ends_with("_test.go") or (file.is_symlink() ?? false) or ! inside(root, file)
    if let Ok(text) = file.read_text() {
      return Ok(true) when rx"(?u)(?m)^\s*package\s+main\b".matches(normalized(text))
    }
  }

  Ok(false)
}

proc make_recipe(root: Path, source: Str, zig: Bool) -> Result[Bool] {
  if zig {
    return Ok(false) unless rx"(?u)\bmake\b".matches(source)
  } else {
    return Ok(false) unless rx"(?u)(?i)\bmake\s+(?:[^\n]*\s)?(?:release(?:-[a-z0-9_-]+)?|dist)\b".matches(source)
  }

  guard let text = safe_text(root / "Makefile") else { return Ok(false) }
  let lines = split_lines(text)
  for index, line in lines {
    if zig {
      continue unless rx"(?u)^[A-Za-z0-9_.-]+\s*:[^\n]*\.zig\b".matches(line)
    } else {
      continue unless rx"(?u)^(?:release(?:-[A-Za-z0-9_-]+)?|dist)\s*:".matches(line)
    }

    let recipe = collect {
      for next in lines[index + 1..] {
        break when next != "" and ! rx"(?u)^\s".matches(next)
        yield next
      }
    }
    let commands = recipe.join("\n")
    if zig and rx"(?u)\bzig\s+build-exe\b".matches(commands) {
      let args = line.split(":")[1].words()
      return Ok(false) when args.is_empty()
      let file = root / args[0]
      return Ok(! (file.is_symlink() ?? false) and (file.is_file() ?? false) and inside(root, file))
    }

    if ! zig and rx"(?u)\bcargo\b".matches(commands) and rx"(?u)\bbuild\b".matches(commands) {
      return cargo_has_executable(root)
    }
  }

  Ok(false)
}

proc c_executable(root: Path) -> Result[Bool] {
  guard let text = safe_text(root / "Makefile") else { return Ok(false) }
  return Ok(false) unless rx"(?u)(?m)^\s*(?:CC|CFLAGS|LDFLAGS)\s*[:?+!]?=".matches(text)
  for pattern in ["*.c", "src/*.c", "src/*/*.c"] {
    for file in checkout_tree.matching(root, root, pattern)? {
      return Ok(true) when (file.is_file() ?? false) and ! (file.is_symlink() ?? false) and inside(root, file)
    }
  }

  Ok(false)
}

proc docker_c(root: Path, source: Str) -> Bool {
  return false unless rx"(?u)\bmake\b".matches(source)
  guard let text = safe_text(root / "Dockerfile") else { return false }
  rx"(?u)git-.*\.tar\.xz".matches(text) and rx"(?u)\bmake\b".matches(text) and rx"(?u)\b(?:CC|CFLAGS)\b".matches(text)
}

proc native_build(root: Path, source: Str) -> Result[Bool] {
  let cargo = rx"(?u)\bcargo\s+(?:build|dev\s+dist)\b".matches(source) or make_recipe(root, source, false)?
  let rust = cargo and cargo_has_executable(root)?
  let go = go_executable(root, source)?
  var swift = false
  if rx"(?u)\bswift\s+build\b".matches(source) {
    if let text = safe_text(root / "Package.swift") {
      swift = rx"(?u)\bexecutableTarget\s*\(|\.executable\s*\(".matches(text)
    }
  }

  var cmake = false
  var zig = false
  for pair in [["CMakeLists.txt", "cmake"], ["build.zig", "zig"]] {
    let command = if pair[1] == "cmake" {
      rx"(?u)\bcmake\s+--build\b".matches(source)
    } else {
      rx"(?u)\bzig\s+build\b".matches(source)
    }
    let file = root / pair[0]
    if command and (file.is_file() ?? false) and ! (file.is_symlink() ?? false) {
      let text = normalized(file.read_text()?)
      if pair[1] == "cmake" {
        cmake = rx"(?u)\badd_executable\s*\(".matches(text)
      } else {
        zig = rx"(?u)\baddExecutable\s*\(".matches(text)
      }
    }
  }

  let zig_make = make_recipe(root, source, true)?
  let c_make = rx"(?u)\bmake\b".matches(source) and c_executable(root)?
  let c_docker = docker_c(root, source)
  Ok(rust or go or swift or cmake or zig or zig_make or c_make or c_docker)
}

## Classify workflow text as binary, package, ambiguous, or no prerelease.
export proc release_kind(root: Path, source: Str) [fs, error] -> Result[Str, Error] {
  let prerelease = rx"(?u)(?im)\bgh\s+release\s+create\b[\s\S]*?(?:^|\s)--prerelease\b".matches(source)
    or (rx"(?u)(?i)\bsoftprops/action-gh-release\b".matches(source) and rx"(?u)(?im)^\s*prerelease\s*:\s*true\b".matches(
      source,
    ))
  return Ok("none") unless prerelease
  return Ok("package") when ".whl" in source.lower()
  if rx"(?u)\bcargo\s+build\b[^\n]*\s--lib\b".matches(source) and ((root / "Cargo.toml").is_file() ?? false) {
    return Ok("package")
  }

  let built = native_build(root, source)?
  let transfer = rx"(?u)(?im)^\s*(?:-\s*)?uses\s*:\s*actions/upload-artifact@".matches(source)
    and rx"(?u)(?im)^\s*(?:-\s*)?uses\s*:\s*actions/download-artifact@".matches(source)
  let assets = rx"(?u)(?i)\.(?:zip|tar\.xz|tar\.gz|tgz|dmg|exe|msi|deb|rpm)\b".matches(source)
    or (transfer and rx"(?u)(?i)(?:aarch64|arm64|x86_64|x64|amd64|apple-darwin|linux|windows|macos)".matches(source))
  let tag = rx"(?u)(?i)release-(?:\$\{\{\s*github\.sha\s*\}\}|\$\{GITHUB_SHA\}|\$GITHUB_SHA\b)".matches(source)
  let target = rx"""(?u)(?i)(?:--target\s+['"]?\$\{?GITHUB_SHA\}?|target_commitish\s*:\s*\$\{\{\s*github\.sha\s*\}\})""".matches(
    source,
  )
    or rx"""(?u)(?i)gh\s+api\s+["']?repos/\$REPOSITORY/git/refs["']?\s+-f\s+["']?ref=refs/tags/\$RELEASE_TAG["']?\s+-f\s+["']?sha=\$GITHUB_SHA""".matches(
      source,
    )
  if rx"(?u)(?m)^\s*workflow_dispatch\s*:".matches(source) and built and assets and transfer and tag and target {
    Ok("binary")
  } else {
    Ok("ambiguous")
  }
}

pure clean(text: Str) -> Str {
  [line for line in split_lines(normalized(text)) if ! line.trim().starts_with("#")].join("\n")
}

pure build_release(tags: List[Str], source: Str) -> Bool {
  "build" in tags and "tool" not in tags and rx"(?u)\.tar\.xz\b".matches(source) and rx"(?u)\.manifest\.json\b".matches(
    source,
  )
}

## Check tool roles only for workflows with a native binary contract.
export proc check_tags(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let id = "binary-release-tags"
  let found = workflows.files(root, repository, id, "fork" in tags)?
  var problems = found.problems
  let rows: List[finding.Finding] = collect {
    for file in found.paths {
      guard let text = (root / file).read_text() else { |problem|
        problems += [finding.finding(repository, id, file, f"cannot read workflow: {problem.message}", "operational")]
        continue
      }
      let source = clean(text)
      let kind = release_kind(root, source)?
      if kind == "ambiguous" {
        continue when "extension" in tags or "build" in tags
        let row = finding.finding(
          repository,
          id,
          file,
          "GitHub prerelease workflow does not establish the supported native binary contract; review its artifact type and release target",
        )
        yield {...row, severity: "warning"}
      } else if kind == "binary" and ! build_release(tags, source) {
        if "tool" not in tags {
          yield finding.finding(repository, id, file, "standard binary prerelease repositories require the tool role")
          continue
        }

        let allowed = ["tool", "fork", "fork-diverged", "linux", "macos", @language_sources.languages]
        let extras = [tag for tag in set.from(tags) if tag not in allowed] |> sort |> collect()
        if ! extras.is_empty() {
          yield finding.finding(
            repository,
            id,
            file,
            "standard binary prerelease repositories allow only tool with fork, fork-diverged, platform, and language tags: remove " + extras.join(
              ", ",
            ),
          )
        }
      }
    }
  }
  Ok(problems + rows)
}

## Determine whether managed workflows declare a native binary prerelease contract.
export proc has_binary_release_contract(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, error] -> Result[Bool, Error] {
  let found = workflows.files(root, repository, "binary-release", "fork" in tags)?
  for relative in found.paths {
    guard let text = (root / relative).read_text() else { continue }
    let source = clean(text)
    return Ok(true) when release_kind(root, source)? == "binary" and ! build_release(tags, source)
  }

  Ok(false)
}
