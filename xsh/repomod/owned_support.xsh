##! Check owned commands' help, repository identities, and installer inventory.

use fleet.intent
use repomod.casefold
use repomod.finding
use repomod.installer_sources
use repomod.ownedpolicy

const rule = "owned-tool-support"
const policy_file = "fleet/policy/owned-tools.toml"
const link = rx"https://github\.com/([A-Za-z0-9-]+)/([A-Za-z0-9_.-]+)"
const identity = rx"github\.com[/:]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)"

pure key(row: finding.Finding) -> Str { (row.file ?? "") + "\0" + row.message }

pure folded(value: Str) -> Str { casefold.fold(value) }

pure repo_name(owner: Str, name: Str) -> Str {
  var result = name
  while result.ends_with(".") { result = result[0..result.byte_len() - 1] }
  if result.ends_with(".git") { result = result[0..result.byte_len() - 4] }
  folded(owner + "/" + result)
}

pure links(source: Str) -> List[Str] {
  var result = []
  for hit in link.find(source) {
    let parts = link.captures(hit.text)
    let name = repo_name(parts[1], parts[2])
    if ! name.ends_with("/") and name not in result { result += [name] }
  }

  result |> sort |> collect()
}

pure maintained(source: Str, maintainer: Str) -> List[Str] {
  let prefix = f"Maintained by {maintainer}: "
  var result = []
  for hit in link.find(source) {
    let before = source.byte_slice(0, length: hit.start)
    var valid = before.ends_with(prefix)
    if ! valid and before.ends_with("\">") {
      let opening = prefix + "<a href=\"" + hit.text + "\">"
      valid = before.ends_with(opening)
    }

    if valid {
      let parts = link.captures(hit.text)
      let name = repo_name(parts[1], parts[2])
      if ! name.ends_with("/") and name not in result { result += [name] }
    }
  }

  result |> sort |> collect()
}

proc read(root: Path, relative: Str) -> Result[Str?, Error] {
  let file = root / relative
  return Ok(null) when file.kind()? != "file"
  Ok(file.read_text()?)
}

pure obj(value: Any) -> intent.Object? {
  if let Ok(row) = value.require(intent.Object) { row } else { null }
}

pure text(value: Any) -> Str? {
  if let Ok(row) = value.require(Str) { row } else { null }
}

type Link = {file: Str, value: Str}

proc manifest_links(root: Path) -> Result[List[Link], Error] {
  let result: List[Link] = collect {
    for name in ["Cargo.toml", "package.json", "pyproject.toml"] {
      guard let source = read(root, name)? else { continue }
      let decoded = codec.decode(if name.ends_with(".json") { "json" } else { "toml" }, source)
      guard let parsed = decoded else { continue }
      guard let table = obj(parsed) else { continue }
      if name == "Cargo.toml" {
        let workspace = obj(intent.field(table, "workspace")) ?? {}
        for raw in [intent.field(table, "package"), intent.field(workspace, "package")] {
          if let section = obj(raw) {
            if let value = text(intent.field(section, "repository")) { yield {file: name, value} }
          }
        }
      } else if name == "package.json" {
        let raw = intent.field(table, "repository")
        let value = if let section = obj(raw) { text(intent.field(section, "url")) } else { text(raw) }
        if let actual = value { yield {file: name, value: actual} }
      } else {
        let project = obj(intent.field(table, "project")) ?? {}
        let urls = obj(intent.field(project, "urls")) ?? {}
        for {key: _, value: raw} in urls {
          if let value = text(raw) { yield {file: name, value} }
        }
      }
    }
  }
  Ok(result)
}

