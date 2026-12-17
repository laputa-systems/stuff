##! Plan refreshed pins and publish only after every selected group succeeds.

use actions_pins
use fleet.intent
use musl_pins
use typescript_pins

const domains = ["actions", "python", "typescript", "musl"]

## Development tools governed by the fleet Python policy.
export const python_tools = ["uv", "ruff", "ty"]

const numeric = rx"^[0-9]+(?:\.[0-9]+){1,3}$"

type Change = {target: Path, before: Str, after: Str, observations: List[Str]}

pure components(label: Str) -> List[Str] {
  let parts = [rx"^0+".replace(part, with: "") for part in label.split(".")]
  [@parts, "", "", ""][..4]
}

## Compare dotted numeric releases with zero padding.
export pure older(release: Str, previous: Str) -> Bool {
  let prior = components(previous)
  for index, part in components(release) {
    let other = prior[index]
    if part != other {
      return if part.byte_len() == other.byte_len() { part < other } else { part.byte_len() < other.byte_len() }
    }
  }

  false
}

proc metadata(url: Str) -> Result[Any] {
  let reply = net.request({
    method: "GET",
    url,
    headers: [{name: "User-Agent", value: "repomod"}],
    timeout: 20s,
    max_body_bytes: 8388608,
    redirects: 0,
  })?
  fail f"HTTP {reply.status} from {url}" when reply.status != 200
  codec.decode("json", reply.body as Str)
}

## Validate the tool versions used by both policy checks and pin refreshes.
export pure python_versions(source: Str) -> Result[Map[Str, Str], Error] {
  guard let decoded = codec.decode("toml", source) else { |problem|
    fail f"approved Python tool versions are invalid TOML: {problem.message}"
  }
  let current = decoded.require(intent.Object)?
  let tools = intent.field(current, "tools").require(intent.Object) ?? {}
  fail "python-tools.toml must contain only [tools] with uv, ruff, and ty" unless current.len() == 1 and intent.sorted(
    tools.keys(),
  ) == ["ruff", "ty", "uv"]
  for name in python_tools {
    fail f"python-tools.toml contains an invalid approved version for {name}" unless numeric.matches(
      intent.field(tools, name).require(Str) ?? "",
    )
  }

  Ok(tools.require()?)
}

proc python(source: Str, origin: Str) -> Result[Str] {
  let tools = python_versions(source)?
  var lines = ["[tools]"]
  for name in python_tools {
    let previous = tools.get(name)?
    guard let document = metadata(f"{origin}/pypi/{name}/json") else { |problem|
      fail f"cannot refresh {name} from PyPI: {problem.message}"
    }
    let data = document.require(intent.Object) ?? {}
    let information = intent.field(data, "info").require(intent.Object) ?? {}
    let observed = intent.field(information, "name").require(Str) ?? ""
    let release = intent.field(information, "version").require(Str) ?? ""
    fail f"PyPI returned invalid stable version metadata for {name}" when observed.lower() != name or ! numeric.matches(
      release,
    )
    fail f"PyPI reported only an older version of {name}; refusing to replace {previous} with {release}" when older(
      release,
      previous,
    )
    lines = [@lines, f"{name} = \"{release}\""]
  }

  Ok(lines.join("\n") + "\n")
}

proc plan(policy: Path, name: Str, pypi: Str) -> Result[Change] {
  let filename = match name {
    "actions" => "actions.toml",
    "python" => "python-tools.toml",
    "typescript" => "typescript-tools.toml",
    "musl" => "musl-toolchain.toml",
    else => { fail f"unknown pin group: {name}" },
  }
  let target = policy / filename
  fail f"{target} is a symlink and is not refreshed" when target.is_symlink() ?? false
  let before = target.read_text()?
  if name == "musl" {
    let report = musl_pins.refresh(before)?
    return Ok({target, before, after: report.after, observations: report.observations})
  }

  let after = match name {
    "actions" => actions_pins.refresh(before)?,
    "python" => python(before, pypi)?,
    else => typescript_pins.refresh(before)?,
  }
  Ok({target, before, after, observations: []})
}

## Plan every selected group before reporting observations or committing changes.
export proc refresh(
  policy: Path,
  only: Str,
  check_only: Bool,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  let names = if only == "" { domains } else { [only] }
  let origin = e"REPOMOD_PYPI_ORIGIN" ?? "https://pypi.org"
  let results = names |> par-map(jobs: 4) { |name| plan(policy, name, origin) } |> collect()
  var changes: List[Change] = []
  var observations = []
  for index, result in results {
    guard let change = result else { |problem|
      io.write_stderr(f"repomod: cannot refresh {names[index]} pins: {problem.message}\n")
      return Ok(2)
    }
    observations = observations + change.observations
    if change.before != change.after { changes = [@changes, change] }
  }

  for note in observations { io.write_stderr(note + "\n") }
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
