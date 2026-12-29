##! Require a pull request workflow that runs the root test target.
use ci_impact
use finding
use language_sources
use lint_workflow
use makefiles
use workflow_make
use workflow_plan
use workflows

type Object = Map[Str, Any]

const id = "gha-test-workflow"
const filter_condition = rx"^(?:\$\{\{\s*)?needs\.([A-Za-z0-9_-]+)\.outputs\.[A-Za-z0-9_-]+\s*==\s*'true'(?:\s*\}\})?$"
const always_run = rx"^\$\{\{\s*always\(\)(?:\s*&&\s*!inputs\.[A-Za-z0-9_-]+)*(?:\s*&&\s*\(github\.event_name == 'pull_request' \|\| github\.event_name == 'push'\))?\s*\}\}$|^always\(\)$"

## Trigger selection and any unsupported configuration.
export type Trigger = {pull_request: Bool, problem: Str?}

type Workflow = {path: Str, commands: List[Str], unsupported: List[Str]}

pure field(value: Object, key: Str) -> Any { value.get(key) ?? null }

pure object(value: Any) -> Object { value.require(Object) ?? {} }

# Split a POSIX shell command as shlex.split does, without enabling comments.
pure shell_words(source: Str) -> List[Str]? {
  var mode = ""
  var word = ""
  var active = false
  var index = 0
  let result: List[Str] = collect {
    while index < source.count_chars() {
      let c = source[index..index + 1]
      index += 1
      if mode == "'" {
        if c == "'" { mode = "" } else { word += c }
      } else if mode == "\"" {
        if c == "\"" {
          mode = ""
        } else if c == "\\" {
          return null when index == source.count_chars()
          let next = source[index..index + 1]
          index += 1
          if next != "\"" and next != "\\" { word += "\\" }
          word += next
        } else {
          word += c
        }
      } else if c in [" ", "\t", "\r", "\n"] {
        if active {
          yield word
          word = ""
          active = false
        }
      } else if c in ["'", "\""] {
        mode = c
        active = true
      } else if c == "\\" {
        return null when index == source.count_chars()
        word += source[index..index + 1]
        index += 1
        active = true
      } else {
        word += c
        active = true
      }
    }

    yield word when active
  }
  return null when mode != ""
  result
}

## Recognize a single make invocation with exactly one allowed target.
export pure make_command(command: Str, targets: Set[Str]) -> Bool {
  return false when "\n" in command.trim()
  guard let tokens = shell_words(command) else { return false }
  return false when tokens.len() < 2 or tokens[0] != "make"
  let assignment = rx"^[A-Za-z_][A-Za-z_0-9]*=(?:[A-Za-z0-9_./:$-]|\$\{\{ *[A-Za-z0-9_.]+ *\}\})*$"
  var count = 0
  for token in tokens[1..] {
    if token in targets { count += 1 } else if ! assignment.matches(token) { return false }
  }

  count == 1
}

## The symbolic remote HEAD is the branch the checkout tracks for policy fixes.
export proc default_branch(root: Path) -> Result[Str?, Error] {
  let result = run.capture --text git -C $root symbolic-ref --quiet refs/remotes/origin/HEAD
  let status = result.status.exit_code()?
  # With --quiet, git exits 1 only when the ref is absent or not symbolic.
  return Ok(null) when status == 1
  fail f"cannot read the default branch: {result.stderr.trim()}" unless status == 0
  let ref = result.stdout.trim()
  let prefix = "refs/remotes/origin/"
  return Ok(null) unless ref.starts_with(prefix)
  let branch = ref[prefix.count_chars()..]
  if branch == "" or rx"(?u)\s".matches(branch) { Ok(null) } else { Ok(branch) }
}

## Classify the pull request trigger and identify unsupported filters.
export proc trigger_problem(document: Object, root: Path) -> Result[Trigger, Error] {
  let trigger = field(document, "on")
  if let Ok(name) = trigger.require(Str) { return Ok({pull_request: name == "pull_request", problem: null}) }
  if let Ok(events) = trigger.require(List[Any]) { return Ok({pull_request: "pull_request" in events, problem: null}) }
  guard let options = trigger.require(Object) else {
    return Ok({pull_request: false, problem: "cannot determine the workflow triggers"})
  }
  return Ok({pull_request: false, problem: null}) when "pull_request" not in options
  let value = field(options, "pull_request")
  return Ok({pull_request: true, problem: null}) when value == null
  guard let config = value.require(Object) else {
    return Ok({pull_request: true, problem: "unsupported pull_request configuration"})
  }
  for key in ["paths", "paths-ignore", "branches-ignore"] {
    return Ok({pull_request: true, problem: f"unsupported pull_request {key}"}) when key in config
  }

  if "branches" in config {
    let branch = default_branch(root)?
    guard let branches = field(config, "branches").require(List[Any]) else {
      return Ok({pull_request: true, problem: "unsupported or ambiguous pull_request branches"})
    }
    return Ok({pull_request: true, problem: "unsupported or ambiguous pull_request branches"}) when branch == null or branch not in branches
  }

  if "types" in config {
    guard let events = field(config, "types").require(List[Any]) else {
      return Ok({pull_request: true, problem: "unsupported pull_request types: require opened, synchronize, reopened"})
    }
    for event in ["opened", "synchronize", "reopened"] {
      return Ok({pull_request: true, problem: "unsupported pull_request types: require opened, synchronize, reopened"}) when event not in events
    }
  }

  Ok({pull_request: true, problem: null})
}

