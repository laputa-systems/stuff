##! Audit shared shell command portability.
use casefold
use command_scan
use command_surface
use finding
use fleet.api
use fleet.intent
use ownedpolicy

type Object = Map[Str, Any]
type Rule = {commands: List[Str], arguments: List[Str], options: List[Str], patterns: List[Regex], use_text: Str, letters: Str}
type Exemption = {name: Str, reason: Str, reassess: Str, paths: List[Str]}
type Policy = {rules: List[Rule], exempt: Map[Str, Exemption]}
type Entry = {key: Int, value: Int}
type Node = {column: Int, end_column: Int, end_line: Int, entries: List[Entry], items: List[Int], kind: Str, line: Int, style: Str, text: Str}
type RunLine = {line: Int, exempt: Bool}
const id = "shell-portability"
const policy_name = "fleet/policy/shell-portability.toml"
const ignored = [".git", ".work", "work", "node_modules", "vendor", "dist", "build", "target", ".venv", "venv", "__pycache__", ".zig-cache", "zig-cache", "zig-pkg", ".next", ".nuxt", "third_party", ".cache", "coverage", ".tox", "eggs", ".direnv", "result", "Pods", "DerivedData", ".cargo-home", ".idea", ".vscode"]
pure field(row: Object, key: Str) -> Any { intent.field(row, key) }
pure strings(raw: Any, label: Str) -> Result[List[Str], Error] {
  return Ok([]) when raw == null
  guard let rows = raw.require(List[Any]) else { fail f"{label} must be a list of non-empty strings" }
  var result = []
  for row in rows {
    guard let value = row.require(Str) else { fail f"{label} must be a list of non-empty strings" }
    fail f"{label} must be a list of non-empty strings" when value.trim() == ""
    result += [value.trim()]
  }
  Ok(result)
}
pure parse(source: Str) -> Result[Policy, Error] {
  let decoded = toml.decode(source) ?? { fail f"cannot load shell-portability policy: {.message}" }
  let doc = decoded.require(Object)?
  let unknown = [item.key for item in doc if item.key not in ["version", "rule", "exempt"]]
  fail "shell-portability.toml needs version = 1 and known keys only" unless unknown.is_empty() and field(doc, "version") is 1
  let entries = field(doc, "rule").require(List[Any]) ?? []
  fail "shell-portability.toml needs a non-empty [[rule]] list" when entries.is_empty()
  var rules: List[Rule] = []
  for index, entry in entries {
    let label = f"rule[{index}]"
    guard let row = entry.require(Object) else { fail f"{label} must be a table" }
    let extra = [item.key for item in row if item.key not in ["commands", "arguments", "options", "patterns", "use", "letters"]] |> sort |> collect()
    fail f"{label} has unknown keys: {extra.join(", ")}" unless extra.is_empty()
    let commands = strings(field(row, "commands"), f"{label}.commands")?
    fail f"{label}.commands must name at least one command" when commands.is_empty()
    let use_text = field(row, "use").require(Str) ?? ""
    fail f"{label}.use must be a non-empty replacement description" when use_text.trim() == ""
    let letters = if "letters" in row { field(row, "letters").require(Str) ?? { |failure| fail f"{label}.letters must be a string" } } else { "" }
    var patterns: List[Regex] = []
    for pattern in strings(field(row, "patterns"), f"{label}.patterns")? {
      let compiled = regex.compile("(?u)" + pattern) ?? { fail f"{label}.patterns entry {ownedpolicy.repr(pattern)} is not a valid regex: {.message}" }
      patterns += [compiled]
    }
    rules += [Rule(commands:, arguments: strings(field(row, "arguments"), f"{label}.arguments")?, options: strings(field(row, "options"), f"{label}.options")?, patterns:, use_text: use_text.trim(), letters:)]
  }
  let raw = field(doc, "exempt")
  let empty: Object = {}
  let exempt_rows = if raw == null { empty } else { raw.require(Object) ?? { |failure| fail "[exempt] must be a table of OWNER/REPO entries" } }
  var exempt: Map[Str, Exemption] = {}
  for item in exempt_rows {
    let name = item.key
    let components = name.split("/")
    fail f"exempt.{name} is not an OWNER/REPO catalog key" unless components.len() == 2
    guard let row = item.value.require(Object) else { fail f"exempt.{name} must be a table with reason and reassess" }
    let extra = [entry.key for entry in row if entry.key not in ["reason", "reassess", "paths"]] |> sort |> collect()
    fail f"exempt.{name} has unknown keys: {extra.join(", ")}" unless extra.is_empty()
    let reason = field(row, "reason").require(Str) ?? ""
    let reassess = field(row, "reassess").require(Str) ?? ""
    fail f"exempt.{name} needs non-empty reason and reassess strings" when reason.trim() == "" or reassess.trim() == ""
    let path_values = strings(field(row, "paths"), f"exempt.{name}.paths") ?? { |failure| fail f"exempt.{name}.paths must be a list of non-empty glob strings" }
    exempt = exempt.set(casefold.fold(name), Exemption(name:, reason: reason.trim(), reassess: reassess.trim(), paths: path_values))
  }
  Ok(Policy(rules:, exempt:))
}