## Check a repository against an already validated owned-tools policy.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  policy: ownedpolicy.Policy,
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  let repo = folded(repository)
  let producers = [item for item in policy.producers if folded(item.repo) == repo]
  if producers.is_empty() {
    guard [item for item in policy.not_applicable if folded(item.repo) == repo].is_empty() else {
      if "tool" in tags or "build" in tags {
        return Ok(
          [
            finding.finding(
              repository,
              rule,
              policy_file,
              "tool and build repositories cannot be not_applicable; declare their commands",
            ),
          ],
        )
      }

      return Ok([])
    }
    if folded(repository.split("/")[0]) in [folded(owner) for owner in policy.owners] and ! [tag for tag in tags if tag in [
      "tool",
      "app",
      "extension",
      "system",
      "build",
      "cloudflare",
      "config",
    ]].is_empty() {
      return Ok(
        [
          finding.finding(
            repository,
            rule,
            policy_file,
            "missing owned-tool coverage: declare its commands or a not_applicable reason",
          ),
        ],
      )
    }

    return Ok([])
  }

  let producer = producers[0]
  var found: List[finding.Finding] = []
  for command in producer.commands {
    if let help = command.help {
      let source = read(root, help.source)?
      if source == null {
        found += [
          finding.finding(repository, rule, help.source, f"{command.name}: declared help source does not exist"),
        ]
      } else {
        if "Bugs and features: TODO.md in that repository" in source and (root / "TODO.md").kind()? != "file" {
          found += [finding.finding(repository, rule, help.source, f"{command.name}: help names TODO.md but the repository has no TODO.md")]
        }
        let names = maintained(source, policy.maintainer)
        if repo not in names {
          let footer = f"Maintained by {policy.maintainer}: https://github.com/{repository}"
          let message = if names.is_empty() {
            f"{command.name}: help source does not contain {ownedpolicy.repr(footer)}"
          } else {
            f"{command.name}: help footer names {names.join(", ")} instead of {repository}"
          }
          found += [finding.finding(repository, rule, help.source, message)]
        }
      }

      let test_source = read(root, help.test)?
      if test_source == null {
        found += [finding.finding(repository, rule, help.test, f"{command.name}: declared help test does not exist")]
      } else if repo not in links(test_source) {
        found += [
          finding.finding(
            repository,
            rule,
            help.test,
            f"{command.name}: help test does not check the footer's https://github.com/{repository} link",
          ),
        ]
      }
    } else if command.status == "gap" {
      let item = finding.finding(
        repository,
        rule,
        policy_file,
        f"{command.name}: help integration gap: {command.support}",
      )
      found += [{...item, severity: "warning"}]
    }
  }

  for item in manifest_links(root)? {
    for hit in identity.find(item.value) {
      let parts = identity.captures(hit.text)
      var name = parts[2]
      if name.ends_with(".git") { name = name[0..name.byte_len() - 4] }
      let named = parts[1] + "/" + name
      if folded(named) != repo and folded(named) != folded(producer.upstream ?? "") {
        let extra = if let upstream = producer.upstream { f" or the declared upstream {upstream}" } else { "" }
        found += [
          finding.finding(
            repository,
            rule,
            item.file,
            f"repository link names {named}, not the maintained {repository}{extra}",
          ),
        ]
      }

      break
    }
  }

  var valid_installer = true
  if let installer = producer.installer {
    match installer_sources.repositories(root, installer, policy.owners) {
      Ok(references) => {
        for reference in references {
          let named = f"{reference.owner}/{reference.name}"
          if [item for item in policy.producers if folded(item.repo) == folded(named)].is_empty() {
            found += [
              finding.finding(
                repository,
                rule,
                installer,
                f"installs {named}, which has no owned-tools producer; a renamed or uncatalogued repository must use its maintained name",
              ),
            ]
          }
        }
      }
      Err(problem) => {
        found += [
          finding.finding(repository, rule, installer, f"cannot read installer: {problem.message}", kind: "operational"),
        ]
        valid_installer = false
      }
    }
  }

  var commands = []
  for directory in if valid_installer { producer.bin } else { [] } {
    let base = root / directory
    if base.kind()? != "dir" {
      found += [finding.finding(repository, rule, directory, "declared command directory does not exist")]
    } else if base.kind()? != "symlink" {
      for child in fs.children(base)? {
        let item = base / child.name
        if item.kind()? == "file" and (item.executable() ?? false) and child.name not in commands {
          commands += [child.name]
        }
      }
    }
  }

  let declared = [item.name for item in producer.commands]
  for name in if producer.bin.is_empty() or ! valid_installer { [] } else { declared } {
    if name not in commands {
      found += [
        finding.finding(repository, rule, policy_file, f"declared command {name} is not a tracked executable"),
      ]
    }
  }

  for name in commands {
    if name not in declared {
      found += [
        finding.finding(
          repository,
          rule,
          policy_file,
          f"tracked executable {name} is not declared under producers.{repository}.commands",
        ),
      ]
    }
  }

  Ok(found |> sort-by(key) |> collect())
}
