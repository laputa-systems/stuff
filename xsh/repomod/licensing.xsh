##! Report where a repository's declared licence terms, standard texts, manifests and scope
##! documentation disagree. Read-only: the rule never writes or proposes a licence grant.

use finding
use fleet.intent
use git_reads
use ownedpolicy

## A path under other terms than the root grant.
export type Scope = {path: Str, canonical: Str, ids: List[Str]}

## One repository's entry. `enforce` makes the released-artifact check fail for it.
export type Project = {root: Expr?, unresolved: Str?, scopes: List[Scope], enforce: Bool}

## The validated licensing policy.
export type Policy = {projects: Map[Str, Project]}

## A parsed SPDX expression with sorted operands, and the licence IDs it names.
export type Expr = {canonical: Str, ids: List[Str]}

## Advisory labels for declared terms and repository roots.
export enum Assessment { Permissive, Copyleft, Review, Unresolved, Upstream, Apache, CheckGrant }

## Advisory branch of a declaration. Choosing a candidate here makes no grant.
export type Choice = {terms: Str, classification: Assessment}

enum Operator { Atom, All, AnyOf }

enum Mode { Strict, Audit }

type Node = {op: Operator, parts: List[Str], choice: Choice}

type Parsed = {node: Node, next: Int}

type Marker = {ids: List[Str], has: List[Str], lacks: List[Str]}

const rule_id = "licensing"

## The inventory's repository-relative path, as findings name it.
export const policy_name = "fleet/policy/licensing.toml"

const repository_name = rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"

const licenses: Map[Str, Assessment] = {
  "0BSD": Permissive,
  "Apache-2.0": Apache,
  "BSD-2-Clause": Permissive,
  "BSD-3-Clause": Permissive,
  "BSL-1.0": Permissive,
  "CC0-1.0": Permissive,
  "GPL-2.0-only": Copyleft,
  "GPL-2.0-or-later": Copyleft,
  "GPL-3.0-only": Copyleft,
  "GPL-3.0-or-later": Copyleft,
  IJG: Permissive,
  ISC: Permissive,
  "LGPL-2.1-only": Copyleft,
  "LGPL-2.1-or-later": Copyleft,
  MIT: Permissive,
  "MIT-0": Permissive,
  "MPL-2.0": Copyleft,
  "OFL-1.1": Review,
  "PSF-2.0": Permissive,
  "Unicode-3.0": Permissive,
  Unlicense: Permissive,
  Zlib: Permissive,
  blessing: Permissive,
}

const exceptions = ["LLVM-exception"]

const audit_licenses: Map[Str, Assessment] = {
  "AGPL-3.0-only": Copyleft,
  "AGPL-3.0-or-later": Copyleft,
  "BSD-1-Clause": Permissive,
  "CDDL-1.0": Copyleft,
  "CDDL-1.1": Copyleft,
  "CDLA-Permissive-2.0": Permissive,
  "EPL-1.0": Copyleft,
  "EPL-2.0": Copyleft,
  "EUPL-1.2": Copyleft,
  "GPL-1.0-only": Copyleft,
  "GPL-1.0-or-later": Copyleft,
  "LGPL-2.0-only": Copyleft,
  "LGPL-2.0-or-later": Copyleft,
  "LGPL-3.0-only": Copyleft,
  "LGPL-3.0-or-later": Copyleft,
  "MPL-1.1": Copyleft,
  NCSA: Permissive,
  OpenSSL: Permissive,
  "bzip2-1.0.6": Permissive,
  "zlib-acknowledgement": Permissive,
}

const bsd_grant = "redistribution and use in source and binary forms, with or without modification, are permitted"
const mit_grant = "permission is hereby granted, free of charge, to any person obtaining a copy"
const isc_grant = "distribute this software for any purpose with or without fee is hereby granted"

