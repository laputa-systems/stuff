##! Lint workflow policy and shared workflow templates.

use actions_pins
use finding
use fleet.intent
use jsonout
use language_sources
use pins
use python_requirements
use tools_lock
use workflow_make
use workflow_plan

type Object = Map[Str, Any]

type Versions = {node: Str, pnpm: Str}

const id = "gha-lint-workflow"
const relative = ".github/workflows/lint.yml"

proc policy_root() [env] -> Path {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  catalog.parent() / "policy"
}

proc action_pins(name: Str) [fs, env, error] -> Result[Map[Str, actions_pins.Pin], Error] {
  let file = policy_root() / "actions.toml"
  let source = file.read_text() ?? {
    fail f"cannot template the {name} workflow: cannot read approved action pins at {file}: {.message}"
  }
  actions_pins.parse(source) ?? { fail f"cannot template the {name} workflow: {.message}" }
}

proc typescript_versions() [fs, env, error] -> Result[Versions, Error] {
  let file = policy_root() / "typescript-tools.toml"
  fail f"approved TypeScript tool pins are a symlink: {file}" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot read approved TypeScript tool pins at {file}: {.message}" }
  let doc = codec.decode("toml", source)?.require(Object)?
  fail "typescript-tools.toml must contain exactly [node] and [pnpm] tables" unless doc.len() == 2 and "node" in doc and "pnpm" in doc
  var versions: Map[Str, Str] = {}
  for name in ["node", "pnpm"] {
    let message = f"typescript-tools.toml [{name}] must contain one exact stable version"
    guard let data = intent.field(doc, name).require(Object) else { fail message }
    fail message unless data.len() == 1 and "version" in data
    guard let version = intent.field(data, "version").require(Str) else { fail message }
    fail message unless rx"^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$".matches(version)
    versions = versions.set(name, if version.starts_with("v") { version[1..] } else { version })
  }

  Ok({node: versions.get("node")?, pnpm: versions.get("pnpm")?})
}

## Render a standard workflow with approved tool setup and source-aware installation.
export proc workflow_source(
  root: Path,
  languages: Set[Str],
  name: Str,
  step: Str,
  target: Str,
  owned_python = false,
) -> Result[Str, Error] {
  let approved = action_pins(name)?
  guard let checkout = approved.get("actions/checkout") else {
    fail f"cannot template the {name} workflow: actions.toml has no actions/checkout pin"
  }
  var lines = [
    f"name: {name}",
    "",
    "on:",
    "  pull_request:",
    "  push:",
    "    branches: [main, master]",
    "",
    "permissions: {}",
    "",
    "concurrency:",
    "  group: \"\${{ github.workflow }}-\${{ github.head_ref || github.run_id }}\"",
    "  cancel-in-progress: true",
    "",
  ]
  if owned_python and "python" in languages {
    lines += ["env:", "  UV_PYTHON_DOWNLOADS: never", "  UV_PYTHON_PREFERENCE: only-system", ""]
  }

  lines += [
    "defaults:",
    "  run:",
    "    shell: bash -euo pipefail {0}",
    "",
    "jobs:",
    f"  {name}:",
    f"    name: {name}",
    "    runs-on: ubuntu-26.04-arm",
    "    permissions:",
    "      contents: read",
    "    steps:",
    "      - uses: " + actions_pins.action_ref("actions/checkout", checkout, true),
    "        with:",
    "          persist-credentials: false",
  ]
  if "python" in languages {
    guard let uv = approved.get("astral-sh/setup-uv") else {
      fail "cannot template the lint workflow: actions.toml has no astral-sh/setup-uv pin"
    }
    let file = policy_root() / "python-tools.toml"
    fail f"cannot template the lint workflow: approved Python tool versions are a symlink: {file}" when file.is_symlink() ?? false
    let source = file.read_text() ?? {
      fail f"cannot template the lint workflow: cannot read approved Python tool versions at {file}: {.message}"
    }
    let versions = pins.python_versions(source) ?? { fail f"cannot template the lint workflow: {.message}" }
    if owned_python {
      guard let owned = approved.get("laputa-systems/buildlib") else {
        fail "cannot template the lint workflow: actions.toml has no laputa-systems/buildlib pin"
      }
      lines += [
        "      - uses: " + actions_pins.action_ref("laputa-systems/buildlib/setup", owned, true),
        "        with:",
        "          tools: cpython",
        "          lock: .github/tools.lock.json",
      ]
    }

    lines += [
      "      - uses: " + actions_pins.action_ref("astral-sh/setup-uv", uv, true),
      "        with:",
      "          version: " + versions.get("uv")?,
    ]
    if ! owned_python { lines += ["      - run: uv python install " + python_requirements.floor] }
  }

  if "typescript" in languages or "javascript" in languages {
    guard let setup = approved.get("pnpm/setup") else {
      fail "cannot template the lint workflow: actions.toml has no pnpm/setup pin"
    }
    let versions = typescript_versions() ?? { fail f"cannot template the lint workflow: {.message}" }
    lines += [
      "      - uses: " + actions_pins.action_ref("pnpm/setup", setup, true),
      "        with:",
      "          version: " + versions.pnpm,
      "          runtime: node@" + versions.node,
      "          install: false",
    ]
    if (root / "package.json").is_file() ?? false {
      lines += [
        if (root / "pnpm-lock.yaml").is_file() ?? false {
          "      - run: pnpm install --frozen-lockfile"
        } else {
          "      - run: pnpm install"
        },
      ]
    }
  }

  lines += [f"      - name: {step}", f"        run: make {target}"]
  Ok(lines.join("\n") + "\n")
}

