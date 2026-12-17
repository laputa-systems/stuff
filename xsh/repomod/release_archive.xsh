##! Enforce tar.xz for published release archives.

use finding
use fleet.intent
use workflows

const id = "release-archive-format"
const policy_file = "fleet/policy/release-policy.toml"
const publish = rx"(?u)(?i)\bgh\s+release\s+(?:create|upload)\b|softprops/action-gh-release|cargo-dist|\bdist\s+(?:plan|build|host)\b"
const scripts = rx"(?u)(?:\./)?((?:scripts|tools)/[\w./-]+(?:\.(?:sh|py)|/make-archive))\b"
const make = rx"(?u)\bmake\s+([\w-]+)"
const called = rx"(?u)uses:\s*\./(\.github/workflows/[\w.-]+\.ya?ml)"
const asset = rx"""(?u)(?i)([^\s"'`(),]+\.(?:zip|tar\.gz|tar\.zst|tgz|tar))(?:[^\w.]|$)"""
const tar = rx"(?u)(?:^|[^.\w/-])tar\b[^\n]*(?:--create\b|\s-?[a-zA-Z]*c[a-zA-Z]*\b)"
const zip = rx"""(?u)(?:^|[^.\w/-])zip\s+|\bditto\s+[^\n]*-c\b[^\n]*-k\b|\bzipfile\.ZipFile\s*\([^\n]*[,=]\s*['"](?:w|x|a)['"]|\b(?:tools/)?make-archive\b"""
const py_tar = rx"""(?u)\btarfile\.open\s*\([^\n]*[,=]\s*['"]w(?::[^'"]*)?['"]"""
const install = rx"(?u)\b(?:apk\s+add|apt(?:-get)?\s+install|brew\s+install|dnf\s+install)\b"
const tar_output = rx"(?u)\btar\b[^\n]*\s-?[a-zA-Z]*f[a-zA-Z]*\b|\|\s*gzip\b"
const standard = rx"(?u)(?:\.tar\.xz|\bcJf\b|\b-cJf\b|\|\s*xz\b|w:xz)"
const gh_release = rx"(?u)\bgh\s+release\s+(?:create|upload)\b"

type Source = {path: Str, text: Str}

pure glob_regex(pattern: Str, path_mode: Bool) -> Str {
  let chars = [ch for ch in pattern]
  var output = "^"
  var i = 0
  while i < chars.len() {
    let ch = chars[i]
    if ch == "*" {
      if path_mode and i + 1 < chars.len() and chars[i + 1] == "*" {
        if i + 2 < chars.len() and chars[i + 2] == "/" {
          output += "(?:.*/)?"
          i += 2
        } else {
          output += ".*"
          i += 1
        }
      } else {
        output += if path_mode { "[^/]*" } else { ".*" }
      }
    } else if ch == "?" {
      output += if path_mode { "[^/]" } else { "." }
    } else if ch == "[" {
      var j = i + 1
      while j < chars.len() and chars[j] != "]" { j += 1 }
      if j < chars.len() {
        var group = chars[i + 1..j].join("")
        if group.starts_with("!") { group = "^" + group[1..] }
        output += "[" + group + "]"
        i = j
      } else {
        output += "\\["
      }
    } else {
      if ch in [".", "+", "(", ")", "{", "}", "|", "^", "$", "\\"] { output += "\\" }
      output += ch
    }

    i += 1
  }

  output + "$"
}

pure glob(pattern: Str, value: Str, path_mode: Bool) -> Result[Bool] {
  let expression = regex.compile(glob_regex(pattern, path_mode))?
  Ok(expression.matches(value))
}

proc read(root: Path, relative: Str) -> Str? {
  let parts = relative.split("/")
  var current = root
  for part in parts {
    continue when part in ["", "."]
    return null when part == ".."
    current = current / part
    return null when current.is_symlink() ?? false
  }

  if let Ok(text) = current.read_text() { text } else { null }
}

pure exemption(archive: intent.Object, repository: Str, name: Str) -> Result[Bool] {
  let values = intent.field(archive, "exemptions").require(List[intent.Object])?
  for row in values {
    let repo = intent.field(row, "repository").require(Str)?
    let pattern = intent.field(row, "pattern").require(Str)?
    if glob(repo, repository, false) and glob(pattern, name.split("/")[-1], false) { return Ok(true) }
  }

  Ok(false)
}

pure diagnostic(repository: Str, path: Str, message: Str, line: Int, severity = "error") -> finding.Finding {
  finding.Finding(
    repository:,
    rule: id,
    file: path,
    message:,
    severity:,
    fixable: false,
    kind: "violation",
    line:,
    column: null,
    code: null,
  )
}