# Phrases of each standard text, matched in lowercase with whitespace and comment
# markers collapsed. One GPL or LGPL text serves both the -only and -or-later IDs.
const markers: List[Marker] = [
  {
    ids: [
      "MIT",
    ],
    has: [
      mit_grant,
      "the above copyright notice and this permission notice",
    ],
    lacks: [],
  },
  {
    ids: [
      "MIT-0",
    ],
    has: [
      mit_grant,
      "furnished to do so.",
    ],
    lacks: [],
  },
  {
    ids: [
      "Apache-2.0",
    ],
    has: [
      "apache license version 2.0, january 2004",
      "terms and conditions for use, reproduction, and distribution",
    ],
    lacks: [],
  },
  {
    ids: [
      "MPL-2.0",
    ],
    has: [
      "mozilla public license version 2.0",
      "covered software",
    ],
    lacks: [],
  },
  {
    ids: [
      "ISC",
    ],
    has: [
      isc_grant,
      "provided that the above copyright notice",
    ],
    lacks: [],
  },
  {
    ids: [
      "0BSD",
    ],
    has: [
      "distribute this software for any purpose with or without fee is hereby granted.",
    ],
    lacks: [],
  },
  {
    ids: [
      "BSD-3-Clause",
    ],
    has: [
      bsd_grant,
      "endorse or promote products",
    ],
    lacks: [],
  },
  {
    ids: [
      "BSD-2-Clause",
    ],
    has: [
      bsd_grant,
    ],
    lacks: [
      "endorse or promote products",
    ],
  },
  {
    ids: [
      "GPL-2.0-only",
      "GPL-2.0-or-later",
    ],
    has: [
      "gnu general public license version 2, june 1991",
    ],
    lacks: [],
  },
  {
    ids: [
      "GPL-3.0-only",
      "GPL-3.0-or-later",
    ],
    has: [
      "gnu general public license version 3, 29 june 2007",
    ],
    lacks: [],
  },
  {
    ids: [
      "LGPL-2.1-only",
      "LGPL-2.1-or-later",
    ],
    has: [
      "gnu lesser general public license version 2.1, february 1999",
    ],
    lacks: [],
  },
  {
    ids: [
      "PSF-2.0",
    ],
    has: [
      "python software foundation license version 2",
    ],
    lacks: [],
  },
  {
    ids: [
      "Unicode-3.0",
    ],
    has: [
      "unicode license v3",
    ],
    lacks: [],
  },
  {
    ids: [
      "Zlib",
    ],
    has: [
      "permission is granted to anyone to use this software for any purpose, including commercial applications",
    ],
    lacks: [],
  },
  {
    ids: [
      "Unlicense",
    ],
    has: [
      "this is free and unencumbered software released into the public domain",
    ],
    lacks: [],
  },
  {
    ids: [
      "IJG",
    ],
    has: [
      "independent jpeg group",
      "permission is hereby granted",
    ],
    lacks: [],
  },
  {
    ids: [
      "OFL-1.1",
    ],
    has: [
      "sil open font license",
      "version 1.1",
    ],
    lacks: [],
  },
  {
    ids: [
      "CC0-1.0",
    ],
    has: [
      "cc0 1.0 universal",
    ],
    lacks: [],
  },
  {
    ids: [
      "BSL-1.0",
    ],
    has: [
      "boost software license - version 1.0",
    ],
    lacks: [],
  },
]

pure render(node: Node) -> Str {
  let ordered = node.parts |> sort |> collect()
  ordered.join(match node.op {
    Atom => ""
    All => " AND "
    AnyOf => " OR "
  })
}

pure single(term: Str, kind: Assessment) -> Node {
  Node(.Atom, [term], Choice(terms: term, classification: kind))
}

pure combine(op: Operator, a: Choice, b: Choice) -> Choice {
  let kind: Assessment = if a.classification == b.classification { a.classification } else if op == .AnyOf {
      if Permissive in [a.classification, b.classification] { Permissive } else { Review }
    } else {
      if Copyleft in [a.classification, b.classification] { Copyleft } else { Review }
    }
  if op == .All { return Choice(terms: f"{a.terms} AND {b.terms}", classification: kind) }
  if a.classification != kind { return b }
  if b.classification != kind { return a }
  if a.terms < b.terms { a } else { b }
}

