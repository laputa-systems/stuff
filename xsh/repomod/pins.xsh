##! Plan and publish refreshed pins, validating all plans before writing any.

use fleet.github
use fleet.intent

const domains = ["actions", "python", "typescript", "musl"]
const python_tools = ["uv", "ruff", "ty"]
const numeric = rx"^[0-9]+(?:\.[0-9]+){1,3}$"
const semver = rx"^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$"
const action_version = rx"^v[0-9]+(?:\.[0-9]+){0,2}$"
const commit = rx"^[a-fA-F0-9]{40}$"

type Candidate = {label: Str, order: List[Int]}

type Change = {target: Path, before: Str, after: Str}

pure version(label: Str) -> Candidate {
  let name = if label.starts_with("v") { label[1..] } else { label }
  let fields = [part.parse_int_decimal() ?? 0 for part in name.split(".")]
  {label, order: [@fields, 0, 0, 0][..4]}
}

pure newer(left: Candidate, right: Candidate) -> Bool {
  for index, number in left.order {
    return number > right.order[index] when number != right.order[index]
  }

  false
}

pure latest(labels: List[Str], major: Int?) -> Candidate? {
  var best: Candidate? = null
  for label in labels {
    let value = version(label)
    continue when major != null and value.order[0] != major
    if best == null or newer(value, best) or (value.order == best.order and value.label > best.label) {
      best = value
    }
  }

  best
}

proc download(url: Str) -> Result[Any] {
  let reply = net.request({
    method: "GET",
    url,
    headers: [{name: "User-Agent", value: "repomod"}],
    timeout: 30s,
    max_body_bytes: 8388608,
    redirects: 0,
  })?
  fail f"HTTP {reply.status} from {url}" when reply.status != 200
  codec.decode("json", reply.body as Str)
}

proc python(source: Str, origin: Str) -> Result[Str] {
  let current = codec.decode("toml", source)?.require(intent.Object)?
  let tools = intent.object_at(current, "tools")?
  fail "python-tools.toml must contain [tools] with uv, ruff, and ty" when current.len() != 1 or tools.len() != 3
  var lines = ["[tools]"]
  for name in python_tools {
    let previous = intent.field(tools, name).require(Str)?
    fail f"approved Python tool {name} must have a stable numeric version" unless numeric.matches(previous)
    let document = download(f"{origin}/pypi/{name}/json")?.require(intent.Object)?
    let information = intent.object_at(document, "info")?
    let observed = intent.field(information, "name").require(Str)?
    let release = intent.field(information, "version").require(Str)?
    fail f"PyPI returned invalid stable version metadata for {name}" when observed.lower() != name or ! numeric.matches(
      release,
    )
    fail f"PyPI reported only an older version of {name}; refusing to replace {previous} with {release}" when newer(
      version(previous),
      version(release),
    )
    lines = [@lines, f"{name} = \"{release}\""]
  }

  Ok(lines.join("\n") + "\n")
}

proc typescript(source: Str) -> Result[Str] {
  let current = codec.decode("toml", source)?.require(intent.Object)?
  let node = intent.field(intent.object_at(current, "node")?, "version").require(Str)?
  let pnpm = intent.field(intent.object_at(current, "pnpm")?, "version").require(Str)?
  fail "typescript-tools.toml must contain exact stable Node.js and pnpm versions" unless semver.matches(node) and semver.matches(
    pnpm,
  )
  let releases = download("https://nodejs.org/dist/index.json")?.require(List[intent.Object])?
  let dist_tags = download("https://registry.npmjs.org/-/package/pnpm/dist-tags")?.require(intent.Object)?
  let node_values = [intent.field(row, "version").require(Str) ?? "" for row in releases]
  let pnpm_values = [row.value.require(Str) ?? "" for row in dist_tags]
  let node_versions = [label for label in node_values if semver.matches(label)]
  let pnpm_versions = [label for label in pnpm_values if semver.matches(label)]
  guard let new_node = latest(node_versions, null) else { fail "official Node.js release index has no stable versions" }
  let major = version(pnpm).order[0]
  guard let new_pnpm = latest(pnpm_versions, major) else {
    fail f"official pnpm dist-tags have no stable pnpm {major} release"
  }
  let node_label = if new_node.label.starts_with("v") { new_node.label[1..] } else { new_node.label }
  let pnpm_label = if new_pnpm.label.starts_with("v") { new_pnpm.label[1..] } else { new_pnpm.label }
  fail f"upstream reported an older Node.js release; refusing to replace {node} with {node_label}" when newer(
    version(node),
    new_node,
  )
  fail f"upstream reported an older pnpm release; refusing to replace {pnpm} with {pnpm_label}" when newer(
    version(pnpm),
    new_pnpm,
  )
  Ok(f"[node]\nversion = \"{node_label}\"\n\n[pnpm]\nversion = \"{pnpm_label}\"\n")
}