pure run_shell(scopes: List[Object]) -> Any {
  for scope in scopes {
    return field(scope, "shell") when "shell" in scope
    let defaults = object(field(scope, "defaults"))
    let run_defaults = object(field(defaults, "run"))
    return field(run_defaults, "shell") when "shell" in run_defaults
  }

  null
}

pure needs(job: Object) -> List[Str] {
  if let Ok(name) = field(job, "needs").require(Str) { return [name] }
  field(job, "needs").require(List[Str]) ?? []
}

pure filtered(document: Object, name: Str, job: Object) -> Bool {
  guard let condition = field(job, "if").require(Str) else { return false }
  let found = filter_condition.captures(condition.trim())
  return false when found.is_empty() or found[1] not in needs(job)
  for entry in object(field(document, "jobs")).values() {
    let gate = object(entry)
    let run_when = field(gate, "if").require(Str) ?? ""
    let required = needs(gate)
    continue unless always_run.matches(run_when.trim()) and found[1] in required and name in required
    if let Ok(uses) = field(gate, "uses").require(Str) { return true unless uses.trim() == "" }
    let steps = field(gate, "steps").require(List[Any]) ?? []
    return true unless steps.is_empty()
  }

  false
}

pure step_problem(document: Object, name: Str, job: Object, step: Object) -> Str? {
  return "unsupported job-level if" when "if" in job and ! filtered(document, name, job)
  return "unsupported job continue-on-error" when "continue-on-error" in job and field(job, "continue-on-error") != false
  return "unsupported reusable-workflow job uses" when "uses" in job
  return "unsupported step-level if" when "if" in step
  return "unsupported step continue-on-error" when "continue-on-error" in step and field(step, "continue-on-error") != false
  let shell = run_shell([step, job, document])
  if shell != null {
    guard let value = shell.require(Str) else { return "unsupported step shell" }
    let parts = rx"(?u)\s+".replace(value.trim(), with: " ").split(" ")
    return "unsupported step shell" when parts[0] not in ["bash", "sh"]
  }

  guard let command = field(step, "run").require(Str) else {
    return "unsupported multi-line or wrapped command; cannot verify failure propagation; put make test in its own step; for a container, use a single-line make test-ci step whose Make target wraps the container run"
  }
  if "\n" not in command.trim() {
    let tokens = shell_words(command) ?? []
    if ! tokens.is_empty() and tokens[0] == "make" {
      for token in tokens[1..] {
        return f"unsupported make flag {token}; put make test in its own step" when token.starts_with("-")
      }

      for operator in ["||", "&&", ";", "|", ">", "<"] {
        return f"unsupported shell operator {operator}; put make test in its own step" when operator in command
      }
    }
  }

  if ! make_command(command, set.from(["test", "test-ci"])) {
    return "unsupported multi-line or wrapped command; cannot verify failure propagation; put make test in its own step; for a container, use a single-line make test-ci step whose Make target wraps the container run"
  }

  null
}

pure has_make_test(command: Str) -> Bool {
  return true when rx"(?u)\bmake\s+(?:-\S+\s+)*test(?:-ci)?\b".matches(command)
  let expression = rx"(?u)(?:^|&&|\|\||;)\s*make\b[^;&|]*"
  for invocation in expression.find(command) {
    let text = invocation.text
    let data = bytes.from_text(text)
    for hit in rx"(?u)\stest(?:-ci)?".find(text) {
      guard let tail = data[hit.end..].utf8() else { continue }
      return true when tail == "" or ! rx"(?u)^[\w-]".matches(tail)
    }
  }

  false
}

pure direct_test(command: Str) -> Bool {
  rx"(?u)\bcargo\s+(?:\+\S+\s+)?(?:test|nextest)\b|\bpytest\b|\bvitest\b|\b(?:pnpm|npm|yarn)\s+(?:run\s+)?test\b|\bnode\s+(?:\S+\s+)*--test\b|\bgo\s+test\b".matches(
    command,
  )
}

proc has_target(root: Path) -> Result[Bool] {
  guard let file = makefiles.selected(root)? else { return Ok(false) }
  return Ok(false) unless file.kind()? == "file"
  return Ok(true) when file.kind()? == "symlink"
  guard let source = file.read_text() else { return Ok(true) }
  guard let targets = workflow_make.declared(source) else { return Ok(true) }
  Ok("test" in targets)
}