pure join(op: Operator, left: Node, right: Node) -> Node {
  var parts = []
  for node in [left, right] {
    if node.op == op {
      parts += node.parts
    } else if op == .All and node.op == .AnyOf {
      parts += [f"({render(node)})"]
    } else {
      parts += [render(node)]
    }
  }

  Node(op:, parts:, choice: combine(op, left.choice, right.choice))
}

pure license_id(word: Str, mode: Mode) -> Result[Str, Error] {
  let base = if word.ends_with("+") { word[..word.byte_len() - 1] } else { word }
  return Ok(base) when rx"^LicenseRef-[A-Za-z0-9.-]+$".matches(base) or base in licenses or (mode == .Audit and base in audit_licenses)
  fail f"unsupported SPDX licence id {ownedpolicy.repr(word)}; extend the licence list in licensing.xsh"
}

pure term(tokens: List[Str], position: Int, mode: Mode) -> Result[Parsed, Error] {
  guard position < tokens.len() else { fail "unexpected end of SPDX expression" }
  var node = Node(.Atom, [], Choice(terms: "", classification: Unresolved))
  var next = position + 1
  if tokens[position] == "(" {
    let inner = any_of(tokens, next, mode)?
    fail "expected ')' in SPDX expression" unless inner.next < tokens.len() and tokens[inner.next] == ")"
    node = inner.node
    next = inner.next + 1
  } else {
    let base = license_id(tokens[position], mode)?
    let kind = licenses.get(base) ?? audit_licenses.get(base) ?? Review
    node = single(tokens[position], if kind == .Apache { .Permissive } else { kind })
  }

  if next < tokens.len() and tokens[next] == "WITH" {
    fail "WITH must follow a licence id in SPDX expression" unless node.op == .Atom and (mode == .Strict or tokens[position] != "(")
    guard next + 1 < tokens.len() and (tokens[next + 1] in exceptions or (mode == .Audit and tokens[next + 1] == "Classpath-exception-2.0")) else {
      fail "unsupported SPDX exception after WITH; extend the exception list in licensing.xsh"
    }
    node = single(f"{node.parts[0]} WITH {tokens[next + 1]}", if node.choice.classification == .Copyleft { .Copyleft } else { .Review })
    next += 2
  }

  Ok({node, next})
}

pure all_of(tokens: List[Str], position: Int, mode: Mode) -> Result[Parsed, Error] {
  var current = term(tokens, position, mode)?
  while current.next < tokens.len() and tokens[current.next] == "AND" {
    let right = term(tokens, current.next + 1, mode)?
    current = {node: join(.All, current.node, right.node), next: right.next}
  }

  Ok(current)
}

pure any_of(tokens: List[Str], position: Int, mode: Mode) -> Result[Parsed, Error] {
  var current = all_of(tokens, position, mode)?
  while current.next < tokens.len() and tokens[current.next] == "OR" {
    let right = all_of(tokens, current.next + 1, mode)?
    current = {node: join(.AnyOf, current.node, right.node), next: right.next}
  }

  Ok(current)
}

type ExpressionTree = {node: Node, tokens: List[Str]}

pure parsed_expression(source: Str, mode: Mode) -> Result[ExpressionTree, Error] {
  let spaced = source.replace("(", with: " ( ").replace(")", with: " ) ").replace("/", with: " OR ")
  let tokens = [word for word in rx"\s+".replace(spaced, with: " ").split(" ") if word != ""]
  let parsed = any_of(tokens, 0, mode)?
  fail "unexpected tokens after SPDX expression" unless parsed.next == tokens.len()
  Ok({node: parsed.node, tokens})
}

## Evaluate a whole root grant separately from a possible alternative in it.
export pure root_assessment(root: Expr?, choice: Choice, fork: Bool) -> Assessment {
  guard let grant = root else { return Unresolved }
  return Copyleft when choice.classification == .Copyleft
  return Upstream when fork
  if (licenses.get(grant.canonical) ?? Unresolved) == .Apache { Apache } else { CheckGrant }
}

