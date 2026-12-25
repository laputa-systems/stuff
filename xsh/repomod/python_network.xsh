##! Detect network calls in Python tests using native syntax validation and ast-grep.
use command_scan
use finding
use python_syntax

type Object = Map[Str, Any]

type Span = {text: Str, start: Int, end: Int}

enum NodeKind {
    ParseError,
    Function,
    Class,
    Call,
    Attribute,
    Assignment,
    Alias,
    FromModule,
    Decorator,
    Identifier,
    DottedName,
    Import,
    ImportFrom,
    Decorated,
    Parameters,
    TypedParameter,
    DefaultParameter,
    TypedDefaultParameter,
    ListSplat,
    DictSplat,
    Block,
    ListNode,
    TupleNode,
    If,
    Elif,
    For,
    While,
    With,
    Try,
    Except,
    Case,
    Match,
}

const import_kinds: List[NodeKind] = [.Import, .ImportFrom]
const marker_kinds: List[NodeKind] = [.Attribute, .Call, .Identifier]
const marker_parents: List[NodeKind] = [.Attribute, .Call, .ListNode, .TupleNode]
const scope_kinds: List[NodeKind] = [.Function, .Class, .Block, .Decorated, .Decorator]

type Node = {kind: NodeKind, text: Str, start: Int, end: Int, line: Int, column: Int, captures: Map[Str, Span]}

type Mark = {marked: Bool, reason: Bool}

type ImportRank = {a_group: Int, b_depth: Int, c_offset: Int}

type RankedImport = {node: Node, rank: ImportRank}

const rule_id = "python-network-tests"
const marker = "pytest.mark.enable_network"
const skipped = [
  ".git",
  ".mypy_cache",
  ".nox",
  ".pytest_cache",
  ".ruff_cache",
  ".tox",
  ".venv",
  ".work",
  "__pycache__",
  "build",
  "dist",
  "fixtures",
  "node_modules",
  "site-packages",
  "target",
  "third_party",
  "vendor",
  "venv",
]
const socket_calls = [
  "create_connection",
  "create_server",
  "fromfd",
  "getaddrinfo",
  "getfqdn",
  "gethostbyaddr",
  "gethostbyname",
  "gethostbyname_ex",
  "gethostname",
  "getnameinfo",
  "getservbyname",
  "getservbyport",
  "if_indextoname",
  "if_nameindex",
  "if_nametoindex",
  "sethostname",
  "socket",
  "socketpair",
]
const urllib_calls = [
  "request.build_opener",
  "request.install_opener",
  "request.urlopen",
  "request.urlretrieve",
  "urlopen",
  "urlretrieve",
]
const network_modules = ["requests", "httpx", "socket", "urllib"]
const definition_rules = r"""
  id: function
  language: python
  rule:
    all:
      - kind: function_definition
      - has: {field: name, pattern: "$NAME"}
      - has: {field: parameters, pattern: "$PARAMS"}
      - has: {field: body, pattern: "$BODY"}
  ---
  id: class
  language: python
  rule:
    all:
      - kind: class_definition
      - has: {field: name, pattern: "$NAME"}
      - has: {field: body, pattern: "$BODY"}
  """
const call_rules = r"""
  id: call
  language: python
  rule:
    all:
      - kind: call
      - has: {field: function, pattern: "$TARGET"}
  """
const attribute_rules = r"""
  id: attribute
  language: python
  rule:
    all:
      - kind: attribute
      - has: {field: object, pattern: "$OBJECT"}
      - has: {field: attribute, pattern: "$FIELD"}
  """
const binding_rules = r"""
  id: assignment
  language: python
  rule:
    all:
      - kind: assignment
      - has: {field: left, pattern: "$LEFT"}
      - has: {field: right, pattern: "$RIGHT"}
  ---
  id: alias
  language: python
  rule:
    all:
      - kind: aliased_import
      - has: {field: name, pattern: "$NAME"}
      - has: {field: alias, pattern: "$ALIAS"}
  ---
  id: from_module
  language: python
  rule:
    all:
      - kind: import_from_statement
      - has: {field: module_name, pattern: "$MODULE"}
  ---
  id: decorator
  language: python
  rule:
    all:
      - kind: decorator
      - has: {pattern: "$EXPR"}
  """

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure obj(value: Any) -> Object { value.require(Object) ?? {} }

