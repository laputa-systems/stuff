##! Orchestrate the fleet musl toolchain policy checks and repair plans.
use alpine_repository as alpine
use casefold
use checkout_tree
use finding
use fleet.intent
use makefiles
use musl_adapters as adapters
use musl_docker as docker
use musl_policy as policy
use release_contract
use workflows

const id = "linux-musl-toolchain"
const musl_triple = rx"(?u)\b(?:x86_64|aarch64)(?:-unknown)?-linux-musl\b"
const toolchain_install = rx"(?i)static\.rust-lang\.org|rustup/archive/|rustup-init|\brustup\s+(?:toolchain|default|update)\b|llvm-prebuilt-musl|llvm-musl-|mold-musl-|^\s*COPY\s+--from=.*(?:\.rustup|\.cargo|llvm|mold)"
const ignored = [".git", ".work", ".venv", "build", "dist", "fixtures", "node_modules", "target", "testdata", "vendor"]

type Object = Map[Str, Any]

type Workflow = {path: Str, source: Str}

type WorkflowData = {rows: List[Workflow], problems: List[finding.Finding]}

type Stage = {alias: Str?, image: Str, instructions: List[Str]}

type DockerPolicies = {repositories: List[Str], owned: policy.Image?}

pure failure(repository: Str, file: Str?, message: Str) -> finding.Finding {
  finding.finding(repository, id, file, message)
}

pure operational(repository: Str, file: Str?, message: Str) -> finding.Finding {
  finding.finding(repository, id, file, message, "operational")
}

pure lower(value: Str) -> Str { casefold.fold(value) }

proc workflow_data(root: Path, repository: Str) -> Result[WorkflowData] {
  let found = workflows.files(root, repository, id, false)?
  var rows: List[Workflow] = []
  var problems = found.problems
  for file in found.paths {
    let content = (root / file).read_text()
    if let Ok(source) = content {
      rows += [Workflow(path: file, source:)]
    } else if let Err(problem) = content {
      problems += [operational(repository, file, f"cannot read workflow: {problem.message}")]
    }
  }

  Ok(WorkflowData(rows:, problems:))
}

pure clean(source: Str) -> Str {
  [if line.trim().starts_with("#") { "" } else { line } for line in source.split("\n")].join("\n")
}

pure is_edge(image: Str) -> Bool {
  let name = image.split("@")[0].split("/")[-1].split(":")
  name.len() == 2 and casefold.fold(name[0]) == "alpine" and name[1] == "edge"
}

pure image_value(value: Any) -> Str? {
  if let Ok(text) = value.require(Str) { return text }
  if let Ok(row) = value.require(Object) { if let Ok(text) = intent.field(row, "image").require(Str) { return text } }
  null
}

pure merged_keys(nodes: List[YamlNode], node_id: Int, visited: Set[Int]) -> List[Str] {
  return [] when node_id in visited or nodes[node_id].kind != "mapping"
  let seen = visited.add(node_id)
  var result = []
  for entry in nodes[node_id].entries {
    let key = nodes[entry.key]
    continue unless key.kind == "scalar" and key.style == "plain" and key.text == "<<"
    let value = nodes[entry.value]
    if value.kind == "mapping" {
      for name in merged_keys(nodes, entry.value, seen) { if name not in result { result += [name] } }
    } else if value.kind == "sequence" {
      var index = value.items.len()
      while index > 0 {
        index -= 1
        for name in merged_keys(nodes, value.items[index], seen) { if name not in result { result += [name] } }
      }
    }
  }

  for entry in nodes[node_id].entries {
    let key = nodes[entry.key]
    continue when key.kind != "scalar" or (key.style == "plain" and key.text == "<<")
    if key.text not in result { result += [key.text] }
  }

  result
}

pure mapping_value(nodes: List[YamlNode], node_id: Int, name: Str, visited: Set[Int]) -> Int? {
  return null when node_id in visited or nodes[node_id].kind != "mapping"
  let seen = visited.add(node_id)
  for entry in nodes[node_id].entries {
    let key = nodes[entry.key]
    return entry.value when key.kind == "scalar" and key.text == name
  }

  for entry in nodes[node_id].entries {
    let key = nodes[entry.key]
    continue unless key.kind == "scalar" and key.style == "plain" and key.text == "<<"
    let value = nodes[entry.value]
    if value.kind == "mapping" {
      if let found = mapping_value(nodes, entry.value, name, seen) { return found }
    } else if value.kind == "sequence" {
      for child in value.items { if let found = mapping_value(nodes, child, name, seen) { return found } }
    }
  }

  null
}

