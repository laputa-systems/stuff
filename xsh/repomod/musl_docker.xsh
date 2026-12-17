##! Dockerfile analysis and source-preserving plans for the musl toolchain.
use alpine_repository as alpine
use casefold
use finding
use musl_policy as policy

## A source edit with half-open character offsets.
export type Edit = {start: Int, end: Int, replacement: Str}

## Findings and safe source edits for a Dockerfile.
export type Analysis = {findings: List[finding.Finding], edits: List[Edit]}

## Parsed Docker image reference.
export type ImageParts = {repository: Str, tag: Str?, digest: Str?}

## Package validation result and approved version, when available.
export type PackageFinding = {finding: finding.Finding?, expected: Str?}

type Stage = {channel: Str?, exempt: Bool}

type StageResult = {stage: Stage, findings: List[finding.Finding], edits: List[Edit]}

type PackageSite = {stage: Stage?, token: alpine.ShellToken, line: alpine.LogicalLine, offset: Int}

type Resolved = {stage: Stage, token: alpine.ShellToken, line: alpine.LogicalLine}

type Default = {value: Str, span: List[Int]?}

pure violation(
  repository: Str,
  file: Str?,
  message: Str,
  line: Int? = null,
  fixable = false,
  severity = "error",
) -> finding.Finding {
  finding.Finding(
    repository:,
    rule: "linux-musl-toolchain",
    file:,
    message:,
    severity:,
    fixable:,
    kind: "violation",
    line:,
    column: null,
    code: null,
  )
}

## Split an image into repository, optional tag and optional digest.
export pure split_image(image: Str) -> ImageParts {
  let pieces = image.split("@")
  let raw = pieces[0]
  let digest = if pieces.len() > 1 { pieces[1..].join("@") } else { null }
  let last = raw.split("/")[-1]
  if ":" in last {
    let parts = raw.split(":")
    return ImageParts(repository: parts[..parts.len() - 1].join(":"), tag: parts[-1], digest:)
  }

  ImageParts(repository: raw, tag: null, digest:)
}

## Lowercase basename of an image repository.
export pure repository_name(repository: Str) -> Str { casefold.fold(repository.split("/")[-1]) }

## Identify stock Alpine edge references.
export pure is_alpine_edge(image: Str) -> Bool {
  let parts = split_image(image)
  repository_name(parts.repository) == "alpine" and parts.tag == "edge"
}

## Create the warning used for stock Alpine images and adapter locks.
export pure stock_finding(
  repository: Str,
  fleet_base: policy.Image,
  file: Str,
  image: Str,
  line: Int? = null,
) -> finding.Finding {
  let row = violation(
    repository,
    file,
    f"stock Alpine base {image} ships libssl3 and libcrypto3, which its apk-tools links; start from the fleet Alpine root {fleet_base.reference}@{fleet_base.digest} or the canonical musl image",
    line:,
    severity: "warning",
  )
  {...row, code: "stock-alpine"}
}

## Apply repository-scoped stock Alpine exemptions and report stale entries.
export pure apply_stock_exemptions(
  repository: Str,
  findings: List[finding.Finding],
  exemptions: List[policy.StockAlpineExemption],
) -> List[finding.Finding] {
  let own = [item for item in exemptions if casefold.fold(item.repository) == casefold.fold(repository)]
  var counts = [0 for _ in own]
  let kept: List[finding.Finding] = collect {
    for row in findings {
      var matched = null
      if row.code == "stock-alpine" and row.file != null {
        for index in range(own.len()) {
          if row.file in own[index].paths {
            matched = index
            break
          }
        }
      }

      if let index = matched {
        counts[index] += 1
      } else if row.code == "stock-alpine" {
        yield {...row, code: null}
      } else {
        yield row
      }
    }

    for index in range(own.len()) {
      let scope = own[index].paths.join(", ")
      let reason = own[index].reason
      let count = counts[index]
      if count > 0 {
        let noun = if count == 1 { "finding" } else { "findings" }
        yield violation(
          repository,
          "fleet/policy/musl-toolchain.toml",
          f"{count} stock Alpine {noun} exempted under {scope}: {reason}",
          severity: "info",
        )
      } else {
        yield violation(
          repository,
          "fleet/policy/musl-toolchain.toml",
          f"stale stock Alpine exemption under {scope}: it exempts no finding; remove it ({reason})",
          severity: "warning",
        )
      }
    }
  }
  kept
}