pure span(value: Any) -> Span {
  let row = obj(value)
  let range_value = obj(field(row, "range"))
  let offsets = obj(field(range_value, "byteOffset"))
  {
    text: field(row, "text").require(Str) ?? "",
    start: field(offsets, "start").require(Int) ?? -1,
    end: field(offsets, "end").require(Int) ?? -1,
  }
}

pure parse_kind(value: Str) -> Result[NodeKind, Error] {
  match value {
    "ERROR" => Ok(.ParseError)
    "function" => Ok(.Function)
    "class" => Ok(.Class)
    "call" => Ok(.Call)
    "attribute" => Ok(.Attribute)
    "assignment" => Ok(.Assignment)
    "alias" => Ok(.Alias)
    "from_module" => Ok(.FromModule)
    "decorator" => Ok(.Decorator)
    "identifier" => Ok(.Identifier)
    "dotted_name" => Ok(.DottedName)
    "import_statement" => Ok(.Import)
    "import_from_statement" => Ok(.ImportFrom)
    "decorated_definition" => Ok(.Decorated)
    "parameters" => Ok(.Parameters)
    "typed_parameter" => Ok(.TypedParameter)
    "default_parameter" => Ok(.DefaultParameter)
    "typed_default_parameter" => Ok(.TypedDefaultParameter)
    "list_splat_pattern" => Ok(.ListSplat)
    "dictionary_splat_pattern" => Ok(.DictSplat)
    "block" => Ok(.Block)
    "list" => Ok(.ListNode)
    "tuple" => Ok(.TupleNode)
    "if_statement" => Ok(.If)
    "elif_clause" => Ok(.Elif)
    "for_statement" => Ok(.For)
    "while_statement" => Ok(.While)
    "with_statement" => Ok(.With)
    "try_statement" => Ok(.Try)
    "except_clause" => Ok(.Except)
    "case_clause" => Ok(.Case)
    "match_statement" => Ok(.Match)
    else => fail f"unknown ast-grep node kind: {value}"
  }
}

pure parse_nodes(raw: Str) -> Result[List[Node], Error] {
  let decoded = codec.decode("json", raw)?.require(List[Any])?
  let nodes: List[Node] = collect {
    for item in decoded {
      let row = item.require(Object)?
      let s = span(item)
      let region = obj(field(row, "range"))
      let position = obj(field(region, "start"))
      let singles = obj(field(obj(field(row, "metaVariables")), "single"))
      var captures: Map[Str, Span] = {}
      for entry in singles { captures = captures.set(entry.key, span(entry.value)) }
      yield {
        kind: parse_kind(field(row, "ruleId").require()?)?,
        text: s.text,
        start: s.start,
        end: s.end,
        line: (field(position, "line").require(Int) ?? 0) + 1,
        column: (field(position, "column").require(Int) ?? 0) + 1,
        captures,
      }
    }
  }
  Ok(nodes)
}

pure node_key(node: Node) -> Int { node.start }

pure kind_rules(kinds: List[Str]) -> Str {
  [f"id: {kind}\nlanguage: python\nrule:\n  kind: {kind}\n" for kind in kinds].join("---\n")
}

