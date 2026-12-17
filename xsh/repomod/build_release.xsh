##! Check the standard public build release workflow.

use finding
use workflows

const id = "build-release-standard"
const release_path = ".github/workflows/release.yml"
const notes_flag = r"""--notes-file "$RUNNER_TEMP/release-notes.md""" + "\""
const notes_script = r"""notes="$RUNNER_TEMP/release-notes.md"
previous=$(gh release list --repo "$GITHUB_REPOSITORY" --exclude-drafts --limit 1 \
  --json tagName --jq '.[0].tagName // ""')
if [[ -z "$previous" ]]; then
  printf 'Initial release at %s.\n' "$GITHUB_SHA" > "$notes"
  exit 0
fi
compare="repos/$GITHUB_REPOSITORY/compare/$previous...$GITHUB_SHA"
status=$(gh api "$compare" --jq '.status')
if [[ "$status" != ahead ]]; then
  printf 'Release notes rejected: %s is %s relative to %s, expected ahead\n' "$GITHUB_SHA" "$status" "$previous" >&2
  exit 1
fi
{
  printf '## Changes since %s\n\n' "$previous"
  gh api --paginate "$compare?per_page=100" --jq '.commits[] | "- \(.sha[0:12]) \(.commit.message | split("\n")[0])"'
  printf '\n**Full changelog**: %s/%s/compare/%s...%s\n' \
    "$GITHUB_SERVER_URL" "$GITHUB_REPOSITORY" "$previous" "$GITHUB_SHA"
} > "$notes"
"""

type Job = {name: Str, start: Int, end: Int}
const create = rx"(?u)\bgh\s+release\s+create\b"
const prerelease_command = rx"(?imu)\bgh\s+release\s+create\b[\s\S]*?(?:^|\s)--prerelease\b"

pure normalized(source: Str) -> List[Str] {
  let source_lines = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(source, with: "\n").split("\n")
  if source_lines[-1] == "" { source_lines[..source_lines.len() - 1] } else { source_lines }
}
pure uncommented(lines: List[Str]) -> List[Str] { [if line.trim().starts_with("#") { "" } else { line } for line in lines] }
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
        let entries = [strip_quotes(item.trim()) for item in rest[1..rest.count_chars() - 1].split(",") if item.trim() != ""]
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
      if indent < least { least = indent; found = [groups[2]] } else if indent == least { found += [groups[2]] }
    }
    return set.from(found) == set.from(["workflow_dispatch"])
  }
  false
}
pure jobs(lines: List[Str]) -> List[Job] {
  let starts = [index for index in range(lines.len()) if rx"(?u)^jobs:\s*$".matches(lines[index])]
  return [] when starts.is_empty()
  let begin = starts[0]
  var end = lines.len()
  for index in range(begin + 1, lines.len()) {
    let line = lines[index]
    if line != "" and ! line.starts_with(" ") and ! line.starts_with("\t") and ! line.starts_with("#") { end = index; break }
  }
  let key = rx"(?u)^  ([A-Za-z0-9_-]+):\s*$"
  let indexes = [index for index in range(begin + 1, end) if key.matches(lines[index])]
  collect {
    for index, position in indexes {
      yield Job(name: key.captures(lines[position])[1], start: position, end: if index + 1 < indexes.len() { indexes[index + 1] } else { end })
    }
  }
}
pure indentation(line: Str) -> Int { line.count_chars() - rx"^ *".replace(line, with: "").count_chars() }
pure step_end(lines: List[Str], start: Int, end: Int, indent: Int) -> Int {
  for index in range(start + 1, end) {
    let line = lines[index]
    if line.trim() != "" and indentation(line) == indent and line[indent..].starts_with("-") { return index }
  }
  end
}
pure rendered_notes(indent: Int) -> List[Str] {
  var prefix = ""
  for _ in range(indent) { prefix += " " }
  let script = normalized(notes_script)
  [prefix + "- name: Write release notes", prefix + "  env:", prefix + r"    GH_TOKEN: ${{ github.token }}", prefix + "  run: |", @[prefix + "    " + line for line in script]]
}
pure trim_tail(lines: List[Str]) -> List[Str] {
  var end = lines.len()
  while end > 0 and lines[end - 1].trim() == "" { end -= 1 }
  lines[..end]
}
pure byte_to_char(source: Str, offset: Int) -> Int {
  var size = 0
  var index = 0
  for character in source { break when size >= offset; size += character.byte_len(); index += 1 }
  index
}
pure notes_valid(original: List[Str], clean: List[Str], ranges: List[Job]) -> Bool {
  var published = false
  for job in ranges {
    let content = clean[job.start..job.end].join("\n")
    let publishing = prerelease_command.matches(content) or (rx"(?iu)\bsoftprops/action-gh-release\b".matches(content) and rx"(?imu)^\s*prerelease\s*:\s*true\b".matches(content))
    continue unless publishing
    published = true
    let matches = prerelease_command.find(content)
    return false when matches.is_empty()
    let prefix = content[..byte_to_char(content, matches[0].start)]
    let create_line = job.start + prefix.split("\n").len() - 1
    var step = -1
    var cursor = create_line
    while cursor > job.start {
      let line = clean[cursor]
      if line[indentation(line)..].starts_with("- ") and indentation(line) <= indentation(clean[create_line]) { step = cursor; break }
      cursor -= 1
    }
    return false when step < 0
    let indent = indentation(clean[step])
    let end = step_end(original, step, job.end, indent)
    return false unless notes_flag in clean[step..end].join("\n")
    let note_key = rx"(?u)^ *-\s+name:\s*Write release notes\s*$"
    let notes = [index for index in range(job.start, job.end) if note_key.matches(clean[index])]
    return false unless notes.len() == 1
    let notes_end = step_end(original, notes[0], job.end, indent)
    return false when notes_end > step
    return false unless trim_tail(original[notes[0]..notes_end]) == rendered_notes(indent)
  }
  published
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
    result += [command[byte_to_char(command, first[0].start)..]]
  }
  result
}