## Evaluate SPDX operators for the report without accepting unknown terms.
export pure audit_choice(source: Str) -> Choice {
  guard let parsed = parsed_expression(source, .Audit) else { return Choice(terms: "", classification: Unresolved) }
  parsed.node.choice
}

## Parse one SPDX expression. A slash is Cargo's legacy OR.
export pure parse_spdx(source: Str) -> Result[Expr, Error] {
  let parsed = parsed_expression(source, .Strict)?
  let tokens = parsed.tokens
  var ids: Set[Str] = set.from([])
  for index, word in tokens {
    continue when word in ["(", ")", "AND", "OR", "WITH"] or (index > 0 and tokens[index - 1] == "WITH")
    ids = ids.add(license_id(word, .Strict)?)
  }

  Ok(Expr(render(parsed.node), ids.to_list() |> sort |> collect()))
}

pure string(row: intent.Object, key: Str, where: Str) -> Result[Str?, Error] {
  return Ok(null) unless key in row
  Ok(intent.string(intent.field(row, key), f"{where}.{key}")?)
}

pure only(row: intent.Object, allowed: List[Str], where: Str) -> Result[Unit, Error] {
  let unknown = [key for key in row.keys() if key not in allowed] |> sort |> collect()
  fail f"{where} has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  Ok(())
}

pure expression(source: Str, where: Str) -> Result[Expr, Error] {
  guard let parsed = parse_spdx(source) else { |problem| fail f"{where}: {problem.message}" }
  Ok(parsed)
}

pure relative(value: Str) -> Bool {
  let parts = value.split("/")
  ! rx"[*?\[\]{}]".matches(value) and [part for part in parts if part in ["", ".", ".."]].is_empty()
}

pure scope_of(value: Any, where: Str) -> Result[Scope, Error] {
  guard let row = value.require(intent.Object) else { fail f"{where} must be a table" }
  only(row, ["path", "license"], where)
  let path = string(row, "path", where)?
  let license = string(row, "license", where)?
  guard path != null and license != null else { fail f"{where} needs path and license" }
  fail f"{where}.path must be a repository-relative path without globs" unless relative(path)
  let parsed = expression(license, f"{where}.license")?
  Ok(Scope(path:, ...parsed))
}

pure project_of(value: Any, where: Str) -> Result[Project, Error] {
  guard let row = value.require(intent.Object) else { fail f"{where} must be a table" }
  only(row, ["license", "upstream", "unresolved", "scopes", "enforce_release_notices"], where)
  let license = string(row, "license", where)?
  let root = if let source = license { expression(source, f"{where}.license")? } else { null }
  if let upstream = string(row, "upstream", where)? {
    fail f"{where}.upstream must be OWNER/REPO" unless repository_name.matches(upstream)
  }

  let unresolved = string(row, "unresolved", where)?
  let enforce = "enforce_release_notices" in row and intent.field(row, "enforce_release_notices").require(Bool)?
  var scopes: List[Scope] = []
  if "scopes" in row {
    guard let items = intent.field(row, "scopes").require(List[Any]) else {
      fail f"{where}.scopes must be an array of tables"
    }
    for index, item in items {
      let scope = scope_of(item, f"{where}.scopes[{index}]")?
      fail f"{where} lists scope {scope.path} twice" when scope.path in [other.path for other in scopes]
      scopes += [scope]
    }
  }

  fail f"{where} needs license, scopes or unresolved" when root == null and scopes.is_empty() and unresolved == null
  Ok(Project(root:, unresolved:, scopes:, enforce:))
}