# Scan in groups: ast-grep repeats source text for every match, and one scan of a large test file exceeds the
# runtime's 16 MiB capture limit.
proc scan(source: Str, binary: Path) -> Result[List[Node], Error] {
  let statements = [
    "dotted_name",
    "import_statement",
    "import_from_statement",
    "decorated_definition",
    "parameters",
    "typed_parameter",
    "default_parameter",
    "typed_default_parameter",
    "list_splat_pattern",
    "dictionary_splat_pattern",
    "block",
    "list",
    "tuple",
    "if_statement",
    "elif_clause",
    "for_statement",
    "while_statement",
    "with_statement",
    "try_statement",
    "except_clause",
    "case_clause",
    "match_statement",
  ]
  let groups = [
    kind_rules(["ERROR", "identifier"]),
    attribute_rules,
    call_rules,
    binding_rules,
    definition_rules,
    kind_rules(statements),
  ]
  let input = bytes.from_text(source)
  let found: List[Node] = collect {
    for rules in groups {
      let result = run.capture --bytes --timeout=300s $binary scan --inline-rules $rules --json=compact --stdin < $input
      fail f"ast-grep scan failed: {result.stderr.utf8() ?? "invalid stderr"}" unless result.status.ok
      yield @parse_nodes(result.stdout as Str)?
    }
  }

  let nodes = found |> sort-by(node_key) |> collect()
  for node in nodes { fail f"ast-grep could not parse Python at line {node.line}" when node.kind == .ParseError }
  Ok(nodes)
}

pure contains(node: Node, s: Span) -> Bool { node.start <= s.start and node.end >= s.end }

pure node_span(node: Node) -> Span { {text: node.text, start: node.start, end: node.end} }

pure capture(node: Node, name: Str) -> Span { node.captures.get(name) ?? {text: "", start: -1, end: -1} }

pure in_span(node: Node, s: Span) -> Bool { node.start >= s.start and node.end <= s.end }

pure at(nodes: List[Node], s: Span, kind: NodeKind) -> Node? {
  for node in nodes { return node when node.kind == kind and node.start == s.start and node.end == s.end }
  null
}

pure dotted(nodes: List[Node], s: Span) -> Str? {
  if let ident = at(nodes, s, .Identifier) { return ident.text }
  guard let attribute = at(nodes, s, .Attribute) else { return null }
  guard let base = dotted(nodes, capture(attribute, "OBJECT")) else { return null }
  base + "." + capture(attribute, "FIELD").text
}

pure target_name(nodes: List[Node], s: Span) -> Str? {
  if let call = at(nodes, s, .Call) { return dotted(nodes, capture(call, "TARGET")) }
  dotted(nodes, s)
}

pure resolve(name: Str, imports: Map[Str, Str]) -> Str {
  let parts = name.split(".")
  let first = imports.get(parts[0]) ?? parts[0]
  if parts.len() == 1 { first } else { first + "." + parts[1..].join(".") }
}

pure network(name: Str) -> Bool {
  let parts = name.split(".")
  return false when parts.len() < 2
  let rest = parts[1..].join(".")
  parts[0] in ["requests", "httpx"] or (parts[0] == "socket" and rest in socket_calls) or (parts[0] == "urllib" and rest in urllib_calls)
}

pure enclosed_by_block(nodes: List[Node], node: Node) -> Bool {
  for other in nodes { return true when other.kind == .Block and contains(other, node_span(node)) }
  false
}

pure import_name(nodes: List[Node], s: Span) -> Str {
  [item.text for item in nodes if item.kind == .Identifier and in_span(item, s)].join(".")
}

pure import_rank(nodes: List[Node], node: Node, scope: Span) -> ImportRank {
  let containers: List[NodeKind] = [.If, .Elif, .For, .While, .With, .Try, .Except, .Case, .Match, .Function, .Class]
  var first = node.start
  var depth = 0
  for parent in nodes {
    if parent.kind in containers and in_span(parent, scope) and contains(parent, node_span(node)) {
      depth += 1
      if parent.start < first { first = parent.start }
    }
  }

  ImportRank(a_group: first, b_depth: depth, c_offset: node.start)
}

pure ranked_key(item: RankedImport) -> ImportRank { item.rank }

