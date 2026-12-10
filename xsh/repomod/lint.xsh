##! Run read-only repository policy checks.

use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views

const available = ["repo-integrity", "repo-template"]
const readmes = ["README.md", "README.rst", "README", "readme.md"]
const metadata = ["Cargo.toml", "pyproject.toml", "package.json", "go.mod", "Package.swift", "Makefile", "justfile"]

## Reject rules that the native policy engine does not implement.
export pure validate_rules(rules: List[Str]) -> Result[Unit, Error] {
  let unsupported = intent.sorted([rule for rule in set.from(rules) if ! (rule in available)])
  fail f"rules not supported by native lint: {unsupported.join(", ")}" unless unsupported.is_empty()
  Ok()
}

## Selection filters for native lint.
export type Filters = {repos: List[Str], owners: List[Str], tags: List[Str], rules: List[Str], include_private: Bool}

## A rule violation or operational finding in the Python wire format.
export type Finding = {
  repository: Str,
  rule: Str,
  file: Str?,
  message: Str,
  severity: Str,
  fixable: Bool,
  kind: Str,
  line: Int?,
  column: Int?,
  code: Str?,
}

pure finding(repository: Str, rule: Str, file: Str?, message: Str, kind = "violation") -> Finding {
  Finding(
    repository:,
    rule:,
    file:,
    message:,
    severity: "error",
    fixable: false,
    kind:,
    line: null,
    column: null,
    code: null,
  )
}

pure overlap(left: List[Str], right: List[Str]) -> Bool {
  ! [item for item in left if item in right].is_empty()
}

proc regular(directory: Path, filename: Str) -> Bool {
  let item = fp"{directory}/{filename}"
  (item.is_file() ?? false) and ! (item.is_symlink() ?? false)
}

proc has_any(directory: Path, names: List[Str]) -> Bool {
  for name in names {
    return true when regular(directory, name)
  }

  false
}

proc extension_manifest(directory: Path) -> Result[Bool] {
  return Ok(true) when regular(directory, "manifest.json")
  for item in fs.children(directory)? {
    if ! (item.path.is_symlink() ?? false) and (item.path.is_dir() ?? false)
      and has_any(item.path, ["manifest.json", "src/manifest.json"]) {
      return Ok(true)
    }
  }

  Ok(false)
}

proc integrity(repository: Str, directory: Path) -> List[Finding] {
  var rows = []
  if ! (fp"{directory}/.git".exists() ?? false) {
    rows = [finding(repository, "repo-integrity", ".git", "checkout has no .git metadata")]
  }

  for name in ["README.md", "Cargo.toml", "pyproject.toml", "package.json"] {
    if fp"{directory}/{name}".is_symlink() ?? false {
      rows = [@rows, finding(repository, "repo-integrity", name, "top-level policy file is a symlink")]
    }
  }

  rows
}

proc template_findings(repository: Str, directory: Path, tags: List[Str]) -> Result[List[Finding]] {
  let needs_readme = overlap(tags, ["tool", "library", "app", "extension"])
  let needs_metadata = needs_readme or overlap(tags, ["system", "build"])
  let readme = has_any(directory, readmes)
  let extension = "extension" in tags
  if extension and ! (directory.exists() ?? false) {
    return Ok(
      [
        finding(
          repository,
          "repo-template",
          null,
          f"rule could not complete: [Errno 2] No such file or directory: '{directory}'",
          "operational",
        ),
      ],
    )
  }

  let has_extension = extension and extension_manifest(directory)?
  let project = has_extension or has_any(directory, metadata)
  var rows = []
  if needs_readme and ! readme {
    rows = [@rows, finding(repository, "repo-template", null, "add a human-written README")]
  }

  if needs_metadata and ! project {
    rows = [
      @rows,
      finding(repository, "repo-template", null, "add project metadata or an understandable build entry point"),
    ]
  }

  if extension and ! has_extension {
    rows = [@rows, finding(repository, "repo-template", null, "add the browser or editor extension manifest")]
  }

  if "library" in tags and readme and ! project {
    rows = [@rows, finding(repository, "repo-template", null, "document package metadata and public API")]
  }

  Ok(rows)
}

pure sort_key(row: Finding) -> Str {
  [row.repository.lower(), row.rule, (row.file ?? "").lower(), row.message].join("\0")
}

