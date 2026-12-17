##! Binary prerelease target and archive standards.

use casefold
use finding
use fleet.intent
use workflows

const id = "binary-release-standard"
const prerelease = rx"(?u)(?im)\bgh\s+release\s+create\b[\s\S]*?(?:^|\s)--prerelease\b"
const action = rx"(?u)(?i)\bsoftprops/action-gh-release\b"
const action_pre = rx"(?u)(?im)^\s*prerelease\s*:\s*true\b"
const dispatch = rx"(?u)(?m)^\s*workflow_dispatch\s*:"
const release_tag = rx"(?u)(?i)release-(?:\$\{\{\s*github\.sha\s*\}\}|\$\{GITHUB_SHA\}|\$GITHUB_SHA\b)"
const target = rx"""(?u)(?i)(?:--target\s+['"]?\$\{?GITHUB_SHA\}?|target_commitish\s*:\s*\$\{\{\s*github\.sha\s*\}\})"""
const api_tag = rx"""(?u)(?i)gh\s+api\s+["']?repos/\$REPOSITORY/git/refs["']?\s+-f\s+["']?ref=refs/tags/\$RELEASE_TAG["']?\s+-f\s+["']?sha=\$GITHUB_SHA"""
const triples = rx"(?u)\b(aarch64-apple-darwin|x86_64-apple-darwin|(?:x86_64|aarch64)(?:-unknown)?-linux-(?:musl|gnu(?:eabihf)?))\b"
const tar = "tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cJf \"dist/archives/$(basename \"$file\").tar.xz\" -C \"$(dirname \"$file\")\" \"$(basename \"$file\")\""
const tar_executable = "tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0755 -cJf \"dist/archives/$(basename \"$file\").tar.xz\" -C \"$(dirname \"$file\")\" \"$(basename \"$file\")\""
const old_upload = "dist/zips/*.zip dist/zips/SHA256SUMS"
const new_upload = "dist/archives/*.tar.xz dist/archives/SHA256SUMS"

type Source = {file: Str, text: Str}

type Sources = {files: List[Source], problems: List[finding.Finding]}

type Job = {start: Int, end: Int}

pure has_prerelease(source: Str) -> Bool {
  prerelease.matches(source) or (action.matches(source) and action_pre.matches(source))
}

pure clean(source: Str) -> Str { [line for line in source.split("\n") if ! line.trim().starts_with("#")].join("\n") }

pure normalized(source: Str) -> Str { source.replace("\r\n", with: "\n").replace("\r", with: "\n") }

pure violation(repository: Str, file: Str, message: Str, fixable = false) -> finding.Finding {
  finding.finding(repository, id, file, message, fixable:)
}

proc sources(root: Path, repository: Str) -> Result[Sources] {
  let found = workflows.files(root, repository, id, false)?
  var problems = found.problems
  var result = []
  for file in found.paths {
    let source = (root / file).read_text()
    if let Ok(text) = source {
      result += [{file, text: normalized(text)}]
    } else if let Err(problem) = source {
      problems += [finding.finding(repository, id, file, f"cannot read workflow: {problem.message}", "operational")]
    }
  }

  Ok({files: result, problems})
}

pure remove_smoke(source: Str) -> Str {
  let lines = source.split("\n")
  let marker = rx"(?u)^( *)-\s+name:\s*Verify Linux ELF artifacts are fully static\s*$"
  for start, line in lines {
    let parts = marker.captures(line)
    continue when parts.is_empty()
    let indent = parts[1].count_chars()
    var end = start + 1
    while end < lines.len() {
      let item = lines[end]
      let spaces = rx"^ *".find(item)[0].text.count_chars()
      break when item.trim() != "" and spaces == indent and item.trim().starts_with("-")
      end += 1
    }

    return (lines[..start] + lines[end..]).join("\n")
  }

  source
}

