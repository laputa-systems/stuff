##! Resolve an owned command to its producer, checkout and installed executable without running it.

use fleet.checkout
use fleet.intent
use fleet.views
use jsonout
use ownedpolicy

const release_tag = rx"^release-[0-9a-f]{40}$"
const recorded_release = rx"(?:^|:)(release-[0-9a-f]{40})(?::|$)"
const digest_line = rx"^([0-9a-f]{64})  (\S+)$"
const commit_id = rx"^[0-9a-fA-F]{40}$"
const space = rx"\s"
const digits = rx"^[0-9]+$"
const octal_digits = "01234567"
const runtime_cache = "__pycache__"

## The git checkout a producer should have.
export type Checkout = {state: Str, path: Str?, origin: Str?}

## The evidence that ties an executable to its producer.
export type Evidence = {
  kind: Str?,
  detail: Str,
  revision: Str?,
  revision_source: Str?,
  work_tree: Str?,
}

## What is on PATH for a command.
export type Executable = {
  state: Str,
  path: Str?,
  resolved: Str?,
  candidates: List[Str],
  evidence: Str?,
  detail: Str?,
  work_tree: Str?,
  revision: Str?,
  revision_source: Str?,
  installed_from: Str?,
}

## An ownership report for one command.
export type Report = {
  command: Str,
  status: Str,
  detail: Str?,
  producers: List[Str],
  repository: Str?,
  url: Str?,
  upstream: Str?,
  sources: List[Str],
  backlog: Str?,
  agents: Str?,
  procedure: Str?,
  help: Str?,
  checkout: Checkout?,
  executable: Executable?,
}

type GitOutput = {ok: Bool, stdout: Str}

pure join_path(directory: Str, name: Str) -> Str {
  return name when name.starts_with("/")
  let parts = [part for part in (directory + "/" + name).split("/") if part != "" and part != "."]
  let joined = parts.join("/")
  if directory.starts_with("/") {
    "/" + joined
  } else if joined == "" {
    "."
  } else {
    joined
  }
}

pure parent_of(location: Str) -> Str {
  let parts = location.split("/")
  return if location.starts_with("/") { "/" } else { "." } when parts.len() <= 2 and (parts[0] == "" or parts.len() == 1)
  let shorter = parts[0..parts.len() - 1].join("/")
  if shorter == "" { "/" } else { shorter }
}

pure octal(value: Int) -> Str {
  return "0" when value == 0
  var rest = value
  var result = ""
  while rest > 0 {
    result = octal_digits[rest % 8..rest % 8 + 1] + result
    rest = rest / 8
  }

  result
}

proc git(directory: Path, args: List[Str]) -> Result[GitOutput, Error] {
  let result = run.capture --text --timeout=120s git -C $directory @args
  Ok({ok: result.status.ok, stdout: result.stdout})
}