pure yaml_order(source: Str, path: List[Str], keys: List[Str]) -> List[Str] {
  let documents = yaml.compose(source) ?? []
  var ordered = []
  if ! documents.is_empty() and ! documents[0].is_empty() {
    let nodes = documents[0]
    var current = 0
    var valid = true
    for name in path {
      guard nodes[current].kind == "mapping" else {
        valid = false
        break
      }
      guard let next = mapping_value(nodes, current, name, set.from([])) else {
        valid = false
        break
      }
      current = next
    }

    if valid and nodes[current].kind == "mapping" {
      for name in merged_keys(nodes, current, set.from([])) {
        if name in keys and name not in ordered { ordered += [name] }
      }
    }
  }

  for name in keys { if name not in ordered { ordered += [name] } }
  ordered
}

pure edge_rows(repository: Str, file: Str, source: Str) -> List[finding.Finding] {
  guard let raw = yaml.decode(source) else { return [] }
  let doc = raw.require(Object) ?? {}
  let jobs = intent.field(doc, "jobs").require(Object) ?? {}
  collect {
    for job_id in yaml_order(source, ["jobs"], jobs.keys()) {
      guard let job = (jobs.get(job_id) ?? null).require(Object) else { continue }
      if let image = image_value(intent.field(job, "container")) {
        if is_edge(image) { yield failure(repository, file, f"Alpine edge is not approved in jobs.{job_id}.container") }
      }

      let services = intent.field(job, "services").require(Object) ?? {}
      for name in yaml_order(source, ["jobs", job_id, "services"], services.keys()) {
        if let image = image_value(services.get(name) ?? null) {
          if is_edge(image) {
            yield failure(repository, file, f"Alpine edge is not approved in jobs.{job_id}.services.{name}")
          }
        }
      }

      let steps = intent.field(job, "steps").require(List[Any]) ?? []
      for index, step in steps {
        guard let row = step.require(Object) else { continue }
        let uses = intent.field(row, "uses").require(Str) ?? ""
        if uses.starts_with("docker://") and is_edge(uses[9..]) {
          yield failure(repository, file, f"Alpine edge is not approved in jobs.{job_id}.steps[{index}].uses")
        }
      }
    }
  }
}

proc release_recipe(root: Path) -> Result[Str?, Error] {
  for name in makefiles.listed(root)? {
    let file = root / name
    continue when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
    guard let text = file.read_text() else { return Ok(null) }
    let lines = text.split("\n")
    let recipe = collect {
      for index, line in lines {
        continue unless rx"^(?:release|dist)(?:[-A-Za-z0-9_]*)?\s*:".matches(line)
        for following in lines[index + 1..] {
          break when following != "" and ! rx"(?u)^\s".matches(following)
          yield following
        }
      }
    }
    return Ok(if recipe.is_empty() { null } else { recipe.join("\n") })
  }

  Ok(null)
}

pure docker_stages(lines: List[alpine.LogicalLine]) -> List[Stage] {
  var stages: List[Stage] = []
  for line in lines {
    if let base = alpine.from_instruction(line.text, {}) {
      stages += [
        Stage(
          alias: if base.alias == null {
            null
          } else {
            casefold.fold(base.alias)
          },
          image: base.image,
          instructions: [],
        ),
      ]
    } else if ! stages.is_empty() {
      let last = stages[-1]
      stages = [
        @stages[..-1],
        Stage(alias: last.alias, image: last.image, instructions: [@last.instructions, line.text]),
      ]
    }
  }

  stages
}

pure builds_on_locked_image(lines: List[alpine.LogicalLine], image: policy.Image?) -> Bool {
  guard let approved = image else { return false }
  let stages = docker_stages(lines)
  ! stages.is_empty() and stages[-1].image == f"{approved.reference}@{approved.digest}"
}

pure installs_toolchain(lines: List[alpine.LogicalLine]) -> Bool {
  ! [line for line in lines if toolchain_install.matches(line.text)].is_empty()
}