pure check_source(repository: Str, source: Source, archive: intent.Object) -> Result[List[finding.Finding]] {
  var result = []
  var upload = false
  var command = false
  var continuation = ""
  var start = 0
  for index, raw in source.text.split("\n") {
    let line = if continuation != "" { continuation + " " + raw.trim() } else { raw }
    if continuation == "" { start = index + 1 }
    let right = rx"(?u)\s+$".replace(line, with: "")
    if right.ends_with("\\") {
      continuation = right[..right.count_chars() - 1]
      continue
    }

    continuation = ""
    let stripped = line.trim()
    continue when stripped == "" or stripped.starts_with("#")
    if rx"(?u)-\s+(?:name|uses|run):".matches(line) {
      upload = rx"(?u)(?:upload-artifact|action-gh-release)".matches(line)
      command = false
    }

    if rx"(?u)(?:upload-artifact|action-gh-release)@".matches(line) { upload = true }
    if gh_release.matches(line) { command = true }
    let match_asset = asset.captures(line)
    let asset_name = if match_asset.is_empty() { "" } else { match_asset[1] }
    let makes_tar = py_tar.matches(line) or (tar.matches(line) and ! install.matches(line) and (asset_name != "" or tar_output.matches(
      line,
    )))
    if zip.matches(line) or (makes_tar and ! standard.matches(line)) or (asset_name != "" and (upload or command)) {
      if asset_name == "" or ! exemption(archive, repository, asset_name) {
        result = [
          @result,
          diagnostic(repository, source.path.split(":")[0], f"release archive must be tar.xz: {stripped}", start),
        ]
      }
    }

    if command { command = false }
  }

  Ok(result)
}

pure record(rows: List[Source], path: Str) -> Bool { ! [row for row in rows if row.path == path].is_empty() }

proc collect(root: Path, initial: List[Source], available: List[Source]) -> Result[List[Source]] {
  var sources = initial
  var pending = initial
  var targets: Set[Str] = set.empty()
  while ! pending.is_empty() {
    let current = pending[-1]
    pending = pending[..pending.len() - 1]
    for hit in called.find(current.text) {
      let name = called.captures(hit.text)[1]
      if ! record(sources, name) {
        for candidate in available {
          if candidate.path == name {
            sources = [@sources, candidate]
            pending = [@pending, candidate]
            break
          }
        }
      }
    }

    for hit in scripts.find(current.text) {
      let name = scripts.captures(hit.text)[1]
      continue when ".." in name.split("/") or record(sources, name)
      if let text = read(root, name) {
        let next = Source(path: name, text:)
        sources = [@sources, next]
        pending = [@pending, next]
      }
    }

    if let content = read(root, "Makefile") {
      let lines = content.split("\n")
      for hit in make.find(current.text) {
        let name = make.captures(hit.text)[1]
        continue when name in targets
        targets = targets.add(name)
        for index, line in lines {
          let label = line.split(":")[0].trim()
          continue unless label == name and line.starts_with(name) and ":" in line
          var end = index + 1
          while end < lines.len() and (lines[end].starts_with("\t") or lines[end].trim() == "") { end += 1 }
          let padding = ["" for _ in range(index + 1)].join("\n")
          let next = Source(path: f"Makefile:{name}", text: padding + lines[index..end].join("\n"))
          sources = [@sources, next]
          pending = [@pending, next]
          break
        }
      }
    }
  }

  Ok(sources)
}

proc dist_findings(root: Path, repository: Str) -> List[finding.Finding] {
  var results = []
  for path in ["dist-workspace.toml", "dist.toml", "Cargo.toml"] {
    guard let text = read(root, path) else { continue }
    guard let parsed = codec.decode("toml", text) else { continue }
    guard let doc = parsed.require(intent.Object) else { continue }
    let dist = if path == "Cargo.toml" {
      let workspace = intent.object_at(doc, "workspace") ?? {}
      let metadata = intent.object_at(workspace, "metadata") ?? {}
      intent.object_at(metadata, "dist") ?? {}
    } else {
      intent.object_at(doc, "dist") ?? {}
    }
    let exists = if path == "Cargo.toml" {
      let workspace = intent.object_at(doc, "workspace") ?? {}
      let metadata = intent.object_at(workspace, "metadata") ?? {}
      "dist" in metadata
    } else {
      "dist" in doc
    }
    continue unless exists
    let value = intent.field(dist, "unix-archive")
    if let Ok(format) = value.require(Str) {
      if format != ".tar.xz" {
        var section = 1
        var line = 0
        for index, text_line in text.split("\n") {
          if text_line.trim() in ["[dist]", "[workspace.metadata.dist]"] and section == 1 { section = index + 1 }
          if "unix-archive" in text_line and line == 0 { line = index + 1 }
        }

        results = [
          @results,
          diagnostic(repository, path, f"cargo-dist unix-archive is {format}", if line == 0 { section } else { line }),
        ]
      }
    }
  }

  results
}