pure import_nodes(nodes: List[Node], scope: Span?) -> Map[Str, Str] {
  var imports: Map[Str, Str] = {}
  let blocks = [item for item in nodes if item.kind == .Block]
  let selected: List[RankedImport] = collect {
    for candidate in nodes {
      continue unless candidate.kind in import_kinds
      if let body = scope {
        continue unless in_span(candidate, body)
        yield {node: candidate, rank: import_rank(nodes, candidate, body)}
      } else {
        continue when enclosed_by_block(blocks, candidate)
        yield {node: candidate, rank: {a_group: candidate.start, b_depth: 0, c_offset: candidate.start}}
      }
    }
  }
  for item in (selected |> sort-by(ranked_key) |> collect()) {
    let node = item.node
    var module = ""
    var module_span: Span = Span(text: "", start: -1, end: -1)
    if node.kind == .ImportFrom {
      guard let detail = at(nodes, node_span(node), .FromModule) else { continue }
      module_span = capture(detail, "MODULE")
      continue when module_span.text.starts_with(".")
      module = import_name(nodes, module_span)
    }

    for child in nodes {
      continue unless in_span(child, node_span(node))
      if child.kind == .Alias {
        let name = import_name(nodes, capture(child, "NAME"))
        let bound = capture(child, "ALIAS").text
        imports = imports.set(bound, if module == "" { name } else { module + "." + name })
      } else if child.kind == .DottedName {
        var nested = false
        for alias in nodes {
          if alias.kind == .Alias and in_span(alias, node_span(node)) and contains(alias, node_span(child)) {
            nested = true
            break
          }
        }

        continue when nested or (child.start == module_span.start and child.end == module_span.end)
        let name = import_name(nodes, node_span(child))
        let bound = name.split(".")[0]
        imports = imports.set(
          if module == "" {
            bound
          } else {
            name
          },
          if module == "" {
            bound
          } else {
            module + "." + name
          },
        )
      }
    }
  }

  imports
}

pure parameter_names(nodes: List[Node], parameters: Span) -> Set[Str] {
  let parameter_kinds: List[NodeKind] = [
    .TypedParameter,
    .DefaultParameter,
    .TypedDefaultParameter,
    .ListSplat,
    .DictSplat,
  ]
  var names: Set[Str] = set.empty()
  for item in nodes {
    continue unless item.kind in parameter_kinds and in_span(item, parameters)
    var nested_parameter = false
    for parent in nodes {
      if parent.kind in parameter_kinds and in_span(parent, parameters) and parent.start <= item.start and parent.end >= item.end and (parent.start != item.start or parent.end != item.end) {
        nested_parameter = true
        break
      }
    }

    continue when nested_parameter
    for identifier in nodes {
      if identifier.kind == .Identifier and in_span(identifier, node_span(item)) {
        names = names.add(identifier.text)
        break
      }
    }
  }

  for identifier in nodes {
    continue unless identifier.kind == .Identifier and in_span(identifier, parameters)
    var nested = false
    for item in nodes {
      if item.kind in parameter_kinds and in_span(item, parameters) and contains(item, node_span(identifier)) {
        nested = true
        break
      }
    }

    if ! nested { names = names.add(identifier.text) }
  }

  names
}

pure comment_text(line: Str) -> Str {
  let chars = [char for char in line]
  var quote = ""
  var escaped = false
  for index in range(chars.len()) {
    let char = chars[index]
    if quote == "\"" and char == "\\" and ! escaped {
      escaped = true
      continue
    }

    if quote != "" and char == quote and ! escaped {
      quote = ""
    } else if quote == "" and char in ["\"", "'"] {
      quote = char
    } else if quote == "" and char == "#" {
      return chars[index + 1..].join("").trim()
    }

    escaped = false
  }

  ""
}

pure has_reason(lines: List[Str], line: Int) -> Bool {
  return false when line < 1 or line > lines.len()
  return true when comment_text(lines[line - 1]) != ""
  var index = line - 2
  while index >= 0 {
    let text = lines[index].trim()
    return false unless text.starts_with("#")
    return true when rx"^#+".replace(text, with: "").trim() != ""
    index -= 1
  }

  false
}