proc actions(source: Str) -> Result[Str] {
  let current = codec.decode("toml", source)?.require(intent.Object)?
  let entries = intent.object_at(current, "actions")?
  let names = entries.keys() |> sort |> collect()
  let connection = github.client()
  let tags = github.get(connection, [f"repos/{name}/tags?per_page=100" for name in names])?
  var lines = []
  for name in names {
    let row = intent.object_at(entries, name)?
    let previous = intent.field(row, "version").require(Str)?
    let channel = intent.field(row, "channel").require(Str)?
    let sha = intent.field(row, "sha").require(Str)?
    fail f"invalid approved pin for {name}" unless action_version.matches(previous) and previous.split(".")[0] == channel and commit.matches(
      sha,
    )
    let records = (tags.get(f"repos/{name}/tags?per_page=100") ?? null).require(List[intent.Object]) ?? []
    let labels = [
      intent.field(record, "name").require(Str) ?? ""
      for record in records
    ]
    guard let selected = latest([label for label in labels if action_version.matches(label)], null) else {
      fail f"GitHub did not report a stable version for {name} in {channel}"
    }
    fail f"GitHub reported only older versions for {name}; refusing to replace {previous} with {selected.label}" when newer(
      version(previous),
      selected,
    )
    let chosen = [record for record in records if intent.field(record, "name") == selected.label][0]
    let resolved = intent.field(intent.object_at(chosen, "commit")?, "sha").require(Str)?.lower()
    fail f"GitHub did not resolve {name}@{selected.label} to a commit" unless commit.matches(resolved)
    lines = [
      @lines,
      f"[actions.\"{name}\"]",
      f"channel = \"{selected.label.split(".")[0]}\"",
      f"version = \"{selected.label}\"",
      f"sha = \"{resolved}\"",
      "",
    ]
  }

  Ok(lines.join("\n"))
}

proc plan(policy: Path, name: Str, pypi: Str) -> Result[Change] {
  let filename = if name == "python" or name == "typescript" { f"{name}-tools.toml" } else { f"{name}.toml" }
  let target = fp"{policy}/{filename}"
  fail f"{target} is a symlink and is not refreshed" when target.is_symlink() ?? false
  let before = target.read_text()?
  let after = if name == "actions" {
    actions(before)?
  } else if name == "python" {
    python(before, pypi)?
  } else {
    typescript(before)?
  }
  Ok({target, before, after})
}

## Refresh pin groups after all selected upstream data has been validated.
export proc refresh(policy: Path, only: Str, check_only: Bool) [fs, net, env, error, io] -> Result[Int, Error] {
  fail f"unknown pin group: {only}" when only != "" and ! (only in domains)
  let names = if only == "" { domains } else { [only] }
  var changes: List[Change] = []
  for name in names {
    if name == "musl" {
      io.write_stderr("repomod: cannot refresh musl pins: native musl refresh is not implemented\n")
      return Ok(2)
    }

    let result = plan(policy, name, e"REPOMOD_PYPI_ORIGIN" ?? "https://pypi.org")
    if let Err(problem) = result {
      io.write_stderr(f"repomod: cannot refresh {name} pins: {problem.message}\n")
      return Ok(2)
    }

    let change = result?
    if change.before != change.after {
      changes = [@changes, change]
    }
  }

  for change in changes {
    if check_only {
      print f"{change.target}: would change"
    } else {
      change.target.write_atomic(change.after)
      print f"{change.target}: updated"
    }
  }

  Ok(if check_only and ! changes.is_empty() { 1 } else { 0 })
}