## Whether a remote URL names the repository, as the Python helper judged it.
export pure origin_matches(repository: Str, remote: Str) -> Bool {
  let value = remote.trim()
  return false when value == "" or space.matches(value)
  var remainder = ""
  if value.starts_with("git@github.com:") {
    remainder = value[15..]
  } else if value.starts_with("ssh://") or value.starts_with("https://") {
    let scheme = if value.starts_with("ssh://") { "ssh" } else { "https" }
    let rest = value[scheme.count_chars() + 3..]
    var end = rest.count_chars()
    for mark in ["/", "?", "#"] {
      if let at = rest.find(mark) {
        end = if at < end { at } else { end }
      }
    }

    let netloc = rest[0..end]
    let tail = rest[end..]
    var fragment = ""
    var query = ""
    var location = tail
    if let at = location.find("#") {
      fragment = location[at + 1..]
      location = location[0..at]
    }

    if let at = location.find("?") {
      query = location[at + 1..]
      location = location[0..at]
    }

    return false when netloc.find("[") != null or netloc.find("]") != null
    let userinfo_end = netloc.reverse().find("@")
    let host_part = if userinfo_end == null { netloc } else { netloc[netloc.count_chars() - userinfo_end..] }
    let username: Str? = if userinfo_end == null {
      null
    } else {
      netloc[0..netloc.count_chars() - userinfo_end - 1].split(":")[0]
    }
    let colon = host_part.find(":")
    let host = if colon == null { host_part } else { host_part[0..colon] }
    let port = if colon == null { "" } else { host_part[colon + 1..] }
    return false when port != "" and ! digits.matches(port)
    return false when port != "" and (port.parse_uint() ?? 70000) > 65535
    return false when host == "" or host.lower() != "github.com"
    return false when query != "" or fragment != "" or port != ""
    return false when scheme == "ssh" and username != null and username != "git"
    return false when scheme == "https" and username != null
    var trimmed = location
    while trimmed.starts_with("/") {
      trimmed = trimmed[1..]
    }

    remainder = trimmed
  } else {
    return false
  }

  if remainder.ends_with(".git") {
    remainder = remainder[0..remainder.count_chars() - 4]
  }

  if remainder.ends_with("/") {
    remainder = remainder[0..remainder.count_chars() - 1]
  }

  let parts = remainder.split("/")
  parts.len() == 2 and parts[0] != "" and parts[1] != "" and remainder.lower() == repository.lower()
}

proc origin_url(directory: Path) -> Result[Str?, Error] {
  let result = git(directory, ["config", "--get-all", "remote.origin.url"])?
  return Ok(null) unless result.ok
  let urls = [line.trim() for line in result.stdout.lines() if line.trim() != ""]
  Ok(if urls.len() == 1 { urls[0] } else { null })
}

proc is_git_checkout(directory: Path) -> Result[Bool, Error] {
  let marker = fp"{directory}/.git"
  if ! (directory.exists() ?? false) or (directory.is_symlink() ?? false) or (marker.is_symlink() ?? false)
    or ! (marker.exists() ?? false) {
    return Ok(false)
  }

  let result = git(directory, ["rev-parse", "--is-inside-work-tree"])?
  Ok(result.ok and result.stdout.trim() == "true")
}

## A repository a catalog manages or ignores.
export type Catalogued = {id: Str, managed: Bool, tags: List[Str], ignores: List[Str]}

## Entries by lowercase name for repositories a catalog manages or ignores.
export pure catalogued(data: intent.Object) -> Result[Map[Catalogued], Error] {
  var rows: Map[Catalogued] = {}
  for row in views.inventory(data)? {
    let management = intent.field(row.value, "management")
    let archived = intent.field(row.value, "recorded_archived") is true
    if management is "ignored" or (management is "managed" and ! archived) {
      let overrides = intent.object_at(row.value, "overrides")?
      let ignores = intent.field(overrides, "ignore").require(List[Str]) ?? []
      let tags = intent.field(row.value, "tags").require(List[Str]) ?? []
      rows = rows.set(row.key.lower(), {id: row.key, managed: management is "managed", tags, ignores})
    }
  }

  Ok(rows)
}

## Resolve a checkout path under the workspace without traversing a symlink.
export proc repository_path(data: intent.Object, name: Str) [fs, env, error] -> Result[Str, Error] {
  let directory = checkout.location(data, name)?
  Ok(resolve_loose(f"{directory}"))
}

proc observe_checkout(data: intent.Object, rows: Map[Catalogued], repository: Str) -> Result[Checkout, Error] {
  guard let entry = rows.get(repository.lower()) else {
    return Ok({state: "uncatalogued", path: null, origin: null})
  }

  let directory = repository_path(data, entry.id)?
  if ! is_git_checkout(fp"{directory}") {
    return Ok({state: "missing", path: directory, origin: null})
  }

  let origin = origin_url(fp"{directory}")?
  let matches = if origin == null { false } else { origin_matches(repository, origin) }
  Ok({state: if matches { "present" } else { "origin-mismatch" }, path: directory, origin})
}

