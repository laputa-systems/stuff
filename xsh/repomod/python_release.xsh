##! PyPI project metadata checks and README repair plans.

use finding
use fleet.intent

const id = "python-release"
const manifest = "pyproject.toml"

type ProjectFile = {source: Str, document: intent.Object}

proc project_file(root: Path) -> ProjectFile? {
  let file = root / manifest
  return null when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
  guard let source = file.read_text() else { return null }
  guard let decoded = codec.decode("toml", source) else { return null }
  guard let document = decoded.require(intent.Object) else { return null }
  {source: source.replace("\r\n", with: "\n").replace("\r", with: "\n"), document}
}

proc has_readme(root: Path) -> Bool {
  let file = root / "README.md"
  ! (file.is_symlink() ?? false) and (file.is_file() ?? false)
}

pure problem(repository: Str, message: Str, fixable = false) -> finding.Finding {
  finding.finding(repository, id, manifest, message, fixable:)
}

## Check PyPI project metadata under the configured backend policy.
export proc check(root: Path, repository: Str, tags: List[Str], policy: intent.Object) [fs, error] -> Result[List[finding.Finding], Error] {
  let _ = tags
  let backend = intent.field(policy, "build_backend").require(Str)?
  guard let project_file_value = project_file(root) else {
    return Ok([problem(repository, "PyPI tag requires readable project metadata")])
  }
  let document = project_file_value.document
  let project = intent.field(document, "project").require(intent.Object) ?? {}
  let build = intent.field(document, "build-system").require(intent.Object) ?? {}
  var rows: List[finding.Finding] = []
  let name = intent.field(project, "name").require(Str) ?? ""
  if name == "" { rows = [@rows, problem(repository, "declare the distribution name in project.name")] }
  let version = intent.field(project, "version").require(Str) ?? ""
  if version == "" {
    let dynamic = intent.field(project, "dynamic").require(List[Any]) ?? []
    let message = if "version" in dynamic {
      "version is dynamic; document its authoritative source and bump procedure"
    } else {
      "set project.version or explicitly declare dynamic versioning"
    }
    rows = [@rows, problem(repository, message)]
  }
  if intent.field(build, "build-backend") != backend {
    rows = [@rows, problem(repository, f"canonical PyPI policy uses {backend}; backend migration needs review")]
  }
  if "readme" not in project and has_readme(root) {
    rows = [@rows, problem(repository, "declare the existing README as distribution metadata", true)]
  }
  Ok(rows)
}

pure lines_with_endings(source: Str) -> List[Str] {
  let chars = [character for character in source]
  var result = []
  var start = 0
  for index, character in chars {
    if character in ["\n", "\u{b}", "\u{c}", "\u{1c}", "\u{1d}", "\u{1e}", "\u{85}", "\u{2028}", "\u{2029}"] {
      result = [@result, chars[start..index + 1].join("")]
      start = index + 1
    }
  }
  if start < chars.len() { result = [@result, chars[start..].join("")] }
  result
}

## Plan adding an existing README to project metadata without writing files.
export proc plan(root: Path, repository: Str, tags: List[Str], policy: intent.Object) [fs, error] -> Result[Map[Str, Str], Error] {
  let _ = repository
  let _ = tags
  let _ = policy
  guard let found = project_file(root) else { return Ok({}) }
  return Ok({}) unless has_readme(root)
  guard let project = intent.field(found.document, "project").require(intent.Object) else { return Ok({}) }
  return Ok({}) when "readme" in project
  let lines = lines_with_endings(found.source)
  var section = null
  for index, line in lines {
    if line.trim() == "[project]" { section = index; break }
  }
  guard let start = section else { return Ok({}) }
  var end = lines.len()
  for index in range(lines.len() - start - 1) {
    let position = start + index + 1
    if lines[position].trim().starts_with("[") { end = position; break }
  }
  let updated = [@lines[..end], "readme = \"README.md\"\n", @lines[end..]].join("")
  Ok({"pyproject.toml": updated})
}