pure copies_locked_rustup(lines: List[alpine.LogicalLine], image: policy.Image?) -> Bool {
  guard let approved = image else { return false }
  let stages = docker_stages(lines)
  return false when stages.len() < 2
  let expected = f"{approved.reference}@{approved.digest}"
  let allowed = [
    stage.alias
    for stage in stages[..-1]
    if stage.alias != null and stage.image == expected and stage.instructions.is_empty()
  ]
  for instruction in stages[-1].instructions {
    let hit = rx"^\s*(?i:COPY)\s+--from=(\S+)\s+/root/\.rustup/?\s+/root/\.rustup/?\s*$".captures(instruction)
    return true when ! hit.is_empty() and casefold.fold(hit[1]) in allowed
  }

  false
}

proc recipe_contract(root: Path, repository: Str, file: Str) -> Result[List[finding.Finding], Error] {
  let recipe = release_recipe(root)?
  if recipe == null {
    return Ok([failure(repository, file, "root Makefile must define a release or dist recipe for musl builds")])
  }

  if "-Z build-std=std" not in recipe or "-Z build-std-features=" not in recipe {
    return Ok(
      [
        failure(
          repository,
          file,
          "root Makefile release recipe must build std with -Z build-std=std and -Z build-std-features=",
        ),
      ],
    )
  }

  Ok([])
}

## Check the Rust release Dockerfile's pinned toolchain and build-std contract.
## A final stage on the canonical image takes its toolchain from that image, unless the file installs another.
export proc rust_contract(
  root: Path,
  repository: Str,
  lock: policy.Lock,
  relative: Str?,
) [fs, error] -> Result[List[finding.Finding], Error] {
  guard let file = relative else { return Ok([]) }
  guard let source = (root / file).read_text() else { |problem|
    return Ok([operational(repository, file, f"cannot read Dockerfile: {problem.message}")])
  }
  let lines = alpine.logical_lines(source)
  let arguments = alpine.arg_values(lines)
  let expanded = alpine.expand(source, arguments)
  if builds_on_locked_image(lines, lock.image) and ! installs_toolchain(alpine.logical_lines(expanded)) {
    return recipe_contract(root, repository, file)
  }

  let tools = lock.toolchain
  let verified = ! [mark for mark in ["sha256sum -c", "add --checksum=", "add --checksum "] if mark in casefold.fold(
    source,
  )].is_empty()
  var findings = recipe_contract(root, repository, file)?
  let versions = set.from(
    [
      rx"""rustup/archive/([^/\s"'\\]+)/""".captures(hit.text)[1]
      for hit in rx"""rustup/archive/([^/\s"'\\]+)/""".find(expanded)
    ],
  )
    .to_list() |> sort |> collect()
  for version in versions {
    if version != tools.rustup_version {
      findings += [failure(repository, file, f"rustup archive {version} is not approved {tools.rustup_version}")]
    }
  }

  if "llvm-prebuilt-musl" not in source {
    findings += [failure(repository, file, "Rust builder must install the musl-linked LLVM prebuilt")]
  }

  for entry in [
    ["LLVM_VERSION", tools.llvm_version, "LLVM version"],
    ["LLVM_RELEASE_SHA", tools.llvm_release, "LLVM release"],
  ] {
    if let Ok(value) = arguments.get(entry[0]) {
      if value != entry[1] { findings += [failure(repository, file, f"{entry[2]} {value} is not approved {entry[1]}")] }
    }
  }

  for hit in rx"llvm-musl-([0-9A-Za-z._-]+)".find(expanded) {
    let tag = rx"llvm-musl-([0-9A-Za-z._-]+)".captures(hit.text)[1]
    if tag not in [tools.llvm_version, f"{tools.llvm_version}-{tools.llvm_release}"] {
      findings += [failure(repository, file, "LLVM archive URL is not the approved release")]
    }
  }

  for entry in [
    ["MOLD_VERSION", tools.mold_version, "mold version"],
    ["MOLD_RELEASE_SHA", tools.mold_release, "mold release"],
  ] {
    if let Ok(value) = arguments.get(entry[0]) {
      if value != entry[1] { findings += [failure(repository, file, f"{entry[2]} {value} is not approved {entry[1]}")] }
    }
  }

  for hit in rx"mold-musl-([0-9A-Za-z._-]+)".find(expanded) {
    let tag = rx"mold-musl-([0-9A-Za-z._-]+)".captures(hit.text)[1]
    if tag not in [tools.mold_version, f"{tools.mold_version}-{tools.mold_release}"] {
      findings += [failure(repository, file, "mold archive URL is not the approved release")]
    }
  }

  for target in ["x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"] {
    if target not in source {
      findings += [failure(repository, file, f"Rust builder must install the {target} target")]
    }
  }

  if "rust-src" not in source and ! copies_locked_rustup(lines, lock.image) {
    findings += [failure(repository, file, "Rust builder must include the rust-src component")]
  }

  for entry in [
    ["musl-cargo", "Rust builder must provide the musl-cargo linker wrapper"],
    ["crtbegin", "Rust builder must provide musl CRT startup stubs"],
    ["libutil.a", "Rust builder must stub libutil.a from musl libc"],
  ] { if entry[0] not in source { findings += [failure(repository, file, entry[1])] } }

  if ! verified {
    findings += [failure(repository, file, "Rust builder must verify remote toolchain archives with sha256")]
  }

  Ok(findings)
}