proc resolve_loose(location: Str) -> Str {
  let found = try { fp"{location}".resolve()? }
  if let Ok(value) = found {
    return f"{value}"
  }

  return location when location == "/" or location == "." or location == ""
  resolve_loose(parent_of(location)) |> join_path(_, fp"{location}".name())
}

proc is_regular(location: Str) -> Bool {
  let info = try { fs.stat(fp"{location}", follow_symlinks: true)? }
  if let Ok(found) = info { found.kind == "file" } else { false }
}

proc candidates(command: Str) -> List[Str] {
  var result = []
  for directory in (e"PATH" ?? "").split(":") {
    continue when directory == ""
    let candidate = join_path(directory, command)
    if is_regular(candidate) and (fs.access(fp"{candidate}", execute: true) ?? false) and ! (candidate in result) {
      result = [@result, candidate]
    }
  }

  result
}

pure no_evidence(detail: Str) -> Evidence {
  {kind: null, detail, revision: null, revision_source: null, work_tree: null}
}

proc install_record(record: Str, command: Str, resolved: Str) -> Result[Evidence, Error] {
  let read = fp"{record}".read_text()
  if let Err(_) = read {
    return Ok(no_evidence(f"no install record at {record}"))
  }

  let lines = read?.lines()
  var digest = ""
  for line in lines[1..] {
    let fields = digest_line.captures(line)
    if fields.len() > 2 and fields[2] == command {
      digest = fields[1]
    }
  }

  return Ok(no_evidence(f"install record {record} lists no sha256 for {command}")) when digest == ""
  let file = fp"{resolved}".read_bytes()
  if let Err(problem) = file {
    return Ok(no_evidence(f"cannot read {resolved}: {problem.message}"))
  }

  return Ok(no_evidence(f"{resolved} does not match the sha256 in {record}")) when hash.sha256(file?).hex() != digest
  let revision = if ! lines.is_empty() and release_tag.matches(lines[0]) { lines[0] } else { null }
  Ok({
    kind: "install-record",
    detail: f"sha256 matches {record}",
    revision,
    revision_source: if revision == null { null } else { "install-record" },
    work_tree: null,
  })
}

error FingerprintError = Unverifiable

stream fingerprint_chunks(item: Path, label: Str, sparse: Bool, prune: Bool) -> Stream[Bytes] {
  let info = fs.stat(item)?
  let mode = octal(info.mode % 4096)
  if info.kind == "symlink" {
    yield bytes.from_text(f"L {label} {mode} {item.readlink()?}\n")
  } else if info.kind == "file" {
    yield bytes.from_text(f"F {label} {mode} {info.size}\n")
    if ! sparse {
      let root = fs.open_root(item.parent())?
      yield @root.read_chunks(fp"{item.name()}".require()?)?
    }
  } else if info.kind == "dir" {
    yield bytes.from_text(f"D {label} {mode}\n")
    for child in fs.children(item, ordered: true)? {
      continue when prune and child.name == runtime_cache and fs.stat(child.path)?.kind == "dir"
      yield @fingerprint_chunks(child.path, f"{label}/{child.name}", sparse, prune)
    }
  } else {
    let refused: Result[Unit, FingerprintError] = Err(.Unverifiable(f"special file: {item}"))
    refused?
  }
}

# Whether a tree holds Python source, an interpreter or a virtual environment marker.
proc holds_python(item: Path) -> Result[Bool, Error] {
  for child in fs.children(item, ordered: true)? {
    return Ok(true) when child.name == "python" or child.name.starts_with("python3")
    let kind = fs.stat(child.path)?.kind
    return Ok(true) when kind == "file" and (child.name.ends_with(".py") or child.name == "pyvenv.cfg")
    return Ok(true) when kind == "dir" and child.name != runtime_cache and holds_python(child.path)
  }

  Ok(false)
}

