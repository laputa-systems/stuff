##! Check the standard public build release workflow.

use binary_notes
use finding
use workflows

const id = "build-release-standard"
const release_path = ".github/workflows/release.yml"
const create = rx"(?u)\bgh\s+release\s+create\b"

pure strip_quotes(value: Str) -> Str { rx"""^['"]+|['"]+$""".replace(value, with: "") }

pure trigger(lines: List[Str]) -> Bool {
  let on = rx"""(?u)^(?:on|'on'|"on")\s*:[ \t]*(.*)$"""
  let event_key = rx"""(?u)^( +)['"]?([A-Za-z0-9_-]+)['"]?\s*:"""
  for index, line in lines {
    let trimmed = rx"(?u)\s+$".replace(line, with: "")
    continue unless on.matches(trimmed)
    let rest = on.captures(trimmed)[1].split("#")[0].trim()
    if rest != "" {
      if rest.starts_with("[") and rest.ends_with("]") {
        let entries = [
          strip_quotes(item.trim())
          for item in rest[1..rest.count_chars() - 1].split(",")
          if item.trim() != ""
        ]
        return set.from(entries) == set.from(["workflow_dispatch"])
      }

      return false when rest[..1] in ["{", "&", "*", "!", "|", ">"]
      return strip_quotes(rest) == "workflow_dispatch"
    }

    var found = []
    var least = 999999
    for child in lines[index + 1..] {
      let significant = child.trim() != "" and ! child.trim().starts_with("#")
      break when significant and ! child.starts_with(" ")
      continue unless significant and event_key.matches(child)
      let groups = event_key.captures(child)
      let indent = groups[1].count_chars()
      if indent < least {
        least = indent
        found = [groups[2]]
      } else if indent == least {
        found += [groups[2]]
      }
    }

    return set.from(found) == set.from(["workflow_dispatch"])
  }

  false
}

pure commands(lines: List[Str]) -> List[Str] {
  var result = []
  for index, line in lines {
    continue unless create.matches(line)
    let parts = collect {
      for item in lines[index..] {
        let stripped = rx"(?u)\s+$".replace(item, with: "")
        let continuation = stripped.ends_with("\\")
        yield if continuation { stripped[..stripped.count_chars() - 1].trim() } else { stripped.trim() }
        break unless continuation
      }
    }
    let command = parts.join(" ")
    let first = create.find(command)
    result += [command[binary_notes.byte_to_char(command, first[0].start)..]]
  }

  result
}

pure assess(repository: Str, source: Str) -> List[finding.Finding] {
  let original = binary_notes.normalized(source)
  let clean = binary_notes.normalized(binary_notes.uncommented(original).join("\n"))
  let text = clean.join("\n")
  let ranges = binary_notes.jobs(clean)
  var messages = []
  if ! trigger(clean) { messages += ["build release must trigger only on workflow_dispatch"] }
  let preflight = [job for job in ranges if job.name == "preflight"]
  if preflight.is_empty() {
    messages += ["build release needs a preflight job that rejects refs other than the default branch"]
  } else {
    let job = preflight[0]
    let preflight_source = clean[job.start..job.end].join("\n")
    if ! ("github.ref" in preflight_source) or ! rx"(?iu)default_branch".matches(preflight_source) or ! rx"(?iu)refs/heads/".matches(
      preflight_source,
    ) {
      messages += ["preflight job must compare github.ref with refs/heads/ plus the default branch"]
    }
  }

  if ! rx"(?u)release-\$\{\{\s*github\.sha\s*\}\}".matches(text) {
    messages += [r"build release must publish under the release-${{ github.sha }} tag"]
  }

  if binary_notes.edits(source) != [] {
    messages += [
      "build release must run the shared 'Write release notes' step before gh release create and pass " + binary_notes.notes_flag,
    ]
  }

  let creates = commands(clean)
  if creates.is_empty() { messages += ["build release must publish with gh release create"] }
  for command in creates {
    if ! rx"(?u)(?<!\S)--prerelease\b".matches(command) { messages += ["gh release create must pass --prerelease"] }
    if ! rx"(?iu)--verify-tag\b".matches(command) { messages += ["gh release create must pass --verify-tag"] }
    if ! rx"""(?u)--target\s+["']?(?:\$\{?GITHUB_SHA\}?|\$\{\{\s*github\.sha\s*\}\})["']?(?=\s|$)""".matches(command) {
      messages += [r"""gh release create must pass --target "$GITHUB_SHA""" + "\""]
    }

    if ! (binary_notes.notes_flag in command) { messages += ["gh release create must pass " + binary_notes.notes_flag] }
  }

  if ! ("SHA256SUMS" in text) { messages += ["build release must publish a SHA256SUMS file"] }
  if ! rx"(?u)\bsha256sum\s+(?:[^\n|;&]*\s)?(?:-c|--check)\b".matches(text) {
    messages += ["build release must check SHA256SUMS with sha256sum -c before publishing"]
  }

  if ! rx"(?u)\.tar\.xz\b".matches(text) { messages += ["build release must publish .tar.xz archives"] }
  if ! rx"(?u)\.manifest\.json\b".matches(text) { messages += ["build release must publish .manifest.json manifests"] }
  [finding.finding(repository, id, release_path, message) for message in messages]
}

## Inspect a public build repository's release workflow.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let files = workflows.files(root, repository, id, "fork" in tags)?
  var rows = files.problems
  var release = null
  for file in files.paths {
    let result = (root / file).read_text()
    if let Err(problem) = result {
      rows += [finding.finding(repository, id, file, f"cannot read workflow: {problem.message}", "operational")]
      continue
    }

    if file == release_path { release = result? }
  }

  if release == null {
    if [row for row in rows if row.file == release_path].is_empty() {
      rows += [finding.finding(repository, id, release_path, f"build repositories require {release_path}")]
    }

    return Ok(rows)
  }

  Ok(rows + assess(repository, release))
}