## Check the selected native rules against one canonical checkout.
export proc check(
  repository: Str,
  directory: Path,
  tags: List[Str],
  rules: List[Str],
) [fs, error] -> Result[List[Finding], Error] {
  var rows = []
  if "repo-integrity" in rules { rows = integrity(repository, directory) }
  if "repo-template" in rules { rows = rows + template_findings(repository, directory, tags)? }
  Ok(rows)
}

## Select catalogued repositories by explicit name, owner, and tag.
export pure select(inventory: Map[Str, intent.Object], filters: Filters) -> Result[List[Str], Error] {
  let unknown_tags = intent.sorted([tag for tag in set.from(filters.tags) if tag == "IGNORE" or ! (tag in intent.tags)])
  fail f"unknown tags: {unknown_tags.join(", ")}" unless unknown_tags.is_empty()
  fail "duplicate tags are not allowed" when set.from(filters.tags).len() != filters.tags.len()
  let managed = [
    row.key
    for row in inventory
    if intent.field(row.value, "management") is "managed" and ! (intent.field(row.value, "recorded_archived") is true)
  ]
  var names = []
  for raw in filters.repos {
    let requested = raw.lower()
    let candidates = [name for name in managed if requested in [name.lower(), name.split("/")[1].lower()]]
    fail f"repository is not catalogued: {raw}" when candidates.is_empty()
    fail f"ambiguous repository '{raw}': {candidates.join(", ")}" when candidates.len() > 1
    names = [@names, candidates[0]]
  }

  let selected = if filters.repos.is_empty() { managed } else { names }
  let owners = [owner.lower() for owner in filters.owners]
  Ok(
    [
      name
      for name in selected
      if (owners.is_empty() or name.split("/")[0].lower() in owners)
        and (filters.tags.is_empty() or overlap(
          filters.tags,
          intent.field(inventory.get(name)?, "tags").require()?,
        ))
    ],
  )
}

## Evaluate native rules and emit exactly the findings available to this engine.
export proc run_lint(
  data: intent.Object,
  filters: Filters,
  machine: Bool,
  strict: Bool,
) [fs, net, env, error, io] -> Result[Int, Error] {
  validate_rules(filters.rules)
  let rules = if filters.rules.is_empty() { available } else { filters.rules }
  let inventory = views.inventory(data)?
  let selected = select(inventory, filters)?
  let remotes = github.metadata(selected, github.client())?
  var rows = []
  var ignored = []
  for name in selected {
    let remote = intent.object_at(remotes, name)?
    let private = intent.field(remote, "private").require(Bool)
    if let Err(_) = private {
      let error_text = intent.field(remote, "error").require(Str) ?? "GitHub did not report it"
      fail f"cannot read the visibility of {name}: {error_text}" when error_text != "repository not found or not accessible"
    }

    continue when (private ?? false) and ! filters.include_private and filters.repos.is_empty()
    let item = inventory.get(name)?
    let override = intent.object_at(item, "overrides")?
    let exclusions = intent.field(override, "ignore").require(List[Str]) ?? []
    if let Ok(reason) = intent.field(override, "ignore_reason").require(Str) {
      ignored = [@ignored, f"ignored {name}: {intent.sorted(exclusions).join(", ")} - {reason}"]
    }

    let directory = checkout.location(data, name)
    if let Ok(root) = directory {
      let tags = intent.field(item, "tags").require(List[Str])?
      let active = [rule for rule in rules if ! (rule in exclusions)]
      rows = rows + check(name, root, tags, active)?
    } else if let Err(problem) = directory {
      rows = [
        @rows,
        finding(name, "repo-integrity", null, f"cannot resolve canonical checkout: {problem.message}", "operational"),
      ]
    }
  }

  let findings = rows |> sort-by(sort_key) |> collect()
  if machine {
    print (codec.encode("json", findings)?)
  } else {
    var previous = ""
    for row in findings {
      if row.repository != previous {
        if previous != "" { print "" }
        print $row.repository
        previous = row.repository
      }

      let label = if row.file == null { "" } else { row.file + " " }
      print f"    {label}{row.rule} {row.message}"
    }

    for line in ignored { print $line }
    if findings.is_empty() { print "no policy findings" }
  }

  return Ok(2) unless [row for row in findings if row.kind == "operational"].is_empty()
  let errors = [row for row in findings if row.severity == "error" or (strict and row.severity == "warning")]
  Ok(if errors.is_empty() { 0 } else { 1 })
}