pure package_parts(token: alpine.ShellToken) -> List[Str] { token.text.split("=") }

## Check an APK package pin and return its approved version where fixable.
export pure package_finding(
  repository: Str,
  lock: policy.Lock,
  file: Str,
  line: Int,
  token: alpine.ShellToken,
  channel: Str?,
  require_table: Bool,
  live: Bool,
) -> Result[PackageFinding, Error] {
  let parts = package_parts(token)
  let name = parts[0]
  let version = if parts.len() > 1 { parts[1..].join("=") } else { null }
  if channel == null {
    guard version != null else {
      return Ok(
        PackageFinding(
          finding: violation(repository, file, f"package {name} must be pinned as name=version", line:),
          expected: null,
        ),
      )
    }
    return Ok(PackageFinding(finding: null, expected: null))
  }

  let selected = policy.channel(lock, channel)?
  let x86: Str? = if let Ok(value) = (selected.packages.get("x86_64") ?? {}).get(name) { value } else { null }
  let arm: Str? = if let Ok(value) = (selected.packages.get("aarch64") ?? {}).get(name) { value } else { null }
  if x86 == null and arm == null {
    guard require_table else {
      guard version != null else {
        return Ok(
          PackageFinding(
            finding: violation(repository, file, f"package {name} must be pinned as name=version", line:),
            expected: null,
          ),
        )
      }
      return Ok(PackageFinding(finding: null, expected: null))
    }
    return Ok(
      PackageFinding(
        finding: violation(repository, file, f"package {name} is not in musl-toolchain.toml; add its approved version", line:),
        expected: null,
      ),
    )
  }

  if x86 != arm {
    if "$" in token.text and version in [x86, arm] { return Ok(PackageFinding(finding: null, expected: null)) }
    return Ok(
      PackageFinding(
        finding: violation(
          repository,
          file,
          f"package {name} has different approved versions per architecture; use an architecture-conditional ARG",
          line:,
        ),
        expected: null,
      ),
    )
  }

  let expected = x86 ?? ""
  if version == null {
    return Ok(
      PackageFinding(
        finding: violation(repository, file, f"package {name} must be pinned as {name}={expected}", line:, fixable: live),
        expected:,
      ),
    )
  }

  if version != expected {
    return Ok(
      PackageFinding(
        finding: violation(repository, file, f"package {name}={version} is stale; use {name}={expected}", line:, fixable: live),
        expected:,
      ),
    )
  }

  Ok(PackageFinding(finding: null, expected:))
}

pure arch(platform: Str?) -> Str? {
  guard let value = platform else { return null }
  return null when value.starts_with("$")
  let parts = value.split("/")
  for index in range(parts.len()) {
    let part = parts[parts.len() - 1 - index]
    return "amd64" when part in ["amd64", "x86_64"]
    return "arm64" when part in ["arm64", "aarch64"]
  }

  null
}

pure digest_for(channel: policy.Channel, architecture: Str?) -> Str {
  if let name = architecture { channel.manifests.get(name) ?? channel.index_digest } else { channel.index_digest }
}

pure source_span(line: alpine.LogicalLine, start: Int, end: Int) -> List[Int]? { alpine.source_span(line, start, end) }