pure assess(repository: Str, source: Str) -> List[finding.Finding] {
  let original = normalized(source)
  let clean = uncommented(original)
  let text = clean.join("\n")
  let ranges = jobs(clean)
  var messages = []
  if ! trigger(clean) { messages += ["build release must trigger only on workflow_dispatch"] }
  let preflight = [job for job in ranges if job.name == "preflight"]
  if preflight.is_empty() {
    messages += ["build release needs a preflight job that rejects refs other than the default branch"]
  } else {
    let job = preflight[0]
    let preflight_source = clean[job.start..job.end].join("\n")
    if ! ("github.ref" in preflight_source) or ! rx"(?iu)default_branch".matches(preflight_source) or ! rx"(?iu)refs/heads/".matches(preflight_source) {
      messages += ["preflight job must compare github.ref with refs/heads/ plus the default branch"]
    }
  }
  if ! rx"(?u)release-\$\{\{\s*github\.sha\s*\}\}".matches(text) { messages += [r"build release must publish under the release-${{ github.sha }} tag"] }
  if ! notes_valid(original, clean, ranges) { messages += ["build release must run the shared 'Write release notes' step before gh release create and pass " + notes_flag] }
  let creates = commands(clean)
  if creates.is_empty() { messages += ["build release must publish with gh release create"] }
  for command in creates {
    if ! rx"(?u)(?<!\S)--prerelease\b".matches(command) { messages += ["gh release create must pass --prerelease"] }
    if ! rx"(?iu)--verify-tag\b".matches(command) { messages += ["gh release create must pass --verify-tag"] }
    if ! rx"""(?u)--target\s+["']?(?:\$\{?GITHUB_SHA\}?|\$\{\{\s*github\.sha\s*\}\})["']?(?=\s|$)""".matches(command) { messages += [r"""gh release create must pass --target "$GITHUB_SHA""" + "\""] }
    if ! (notes_flag in command) { messages += ["gh release create must pass " + notes_flag] }
  }
  if ! ("SHA256SUMS" in text) { messages += ["build release must publish a SHA256SUMS file"] }
  if ! rx"(?u)\bsha256sum\s+(?:[^\n|;&]*\s)?(?:-c|--check)\b".matches(text) { messages += ["build release must check SHA256SUMS with sha256sum -c before publishing"] }
  if ! rx"(?u)\.tar\.xz\b".matches(text) { messages += ["build release must publish .tar.xz archives"] }
  if ! rx"(?u)\.manifest\.json\b".matches(text) { messages += ["build release must publish .manifest.json manifests"] }
  [finding.finding(repository, id, release_path, message) for message in messages]
}

## Inspect a public build repository's release workflow.
export proc check(root: Path, repository: Str, tags: List[Str], private: Bool) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let files = workflows.files(root, repository, id, "fork" in tags)?
  var rows = files.problems
  var release = null
  for file in files.paths {
    let result = (root / file).read_text()
    if let Err(problem) = result { rows += [finding.finding(repository, id, file, f"cannot read workflow: {problem.message}", "operational")]; continue }
    if file == release_path { release = result? }
  }
  if release == null {
    if [row for row in rows if row.file == release_path].is_empty() { rows += [finding.finding(repository, id, release_path, f"build repositories require {release_path}")] }
    return Ok(rows)
  }
  Ok(rows + assess(repository, release))
}
