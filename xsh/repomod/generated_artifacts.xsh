##! Report tracked generated artifacts and plan root ignore coverage.

use casefold
use finding
use language_sources
use path_exemptions

const id = "generated-artifacts"
const policy_file = "generated-artifacts.toml"
const policy_path = "fleet/policy/generated-artifacts.toml"
const ignore_file = ".gitignore"

type Artifact = {name: Str, language: Str?, pathspec: Str}

type Probe = {language: Str, path: Str, pattern: Str}

const artifacts: List[Artifact] = [
  {name: ".DS_Store", language: null, pathspec: ":(glob)**/.DS_Store"},
  {name: "Thumbs.db", language: null, pathspec: ":(glob)**/Thumbs.db"},
  {name: "__pycache__", language: "python", pathspec: ":(glob)**/__pycache__/**"},
  {name: ".pytest_cache", language: "python", pathspec: ":(glob)**/.pytest_cache/**"},
  {name: ".ruff_cache", language: "python", pathspec: ":(glob)**/.ruff_cache/**"},
  {name: ".mypy_cache", language: "python", pathspec: ":(glob)**/.mypy_cache/**"},
  {name: ".tox", language: "python", pathspec: ":(glob)**/.tox/**"},
  {name: ".venv", language: "python", pathspec: ":(glob)**/.venv/**"},
  {name: "node_modules", language: "javascript", pathspec: ":(glob)**/node_modules/**"},
  {name: "target", language: "rust", pathspec: ":(glob)**/target/**"},
  {name: ".build", language: "swift", pathspec: ":(glob)**/.build/**"},
  {name: ".zig-cache", language: "zig", pathspec: ":(glob)**/.zig-cache/**"},
  {name: "zig-out", language: "zig", pathspec: ":(glob)**/zig-out/**"},
  {name: ".pyc", language: "python", pathspec: ":(glob)**/*.pyc"},
  {name: ".pyo", language: "python", pathspec: ":(glob)**/*.pyo"},
]

const probes: List[Probe] = [
  {language: "python", path: ".venv/repomod-ignore-probe", pattern: ".venv/"},
  {language: "python", path: "__pycache__/repomod-ignore-probe.pyc", pattern: "__pycache__/"},
  {language: "python", path: ".pytest_cache/repomod-ignore-probe", pattern: ".pytest_cache/"},
  {language: "python", path: ".ruff_cache/repomod-ignore-probe", pattern: ".ruff_cache/"},
  {language: "python", path: ".mypy_cache/repomod-ignore-probe", pattern: ".mypy_cache/"},
  {language: "python", path: ".tox/repomod-ignore-probe", pattern: ".tox/"},
  {language: "rust", path: "target/repomod-ignore-probe", pattern: "target/"},
  {language: "javascript", path: "node_modules/repomod-ignore-probe", pattern: "node_modules/"},
  {language: "typescript", path: "node_modules/repomod-ignore-probe", pattern: "node_modules/"},
  {language: "swift", path: ".build/repomod-ignore-probe", pattern: ".build/"},
  {language: "zig", path: ".zig-cache/repomod-ignore-probe", pattern: ".zig-cache/"},
  {language: "zig", path: "zig-out/repomod-ignore-probe", pattern: "zig-out/"},
]

pure path_key(value: Str) -> Str { casefold.fold(value) }

proc tracked(root: Path, detected: Set[Str]) -> Result[List[Str]] {
  let specs = [item.pathspec for item in artifacts if item.language == null or item.language in detected]
  let result = run.capture --text --timeout=120s GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 git -C $root ls-files -z \
    -- @specs
  if ! result.status.ok {
    let problem = result.stderr.trim()
    fail if problem == "" { "git ls-files failed" } else { problem }
  }

  Ok([item for item in result.stdout.split("\0") if item != ""] |> sort-by(path_key) |> collect())
}

pure artifact_name(relative: Str, detected: Set[Str]) -> Str? {
  let parts = relative.split("/")
  return null when ! [part for part in parts if casefold.fold(part) in [
    "example",
    "examples",
    "fixture",
    "fixtures",
    "test",
    "tests",
    "third_party",
    "vendor",
  ]].is_empty()
  for item in artifacts {
    continue when item.language != null and item.language not in detected
    if item.name in [".pyc", ".pyo"] {
      return item.name when relative.ends_with(item.name)
    } else if item.name in parts {
      if item.name == "target" {
        let preceding = collect {
          for part in parts {
            break when part == "target"
            yield part
          }
        }
        continue when "src" in preceding
      }

      return item.name
    }
  }

  null
}