proc tree_digest(item: Path, sparse: Bool, prune: Bool) -> Result[Str, Error] {
  Ok(hash.digest_stream(fingerprint_chunks(item, ".", sparse, prune), "sha256")?.hex())
}

## One proof in the install manifest.
export type Entry = {kind: Str, fingerprint: Str}

## Whether a proof that usr's sync wrote (tools/sync/sync_ownership.xsh) still matches the installed path. A directory
## proof over a Python tree leaves out the caches that running the interpreter writes, and proofs from before that rule
## count them. An "S" proof covers mode and size, not content.
export proc entry_holds(entry: Entry, item: Path) -> Result[Bool, Error] {
  let present = fs.stat(item)?.kind
  let directory = present == "dir"
  return Ok(false) unless directory == (entry.kind == "D")
  let sparse = entry.kind == "S"
  return Ok(true) when directory and holds_python(item) and tree_digest(item, sparse, true)? == entry.fingerprint
  Ok(tree_digest(item, sparse, false)? == entry.fingerprint)
}

proc matches_entry(entries: Map[Entry], location: Str) -> Bool? {
  guard let entry = entries.get(location) else { return null }
  entry_holds(entry, fp"{location}") ?? false
}

type Manifest = {entries: Map[Entry], problem: Str?}

proc read_manifest(file: Str) -> Result[Manifest, Error] {
  let empty: Map[Entry] = {}
  if fp"{file}".is_symlink() ?? false {
    return Ok({entries: empty, problem: f"install manifest {file} is a symlink"})
  }

  let read = fp"{file}".read_text()
  if let Err(problem) = read {
    let missing = ! (fp"{file}".exists() ?? false)
    return Ok(
      {
        entries: empty,
        problem: if missing {
          f"no install manifest at {file}"
        } else {
          f"cannot read install manifest {file}: {problem.message}"
        },
      },
    )
  }

  let decoded = try { json.decode(read?)? }
  if let Err(problem) = decoded {
    return Ok({entries: empty, problem: f"cannot read install manifest {file}: {problem.message}"})
  }

  let invalid: Manifest = Manifest(empty, f"install manifest {file} is not schema 1")
  guard let document = decoded?.require(intent.Object) else { return Ok(invalid) }
  guard intent.field(document, "schema") is 1 else { return Ok(invalid) }
  guard let table = intent.field(document, "entries").require(intent.Object) else { return Ok(invalid) }
  var entries = empty
  for item in table {
    let fields = item.value.require(intent.Object) ?? {}
    let kind = intent.field(fields, "kind").require(Str)
    let fingerprint = intent.field(fields, "fingerprint").require(Str)
    guard fields.len() == 2 and kind is Ok(_) and fingerprint is Ok(_) else {
      return Ok({entries: empty, problem: f"install manifest {file} has invalid entries"})
    }

    entries = entries.set(item.key, {kind: kind?, fingerprint: fingerprint?})
  }

  Ok({entries, problem: null})
}

pure under(directory: Str, location: Str) -> Bool {
  directory == "/" or location.starts_with(directory + "/")
}

proc installer_manifest(manifest: Str, launcher: Str, resolved: Str, record: Str) -> Result[Evidence, Error] {
  let loaded = read_manifest(manifest)?
  if let problem = loaded.problem {
    return Ok(no_evidence(problem))
  }

  let entries = loaded.entries
  let launcher_match = matches_entry(entries, launcher)
  return Ok(no_evidence(f"{launcher} is not in the install manifest")) when launcher_match == null
  return Ok(no_evidence(f"{launcher} changed since it was installed")) when launcher_match == false
  if resolved != launcher {
    var covering: Map[Str] = {}
    var order = []
    for key in entries.keys() {
      continue when key == launcher
      let real = resolve_loose(parent_of(key)) |> join_path(_, fp"{key}".name())
      covering = covering.set(key, real)
      order = [@order, key]
    }

    var owner = null
    var depth = -1
    for key in order {
      let real = covering.get(key) ?? ""
      if real == resolved or under(real, resolved) {
        let size = real.split("/").len()
        if size > depth {
          owner = key
          depth = size
        }
      }
    }

    if owner == null {
      return Ok(no_evidence(f"{resolved} is not covered by the install manifest"))
    }

    let covered = owner
    if matches_entry(entries, covered) != true {
      return Ok(no_evidence(f"{covered} changed since it was installed"))
    }
  }

  let text = fp"{record}".read_text() ?? ""
  let found = recorded_release.captures(text.trim())
  let revision = if found.len() > 1 { found[1] } else { null }
  Ok({
    kind: "installer-manifest",
    detail: f"fingerprint matches {manifest}",
    revision,
    revision_source: if revision == null { null } else { "install-record" },
    work_tree: null,
  })
}

