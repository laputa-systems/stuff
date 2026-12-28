##! Compare direct provider choices on matching visible cohorts, retaining declaration evidence.
use compile_cache
use dependency_model as model
use dependency_roles as roles
use dependency_store
use finding
use fleet.api
use language_policy
use legacy_scripting

enum Ratchet: Str { Cache = "compile-cache", Scripting = "legacy-scripting" }
type Enrollment = {repository: Str, rules: List[Ratchet]}
type Checks = {version: Int, ratchets: List[Enrollment]}

## Use the same validated enrollment for source checks and the remote protection audit.
export pure enrollments(source: Str) -> Result[Map[Str, List[Ratchet]], Error] {
  let policy = toml.decode(source)?.require(Checks)?
  fail "unknown convergence policy version" unless policy.version == 1
  fail "missing ratchet enrollments" when policy.ratchets.is_empty()
  var result: Map[Str, List[Ratchet]] = {}
  for row in policy.ratchets {
    let {repository, rules} = row
    fail f"{repository}: duplicate ratchet enrollment" when repository in result
    fail f"{repository}: incomplete or duplicate ratchets" unless rules.len() == 2 and Cache in rules and Scripting in rules
    result = result.set(repository, rules)
  }
  Ok(result)
}

## Each check reads its own policy checkout and inspects the same two source trees.
export proc source_regressions(repository: Str, previous: Path, current: Path) -> Result[List[finding.Finding], Error] {
  let catalog = p"fleet/catalog.toml"
  let convergence = p"fleet/policy/convergence.toml"
  if repository == "laputa-systems/stuff" {
    dependency_store.refuse_symlinks(current / catalog)
    let _candidate = api.load_catalog(current / catalog)?
    dependency_store.refuse_symlinks(current / convergence)
    let before = enrollments((previous / convergence).read_text()?)?
    let after = enrollments((current / convergence).read_text()?)?
    for name in before.keys() {
      fail f"{name}: lost fleet-policy enrollment" unless name in after
    }
  }
  let rules = enrollments(convergence.read_text()?)?.get(repository)?
  let violations: List[finding.Finding] = collect {
    for check in rules {
      match check {
        Cache => {
          let before = compile_cache.check(previous, repository)?
          let after = compile_cache.check(current, repository)?
          yield @[item for item in before if item.kind == "operational"]
          yield @[item for item in after if item.kind == "operational" or item not in before]
        }
        Scripting => {
          let file = language_policy.policy_file(catalog)
          let policy = language_policy.load(file)?
          fail f"{repository}: missing migrated surfaces" when [s for s in policy.migrated if s.repository == repository].is_empty()
          yield @legacy_scripting.check(current, repository, [], file, previous:)?
        }
      }
    }
  }
  Ok(violations)
}

## A direct declaration and the graph evidence for its provider.
export type Use = {
  repository: Str,
  option: Str,
  instance: model.Instance,
  edge: model.Edge,
}

## Provider lines grouped by role, and observed inventory size.
export type Census = {
  uses: Map[Str, List[Use]],
  identities: Int,
  versions: Int,
  direct: Int,
  commands: Int,
  partial: Int,
}

type Provider = {role: Str, option: Str}

## Distinct declared components per repository. An image can be a build stage or a test input.
export type Distribution = {
  apk: List[model.Component],
  packages: List[model.Component],
  images: List[model.Component],
  libraries: List[model.Component],
  commands: Int,
}

## Use the inventory's manager namespaces, including mirrored and first-party images.
export pure distribution(repo: model.RepositoryData) -> Distribution {
  var apk: List[model.Component] = []
  var packages: List[model.Component] = []
  var images: List[model.Component] = []
  var libraries: List[model.Component] = []
  var commands = 0
  for item in repo.components {
    match item.ecosystem {
      "apk" => { apk += [item] }
      "docker" => { images += [item] }
      "command" => { commands += 1 }
      "system" => {
        if rx"^(apt|brew|dnf|pacman)/".matches(item.name) { packages += [item] } else { libraries += [item] }
      }
      else => {}
    }
  }
  Distribution(apk:, packages:, images:, libraries:, commands:)
}