pure marker_at(nodes: List[Node], expr: Span, imports: Map[Str, Str]) -> Bool {
  guard let name = target_name(nodes, expr) else { return false }
  resolve(name, imports) == marker
}

pure decorators(
  nodes: List[Node],
  scopes: List[Node],
  definition: Node,
  lines: List[Str],
  imports: Map[Str, Str],
) -> Mark {
  var marked = false
  var reason = false
  for parent in scopes {
    continue unless parent.kind == .Decorated and parent.end == definition.end and parent.start < definition.start
    for item in scopes {
      if item.kind == .Decorator and item.start >= parent.start and item.end <= definition.start and marker_at(
        nodes,
        capture(item, "EXPR"),
        imports,
      ) {
        marked = true
        reason = reason or has_reason(lines, item.line)
      }
    }
  }

  {marked, reason}
}

pure module_mark(nodes: List[Node], lines: List[Str], imports: Map[Str, Str]) -> Mark {
  for node in nodes {
    continue unless node.kind == .Assignment and capture(node, "LEFT").text == "pytestmark"
    continue when enclosed_by_block(nodes, node)
    var right = capture(node, "RIGHT")
    while true {
      guard let nested_assignment = at(nodes, right, .Assignment) else { break }
      right = capture(nested_assignment, "RIGHT")
    }

    var marked = marker_at(nodes, right, imports)
    if at(nodes, right, .ListNode) != null or at(nodes, right, .TupleNode) != null {
      for item in nodes {
        continue unless item.kind in marker_kinds and in_span(item, right) and marker_at(
          nodes,
          node_span(item),
          imports,
        )
        var nested = false
        for parent in nodes {
          if parent.kind in marker_parents and in_span(parent, right) and parent.start != right.start and parent.start <= item.start and parent.end >= item.end and (parent.start != item.start or parent.end != item.end) {
            nested = true
            break
          }
        }

        if ! nested { marked = true }
      }
    }

    return {marked: true, reason: has_reason(lines, node.line)} when marked
  }

  {marked: false, reason: false}
}

pure test_class(nodes: List[Node], function: Node) -> Node? {
  var chosen: Node? = null
  for item in nodes {
    if item.kind == .Class and contains(item, node_span(function)) {
      if let prior = chosen { if item.start > prior.start { chosen = item } } else { chosen = item }
    }

    if item.kind == .Function and item.start != function.start and contains(item, node_span(function)) { return null }
  }

  chosen
}

pure is_test(nodes: List[Node], function: Node) -> Bool {
  let name = capture(function, "NAME").text
  return false unless name.starts_with("test_")
  let class = test_class(nodes, function)
  var blocks = 0
  for item in nodes { if item.kind == .Block and contains(item, node_span(function)) { blocks += 1 } }
  if let parent = class { return blocks == 1 and capture(parent, "NAME").text.starts_with("Test") }
  blocks == 0
}

pure lower_bound(nodes: List[Node], offset: Int) -> Int {
  var low = 0
  var high = nodes.len()
  while low < high {
    let middle = low + (high - low) / 2
    if nodes[middle].start < offset { low = middle + 1 } else { high = middle }
  }

  low
}