## Detect a command writing an edge repository URL to apk's repositories file.
export pure writes_edge_repository_file(text: Str, arguments: Map[Str, Str]) -> Bool {
  return false when ">" not in text
  let tokens = alpine.shell_tokens(text, split_redirects: true)
  var edge = false
  var writes = false
  for index in range(tokens.len()) {
    let token = tokens[index]
    if token.separator {
      edge = false
      writes = false
      continue
    }

    let raw = text[token.start..token.end]
    break when raw.starts_with("#")
    let value = if raw.starts_with("'") and raw.ends_with("'") {
      token.text
    } else {
      alpine.expand(token.text, arguments)
    }
    edge = edge or "/alpine/edge/" in value
    if raw in [">", ">>"] and index + 1 < tokens.len() {
      writes = writes or tokens[index + 1].text == "/etc/apk/repositories"
    }

    return true when edge and writes
  }

  false
}

pure stage_check(
  repository: Str,
  lock: policy.Lock,
  file: Str,
  line: alpine.LogicalLine,
  token: Str,
  platform: Str?,
  arguments: Map[Str, Str],
  defaults: Map[Str, Default],
  adapter: policy.Adapter?,
  owned_image: policy.Image?,
  span: List[Int]?,
) -> Result[StageResult, Error] {
  let image = alpine.expand(token, arguments)
  var location = span
  var rows: List[finding.Finding] = []
  var edits: List[Edit] = []
  let no = Stage(null, false)
  if "$" in image {
    rows += [violation(repository, file, "base image uses an unresolved build argument", line: line.line)]
    return Ok(StageResult(stage: no, findings: rows, edits:))
  }

  let parsed = split_image(image)
  if let canonical = lock.image {
    if casefold.fold(parsed.repository) == casefold.fold(canonical.reference) {
      if "$" in token {
        let variable = rx"^\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))$".captures(token)
        let name = if variable.is_empty() { "" } else if variable[1] != "" { variable[1] } else { variable[2] }
        if let Ok(value) = defaults.get(name) {
          location = if value.value == image { value.span } else { null }
        } else {
          location = null
        }
      }

      if parsed.digest != canonical.digest {
        rows += [
          violation(
            repository,
            file,
            f"canonical builder image must use the approved digest {canonical.digest}",
            line: line.line,
            fixable: location != null,
          ),
        ]
        if let place = location {
          edits += [Edit(start: place[0], end: place[1], replacement: canonical.reference + "@" + canonical.digest)]
        }
      }

      return Ok(StageResult(stage: Stage(null, true), findings: rows, edits:))
    }
  }

  if let owned = owned_image {
    if parsed.repository == owned.reference and parsed.digest == owned.digest {
      return Ok(StageResult(stage: Stage(null, true), findings: rows, edits:))
    }
  }

  if let fleet = lock.alpine_image {
    if casefold.fold(parsed.repository) == casefold.fold(fleet.reference) {
      if parsed.digest != fleet.digest {
        rows += [
          violation(
            repository,
            file,
            f"fleet Alpine base must use the approved digest {fleet.digest}",
            line: line.line,
            fixable: location != null,
          ),
        ]
        if let place = location {
          edits += [Edit(start: place[0], end: place[1], replacement: fleet.reference + "@" + fleet.digest)]
        }
      }

      return Ok(StageResult(stage: Stage("stable", false), findings: rows, edits:))
    }
  }

  let name = repository_name(parsed.repository)
  if name != "alpine" {
    if name in ["debian", "ubuntu"] and (parsed.digest == null or ! rx"^sha256:[0-9a-f]{64}$".matches(parsed.digest)) {
      rows += [violation(repository, file, "Debian or Ubuntu host image must be digest-pinned", line: line.line)]
    } else if name != "scratch" {
      rows += [
        violation(
          repository,
          file,
          f"base image {parsed.repository} is not an approved Alpine base or the published canonical image",
          line: line.line,
        ),
      ]
    }

    return Ok(StageResult(stage: Stage(null, name == "scratch"), findings: rows, edits:))
  }

  let stable = policy.channel(lock, "stable")?
  if parsed.tag == "edge" {
    rows += [
      violation(
        repository,
        file,
        f"Alpine edge is not approved; move to the stable channel {stable.image}",
        line: line.line,
      ),
    ]
    return Ok(StageResult(stage: no, findings: rows, edits:))
  }

  if let fleet = lock.alpine_image { rows += [stock_finding(repository, fleet, file, image, line: line.line)] }
  var channel: Str? = if adapter != null { "stable" } else { null }
  if let tag = parsed.tag {
    if rx"(?u)^\d+\.\d+(?:\.\d+)?$".matches(tag) and tag.split(".")[..2] == stable.branch.split(".") {
      channel = "stable"
    }
  }

  if let digest = parsed.digest {
    guard rx"^sha256:[0-9a-f]{64}$".matches(digest) else {
      rows += [violation(repository, file, f"base digest is not a sha256 digest: {digest}", line: line.line)]
      return Ok(StageResult(stage: Stage(channel:, exempt: false), findings: rows, edits:))
    }
    if channel == null {
      for {key, value} in lock.channels {
        if digest_for(value, arch(platform)) == digest {
          channel = key
          break
        }
      }
    }
  }

  guard let selected = channel else {
    rows += [
      violation(repository, file, "Alpine base digest does not match the approved stable digest", line: line.line),
    ]
    return Ok(StageResult(stage: no, findings: rows, edits:))
  }
  let approved = policy.channel(lock, selected)?
  let expected = digest_for(approved, arch(platform))
  if parsed.digest != expected {
    rows += [
      violation(
        repository,
        file,
        f"Alpine base must use the approved {selected} digest {expected}",
        line: line.line,
        fixable: location != null,
      ),
    ]
    if let place = location {
      edits += [Edit(start: place[0], end: place[1], replacement: approved.image.split("@")[0] + "@" + expected)]
    }
  }

  Ok(StageResult(stage: Stage(channel:, exempt: false), findings: rows, edits:))
}