pure indentation(line: Str) -> Int { rx"(?u)^\s*".find(line)[0].text.count_chars() }

pure yaml_step(source: Str, offset: Int) -> Str {
  let lines = source.split("\n")
  let prefix = bytes.from_text(source)[..offset] as Str
  let index = prefix.split("\n").len() - 1
  let indent = indentation(lines[index])
  var start = index
  while start > 0 {
    let previous = lines[start - 1]
    start -= 1
    break when previous.trim().starts_with("- ") and indentation(previous) <= indent
  }

  var end = lines.len()
  for cursor in range(start + 1, lines.len()) {
    if lines[cursor].trim().starts_with("- ") and indentation(lines[cursor]) < indent {
      end = cursor
      break
    }
  }

  lines[start..end].join("\n")
}

proc safe_reference(root: Path, raw: Str) -> Str? {
  let name = raw.trim()
  let file = if name.starts_with("/") { fp"{name}" } else { root / name }
  let relative = f"{file.relative_to(root)}"
  return null when relative.starts_with("/") or ".." in relative.split("/")
  var current = root
  for part in relative.split("/") {
    current = current / part
    return null when current.is_symlink() ?? false
  }

  return null unless file.is_file() ?? false
  guard let real = file.resolve() else { return null }
  guard let base = root.resolve() else { return null }
  if f"{real}" == f"{base / relative}" { relative } else { null }
}

proc workflow_references(root: Path, rows: List[Workflow]) -> Set[Str] {
  var found: Set[Str] = set.from([])
  let expression = rx"""(?m)(?:--file|(?:^|\s)-f)[= ]([^\s'"\\]+)|^\s*file:\s*([^\s'"#]+)"""
  for row in rows {
    continue unless musl_triple.matches(row.source)
    for hit in expression.find(row.source) {
      let captures = expression.captures(hit.text)
      let value = if captures[1] != "" { captures[1] } else { captures[2] }
      guard let relative = safe_reference(root, value) else { continue }
      let content = (root / relative).read_text()
      let mentions = if let Ok(source) = content { "musl" in casefold.fold(source) } else { true }
      if mentions or "musl" in casefold.fold(yaml_step(row.source, hit.start)) { found = found.add(relative) }
    }
  }

  found
}

pure docker_name(name: Str) -> Bool { rx"^(?:Dockerfile(?:\..+)?|.+\.Dockerfile)$".matches(name) }

proc find_dockerfiles(root: Path, refs: Set[Str]) -> Result[List[Str]] {
  var pending = [root]
  var found = refs
  while ! pending.is_empty() {
    let directory = pending[-1]
    pending = pending[..-1]
    for file in checkout_tree.paths(root, directory)? {
      continue when file.is_symlink() ?? false
      if file.is_dir() ?? false {
        if file.name() not in ignored { pending += [file] }
      } else if (file.is_file() ?? false) and docker_name(file.name()) {
        found = found.add(f"{file.relative_to(root)}")
      }
    }
  }

  Ok(found.to_list() |> sort-by(lower) |> collect())
}