proc source_link(launcher: Str, resolved: Str, repository: Str) [fs, process, error] -> Result[Evidence?, Error] {
  return Ok(null) unless (fp"{launcher}".is_symlink() ?? false) and is_regular(resolved)
  let found = try {
    let top = git(fp"{parent_of(resolved)}", ["rev-parse", "--show-toplevel"])?
    return Ok(null) when ! top.ok or top.stdout.trim() == ""
    let root = resolve_loose(top.stdout.trim())
    let origin = origin_url(fp"{root}")?
    return Ok(null) when origin == null or ! origin_matches(repository, origin)
    return Ok(null) unless under(root, resolved)
    let relative = resolved[root.count_chars() + 1..]
    let listed = git(fp"{root}", ["ls-files", "-z", "--", relative])?
    fail "git ls-files failed" unless listed.ok
    let tracked = [name for name in listed.stdout.split("\0") if name != ""] |> sort-by(lower_key) |> collect()
    if tracked != [relative] {
      return Ok(no_evidence(f"{resolved} is not tracked in {root}"))
    }

    let changes = git(fp"{root}", ["diff", "--quiet", "HEAD", "--", relative])?
    if ! changes.ok {
      return Ok({
        kind: "source-link",
        detail: f"tracked {relative} in {root} differs from HEAD",
        revision: null,
        revision_source: null,
        work_tree: root,
      })
    }

    let head = git(fp"{root}", ["rev-parse", "HEAD"])?
    fail "git rev-parse failed" unless head.ok
    let revision = head.stdout.trim()
    fail "git returned an invalid HEAD object id" unless commit_id.matches(revision)
    {
      kind: "source-link",
      detail: f"tracked {relative} in {root}",
      revision,
      revision_source: "work-tree-head",
      work_tree: root,
    }
  }
  Ok(if let Ok(evidence) = found { evidence } else { null })
}

pure lower_key(name: Str) -> Str { name.lower() }

pure bare_report(command: Str, status: Str, detail: Str?, producers: List[Str]) -> Report {
  {
    command,
    status,
    detail,
    producers,
    repository: null,
    url: null,
    upstream: null,
    sources: [],
    backlog: null,
    agents: null,
    procedure: null,
    help: null,
    checkout: null,
    executable: null,
  }
}

type Match = {producer: ownedpolicy.Producer, entry: ownedpolicy.Declared}

pure none_installed() -> Executable {
  {
    state: "not-installed",
    path: null,
    resolved: null,
    candidates: [],
    evidence: null,
    detail: null,
    work_tree: null,
    revision: null,
    revision_source: null,
    installed_from: null,
  }
}