pure job_ranges(source: Str) -> List[Job] {
  let lines = source.split("\n")
  var jobs = -1
  for index, line in lines {
    if rx"(?u)^jobs:\s*$".matches(line) {
      jobs = index
      break
    }
  }

  return [] when jobs < 0
  var end = lines.len()
  for index in range(jobs + 1, lines.len()) {
    let line = lines[index]
    if line != "" and ! line.starts_with(" ") and ! line.starts_with("\t") and ! line.starts_with("#") {
      end = index
      break
    }
  }

  var starts = [index for index in range(jobs + 1, end) if rx"(?u)^  [A-Za-z0-9_-]+:\s*$".matches(lines[index])]
  collect {
    for pos, index in starts {
      yield Job(start: index, end: if pos + 1 < starts.len() { starts[pos + 1] } else { end })
    }
  }
}

pure occurrences(source: Str, word: Str) -> Int { source.split(word).len() - 1 }

pure executable_fix(source: Str) -> Str? {
  if occurrences(source, tar) != 1 { null } else { source.replace(tar, with: tar_executable) }
}

pure archive_fix(source: Str) -> Str? {
  return null unless occurrences(source, "dist/zips/") == 3 and occurrences(source, old_upload) == 1
  return null unless rx"(?u)gh\s+release\s+create[^\n]*dist/zips/\*\.zip dist/zips/SHA256SUMS".matches(source)
  let lines = source.split("\n")
  let marker = rx"^( +)mkdir dist/zips$"
  var starts = []
  var ends = []
  var blocks = []
  for index, line in lines {
    let groups = marker.captures(line)
    continue when groups.is_empty()
    let indent = groups[1]
    continue unless index + 2 < lines.len() and lines[index + 1] == indent + "for file in \\"
    var next = index + 2
    let members = collect {
      while next < lines.len() and lines[next].starts_with(indent + "  dist/") {
        yield lines[next]
        next += 1
      }
    }
    continue when members.is_empty() or next + 4 >= lines.len()
    let zip_line = indent + "  zip -9 --junk-paths \"dist/zips/$(basename \"$file\").zip\" \"$file\""
    continue unless lines[next] == zip_line and lines[next + 1] == indent + "done" and lines[next + 2] == indent + "cd dist/zips" and lines[next + 3] == indent + "sha256sum *.zip | LC_ALL=C sort -k2 > SHA256SUMS" and lines[next + 4] == indent + "sha256sum -c SHA256SUMS"
    starts += [index]
    ends += [next + 5]
    blocks += [
      [
        indent + "mkdir dist/archives",
        indent + "for file in \\",
        @members,
        indent + "  " + tar_executable,
        indent + "done",
        indent + "cd dist/archives",
        indent + "sha256sum *.tar.xz | LC_ALL=C sort -k2 > SHA256SUMS",
        indent + "sha256sum -c SHA256SUMS",
      ],
    ]
  }

  return null unless starts.len() == 1
  let publish_job = [
    job
    for job in job_ranges(source)
    if starts[0] >= job.start and starts[0] < job.end and has_prerelease(clean(lines[job.start..job.end].join("\n"))) and rx"(?m)^    runs-on: ubuntu-".matches(
      lines[job.start..job.end].join("\n"),
    )
  ]
  return null when publish_job.is_empty()
  [@lines[..starts[0]], @blocks[0], @lines[ends[0]..]].join("\n").replace(old_upload, with: new_upload)
}