pure findings_for(nodes: List[Node], source: Str, repository: Str, relative: Str) -> List[finding.Finding] {
  let lines = source.split("\n")
  let global_imports = import_nodes(nodes, null)
  let module = module_mark(nodes, lines, global_imports)
  let scopes = [item for item in nodes if item.kind in scope_kinds]
  let result: List[finding.Finding] = collect {
    for function in nodes {
      continue unless function.kind == .Function and is_test(scopes, function)
      var start = function.start
      for wrapper in scopes {
        if wrapper.kind == .Decorated and wrapper.end == function.end and wrapper.start < start {
          start = wrapper.start
        }
      }

      let begin_index = lower_bound(nodes, start)
      let end_index = lower_bound(nodes, function.end + 1)
      let local_nodes = [item for item in nodes[begin_index..end_index] if item.end <= function.end]
      var imports = global_imports
      for entry in import_nodes(local_nodes, capture(function, "BODY")) {
        imports = imports.set(entry.key, entry.value)
      }

      for name in parameter_names(local_nodes, capture(function, "PARAMS")) { imports = imports.remove(name) }
      let own_mark = decorators(nodes, scopes, function, lines, global_imports)
      let parent = test_class(scopes, function)
      let class_mark = if let parent_class = parent {
        decorators(nodes, scopes, parent_class, lines, global_imports)
      } else {
        Mark(marked: false, reason: false)
      }
      let marked = own_mark.marked or class_mark.marked or module.marked
      let reason = own_mark.reason or class_mark.reason or module.reason
      for call in local_nodes {
        continue unless call.kind == .Call
        guard let name = dotted(local_nodes, capture(call, "TARGET")) else { continue }
        let first = name.split(".")[0]
        continue unless first in imports
        let actual = resolve(name, imports)
        continue unless network(actual)
        break when marked and reason
        let function_name = capture(function, "NAME").text
        let message = if marked {
          f"{function_name} is marked @{marker} but has no nearby reason comment"
        } else {
          f"{function_name} calls {actual} without @{marker}"
        }
        yield finding.Finding(
          repository:,
          rule: rule_id,
          file: relative,
          message:,
          severity: "warning",
          fixable: false,
          kind: "violation",
          line: call.line,
          column: source.byte_slice(0, length: call.start).split("\n")[-1].byte_len() + 1,
          code: null,
        )
        break
      }
    }
  }
  result
}

pure names_network_module(source: Str) -> Bool {
  for name in network_modules { return true when name in source }
  false
}

pure is_test_path(relative: Str) -> Bool {
  let parts = relative.split("/")
  let name = parts[-1]
  return false when name == "conftest.py"
  return name.starts_with("test_") or name.ends_with("_test.py") when parts.len() == 1
  for component in parts[0..parts.len() - 1] { return true when component in ["test", "tests"] }
  false
}

proc test_files(root: Path, directory: Path) -> Result[List[Path], Error] {
  guard let children = fs.children(directory) else { return Ok([]) }
  let result: List[Path] = collect {
    for child in children {
      let file = child.path
      let name = file.name()
      continue when file.is_symlink() ?? false
      if file.is_dir() ?? false {
        continue when name.starts_with(".") or name in skipped or name in ["Lib", "Lib64"] or rx"^python3\.[0-9]+$".matches(
          name,
        )
        yield @test_files(root, file)?
      } else if name.ends_with(".py") and (file.is_file() ?? false) and is_test_path(f"{file.relative_to(root)}") {
        yield file
      }
    }
  }
  Ok(result)
}

pure file_key(file: Path) -> Str { f"{file}" }

## Check a Python-tagged repository, returning violations and source-specific operational errors.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
) [fs, net, process, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when "python" not in tags
  let base = path.absolute(root)?
  let files = test_files(base, base)? |> sort-by(file_key) |> collect()
  return Ok([]) when files.is_empty()
  let binary = command_scan.require_ast_grep()?
  var rows: List[finding.Finding] = []
  for file in files {
    let relative = f"{file.relative_to(base)}"
    guard let source = file.read_text() else { |problem|
      rows += [
        finding.finding(repository, rule_id, relative, f"cannot read test file: {problem.message}", kind: "operational"),
      ]
      continue
    }
    if let Err(problem) = python_syntax.validate(source) {
      if problem is python_syntax.ValidationError.Invalid {
        rows += [
          finding.finding(
            repository,
            rule_id,
            relative,
            f"cannot parse test file: {problem.message}",
            kind: "operational",
          ),
        ]
        continue
      }

      return Err(problem)
    }

    continue unless names_network_module(source)
    rows += findings_for(scan(source, binary)?, source, repository, relative)
  }

  Ok(rows)
}