pure option_hit(words: List[Str], spec: Str, letters: Str) -> Bool {
  if " " in spec {
    let parts = spec.split(" ")
    for i in range(words.len()) {
      if i + parts.len() <= words.len() and words[i..i + parts.len()] == parts { return true }
    }
    return false
  }
  if spec.starts_with("--") { return [word for word in words if word == spec or word.starts_with(spec + "=")].len() > 0 }
  if spec.count_chars() == 2 {
    let option = spec[1..2]
    for word in words {
      continue unless rx"^-[A-Za-z0-9]".matches(word) and !word.starts_with("--")
      let body = word[1..]
      if rx"^[A-Za-z0-9]+$".matches(body) {
        if letters != "" and ![c for c in body if c not in letters].is_empty() { continue }
        if option in body { return true }
      } else if body.starts_with(option) { return true }
    }
    return false
  }
  spec in words
}
pure hits(rule: Rule, words: List[Str]) -> List[Str] {
  var scan = words
  for i, word in words { if word == "--" { scan = words[..i]; break } }
  var result = []
  if rule.arguments.is_empty() and rule.options.is_empty() and rule.patterns.is_empty() { result += [""] }
  if !rule.arguments.is_empty() and scan.len() >= rule.arguments.len() and scan[..rule.arguments.len()] == rule.arguments { result += [rule.arguments.join(" ")] }
  for option in rule.options { if option_hit(scan, option, rule.letters) { result += [option] } }
  for pattern in rule.patterns {
    for word in scan { if pattern.matches(word) { result += ["argument " + ownedpolicy.repr(word)]; break } }
  }
  result
}
pure platform(name: Str) -> Bool {
  let parts = name.split("/")
  for part in parts[..parts.len() - 1] { return true when part in ["darwin", "macos", "linux", "alpine"] }
  let base = parts[-1]
  rx"^.*(?:_linux\..*|_darwin\..*|_macos\..*|-linux|-macos)$".matches(base)
}
pure family(label: Str) -> Str? {
  let value = casefold.fold(label)
  if "macos" in value or "xcode" in value or "mac-os" in value { return "macos" }
  if "windows" in value or "win-" in value { return "windows" }
  if "alpine" in value { return "alpine" }
  for name in ["ubuntu", "debian", "linux", "fedora", "centos", "rocky", "almalinux", "amzn", "amazon", "suse", "opensuse"] { return "linux" when name in value }
  null
}
pure single_os(nodes: List[Node], index: Int?) -> Bool {
  guard let i = index else { return false }
  let node = nodes[i]
  if node.kind == "scalar" { return r"${{" not in node.text and family(node.text) != null }
  return false unless node.kind == "sequence" and !node.items.is_empty()
  var value: Str? = null
  for child in node.items {
    let item = nodes[child]
    return false unless item.kind == "scalar" and r"${{" not in item.text
    guard let current = family(item.text) else { return false }
    return false when value != null and value != current
    value = current
  }
  value != null
}
pure member_depth(nodes: List[Node], index: Int, key: Str, depth: Int) -> Int? {
  return null when depth > 128
  let node = nodes[index]
  if node.kind == "sequence" {
    for item in node.items { if let found = member_depth(nodes, item, key, depth + 1) { return found } }
    return null
  }
  return null unless node.kind == "mapping"
  for entry in node.entries { if nodes[entry.key].kind == "scalar" and nodes[entry.key].text == key { return entry.value } }
  for entry in node.entries {
    if nodes[entry.key].kind == "scalar" and nodes[entry.key].text == "<<" {
      if let found = member_depth(nodes, entry.value, key, depth + 1) { return found }
    }
  }
  null
}
pure member(nodes: List[Node], index: Int, key: Str) -> Int? { member_depth(nodes, index, key, 0) }
pure collect_runs(nodes: List[Node], index: Int, exempt: Bool, depth: Int) -> List[RunLine] {
  return [] when depth > 128
  let node = nodes[index]
  var result: List[RunLine] = []
  if node.kind == "mapping" {
    for entry in node.entries {
      let key = nodes[entry.key]
      let value = nodes[entry.value]
      if key.kind == "scalar" and key.text == "run" and value.kind == "scalar" {
        let line = if value.style in ["literal", "folded"] { key.line + 1 } else if value.line > key.line { value.line } else { key.line }
        result += [RunLine(line:, exempt:)]
      } else { result += collect_runs(nodes, entry.value, exempt, depth + 1) }
    }
  } else if node.kind == "sequence" {
    for item in node.items { result += collect_runs(nodes, item, exempt, depth + 1) }
  }
  result
}
pure unique_keys(nodes: List[Node], index: Int, depth: Int) -> Bool {
  return false when depth > 128
  let node = nodes[index]
  if node.kind == "mapping" {
    var seen: Set[Str] = set.from([])
    for entry in node.entries {
      let key = nodes[entry.key]
      return false unless key.kind == "scalar"
      return false when key.text in seen
      seen = seen.add(key.text)
      return false unless unique_keys(nodes, entry.value, depth + 1)
    }
  } else if node.kind == "sequence" {
    for item in node.items { return false unless unique_keys(nodes, item, depth + 1) }
  }
  true
}
pure workflow_lines(source: Str) -> List[RunLine] {
  let docs = yaml.compose(source) ?? []
  return [] unless docs.len() == 1 and !docs[0].is_empty()
  let nodes = docs[0]
  return [] unless unique_keys(nodes, 0, 0)
  var all = collect_runs(nodes, 0, false, 0)
  if let jobs = member(nodes, 0, "jobs") {
    if nodes[jobs].kind == "mapping" {
      for entry in nodes[jobs].entries {
        let job = entry.value
        continue unless nodes[job].kind == "mapping"
        let rows = collect_runs(nodes, job, single_os(nodes, member(nodes, job, "runs-on")), 0)
        for row in rows { all = [@[old for old in all if old.line != row.line], row] }
      }
    }
  }
  all
}
pure site_exempt(site: command_scan.CallSite, files: List[command_surface.SurfaceFile], workflows: Map[Str, List[RunLine]]) -> Bool {
  return true when platform(site.path)
  for file in files {
    continue unless file.path == site.path
    return true when file.kind == "dockerfile"
    if file.kind == "workflow" {
      var nearest = -1
      var answer = false
      for row in workflows.get(file.path) ?? [] {
        if row.line <= site.line and row.line > nearest { nearest = row.line; answer = row.exempt }
      }
      return answer
    }
  }
  false
}
pure compare(left: finding.Finding, right: finding.Finding) -> Bool {
  let a = left.file ?? ""
  let b = right.file ?? ""
  if a != b { return a < b }
  if left.line != right.line { return (left.line ?? 0) < (right.line ?? 0) }
  left.message < right.message
}
pure evaluate(repository: Str, policy: Policy, files: List[command_surface.SurfaceFile], sites: List[command_scan.CallSite]) -> List[finding.Finding] {
  var rows: List[finding.Finding] = []
  var workflows: Map[Str, List[RunLine]] = {}
  for file in files { if file.kind == "workflow" { workflows = workflows.set(file.path, workflow_lines(file.text)) } }
  for site in sites {
    continue when site_exempt(site, files, workflows)
    for rule in policy.rules {
      continue unless site.name in rule.commands
      for hit in hits(rule, site.arguments) {
        let label = site.name + (if hit == "" { "" } else { " " + hit })
        let message = f"{label} is not portable in shared shell; {rule.use_text}"
        let row = finding.Finding(repository:, rule: id, file: site.path, message:, severity: "error", fixable: false, kind: "violation", line: site.line, column: null, code: null)
        var at = 0
        while at < rows.len() and !compare(row, rows[at]) { at += 1 }
        rows = [@rows[..at], row, @rows[at..]]
      }
    }
  }
  rows
}