pure providers(policy: List[roles.Role]) -> Map[Str, List[Provider]] {
  var index: Map[Str, List[Provider]] = {}
  for role in policy {
    for {key: option, value: packages} in role.options {
      for name in packages {
        let key = role.ecosystem + "/" + roles.normalize(role.ecosystem, name)
        index = index.set(key, [@index.get(key) ?? [], Provider(role: role.name, option:)])
      }
    }
  }
  index
}

## Retain local and vendored providers for review. Count only external package references in the totals.
export pure scan(policy: List[roles.Role], repositories: Map[Str, model.RepositoryData], names: List[Str]) -> Census {
  let index = providers(policy)
  var uses: Map[Str, List[Use]] = {}
  var identities: Set[Str] = set.empty()
  var versions: Set[Str] = set.empty()
  var direct = 0
  var commands = 0
  var partial = 0
  for repository in names {
    let repo = repositories[repository]
    if ! repo.issues.is_empty() { partial += 1 }
    let instances = {item.id: item for item in repo.instances}
    let components = {item.purl: item for item in repo.components}
    let projects = set.from([item.id for item in repo.projects])
    var packages: Set[Str] = set.empty()
    var tools: Set[Str] = set.empty()
    var external: Set[Str] = set.empty()
    for item in repo.instances {
      if item.component.starts_with("pkg:command/") and ! item.first_party { tools = tools.add(item.component) }
      continue when item.first_party or item.source_kind in ["workspace", "path"]
      guard let component = components.get(item.component) else { continue }
      if component.ecosystem in ["cargo", "npm", "pypi"] {
        let key = component.ecosystem + "/" + roles.normalize(component.ecosystem, component.name)
        identities = identities.add(key)
        if let version = item.version { versions = versions.add(key + "@" + version) }
        external = external.add(item.id)
      }
    }
    for edge in repo.edges {
      continue unless edge.relation == "direct" and edge.from_id in projects
      guard let instance = instances.get(edge.to_id) else { continue }
      guard let component = components.get(instance.component) else { continue }
      if instance.id in external { packages = packages.add(instance.component) }
      let ecosystem = if component.ecosystem == "local" and edge.from_id.ends_with(":cargo") { "cargo" } else { component.ecosystem }
      let key = ecosystem + "/" + roles.normalize(ecosystem, component.name)
      for provider in index.get(key) ?? [] {
        let row = Use(repository:, option: provider.option, instance:, edge:)
        uses = uses.set(provider.role, [@uses.get(provider.role) ?? [], row])
      }
    }
    direct += packages.len()
    commands += tools.len()
  }
  Census(uses:, identities: identities.len(), versions: versions.len(), direct:, commands:, partial:)
}

## One direct provider choice, independent of presentation and duplicate paths.
export type Choice = {repository: Str, role: Str, option: Str, scope: Str}

## Display a choice after comparisons have been made.
export pure describe(item: Choice) -> Str {
  f"{item.repository} · {item.role} · {item.option} · {item.scope}"
}

## Each unexcepted, nonpreferred provider counts once per consuming repository and scope.
export pure debt(policy: List[roles.Role], census: Census) -> List[Choice] {
  let found: List[Choice] = collect {
    for role in policy {
      guard let preferred = role.preferred else { continue }
      let uses = census.uses.get(role.name) ?? []
      let adopters = set.from([item.repository for item in uses if item.option == preferred])
      var seen: Map[Str, Map[Str, Set[Str]]] = {}
      for item in uses {
        let {repository, option, edge, ..} = item
        continue when repository in role.exceptions or option == preferred
        continue when repository in adopters and roles.allows(role, set.from([preferred, option]))
        let options = seen.get(repository) ?? {}
        let scopes = options.get(option) ?? set.empty()
        continue when edge.scope in scopes
        seen = seen.set(repository, options.set(option, scopes.add(edge.scope)))
        yield Choice(repository:, role: role.name, option:, scope: edge.scope)
      }
    }
  }
  found
}

## Only pair repositories that were present and fully inventoried at both endpoints.
export pure comparable(old: Map[Str, model.RepositoryData], current: Map[Str, model.RepositoryData], names: List[Str]) -> List[Str] {
  [name for name in names if name in old and old[name].issues.is_empty() and current[name].issues.is_empty()]
}