## Inspect every workflow, retaining operational failures before violations.
export proc check(root: Path, repository: Str, tags: List[Str]) -> Result[List[finding.Finding], Error] {
  let _ = tags
  let adoption = ci_impact.plan(root, repository)?
  let selected = workflows.files(root, repository, id, false)?
  var problems = selected.problems
  var found: List[Workflow] = []
  var supported = false
  for relative in selected.paths {
    guard let source = (root / relative).read_text() else { |problem|
      problems += [finding.finding(repository, id, relative, f"cannot read workflow: {problem.message}", "operational")]
      continue
    }
    guard let decoded = yaml.decode(source) else { |problem|
      problems += [
        finding.finding(repository, id, relative, f"cannot parse workflow YAML: {problem.message}", "operational"),
      ]
      continue
    }
    guard let document = decoded.require(Object) else {
      problems += [finding.finding(repository, id, relative, "cannot determine the workflow triggers", "operational")]
      continue
    }
    let trigger = trigger_problem(document, root)?
    if ! trigger.pull_request {
      if let issue = trigger.problem { problems += [finding.finding(repository, id, relative, issue, "operational")] }
      continue
    }

    let jobs = object(field(document, "jobs"))
    var commands = []
    var unsupported = []
    for job in jobs {
      guard let job_data = job.value.require(Object) else { continue }
      if "uses" in job_data { unsupported += ["unsupported reusable-workflow job uses"] }
      let steps = field(job_data, "steps").require(List[Any]) ?? []
      for entry in steps {
        guard let step = entry.require(Object) else { continue }
        guard let command = field(step, "run").require(Str) else { continue }
        commands += [command]
        if has_make_test(command) {
          let issue = if trigger.problem != null { trigger.problem } else { step_problem(document, job.key, job_data, step) }
          if let message = issue { unsupported += [message] } else { supported = true }
        }
      }
    }

    found += [{path: relative, commands, unsupported}]
  }

  return Ok(problems) unless problems.is_empty()
  if ! adoption.is_empty() {
    return Ok([finding.finding(repository, id, ".github/workflows/ci.yml", "adopt the reviewed change-aware CI scope", fixable: true)])
  }
  if ci_impact.scope(repository)? != null {
    if ci_impact.qualified(root, repository) {
      return Ok([finding.finding(repository, id, ".github/workflows/ci.yml", "product inputs changed since review; re-review and refresh the CI impact baseline")]) when ci_impact.stale(root, repository)
      return Ok([])
    }
    return Ok([finding.finding(repository, id, ".github/workflows/ci.yml", "change-aware CI differs from its reviewed generation; requalify the input scope")])
  }
  return Ok([]) when supported
  let unsupported = [
    finding.finding(repository, id, item.path, message)
    for item in found
    for message in item.unsupported
  ]
  return Ok(unsupported) unless unsupported.is_empty()
  let direct = [item.path for item in found if ! [command for command in item.commands if direct_test(command)].is_empty()]
    |> sort
    |> collect()
  return Ok(
    [
      finding.finding(
        repository,
        id,
        name,
        "runs tests directly on pull requests; run make test or make test-ci instead so CI and local verification share one entry point",
      )
      for name in direct
    ],
  ) unless direct.is_empty()
  if ! has_target(root) {
    return Ok(
      [
        finding.finding(
          repository,
          id,
          "Makefile",
          "no pull request workflow runs the tests; add a root Makefile test target and a workflow that runs make test",
        ),
      ],
    )
  }

  for name in ["ci.yml", "ci.yaml"] {
    guard (root / ".github/workflows" / name).kind(follow_symlinks: true)? == null else {
      return Ok(
        [
          finding.finding(
            repository,
            id,
            f".github/workflows/{name}",
            "no pull request workflow runs make test; add a make test step",
          ),
        ],
      )
    }
  }

  Ok(
    [
      finding.finding(
        repository,
        id,
        ".github/workflows/ci.yml",
        "add a CI workflow that runs make test on pull requests",
        fixable: true,
      ),
    ],
  )
}

## Build an action-locked plan for a missing workflow without modifying the repository.
export proc plan(root: Path, repository: Str, tags: List[Str]) -> Result[Map[Str, Str], Error] {
  let adoption = ci_impact.plan(root, repository)?
  return workflow_plan.lock(root, adoption) unless adoption.is_empty()
  let findings = check(root, repository, tags)?
  return Ok({}) when [item for item in findings if item.fixable].is_empty()
  for name in ["ci.yml", "ci.yaml"] {
    fail "ci workflow appeared while planning the fix" when (root / ".github/workflows" / name).exists() ?? false
  }

  let source = lint_workflow.workflow_source(root, language_sources.sources(root)?, "ci", "test", "test")?
  workflow_plan.lock(root, {".github/workflows/ci.yml": source})
}