proc existing(root: Path) [fs] -> Path? {
  for name in ["lint.yml", "lint.yaml"] {
    let file = root / ".github/workflows" / name
    return file when (file.is_symlink() ?? false) or (file.is_file() ?? false)
  }

  null
}

pure runs_lint(source: Str) -> Bool {
  var normalized = source.replace("\r\n", with: "\n")
  for separator in ["\r", "\u{b}", "\u{c}", "\u{1c}", "\u{1d}", "\u{1e}", "\u{85}", "\u{2028}", "\u{2029}"] {
    normalized = normalized.replace(separator, with: "\n")
  }

  let lines = [if rx"(?u)^\s*#".matches(line) { "" } else { line } for line in normalized.split("\n")]
  rx"(?u)(?m)\bmake\s+(?:[^\n#]*\s)?lint\b".matches(lines.join("\n"))
}

## Report the missing, unreadable or noncompliant lint workflow.
export proc check(root: Path, repository: Str, tags: List[Str]) -> Result[List[finding.Finding], Error] {
  let _ = tags
  guard let file = existing(root) else {
    return Ok(
      [
        finding.finding(
          repository,
          id,
          relative,
          "add a lint workflow that runs make lint",
          fixable: workflow_make.defines_target(root, "lint"),
        ),
      ],
    )
  }
  let path = f"{file.relative_to(root)}"
  if file.is_symlink() ?? false {
    return Ok(
      [finding.finding(repository, id, path, "lint workflow is a symlink and was not inspected", "operational")],
    )
  }

  guard let source = file.read_text() else { |problem|
    return Ok([finding.finding(repository, id, path, f"cannot read lint workflow: {problem.message}", "operational")])
  }
  if ! runs_lint(source) { return Ok([finding.finding(repository, id, path, "lint workflow must run make lint")]) }
  Ok([])
}

proc python_lock(root: Path) [fs, env, error] -> Result[Map[Str, Str]?, Error] {
  guard let approved = tools_lock.read_policy(tools_lock.policy_file()) else { return Ok(null) }
  guard let entry = intent.field(approved, "cpython").require(Object) else { return Ok(null) }
  let file = root / ".github/tools.lock.json"
  return Ok(null) when file.is_symlink() ?? false
  var current = null
  var document: Object = {schema: 1, tools: {}}
  if file.exists() ?? false {
    return Ok(null) unless file.is_file() ?? false
    guard let source = file.read_text() else { return Ok(null) }
    current = source
    guard let parsed = codec.decode("json", source) else { return Ok(null) }
    guard let decoded = parsed.require(Object) else { return Ok(null) }
    return Ok(null) unless intent.field(decoded, "schema") is 1
    return Ok(null) unless intent.field(decoded, "tools") is Object
    document = decoded
  }

  let selected: Object = {
    repository: intent.field(entry, "repository"),
    tag: intent.field(entry, "tag"),
    product: intent.field(entry, "product"),
    version: intent.field(entry, "version"),
    assets: intent.field(entry, "assets"),
  }
  let tools = intent.field(document, "tools").require(Object)?
  let updated = document.set("tools", tools.set("cpython", selected))
  let content = jsonout.sorted_value(updated, 0)? + "\n"
  var changes: Map[Str, Str] = {}
  if current != content { changes = changes.set(".github/tools.lock.json", content) }
  Ok(changes)
}

## Plan a missing lint workflow and its required lock files without changing the checkout.
export proc plan(root: Path, repository: Str, tags: List[Str]) -> Result[Map[Str, Str], Error] {
  let _ = repository
  let _ = tags
  return Ok({}) when existing(root) != null
  # A generated lint workflow is only safe when a lint target already exists;
  # otherwise the workflow fails and the fixer loops on workflow-make-targets.
  return Ok({}) unless workflow_make.defines_target(root, "lint")
  let languages = language_sources.sources(root)?
  var changes: Map[Str, Str] = {}
  if "python" in languages {
    guard let lock = python_lock(root)? else { return Ok({}) }
    changes = lock
  }

  changes = changes.set(relative, workflow_source(root, languages, "lint", "lint", "lint", owned_python: true)?)
  workflow_plan.lock(root, changes)
}