pure target_findings(
  repository: Str,
  file: Str,
  source: Str,
  tags: List[Str],
  policy: intent.Object,
) -> Result[List[finding.Finding]] {
  let content = remove_smoke(source)
  let lowered = casefold.fold(content)
  let forbidden = intent.field(policy, "forbidden_target_markers").require(List[Str])?
  let markers = intent.sorted(set.from([marker for marker in forbidden if marker in lowered]).to_list())
  if ! markers.is_empty() {
    return Ok(
      [
        violation(
          repository,
          file,
          "binary prerelease targets must be musl or Apple silicon; remove glibc markers: " + markers.join(", "),
        ),
      ],
    )
  }

  let found = intent.sorted(set.from([item.text.lower() for item in triples.find(content)]).to_list())
  let display = if found.is_empty() { "no release targets" } else { found.join(", ") }
  if "macos" in tags and "linux" not in tags {
    let expected = intent.sorted(intent.field(policy, "macos_targets").require()?)
    return Ok([]) when found == expected
    return Ok(
      [
        violation(
          repository,
          file,
          "macOS-only binary prerelease must build exactly " + expected.join(", ") + "; found: " + display,
        ),
      ],
    )
  }

  if "linux" in tags and "macos" not in tags {
    let expected = intent.sorted(intent.field(policy, "linux_arches").require()?)
    let arches = intent.sorted(set.from([item.split("-")[0] for item in found]).to_list())
    let suffix = intent.field(policy, "linux_musl_suffix").require(Str)?
    if ! found.is_empty() and arches == expected and [item for item in found if ! item.ends_with(suffix) or "darwin" in item].is_empty() {
      return Ok([])
    }

    return Ok(
      [
        violation(
          repository,
          file,
          "Linux-only binary prerelease must build the musl targets for " + expected.join(", ") + " with no darwin or glibc targets; found: " + display,
        ),
      ],
    )
  }

  let expected = intent.sorted(intent.field(policy, "portable_targets").require()?)
  if found == expected {
    Ok([])
  } else {
    Ok(
      [
        violation(
          repository,
          file,
          "portable binary prerelease must build exactly " + expected.join(", ") + " with no glibc targets; found: " + display,
        ),
      ],
    )
  }
}

pure format_findings(repository: Str, file: Str, source: Str) -> List[finding.Finding] {
  let rows = collect {
    if ! dispatch.matches(source) {
      yield violation(repository, file, "binary prerelease must run on workflow_dispatch like ish")
    }

    if ! release_tag.matches(source) {
      yield violation(
        repository,
        file,
        r"binary prerelease must publish under a release-${{ github.sha }} tag like ish",
      )
    }

    if ! target.matches(source) and ! api_tag.matches(source) {
      yield violation(repository, file, "binary prerelease must target the triggering commit like ish")
    }

    if ! rx"(?u)(?i)\.tar\.xz\b".matches(source) or ! ("SHA256SUMS" in source) {
      yield violation(
        repository,
        file,
        "binary prerelease must publish per-platform .tar.xz archives with a verified SHA256SUMS file like ish",
        archive_fix(source) != null,
      )
    }

    if tar in source {
      yield violation(
        repository,
        file,
        "binary prerelease archives must store executable binaries (tar --mode=0755) like ish",
        executable_fix(source) != null,
      )
    }

    if ! api_tag.matches(source) or ! rx"(?u)(?i)--verify-tag\b".matches(source) {
      yield violation(
        repository,
        file,
        "binary prerelease must create the release tag at the triggering commit through the GitHub API and pass --verify-tag to gh release create like ish",
      )
    }

    if ! rx"(?i)default_branch".matches(source) or ! rx"(?i)refs/heads/".matches(source) {
      yield violation(
        repository,
        file,
        "binary prerelease must refuse dispatches off the default branch with an ish-style preflight ref check",
      )
    }
  }
  rows
}

## Report target and archive standard violations for public, non-fork prereleases.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
  policy: intent.Object,
) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private or "fork" in tags
  let found = sources(root, repository)?
  var rows = found.problems
  for item in found.files {
    let source = clean(item.text)
    continue unless has_prerelease(source)
    rows += target_findings(repository, item.file, source, tags, policy)?
    rows += format_findings(repository, item.file, source)
  }

  Ok(rows)
}

## Prepare a source-preserving repair only for recognized archive templates.
export proc plan(root: Path, tags: List[Str], private: Bool) [fs, error] -> Result[Map[Str, Str], Error] {
  return Ok({}) when private or "fork" in tags
  let found = sources(root, "")?
  var result: Map[Str, Str] = {}
  for item in found.files {
    continue unless has_prerelease(clean(item.text))
    var updated = archive_fix(item.text) ?? item.text
    updated = executable_fix(updated) ?? updated
    if updated != item.text { result = result.set(item.file, updated) }
  }

  Ok(result)
}