proc missing_patterns(root: Path, detected: Set[Str]) -> Result[List[Str]] {
  let selected = [item for item in probes if item.language in detected]
  let file = root / ".gitignore"
  var matched: Set[Str] = set.empty()
  if ! selected.is_empty() and ! (file.is_symlink() ?? false) and (file.is_file() ?? false) {
    let payload = bytes.from_text([item.path + "\0" for item in selected].join(""))
    let result = run.capture --text --timeout=120s GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 git -C $root \
      check-ignore --no-index --verbose -z --stdin < $payload
    if ! result.status.ok and ! result.status.exited_with(1) {
      let problem = result.stderr.trim()
      fail if problem == "" { "git check-ignore failed" } else { problem }
    }

    if result.status.ok {
      let fields = result.stdout.split("\0")
      fail "git check-ignore returned invalid verbose output" unless fields.len() % 4 == 1 and fields[-1] == ""
      if let Ok(expected) = file.resolve() {
        var index = 0
        while index + 3 < fields.len() {
          let source = fp"{fields[index]}"
          let absolute = if f"{source}".starts_with("/") { source } else { root / source }
          if let Ok(resolved) = absolute.resolve() {
            if resolved == expected { matched = matched.add(fields[index + 3]) }
          }

          index += 4
        }
      }
    }
  }

  Ok(set.from([item.pattern for item in selected if item.path not in matched]).to_list() |> sort |> collect())
}

proc appendable(root: Path) -> Bool {
  let file = root / ".gitignore"
  ! (file.is_symlink() ?? false) and ((file.is_file() ?? false) or ! (file.exists() ?? false))
}

# Report each tracked artifact path, named by its artifact, and any missing root ignore patterns.
proc inspect(root: Path, repository: Str) -> Result[List[finding.Finding], Error] {
  let detected = language_sources.sources(root)?
  var rows = []
  for relative in tracked(root, detected)? {
    if let name = artifact_name(relative, detected) { rows += [finding.finding(repository, id, relative, name)] }
  }

  let missing = missing_patterns(root, detected)?
  if ! missing.is_empty() {
    rows += [
      finding.Finding(
        repository:,
        rule: id,
        file: ignore_file,
        message: "composed ignore policy is missing in-repository patterns for " + missing.join(", "),
        severity: "warning",
        fixable: appendable(root),
        kind: "violation",
        line: null,
        column: null,
        code: null,
      ),
    ]
  }

  Ok(rows)
}

# Group the per-path artifact findings by artifact, then append the ignore finding and the exemption notes.
pure grouped(repository: Str, rows: List[finding.Finding]) -> List[finding.Finding] {
  var groups: Map[Str, List[Str]] = {}
  for row in rows {
    continue when row.file == ignore_file or row.file == policy_path
    groups = groups.set(row.message, [@groups.get(row.message) ?? [], row.file ?? ""])
  }

  let named = collect {
    for name in (groups.keys() |> sort |> collect()) {
      let found = groups.get(name) ?? []
      yield finding.finding(
        repository,
        id,
        found[0],
        f"{found.len()} tracked generated artifact path(s) match {name}; remove them from Git",
      )
    }
  }
  named + [row for row in rows if row.file == ignore_file] + [row for row in rows if row.file == policy_path]
}

## Report tracked artifacts and missing root ignore patterns, less the paths that supplied policy text exempts.
export proc check_with_policy(
  root: Path,
  repository: Str,
  source: Str,
) [fs, process, error] -> Result[List[finding.Finding], Error] {
  guard let exemptions = path_exemptions.parse(source, policy_path) else { |problem|
    return Ok([finding.finding(repository, id, policy_path, problem.message, "operational")])
  }
  let rows = path_exemptions.apply(exemptions, id, policy_path, repository, inspect(root, repository)?)?
  Ok(grouped(repository, rows))
}

## Report tracked artifacts and missing root ignore patterns, less the paths exempted in the fleet policy.
export proc check(root: Path, repository: Str) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  guard let source = path_exemptions.read(policy_file, policy_path) else { |problem|
    return Ok([finding.finding(repository, id, policy_path, problem.message, "operational")])
  }
  check_with_policy(root, repository, source)
}

## Plan the missing ignore patterns without changing the checkout.
export proc plan(root: Path) [fs, process, error] -> Result[Map[Str, Str], Error] {
  let missing = missing_patterns(root, language_sources.sources(root)?)?
  return Ok({}) when missing.is_empty()
  fail "cannot fix .gitignore because it is not a regular file" unless appendable(root)
  let file = root / ".gitignore"
  var source = if file.exists() ?? false { file.read_text()? } else { "" }
  let newline = if "\r\n" in source { "\r\n" } else { "\n" }
  if source != "" and ! source.ends_with("\n") { source += newline }
  Ok({[".gitignore"]: source + [pattern + newline for pattern in missing].join("")})
}