## Evaluate supplied call sites against policy text without inspecting a checkout.
export pure evaluate_text(repository: Str, source: Str, files: List[command_surface.SurfaceFile], sites: List[command_scan.CallSite]) -> Result[List[finding.Finding], Error] {
  Ok(evaluate(repository, parse(source)?, files, sites))
}

pure glob(pattern: Str, value: Str) -> Bool {
  let chars = [c for c in pattern]
  var expression = "(?s)^"
  var i = 0
  while i < chars.len() {
    let c = chars[i]
    if c == "*" { expression += ".*" } else if c == "?" { expression += "." } else if c == "[" {
      var end = i + 1
      if end < chars.len() and chars[end] == "!" { end += 1 }
      if end < chars.len() and chars[end] == "]" { end += 1 }
      while end < chars.len() and chars[end] != "]" { end += 1 }
      if end == chars.len() { expression += "\\[" } else {
        var group = chars[i + 1..end].join("")
        if group.starts_with("!") { group = "^" + group[1..] } else if group.starts_with("^") { group = "\\" + group }
        expression += "[" + group + "]"
        i = end
      }
    } else {
      if c in [".", "+", "(", ")", "{", "}", "|", "^", "$", "\\"] { expression += "\\" }
      expression += c
    }
    i += 1
  }
  if let Ok(compiled) = regex.compile(expression + "$") { compiled.matches(value) } else { false }
}
proc walk(root: Path, relative: Str) [fs, error] -> Result[List[command_surface.SurfaceFile], Error] {
  let directory = if relative == "" { root } else { root / relative }
  guard let children = fs.children(directory) else { return Ok([]) }
  let names = [child.path.name() for child in children] |> sort |> collect()
  var files: List[command_surface.SurfaceFile] = []
  var dirs = []
  for name in names {
    let item = directory / name
    continue when item.is_symlink() ?? false
    let next = if relative == "" { name } else { relative + "/" + name }
    if item.is_dir() ?? false {
      if name not in ignored { dirs += [next] }
    } else if (item.is_file() ?? false) and command_surface.candidate_path(next) {
      if let Ok(text) = item.read_text() {
        if let found = command_surface.surface_file(next, text) { files += [found] }
      }
    }
  }
  for sub in dirs { files += walk(root, sub)? }
  Ok(files)
}
pure violation(repository: Str, message: Str) -> finding.Finding { finding.finding(repository, id, policy_name, message) }
proc known_repositories(catalog: Path) [fs, env, error] -> Result[List[Str], Error] {
  let data = api.load_catalog(catalog)?
  let repos = intent.object_at(data, "repos")?
  var result = []
  for owner in repos {
    for repo in owner.value.require(Object)? {
      let tags = repo.value.require(List[Str])?
      if "IGNORE" not in tags { result += [f"{owner.key}/{repo.key}"] }
    }
  }
  Ok(result)
}
pure fold_key(name: Str) -> Str { casefold.fold(name) }
## Check command portability against the fleet policy and catalog.
export proc check(root: Path, repository: Str, tags: List[Str]) [fs, env, process, error] -> Result[List[finding.Finding], Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy_path = catalog.parent() / "policy/shell-portability.toml"
  let contents = policy_path.read_text() ?? { return Ok([finding.finding(repository, id, policy_name, f"cannot load shell-portability policy: {.message}", "operational")]) }
  let policy = parse(contents) ?? { return Ok([finding.finding(repository, id, policy_name, .message, "operational")]) }
  var diagnostics: List[finding.Finding] = []
  if !policy.exempt.is_empty() {
    let known = known_repositories(catalog) ?? { return Ok([finding.finding(repository, id, policy_name, .message, "operational")]) }
    let ordered = known |> sort-by(fold_key) |> collect()
    if ordered.is_empty() or repository == ordered[0] {
      for entry in policy.exempt {
        if entry.value.name not in known { diagnostics += [violation(repository, f"exempt.{entry.value.name} is not an active catalog repository")] }
      }
    }
  }
  let files = walk(root, "")?
  let sites = command_scan.call_sites(files) ?? { return Ok([@diagnostics, finding.finding(repository, id, null, .message, "operational")]) }
  let rows = evaluate(repository, policy, files, sites)
  guard let exempt = policy.exempt.get(casefold.fold(repository)) else { return Ok(diagnostics + rows) }
  if !exempt.paths.is_empty() {
    var remaining: List[finding.Finding] = []
    var count = 0
    for row in rows {
      var covered = false
      for pattern in exempt.paths { if glob(pattern, row.file ?? "") { covered = true; break } }
      if covered { count += 1 } else { remaining += [row] }
    }
    if count == 0 { remaining += [violation(repository, f"stale exemption for {exempt.name}: its paths match no shell-portability finding in this repository ({exempt.reason}); remove it")] }
    return Ok(diagnostics + remaining)
  }
  if !rows.is_empty() { return Ok(diagnostics) }
  Ok([@diagnostics, violation(repository, f"stale exemption for {exempt.name}: it matches no shell-portability finding in this repository ({exempt.reason}); remove it or restore the portable spelling it was granted for")])
}