pure apply_exemptions(
  repository: Str,
  archive: intent.Object,
  findings: List[finding.Finding],
) -> Result[List[finding.Finding]] {
  let all: List[intent.Object] = if "path_exemptions" in archive {
    intent.field(archive, "path_exemptions").require()?
  } else {
    []
  }
  let selected = [
    row
    for row in all
    if (intent.field(row, "repository").require(Str) ?? "").lower() == repository.lower()
  ]
  var counts = [0 for _ in selected]
  var output = []
  for item in findings {
    var matched = -1
    if item.kind == "violation" and item.file != null {
      for index, row in selected {
        let paths = intent.field(row, "paths").require(List[Str])?
        var covered = false
        for pattern in paths {
          if glob(pattern, item.file, true) {
            covered = true
            break
          }
        }

        if covered {
          matched = index
          break
        }
      }
    }

    if matched < 0 {
      output = [@output, item]
    } else {
      counts = [if index == matched { counts[index] + 1 } else { counts[index] } for index in range(counts.len())]
    }
  }

  for index, row in selected {
    let scope = intent.field(row, "paths").require(List[Str])?.join(", ")
    let reason = intent.field(row, "reason").require(Str)?.trim()
    let count = counts[index]
    let noun = if count == 1 { "finding" } else { "findings" }
    let message = if count > 0 {
      f"{count} {noun} exempted under {scope}: {reason}"
    } else {
      f"stale exemption under {scope}: it exempts no finding; remove it ({reason})"
    }
    output = [
      @output,
      finding.Finding(
        repository:,
        rule: id,
        file: policy_file,
        message:,
        severity: if count > 0 {
          "info"
        } else {
          "warning"
        },
        fixable: false,
        kind: "violation",
        line: null,
        column: null,
        code: null,
      ),
    ]
  }

  Ok(output)
}

## Check a checkout against supplied release policy, including scoped exemptions.
export proc check_with_policy(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
  policy: intent.Object,
) [fs, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let archive = intent.object_at(policy, "archive")?
  let found = workflows.files(root, repository, id, "fork" in tags)?
  var findings = found.problems
  var available = []
  for path in found.paths {
    let source = (root / path).read_text()
    if let Ok(text) = source {
      available = [@available, Source(path:, text:)]
    } else if let Err(problem) = source {
      findings = [
        @findings,
        finding.finding(repository, id, path, f"cannot read workflow: {problem.message}", "operational"),
      ]
    }
  }

  let releases = [source for source in available if publish.matches(source.text)]
  if ! releases.is_empty() {
    for source in collect(root, releases, available)? {
      findings = findings + check_source(repository, source, archive)?
    }

    if ! [source for source in releases if "cargo-dist" in source.text or "dist plan" in source.text].is_empty() {
      findings = findings + dist_findings(root, repository)
    }
  }

  apply_exemptions(repository, archive, findings)
}

pure validate_archive(policy: intent.Object) -> Result[Unit] {
  let archive = intent.object_at(policy, "archive")?
  fail "release-policy.toml has an invalid archive contract" unless intent.field(archive, "format") is "tar.xz"
  let exemptions = intent.field(archive, "exemptions").require(List[intent.Object])?
  for item in exemptions {
    for field in ["repository", "pattern", "reason"] {
      let value = intent.field(item, field).require(Str)?
      fail "release-policy.toml has an invalid archive contract" when value == ""
    }
  }

  let paths: List[intent.Object] = if "path_exemptions" in archive {
    intent.field(archive, "path_exemptions").require()?
  } else {
    []
  }
  for item in paths {
    let name = intent.field(item, "repository").require(Str)?
    let pieces = name.split("/")
    let reason = intent.field(item, "reason").require(Str)?
    let patterns = intent.field(item, "paths").require(List[Str])?
    fail "release-policy.toml has invalid archive path exemptions" when item.keys().len() != 3 or pieces.len() != 2 or pieces[0] == "" or pieces[1] == "" or reason.trim() == "" or patterns.is_empty() or ! [pattern for pattern in patterns if pattern == "" or pattern.starts_with(
      "/",
    )].is_empty()
  }

  Ok()
}

## Enforce the fleet release archive policy for one repository.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
) [fs, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = codec.read("toml", catalog.parent() / "policy/release-policy.toml")?.require(intent.Object)?
  validate_archive(policy)
  check_with_policy(root, repository, tags, private, policy)
}