proc observe_executable(
  policy: ownedpolicy.Policy,
  repository: Str,
  entry: ownedpolicy.Declared,
  command: Str,
) -> Result[Executable, Error] {
  let found = candidates(command)
  return Ok(none_installed()) when found.is_empty()
  let home = join_path(e"HOME" ?? "~", "")
  let managed_bin = join_path(home, entry.launcher_dir)
  let first = found[0]
  let resolved = resolve_loose(first)
  let managed = [item for item in found if parent_of(item) == managed_bin]
  var state = "unverified"
  var evidence: Evidence? = null
  if parent_of(first) != managed_bin {
    if managed.is_empty() {
      evidence = no_evidence(f"{first} is outside the managed {managed_bin}")
    } else {
      state = "shadowed"
    }
  } else {
    var proof: Evidence? = null
    if let record = entry.record {
      proof = install_record(join_path(home, record), command, resolved)?
    } else {
      proof = source_link(first, resolved, repository)?
      if proof == null {
        let state_home = if (e"XDG_STATE_HOME" ?? "") != "" {
          e"XDG_STATE_HOME" ?? ""
        } else {
          join_path(home, ".local/state")
        }
        proof = installer_manifest(
          join_path(home, policy.install_manifest),
          first,
          resolved,
          join_path(join_path(state_home, "dl"), command),
        )?
      }
    }

    evidence = proof
    state = if (proof?.kind ?? "") == "" {
      "unverified"
    } else if entry.installed_from != null {
      "upstream-install"
    } else {
      "verified"
    }
  }

  Ok({
    state,
    path: first,
    resolved,
    candidates: found,
    evidence: evidence?.kind,
    detail: evidence?.detail,
    work_tree: evidence?.work_tree,
    revision: evidence?.revision,
    revision_source: evidence?.revision_source,
    installed_from: entry.installed_from,
  })
}

## Where a repository keeps its tickets. A repository that has dropped TODO.md uses its typed records.
export proc queue_path(directory: Str?) -> Str {
  if let root = directory {
    let typed = fp"{root}/work/tickets".is_dir() ?? false
    return "tree/HEAD/work/tickets" when typed and ! fp"{root}/TODO.md".exists()
  }
  "blob/HEAD/TODO.md"
}

## Resolve ownership without running the named executable.
export proc resolve(
  data: intent.Object,
  policy: ownedpolicy.Policy,
  command: Str,
) [fs, process, env, error] -> Result[Report, Error] {
  var matches: List[Match] = []
  for producer in policy.producers {
    for entry in producer.commands {
      if entry.name == command {
        matches = [@matches, {producer, entry}]
      }
    }
  }

  if matches.is_empty() {
    return Ok(bare_report(command, "unknown", "no owned producer declares this command", []))
  }

  if matches.len() > 1 {
    let named = [item.producer.repo for item in matches] |> sort |> collect()
    return Ok(bare_report(command, "ambiguous", null, named))
  }

  let producer = matches[0].producer
  let entry = matches[0].entry
  let url = f"https://github.com/{producer.repo}"
  let rows = catalogued(data)?
  let checkout = observe_checkout(data, rows, producer.repo)?
  let executable = observe_executable(policy, producer.repo, entry, command)?
  let status = if checkout.state == "missing" {
    "missing-checkout"
  } else if checkout.state != "present" {
    checkout.state
  } else if executable.state != "verified" {
    executable.state
  } else {
    "owned"
  }
  Ok({
    command,
    status,
    detail: null,
    producers: [],
    repository: producer.repo,
    url,
    upstream: producer.upstream,
    sources: producer.sources,
    backlog: f"{url}/{queue_path(checkout.path)}",
    agents: f"{url}/blob/HEAD/AGENTS.md",
    procedure: policy.procedure,
    help: entry.status,
    checkout,
    executable,
  })
}

pure member(key: Str, value: Str) -> jsonout.Member {
  {key, value}
}

pure checkout_json(checkout: Checkout) -> Str {
  let base = [member("state", jsonout.string(checkout.state)), member("path", jsonout.optional(checkout.path))]
  let members = if checkout.state == "present" or checkout.state == "origin-mismatch" {
    [@base, member("origin", jsonout.optional(checkout.origin))]
  } else {
    base
  }
  jsonout.object(1, members)
}

