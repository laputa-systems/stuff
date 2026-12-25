##! Check and plan Rust release and distribution profiles.

use finding
use fleet.intent
use release_contract
use workflows

const rule_id = "rust-release-profiles"
const release_message = "release profile must be the thin CI profile (opt-level 3, lto = \"thin\", panic = \"abort\", no codegen-units cap, unstripped)"
const dist_message = "dist profile must extend release with fat LTO, a single codegen unit, and stripped binaries for prereleases"
const release_block = "[profile.release]\nopt-level = 3\nlto = \"thin\"\npanic = \"abort\"\nstrip = false\n"
const dist_block = "[profile.dist]\ninherits = \"release\"\nlto = \"fat\"\ncodegen-units = 1\nstrip = true\n"

enum Profile { Absent, Deviates, Conformant }

type Manifest = {source: Str?, document: intent.Object?, problem: Str?}

pure integer(value: Any, expected: Int) -> Bool {
  if let Ok(number) = value.require(Int) { return number == expected }
  if let Ok(number) = value.require(Float) { return number == expected.float() }
  return true when expected == 1 and value is true
  if let Ok(string) = value.require(Str) { return string.trim() == f"{expected}" }
  false
}

pure release_status(value: Any) -> Profile {
  return .Absent when value == null
  guard let table = value.require(intent.Object) else { return .Deviates }
  return .Deviates unless integer(intent.field(table, "opt-level"), 3)
  return .Deviates unless intent.field(table, "lto") is "thin" and intent.field(table, "panic") is "abort"
  let strip = intent.field(table, "strip")
  return .Deviates unless strip == null or strip is false or strip is "none"
  let units = intent.field(table, "codegen-units")
  if units != null and integer(units, 1) { .Deviates } else { .Conformant }
}

pure dist_status(value: Any) -> Profile {
  return .Absent when value == null
  guard let table = value.require(intent.Object) else { return .Deviates }
  return .Deviates unless intent.field(table, "inherits") is "release" and intent.field(table, "lto") is "fat"
  if integer(intent.field(table, "codegen-units"), 1) and intent.field(table, "strip") is true {
    .Conformant
  } else {
    .Deviates
  }
}

proc manifest(root: Path) -> Manifest {
  let file = root / "Cargo.toml"
  return {source: null, document: null, problem: null} when file.kind()? != "file"
  guard let source = file.read_text() else { |problem|
    return {source: null, document: null, problem: f"cannot read Cargo.toml: {problem.message}"}
  }
  guard let parsed = toml.decode(source) else { |problem|
    return {source: null, document: null, problem: f"Cargo.toml is invalid TOML: {problem.message}"}
  }
  guard let document = parsed.require(intent.Object) else {
    return {source: null, document: null, problem: "Cargo.toml is invalid TOML"}
  }
  {source, document, problem: null}
}

proc needs_dist(root: Path, repository: Str, tags: List[Str]) -> Result[Bool] {
  guard release_contract.cargo_has_executable(root) else { return Ok(false) }
  release_contract.has_binary_release_contract(root, repository, tags)
}

proc profile_findings(
  root: Path,
  repository: Str,
  tags: List[Str],
  document: intent.Object,
) -> Result[List[finding.Finding]] {
  let tables = intent.field(document, "profile").require(intent.Object) ?? {}
  var rows = []
  if release_status(intent.field(tables, "release")) == .Deviates {
    rows = [@rows, finding.finding(repository, rule_id, "Cargo.toml", release_message, fixable: true)]
  }

  if needs_dist(root, repository, tags) and dist_status(intent.field(tables, "dist")) != .Conformant {
    rows = [@rows, finding.finding(repository, rule_id, "Cargo.toml", dist_message, fixable: true)]
  }

  Ok(rows)
}

proc workflow_findings(root: Path, repository: Str, tags: List[Str]) -> Result[List[finding.Finding]] {
  let files = workflows.files(root, repository, rule_id, "fork" in tags)?
  var problems = files.problems
  var rows = []
  for file in files.paths {
    let attempt = (root / file).read_text()
    if let Ok(source) = attempt {
      let command = rx"(?isu)\bgh\s+release\s+create\b[\s\S]*?(?:^|\s)--prerelease\b".matches(source)
      let marked = rx"(?iu)\bgh\s+release\s+create\b".matches(source) and rx"(?imu)^\s*prerelease\s*:\s*true\b".matches(
        source,
      )
      if command or marked {
        for line in source.lines() {
          if "cargo build" in line and "--release" in line and "--profile" not in line {
            rows = [
              @rows,
              finding.finding(repository, rule_id, file, "prerelease builds must use --profile dist, not --release"),
            ]
            break
          }
        }
      }
    } else if let Err(problem) = attempt {
      problems = [
        @problems,
        finding.finding(repository, rule_id, file, f"cannot read workflow: {problem.message}", "operational"),
      ]
    }
  }

  Ok(problems + rows)
}