proc host_build_findings(
  root: Path,
  repository: Str,
  adapter: policy.Adapter?,
  rows: List[Workflow],
) -> Result[List[finding.Finding]] {
  let zzz_pinned = adapter != null and adapter.kind == "zzz" and adapter.zig_archive_sha256 != null
  let result = collect {
    for row in rows {
      let text = clean(row.source)
      continue unless release_contract.release_kind(root, text)? == "binary" and musl_triple.matches(text)
      continue unless rx"(?m)^\s*runs-on:\s*ubuntu-".matches(text)
      continue unless [marker for marker in [
        "container:",
        "docker build",
        "docker run",
        "docker/build-push-action",
        "docker/setup-buildx-action",
        "DOCKER_PLATFORM",
      ] if marker in text].is_empty()
      continue when zzz_pinned
      yield failure(
        repository,
        row.path,
        "binary prerelease must build Linux musl targets in a container or through Docker",
      )
    }
  }
  Ok(result)
}

pure selected_adapter(lock: policy.Lock, repository: Str) -> policy.Adapter? {
  if let Ok(value) = lock.adapters.get(repository) { return value }
  null
}

pure workflow_map(rows: List[Workflow]) -> Map[Str, Str] {
  var result: Map[Str, Str] = {}
  for row in rows { result = result.set(row.path, row.source) }
  result
}

proc docker_policies() -> Result[DockerPolicies] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent() / "policy/owned-tools-image.toml"
  fail f"owned-tools image policy is missing or not a regular file: {file}" when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
  let source = file.read_text()?
  let doc = codec.decode("toml", source)?.require(Object)?
  let owned = policy.Image(
    reference: intent.field(doc, "reference").require()?,
    digest: intent.field(doc, "digest").require()?,
  )
  let current = alpine.current()
  let urls = if let Ok(value) = current {
    [f"{value.base}{value.branch}/main", f"{value.base}{value.branch}/community"]
  } else {
    []
  }
  Ok({repositories: urls, owned})
}

## Evaluate the musl rule against a supplied, already validated policy.
export proc check_with(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
  lock: policy.Lock,
) [fs, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private or "fork" in tags or "macos" in tags
  let workflows = workflow_data(root, repository)?
  var findings = workflows.problems
  for row in workflows.rows { findings += edge_rows(repository, row.path, row.source) }
  let adapter = selected_adapter(lock, repository)
  if adapter != null and adapter.kind in ["python-build", "chromium-build"] {
    findings += adapters.lock_findings(root, repository, lock, adapter)?
    return Ok(docker.apply_stock_exemptions(repository, findings, lock.stock_alpine_exemptions))
  }

  var references = workflow_references(root, workflows.rows)
  if adapter != null and adapter.kind == "cmake-build" and adapter.dockerfile != null {
    let file = root / adapter.dockerfile
    if ! (file.is_file() ?? false) or (file.is_symlink() ?? false) {
      findings += [operational(repository, adapter.dockerfile, "adapter Dockerfile is missing")]
    } else {
      references = references.add(adapter.dockerfile)
    }

    findings += adapters.lock_findings(root, repository, lock, adapter)?
  }

  let candidates = find_dockerfiles(root, references)?
  let require_table = adapter == null or adapter.kind != "git-build"
  var inputs: Map[Str, Str] = {}
  var read_errors: Map[Str, Str] = {}
  let selected = collect {
    for relative in candidates {
      let source = (root / relative).read_text()
      if let Ok(content) = source {
        if docker.dockerfile_in_scope(content, relative in references) {
          yield relative
          inputs = inputs.set(relative, content)
        }
      } else if let Err(problem) = source {
        yield relative
        read_errors = read_errors.set(relative, problem.message)
      }
    }
  }
  let shared = if inputs.is_empty() { DockerPolicies([], null) } else { docker_policies()? }
  for relative in selected {
    if let Ok(problem) = read_errors.get(relative) {
      findings += [operational(repository, relative, f"cannot read Dockerfile: {problem}")]
      continue
    }

    guard let source = inputs.get(relative) else { continue }
    let result = docker.analyze(
      repository,
      lock,
      relative,
      source,
      adapter,
      require_table,
      shared.repositories,
      shared.owned,
    )?
    findings += result.findings
  }

  if release_contract.has_binary_release_contract(root, repository, tags) and ((root / "Cargo.toml").is_file() ?? false) {
    let file = if "Dockerfile" in selected { "Dockerfile" } else if selected.is_empty() { null } else { selected[0] }
    findings += rust_contract(root, repository, lock, file)?
  }

  if adapter != null {
    findings += adapters.workflow_findings(root, repository, lock, adapter, workflow_map(workflows.rows))?
  }

  findings += host_build_findings(root, repository, adapter, workflows.rows)?
  var seen: Set[Str] = set.from([])
  let unique: List[finding.Finding] = collect {
    for item in findings {
      let file = item.file ?? ""
      let key = f"{file}\0{item.message}\0{item.kind}"
      if key not in seen {
        seen = seen.add(key)
        yield item
      }
    }
  }
  Ok(docker.apply_stock_exemptions(repository, unique, lock.stock_alpine_exemptions))
}