## Analyze one Dockerfile without reading or changing its checkout.
export pure analyze(
  repository: Str,
  lock: policy.Lock,
  relative: Str,
  source: Str,
  adapter: policy.Adapter?,
  require_table: Bool,
  approved_repositories: List[Str],
  owned_image: policy.Image?,
) -> Result[Analysis, Error] {
  let lines = alpine.logical_lines(source)
  let arguments = alpine.arg_values(lines)
  let from_pattern = rx"(?i)^\s*FROM\s+((?:--\S+\s+)*)(\S+)(?:\s+AS\s+(\S+))?\s*$"
  let prefix_pattern = rx"(?i)^\s*FROM\s+(?:--\S+\s+)*"
  let run_pattern = rx"(?i)^\s*RUN\b"
  let arg_pattern = rx"(?i)^\s*ARG\s+([A-Za-z_][A-Za-z0-9_]*)=(.*)\s*$"
  let global: List[alpine.LogicalLine] = collect {
    for line in lines {
      break when from_pattern.matches(line.text)
      yield line
    }
  }
  let image_arguments = alpine.arg_values(global)
  var defaults: Map[Str, Default] = {}
  for line in global {
    let parts = arg_pattern.captures(line.text)
    continue when parts.is_empty()
    var raw = parts[2].trim()
    if raw.count_chars() >= 2 and ((raw.starts_with("'") and raw.ends_with("'")) or (raw.starts_with("\"") and raw.ends_with(
      "\"",
    ))) {
      raw = raw[1..raw.count_chars() - 1]
    }

    continue when raw == ""
    let eq = line.text.find("=") ?? 0
    let suffix = line.text.byte_slice(eq + 1, line.text.byte_len())
    let offset = suffix.find(raw) ?? 0
    let begin = line.text.byte_slice(0, eq + 1 + offset).count_chars()
    defaults = defaults.set(parts[1], Default(raw, source_span(line, begin, begin + raw.count_chars())))
  }

  var findings: List[finding.Finding] = []
  var edits: List[Edit] = []
  var package_edits: List[Edit] = []
  var current: Stage? = null
  var named: Map[Str, Stage] = {}
  var packages: List[PackageSite] = []
  for line in lines {
    let parts = from_pattern.captures(line.text)
    if ! parts.is_empty() {
      let token = parts[2]
      let parent = casefold.fold(alpine.expand(token, image_arguments))
      if let Ok(previous) = named.get(parent) {
        current = previous
      } else {
        let prefix = prefix_pattern.find(line.text)[0]
        let begin = line.text.byte_slice(0, prefix.end).count_chars()
        let location = source_span(line, begin, begin + token.count_chars())
        let platform_parts = rx"--platform=(\S+)".captures(parts[1])
        let platform = if platform_parts.is_empty() { null } else { platform_parts[1] }
        let checked = stage_check(
          repository,
          lock,
          relative,
          line,
          token,
          platform,
          image_arguments,
          defaults,
          adapter,
          owned_image,
          location,
        )?
        current = checked.stage
        findings += checked.findings
        edits += checked.edits
      }

      if parts[3] != "" { if let value = current { named = named.set(casefold.fold(parts[3]), value) } }
      continue
    }

    let run_match = run_pattern.find(line.text)
    continue when run_match.is_empty()
    let offset = line.text.byte_slice(0, run_match[0].end).count_chars()
    let run_text = line.text[offset..]
    if writes_edge_repository_file(run_text, arguments) {
      findings += [
        violation(repository, relative, "Alpine edge is not approved in /etc/apk/repositories", line: line.line),
      ]
    }

    for command in alpine.apk_commands(run_text) {
      if adapter != null and adapter.kind == "cmake-build" and adapter.dockerfile == relative and command.arguments == [
        "--no-cache",
        "--no-scripts",
        "--repositories-file",
        "/dev/null",
        "/tmp/apks/*.apk",
      ] {
        continue
      }

      for url in command.repositories {
        if alpine.expand(url, arguments) not in approved_repositories {
          findings += [
            violation(repository, relative, f"apk add uses a non-approved repository: {url}", line: line.line),
          ]
        }
      }

      for token in command.packages { packages += [PackageSite(stage: current, token:, line:, offset:)] }
    }

    if rx"(?u)https?://\S+\.apk\b".matches(run_text) {
      findings += [violation(repository, relative, "musl builder must not install a direct .apk URL", line: line.line)]
    }
  }

  var resolved: List[Resolved] = []
  var file_fixable = true
  for item in packages {
    guard let stage = item.stage else { continue }
    continue when stage.exempt
    let expanded = alpine.expand(item.token.text, arguments)
    if "$" in expanded {
      findings += [
        violation(
          repository,
          relative,
          f"apk package token {item.token.text} uses an unresolved build argument",
          line: item.line.line,
        ),
      ]
      file_fixable = false
      continue
    }

    let raw = expanded.split("=")
    let name = raw[0]
    let version: Str? = if raw.len() > 1 { raw[1..].join("=") } else { null }
    if let channel = stage.channel {
      let selected = policy.channel(lock, channel)?
      let x86: Str? = if let Ok(v) = (selected.packages.get("x86_64") ?? {}).get(name) { v } else { null }
      let arm: Str? = if let Ok(v) = (selected.packages.get("aarch64") ?? {}).get(name) { v } else { null }
      if x86 == null and arm == null {
        if require_table or version == null { file_fixable = false }
      } else if x86 != arm and ! ("$" in item.token.text and version in [x86, arm]) {
        file_fixable = false
      }
    } else if version == null {
      file_fixable = false
    }

    let token = alpine.ShellToken(
      text: expanded,
      start: item.offset + item.token.start,
      end: item.offset + item.token.end,
      separator: false,
    )
    resolved += [Resolved(stage:, token:, line: item.line)]
  }

  for item in resolved {
    let check = package_finding(
      repository,
      lock,
      relative,
      item.line.line,
      item.token,
      item.stage.channel,
      require_table,
      file_fixable,
    )?
    if let row = check.finding { findings += [row] }
    if let expected = check.expected {
      if item.stage.channel != null {
        if let place = source_span(item.line, item.token.start, item.token.end) {
          package_edits += [
            Edit(start: place[0], end: place[1], replacement: package_parts(item.token)[0] + "=" + expected),
          ]
        }
      }
    }
  }

  if file_fixable { edits += package_edits }
  let lowered = casefold.fold(source)
  if "apt-get" in lowered { findings += [violation(repository, relative, "musl builder must not use apt-get")] }
  let gnu_source = if adapter != null and adapter.kind == "chromium-build" {
    source.replace("x86_64-unknown-linux-gnu", with: "")
  } else {
    source
  }
  if "unknown-linux-gnu" in gnu_source {
    findings += [violation(repository, relative, "musl builder must not build unknown-linux-gnu targets")]
  }

  let checksum = ! [marker for marker in ["sha256sum -c", "add --checksum=", "add --checksum "] if marker in lowered].is_empty()
  if "sh.rustup.rs" in source or "rustup/dist/" in source {
    findings += [
      violation(
        repository,
        relative,
        "musl builder must install rustup from the versioned archive URL, not an unverified installer",
      ),
    ]
  } else if ! checksum and ! [marker for marker in ["rustup/archive/", "llvm-prebuilt-musl", "mold-musl"] if marker in source].is_empty() {
    findings += [violation(repository, relative, "musl builder must verify every remote toolchain archive with sha256")]
  }

  let owner = (lock.owner_rebuilds.get(repository) ?? {}).get(relative)
  let reason: Str? = if let Ok(value) = owner {
    "owner rebuild required: " + value
  } else if ! rx"^(?:Dockerfile(?:\..+)?|.+\.Dockerfile)$".matches(relative.split("/")[-1]) {
    "Dockerfile path requires a manual update"
  } else {
    null
  }
  if let explanation = reason {
    findings = [
      if row.fixable { {...row, fixable: false, message: row.message + "; " + explanation} } else { row }
      for row in findings
    ]
    edits = []
  }

  Ok(Analysis(findings:, edits:))
}