## Validate and decode a licensing policy document.
export pure parse(source: Str) -> Result[Policy, Error] {
  let data: intent.Object = toml.decode(source)?.require()?
  only(data, ["version", "defaults", "projects"], "licensing policy")
  fail "licensing policy version must be 2" unless intent.field(data, "version") is 2
  let defaults = intent.object_at(data, "defaults")?
  let flags = [
    "preserve_existing_grants",
    "preserve_upstream_notices",
    "automatic_relicensing",
    "require_provenance_review",
    "require_release_notice_review",
  ]
  only(defaults, ["new_original_code", @flags], "defaults")
  for name in flags {
    fail f"defaults.{name} must be a boolean" unless name not in defaults or intent.field(defaults, name) is Bool
  }

  if let code = string(defaults, "new_original_code", "defaults")? {
    let _ = expression(code, "defaults.new_original_code")?
  }

  let table = intent.object_at(data, "projects")?
  var projects: Map[Str, Project] = {}
  for name in (table.keys() |> sort |> collect()) {
    fail f"licensing policy project {ownedpolicy.repr(name)} must be OWNER/REPO" unless repository_name.matches(name)
    projects = projects.set(name, project_of(intent.field(table, name), f"projects.{name}")?)
  }

  Ok(Policy(projects:))
}

## The standard texts present in one licence file, each as the IDs it can stand for.
export pure recognise(source: Str) -> List[List[Str]] {
  let unmarked = rx"(?m)^[ \t]*(?://+|/\*+|\*+|#+|>+)".replace(source.lower(), with: " ")
  let body = rx"\s+".replace(unmarked, with: " ")
  [marker.ids for marker in markers if [phrase for phrase in marker.has if ! (phrase in body)].is_empty()
    and [phrase for phrase in marker.lacks if phrase in body].is_empty()]
}

## The licence IDs whose standard text an expression still lacks. Any one alternative serves an
## expression that is only OR.
export pure lacking(expression: Expr, present: List[Str]) -> List[Str] {
  let missing = [id for id in expression.ids if id not in present and ! id.starts_with("LicenseRef-")]
  let alternatives = " OR " in expression.canonical and " AND " not in expression.canonical
  if alternatives and missing.len() < expression.ids.len() { [] } else { missing }
}

pure overlaps(left: List[Str], right: List[Str]) -> Bool { ! [item for item in left if item in right].is_empty() }

pure parent(path: Str) -> Str {
  let parts = path.split("/")
  parts[..parts.len() - 1].join("/")
}

pure under(path: Str, directory: Str) -> Bool { path == directory or path.starts_with(directory + "/") }

pure license_file(path: Str) -> Bool { rx"(?:^|/)(?:LICENSE|LICENCE|COPYING)[^/]*$".matches(path) }

pure manifest(path: Str) -> Bool {
  rx"(?:^|/)(?:Cargo\.toml|package\.json|pyproject\.toml)$".matches(path) and ! rx"(?:^|/)(?:tests|fixtures|testdata)/".matches(
    path,
  )
}

pure report(repository: Str, file: Str?, message: Str, severity = "info", kind = "violation") -> finding.Finding {
  finding.Finding(
    repository:,
    rule: rule_id,
    file:,
    message:,
    severity:,
    fixable: false,
    kind:,
    line: null,
    column: null,
    code: null,
  )
}

pure operational(repository: Str, file: Str?, message: Str) -> finding.Finding {
  report(repository, file, message, severity: "error", kind: "operational")
}

pure document(path: Str, source: Str) -> Result[intent.Object, Error] {
  let format = if path.ends_with(".json") { "json" } else { "toml" }
  let decoded: intent.Object = codec.decode(format, source)?.require()?
  Ok(decoded)
}

pure text(value: Any) -> Str? {
  if let Ok(found) = value.require(Str) { found } else { null }
}

pure states(source: Str, expected: Expr) -> Bool {
  if let Ok(parsed) = parse_spdx(source) { parsed.canonical == expected.canonical } else { false }
}

