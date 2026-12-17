##! Check and plan canonical binary release notes.

use finding
use release_contract
use workflows

## The required release notes argument.
export const notes_flag = r"""--notes-file "$RUNNER_TEMP/release-notes.md""" + "\""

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

## A workflow job and its line bounds.
export type Job = {name: Str, start: Int, end: Int}

const prerelease_command = rx"(?imu)\bgh\s+release\s+create\b[\s\S]*?(?:^|\s)--prerelease\b"

## Split text into Python-compatible logical lines.
export pure normalized(source: Str) -> List[Str] {
  let source_lines = rx"\r\n|[\n\r\x0b\x0c\x1c-\x1e\u0085\u2028\u2029]".replace(source, with: "\n").split("\n")
  if source_lines[-1] == "" { source_lines[..source_lines.len() - 1] } else { source_lines }
}

## Remove full-line workflow comments.
export pure uncommented(lines: List[Str]) -> List[Str] {
  [if line.trim().starts_with("#") { "" } else { line } for line in lines]
}

## Locate workflow jobs by their conventional indentation.
export pure jobs(lines: List[Str]) -> List[Job] {
  let starts = [index for index in range(lines.len()) if rx"(?u)^jobs:\s*$".matches(lines[index])]
  return [] when starts.is_empty()
  let begin = starts[0]
  var end = lines.len()
  for index in range(begin + 1, lines.len()) {
    let line = lines[index]
    if line != "" and ! line.starts_with(" ") and ! line.starts_with("\t") and ! line.starts_with("#") {
      end = index
      break
    }
  }

  let key = rx"(?u)^  ([A-Za-z0-9_-]+):\s*$"
  let indexes = [index for index in range(begin + 1, end) if key.matches(lines[index])]
  collect {
    for index, position in indexes {
      yield Job(
        name: key.captures(lines[position])[1],
        start: position,
        end: if index + 1 < indexes.len() {
          indexes[index + 1]
        } else {
          end
        },
      )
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
  [
    prefix + "- name: Write release notes",
    prefix + "  env:",
    prefix + r"    GH_TOKEN: ${{ github.token }}",
    prefix + "  run: |",
    @[prefix + "    " + line for line in script],
  ]
}

pure trim_tail(lines: List[Str]) -> List[Str] {
  var end = lines.len()
  while end > 0 and lines[end - 1].trim() == "" { end -= 1 }
  lines[..end]
}

## Convert a byte offset into a character offset.
export pure byte_to_char(source: Str, offset: Int) -> Int {
  var size = 0
  var index = 0
  for character in source {
    break when size >= offset
    size += character.byte_len()
    index += 1
  }

  index
}

## A line-oriented edit to a workflow.
export type Edit = {start: Int, end: Int, block: List[Str]}

## Determine the edits required for every prerelease publishing job; null means manual review.
export pure edits(source: Str) -> List[Edit]? {
  let lines = normalized(source)
  let clean = normalized(uncommented(lines).join("\n"))
  let ranges = jobs(clean)
  var published = false
  let result: List[Edit] = collect {
    for job in ranges {
      let content = clean[job.start..job.end].join("\n")
      let publishing = prerelease_command.matches(content) or (rx"(?iu)\bsoftprops/action-gh-release\b".matches(content) and rx"(?imu)^\s*prerelease\s*:\s*true\b".matches(
        content,
      ))
      continue unless publishing
      published = true
      let matches = prerelease_command.find(content)
      return null when matches.is_empty()
      let prefix = content[..byte_to_char(content, matches[0].start)]
      let create_line = job.start + prefix.split("\n").len() - 1
      var step = -1
      var cursor = create_line
      while cursor > job.start {
        let line = clean[cursor]
        if line[indentation(line)..].starts_with("- ") and indentation(line) <= indentation(clean[create_line]) {
          step = cursor
          break
        }

        cursor -= 1
      }

      return null when step < 0
      let indent = indentation(clean[step])
      let end = step_end(lines, step, job.end, indent)
      let note_key = rx"(?u)^ *-\s+name:\s*Write release notes\s*$"
      let notes = [index for index in range(job.start, job.end) if note_key.matches(clean[index])]
      let blocks = [Edit(start:, end: step_end(lines, start, job.end, indent), block: []) for start in notes]
      let has_flag = notes_flag in clean[step..end].join("\n")
      if has_flag and blocks.len() == 1 and blocks[0].end <= step and trim_tail(lines[blocks[0].start..blocks[0].end]) == rendered_notes(
        indent,
      ) {
        continue
      }

      var create_block = lines[step..end]
      if ! has_flag {
        var changed = false
        for index in range(create_line - step, create_block.len()) {
          let flag = rx"(?u)(?<!\S)--prerelease\b"
          let flags = flag.find(clean[step + index])
          continue when flags.is_empty()
          let actual = flag.find(create_block[index])
          return null when actual.is_empty()
          let start = byte_to_char(create_block[index], actual[0].start)
          let finish = byte_to_char(create_block[index], actual[0].end)
          create_block[index] = create_block[index][..start] + "--prerelease " + notes_flag + create_block[index][finish..]
          changed = true
          break
        }

        return null unless changed
      }

      yield @blocks
      yield Edit(start: step, end:, block: [@rendered_notes(indent), "", @trim_tail(create_block)])
    }
  }
  if published { result } else { null }
}

pure edit_key(edit: Edit) -> Str {
  let start = f"0000000000{edit.start}"
  let end = f"0000000000{edit.end}"
  start[start.count_chars() - 10..] + end[end.count_chars() - 10..] + edit.block.join("\0")
}

## Apply previously validated edits with Python's whitespace handling.
export pure apply_edits(source: Str, changes: List[Edit]) -> Str {
  var lines = normalized(source)
  let sorted = changes |> sort-by(edit_key) |> collect()
  for index in range(sorted.len()) {
    let edit = sorted[sorted.len() - index - 1]
    let before = trim_tail(lines[..edit.start])
    var after = lines[edit.end..]
    while ! after.is_empty() and after[0].trim() == "" { after = after[1..] }
    let middle = if edit.block.is_empty() { before } else { [@before, "", @edit.block] }
    lines = if after.is_empty() { middle } else { [@middle, "", @after] }
  }

  lines.join("\n") + "\n"
}

## Report binary prerelease workflows needing canonical changelog notes.
export proc check(root: Path, repository: Str, private: Bool) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let files = workflows.files(root, repository, "binary-release-notes", false)?
  var findings = files.problems
  var sources: Map[Str, Str] = {}
  for file in files.paths {
    let text = (root / file).read_text()
    if let Err(problem) = text {
      findings += [
        finding.finding(
          repository,
          "binary-release-notes",
          file,
          f"cannot read workflow: {problem.message}",
          "operational",
        ),
      ]
      continue
    }

    sources = sources.set(file, text?)
  }

  for file in files.paths {
    guard let source = sources.get(file) else { continue }
    let clean = uncommented(normalized(source)).join("\n")
    continue unless release_contract.release_kind(root, clean)? == "binary"
    let changes = edits(source)
    continue when changes == []
    let message = "binary prerelease must publish the commit changelog since the previous release: run the shared 'Write release notes' step before gh release create and pass " + notes_flag
    findings += [finding.finding(repository, "binary-release-notes", file, message, "violation", changes != null)]
  }

  Ok(findings)
}

## Return proposed workflow rewrites without changing the checkout.
export proc plan(root: Path) [fs, error] -> Result[Map[Str, Str], Error] {
  let files = workflows.files(root, "", "binary-release-notes", false)?
  var output: Map[Str, Str] = {}
  for file in files.paths {
    guard let source = (root / file).read_text() else { continue }
    let clean = uncommented(normalized(source)).join("\n")
    continue unless release_contract.release_kind(root, clean)? == "binary"
    if let changes = edits(source) {
      if ! changes.is_empty() { output = output.set(file, apply_edits(source, changes)) }
    }
  }

  Ok(output)
}