## Apply deduplicated source edits from right to left.
export pure apply_edits(source: Str, edits: List[Edit]) -> Str {
  var remaining: List[Edit] = []
  for edit in edits { if edit not in remaining { remaining += [edit] } }
  var result = source
  while ! remaining.is_empty() {
    var best = 0
    for index in range(remaining.len()) {
      let a = remaining[index]
      let b = remaining[best]
      if a.start > b.start or (a.start == b.start and a.end > b.end) or (a.start == b.start and a.end == b.end and a.replacement > b.replacement) {
        best = index
      }
    }

    let edit = remaining[best]
    result = result[..edit.start] + edit.replacement + result[edit.end..]
    remaining = [@remaining[..best], @remaining[best + 1..]]
  }

  result
}

## Decide whether an already-read Dockerfile is in the musl rule's scope.
export pure dockerfile_in_scope(source: Str, referenced: Bool) -> Bool {
  return true when referenced or "musl" in casefold.fold(source)
  return false when "edge" not in source
  let lines = alpine.logical_lines(source)
  let arguments = alpine.arg_values(lines)
  let run_pattern = rx"(?i)^\s*RUN\b"
  for line in lines {
    if let base = alpine.from_instruction(line.text, arguments) { return true when is_alpine_edge(base.image) }
    let run_match = run_pattern.find(line.text)
    if ! run_match.is_empty() {
      let offset = line.text.byte_slice(0, run_match[0].end).count_chars()
      let content = line.text[offset..]
      return true when writes_edge_repository_file(content, arguments)
      for command in alpine.apk_commands(content) {
        for url in command.repositories { return true when "/alpine/edge/" in alpine.expand(url, arguments) }
      }
    }
  }

  false
}