# `license.workspace = true` takes the value of the nearest enclosing workspace manifest.
pure inherited(path: Str, sources: Map[Str, Str]) -> Str? {
  var directory = parent(path)
  loop {
    let candidate = if directory == "" { "Cargo.toml" } else { directory + "/Cargo.toml" }
    if let Ok(source) = sources.get(candidate) {
      if let Ok(decoded) = document(candidate, source) {
        if "workspace" in decoded.keys() {
          let workspace = intent.object_at(decoded, "workspace") ?? {}
          let package = intent.object_at(workspace, "package") ?? {}
          return text(intent.field(package, "license"))
        }
      }
    }

    return null when directory == ""
    directory = parent(directory)
  }
}

# The licence a manifest declares, against the grant covering its directory.
proc manifest_findings(
  root: Path,
  repository: Str,
  path: Str,
  grant: Expr?,
  label: Str,
  sources: Map[Str, Str],
) -> Result[List[finding.Finding], Error] {
  guard let source = sources.get(path) else { return Ok([]) }
  guard let decoded = document(path, source) else { |problem|
    return Ok([operational(repository, path, f"invalid manifest {path}: {problem.message}")])
  }
  guard let expected = grant else { return Ok([]) }
  var declared: List[Any] = []
  var carried = null
  if path.ends_with("package.json") {
    declared = [intent.field(decoded, "license")]
  } else if path.ends_with("Cargo.toml") {
    let workspace = intent.object_at(decoded, "workspace") ?? {}
    for table in [intent.object_at(decoded, "package") ?? {}, intent.object_at(workspace, "package") ?? {}] {
      let value = intent.field(table, "license")
      declared += [if value == {workspace: true} { inherited(path, sources) } else { value }]
    }
  } else {
    let value = intent.field(intent.object_at(decoded, "project") ?? {}, "license")
    if let Ok(table) = value.require(intent.Object) {
      if let body = text(intent.field(table, "text")) {
        carried = body
      } else if let name = text(intent.field(table, "file")) {
        return Ok([operational(repository, path, f"license.file {name} must be a path under the manifest")]) unless relative(
          name,
        )
        let directory = parent(path)
        let target = root / (if directory == "" { name } else { directory + "/" + name })
        guard let body = target.read_text() else { |problem|
          return Ok([operational(repository, path, f"cannot read license.file {name}: {problem.message}")])
        }
        carried = body
      }
    } else {
      declared = [value]
    }
  }

  var result: List[finding.Finding] = []
  if let body = carried {
    let agrees = [group for group in recognise(body) if overlaps(group, expected.ids)]
    if agrees.is_empty() and ! states(body, expected) {
      result += [
        report(
          repository,
          path,
          f"{path} carries a licence text that does not match the {label} grant {expected.canonical}",
        ),
      ]
    }
  }

  for value in declared {
    continue when value == null
    let shown = text(value) ?? "a non-string value"
    continue when states(shown, expected)
    let message = if shown == "UNLICENSED" {
      f"{path} declares UNLICENSED, which conflicts with the {label} grant {expected.canonical}"
    } else {
      f"{path} declares {ownedpolicy.repr(shown)} but the {label} grant is {expected.canonical}"
    }
    if message not in [row.message for row in result] { result += [report(repository, path, message)] }
  }

  Ok(result)
}

## Read the policy file, refusing a symlink.
export proc load(file: Path) [fs, error] -> Result[Policy, Error] {
  fail "licensing policy is a symlink" when file.is_symlink() ?? false
  parse(file.read_text()?)
}