proc makefile_findings(root: Path, repository: Str) -> List[finding.Finding] {
  let file = root / "Makefile"
  return [] when file.kind()? != "file"
  guard let source = file.read_text() else { return [] }
  var current = null
  var rows = []
  let header = rx"(?u)^(release(?:-[A-Za-z0-9_-]+)?|dist)\s*:"
  for line in source.lines() {
    if line != "" and ! rx"(?u)^\s".matches(line) {
      let parts = header.captures(line)
      current = if parts.is_empty() { null } else { parts[1] }
      continue
    }

    if current != null and line.trim() != "" and "--release" in line and "--profile" not in line {
      rows = [
        @rows,
        finding.finding(
          repository,
          rule_id,
          "Makefile",
          f"release packaging target '{current}' must build with --profile dist, not --release",
        ),
      ]
      current = null
    }
  }

  rows
}

## Check profiles and report workflow and Makefile findings.
export proc check(root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when "fork" in tags
  let loaded = manifest(root)
  if loaded.problem != null {
    return Ok([finding.finding(repository, rule_id, "Cargo.toml", loaded.problem, "operational")])
  }

  return Ok([]) when loaded.document == null
  let rows = profile_findings(root, repository, tags, loaded.document)?
  Ok(rows + workflow_findings(root, repository, tags)? + makefile_findings(root, repository))
}

pure replace_table(source: Str, header: Str, block: Str) -> Str {
  let lines = source.split("\n")
  var start = null
  var end = lines.len()
  let expected = if header == "profile.release" {
    rx"(?u)^\[\s*profile\.release\s*\]$"
  } else {
    rx"(?u)^\[\s*profile\.dist\s*\]$"
  }
  for index, line in lines {
    let stripped = line.trim()
    continue when stripped == "" or stripped.starts_with("#")
    if expected.matches(stripped) {
      start = index
      continue
    }

    if start != null and rx"^\[.*\]$".matches(stripped) {
      end = index
      break
    }
  }

  if start == null {
    let separator = if source == "" or source.ends_with("\n") { "" } else { "\n" }
    return source + separator + block
  }

  let before = if start == 0 { "" } else { lines[..start].join("\n") + "\n" }
  let after = if end >= lines.len() { "" } else { lines[end..].join("\n") }
  before + block + after
}

pure trim_paths(release: Any) -> Str {
  guard let table = release.require(intent.Object) else { return "" }
  guard let scope = intent.field(table, "trim-paths").require(Str) else { return "" }
  f"trim-paths = \"{scope}\"\n"
}

## Plan Cargo.toml profile repairs without writing files.
export proc plan(root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[Map[Str, Str], Error] {
  return Ok({}) when "fork" in tags
  let loaded = manifest(root)
  fail loaded.problem when loaded.problem != null
  return Ok({}) when loaded.document == null or loaded.source == null
  let tables = intent.field(loaded.document, "profile").require(intent.Object) ?? {}
  var updated = loaded.source
  let release = intent.field(tables, "release")
  if release_status(release) == .Deviates {
    updated = replace_table(updated, "profile.release", release_block + trim_paths(release))
  }

  if needs_dist(root, repository, tags) and dist_status(intent.field(tables, "dist")) != .Conformant {
    updated = replace_table(updated, "profile.dist", dist_block)
  }

  if updated == loaded.source { Ok({}) } else { Ok({"Cargo.toml": updated}) }
}

## Validate profile fixes when Cargo.toml was changed.
export proc validate(
  root: Path,
  repository: Str,
  tags: List[Str],
  changed: List[Str],
) [fs, error] -> Result[List[Str], Error] {
  return Ok([]) unless "Cargo.toml" in changed
  let loaded = manifest(root)
  return Ok([loaded.problem]) when loaded.problem != null
  return Ok(["Cargo.toml is missing"]) when loaded.document == null
  let rows = profile_findings(root, repository, tags, loaded.document)?
  Ok([row.message for row in rows if row.fixable])
}