## Produce validated file changes using a supplied policy, without writing a checkout.
export proc plan_with(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
  lock: policy.Lock,
) [fs, env, error] -> Result[Map[Str, Str], Error] {
  return Ok({}) when private or "fork" in tags or "macos" in tags
  let adapter = selected_adapter(lock, repository)
  return Ok({}) when adapter != null and adapter.kind in ["python-build", "chromium-build", "cmake-build"]
  let workflows = workflow_data(root, repository)?
  let references = workflow_references(root, workflows.rows)
  let candidates = find_dockerfiles(root, references)?
  let require_table = adapter == null or adapter.kind != "git-build"
  var changes: Map[Str, Str] = {}
  var content: Map[Str, Str] = {}
  for relative in candidates {
    if let Ok(source) = (root / relative).read_text() {
      if docker.dockerfile_in_scope(source, relative in references) { content = content.set(relative, source) }
    }
  }

  if ! content.is_empty() {
    let shared = docker_policies()?
    for relative in candidates {
      guard let source = content.get(relative) else { continue }
      let analysis = docker.analyze(
        repository,
        lock,
        relative,
        source,
        adapter,
        require_table,
        shared.repositories,
        shared.owned,
      )?
      if ! analysis.edits.is_empty() {
        let fixed = docker.apply_edits(source, analysis.edits)
        if fixed != source { changes = changes.set(relative, fixed) }
      }
    }
  }

  if adapter != null and adapter.kind == "node-build" and adapter.workflow != null {
    let file = root / adapter.workflow
    if ! (file.is_symlink() ?? false) and (file.is_file() ?? false) {
      if let Ok(source) = file.read_text() {
        let fixed = adapters.fixed_node_workflow(source, lock, "stable")?
        if fixed != source { changes = changes.set(adapter.workflow, fixed) }
      }
    }
  }

  if adapter != null and adapter.kind == "zzz" and adapter.zig_archive_sha256 != null {
    for row in workflows.rows {
      continue unless rx"""https://ziglang\.org/download/[0-9][^/\s"']*/zig-[^\s"']+\.tar\.xz""".matches(row.source)
      continue when adapter.zig_archive_sha256 in row.source
      let fixed = adapters.fixed_zig_workflow(row.source, adapter.zig_archive_sha256)
      if fixed != row.source { changes = changes.set(row.path, fixed) }
    }
  }

  Ok(changes)
}

## Check the repository against the selected fleet policy.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  private = false,
) [fs, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private or "fork" in tags or "macos" in tags
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent() / "policy/musl-toolchain.toml"
  let loaded = policy.load(file)
  if let Err(problem) = loaded { return Ok([operational(repository, "musl-toolchain.toml", problem.message)]) }
  check_with(root, repository, tags, private, loaded?)
}

## Return the rule's validated file plan against the selected fleet policy.
export proc plan(
  root: Path,
  repository: Str,
  tags: List[Str],
  private = false,
) [fs, env, error] -> Result[Map[Str, Str], Error] {
  return Ok({}) when private or "fork" in tags or "macos" in tags
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let file = catalog.parent() / "policy/musl-toolchain.toml"
  guard let lock = policy.load(file) else { return Ok({}) }
  plan_with(root, repository, tags, private, lock)
}