## Check one repository against its policy entry. `active` lists the catalog's tier 1 and 2
## repositories, which must have an entry. The rule only reads git-tracked files.
export proc check(
  root: Path,
  repository: Str,
  policy_file: Path,
  active: List[Str],
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  guard let policy = load(policy_file) else { |problem|
    return Ok([operational(repository, policy_name, f"cannot load licensing policy: {problem.message}")])
  }
  guard let project = policy.projects.get(repository) else {
    return Ok(
      [
        report(repository, policy_name, f"unclassified licensing disposition; add this repository to {policy_name}")
        for name in active
        if name == repository
      ],
    )
  }

  guard let paths = git_reads.listed(root) else { |problem|
    return Ok([operational(repository, null, problem.message)])
  }
  var result: List[finding.Finding] = []
  var sources: Map[Str, Str] = {}
  var unreadable = []
  let documents = ["LICENSING.md", "NOTICE", "README.md"]
  for path in paths {
    continue unless license_file(path) or manifest(path) or path in documents
    match (root / path).read_text() {
      Ok(source) => sources = sources.set(path, source)
      Err(problem) => {
        unreadable += [path]
        result += [operational(repository, path, f"cannot read {path}: {problem.message}")]
      }
    }
  }

  var texts: Map[Str, List[List[Str]]] = {}
  for path in paths {
    if license_file(path) {
      if let Ok(source) = sources.get(path) { texts = texts.set(path, recognise(source)) }
    }
  }

  let license_paths = texts.keys() |> sort |> collect()
  let root_files = [path for path in license_paths if "/" not in path]
  let present = collect {
    for path in root_files {
      for group in texts.get(path) ?? [] { yield @group }
    }
  }

  if let sentence = project.unresolved { result += [report(repository, policy_name, sentence)] }

  if let grant = project.root {
    let missing = [id for id in grant.ids if id not in present and ! id.starts_with("LicenseRef-")]
    if ! missing.is_empty() and [path for path in unreadable if "/" not in path and license_file(path)].is_empty() {
      let unknown = [path for path in root_files if (texts.get(path) ?? []).is_empty()]
      for path in unknown {
        result += [
          report(repository, path, f"{path} is not a recognised standard text; no root {missing.join(", ")} text found"),
        ]
      }

      if unknown.is_empty() {
        for id in missing {
          result += [report(repository, null, f"no standard {id} text in a root LICENSE or COPYING file")]
        }
      }
    }
  }

  for scope in project.scopes {
    if [path for path in paths if under(path, scope.path)].is_empty() {
      result += [report(repository, scope.path, f"declared scope {scope.path} has no tracked file")]
      continue
    }

    let base = if scope.path in paths { parent(scope.path) } else { scope.path }
    let near = [path for path in license_paths if "/" in path and under(base, parent(path))]
    if near.is_empty() and ! [id for id in scope.ids if id not in present].is_empty() {
      result += [
        report(
          repository,
          scope.path,
          f"scope {scope.path} ({scope.canonical}) has no licence text of its own or at the root",
        ),
      ]
    }
  }

  for path in paths {
    continue unless manifest(path)
    var grant = project.root
    var label = "root"
    var depth = 0
    for scope in project.scopes {
      if under(path, scope.path) and scope.path.byte_len() > depth {
        grant = Expr(scope.canonical, scope.ids)
        label = f"{scope.path} scope"
        depth = scope.path.byte_len()
      }
    }

    result += manifest_findings(root, repository, path, grant, label, sources)?
  }

  let granted = project.root?.ids ?? []
  let undeclared = collect {
    for path in license_paths {
      continue unless "/" in path
      continue unless [scope for scope in project.scopes if under(path, scope.path)].is_empty()
      let outside = [group for group in texts.get(path) ?? [] if ! overlaps(group, granted)]
      yield parent(path) unless outside.is_empty()
    }
  }

  var highest = []
  for directory in (set.from(undeclared).to_list() |> sort |> collect()) {
    if [other for other in highest if under(directory, other)].is_empty() { highest += [directory] }
  }

  for directory in highest {
    result += [
      report(repository, directory, f"{directory} carries a licence outside the root grant but no scope declares it"),
    ]
  }

  let described = [sources.get(name) ?? "" for name in documents].join("\n")
  let silent = [scope.path for scope in project.scopes if scope.path not in described]
  if ! silent.is_empty() {
    let shown = if silent.len() > 5 {
      silent[..5].join(", ") + f" and {silent.len() - 5} more"
    } else {
      silent.join(", ")
    }
    result += [report(repository, policy_name, f"LICENSING.md, NOTICE and README.md do not mention: {shown}")]
  }

  Ok(result)
}