pure executable_json(executable: Executable) -> Str {
  return jsonout.object(1, [member("state", jsonout.string(executable.state))]) when executable.state == "not-installed"
  jsonout.object(
    1,
    [
      member("state", jsonout.string(executable.state)),
      member("path", jsonout.optional(executable.path)),
      member("resolved", jsonout.optional(executable.resolved)),
      member("candidates", jsonout.strings(2, executable.candidates)),
      member("evidence", jsonout.optional(executable.evidence)),
      member("detail", jsonout.optional(executable.detail)),
      member("work_tree", jsonout.optional(executable.work_tree)),
      member("revision", jsonout.optional(executable.revision)),
      member("revision_source", jsonout.optional(executable.revision_source)),
      member("installed_from", jsonout.optional(executable.installed_from)),
    ],
  )
}

## Render the report as the JSON the Python lookup wrote.
export pure render_json(report: Report) -> Str {
  let head = [member("command", jsonout.string(report.command))]
  if report.status == "unknown" {
    return jsonout.object(
      0,
      [@head, member("status", jsonout.string("unknown")), member("detail", jsonout.optional(report.detail))],
    )
  }

  if report.status == "ambiguous" {
    return jsonout.object(
      0,
      [@head, member("status", jsonout.string("ambiguous")), member("producers", jsonout.strings(1, report.producers))],
    )
  }

  let {checkout, executable, ..} = report
  jsonout.object(
    0,
    [
      @head,
      member("repository", jsonout.optional(report.repository)),
      member("url", jsonout.optional(report.url)),
      member("upstream", jsonout.optional(report.upstream)),
      member("sources", jsonout.strings(1, report.sources)),
      member("backlog", jsonout.optional(report.backlog)),
      member("agents", jsonout.optional(report.agents)),
      member("procedure", jsonout.optional(report.procedure)),
      member("help", jsonout.optional(report.help)),
      member("checkout", if checkout == null { "null" } else { checkout_json(checkout) }),
      member("executable", if executable == null { "null" } else { executable_json(executable) }),
      member("status", jsonout.string(report.status)),
    ],
  )
}

pure shown(name: Str, value: Str?) -> List[Str] {
  if value == null or value == "" { [] } else { [f"{name}={value}"] }
}

pure python_list(items: List[Str]) -> Str {
  "[" + [ownedpolicy.repr(item) for item in items].join(", ") + "]"
}

## Render the report as the lines the Python lookup printed.
export pure render_text(report: Report) -> List[Str] {
  var lines = [f"{report.command}: {report.status}"]
  for item in [
    {name: "repository", value: report.repository},
    {name: "url", value: report.url},
    {name: "upstream", value: report.upstream},
    {name: "backlog", value: report.backlog},
    {name: "procedure", value: report.procedure},
  ] {
    if let value = item.value {
      lines = [@lines, f"  {item.name}: {value}"] when value != ""
    }
  }

  if report.status == "ambiguous" {
    lines = [@lines, "  producers: " + report.producers.join(", ")]
  }

  if let checkout = report.checkout {
    let origin = if checkout.state == "present" or checkout.state == "origin-mismatch" {
      shown("origin", checkout.origin)
    } else {
      []
    }
    let parts = [@shown("state", checkout.state), @shown("path", checkout.path), @origin]
    lines = [@lines, "  checkout: " + parts.join(", ")]
  }

  if let executable = report.executable {
    let listed = if executable.candidates.is_empty() {
      []
    } else {
      [f"candidates={python_list(executable.candidates)}"]
    }
    let parts = [
      @shown("state", executable.state),
      @shown("path", executable.path),
      @shown("resolved", executable.resolved),
      @listed,
      @shown("evidence", executable.evidence),
      @shown("detail", executable.detail),
      @shown("work_tree", executable.work_tree),
      @shown("revision", executable.revision),
      @shown("revision_source", executable.revision_source),
      @shown("installed_from", executable.installed_from),
    ]
    lines = [@lines, "  executable: " + parts.join(", ")]
  }

  lines
}
