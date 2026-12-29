##! Compare direct provider choices on matching visible cohorts, retaining declaration evidence.
use compile_cache
use dependency_model as model
use dependency_roles as roles
use dependency_store
use finding
use fleet.api
use language_policy
use legacy_scripting

type Target = {producer: Str, consumers: List[Str], proof: Str}
type Artifact = {
  repository: Str, binary: Str, revision: Str, target: Str, sha256: Str, linkage: Str, runtime: Str?, crypto: Str?, source: Str,
  build_class: Str?, runtime_revision: Str?, sysroot_sha256: Str?, job: Str?,
}
## Qualification targets and individual historical executable observations.
export type Policy = {targets: List[Target], artifacts: List[Artifact]}
type Platforms = {platform_pairs: List[Str]}

## Check all observations before applying repository visibility. Provider labels are display data.
export pure decode_policy(source: Str, platforms: List[Str]) -> Result[Policy, Error] {
  let file = "fleet/policy/convergence.toml"
  let document = toml.decode(source) ?? { fail f"{file}: {.message}" }
  let policy = document.require(Policy) ?? { fail f"{file}: {.message}" }
  for item in policy.artifacts {
    let context = f"{file}: {item.repository} {item.binary} ({item.target})"
    fail f"{context}: invalid binary" when item.binary.trim() == ""
    fail f"{context}: invalid target" unless item.target.replace("-", with: "/") in platforms
    fail f"{context}: invalid sha256" unless rx"^[0-9a-f]{64}$".matches(item.sha256)
    fail f"{context}: invalid revision" unless rx"^[0-9a-f]{40}$".matches(item.revision)
    fail f"{context}: invalid source" unless rx"^https://github[.]com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/(blob|commit)/[a-f0-9]{40}([/#].*)?$".matches(item.source)
    fail f"{context}: invalid linkage" unless item.linkage in ["dynamic", "static", "static PIE"]
    if let runtime = item.runtime {
      fail f"{context}: invalid runtime" unless runtime in ["musl", "Crabc", "glibc", "libSystem"]
    }
    if let kind = item.build_class {
      fail f"{context}: invalid build class" unless kind in ["local", "agent", "ci", "release"]
    }
    if item.runtime == "Crabc" or item.runtime_revision != null or item.sysroot_sha256 != null or item.job != null {
      fail f"{context}: incomplete Linux provider observation" unless item.runtime != null and item.build_class != null and item.target.starts_with("linux-")
      fail f"{context}: invalid provider revision" unless rx"^[0-9a-f]{40}$".matches(item.runtime_revision ?? "")
      fail f"{context}: invalid sysroot digest" unless rx"^[0-9a-f]{64}$".matches(item.sysroot_sha256 ?? "")
      let job = item.job ?? ""
      fail f"{context}: invalid producer job" unless job.starts_with(f"https://github.com/{item.repository}/actions/runs/") and rx"^https://github[.]com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/actions/runs/[1-9][0-9]*/job/[1-9][0-9]*$".matches(job)
    }
    if let crypto = item.crypto {
      fail f"{context}: invalid crypto" unless crypto in ["Graviola", "OpenSSL", "AWS-LC", "ring", "RustCrypto", "BoringSSL"]
    }
  }
  Ok(policy)
}

## Load the same validated policy for the dashboard and receipt checks.
export proc read_policy(root: Path) -> Result[Policy, Error] {
  let file = root / "fleet/policy/convergence.toml"
  let targets_file = root / "fleet/policy/platforms.toml"
  dependency_store.refuse_symlinks(file)
  dependency_store.refuse_symlinks(targets_file)
  let platforms = toml.decode(targets_file.read_text()?)?.require(Platforms)?
  decode_policy(file.read_text()?, platforms.platform_pairs)
}

type PackageJob = {id: Int, run_id: Int, html_url: Str, head_sha: Str, workflow_name: Str, name: Str, conclusion: Str}

## Replay one independently acquired job against the historical observations.
export proc verify_xsh_links(root: Path, evidence: Path) [fs, error] -> Result[Unit, Error] {
  let policy = read_policy(root)?
  let job = json.read(evidence / "job.json")?.require(PackageJob)?
  fail "XSH package job did not pass" unless job.conclusion == "success"
  fail "unexpected XSH job identity" unless job.html_url == f"https://github.com/laputa-systems/xsh/actions/runs/{job.run_id}/job/{job.id}"
  let kind = match job.workflow_name {
    "Release" => "release"
    "Crabc release dry run" => "ci"
    else => { fail "unexpected XSH package workflow" }
  }
  let triple = match job.name {
    "Package aarch64-unknown-linux-musl" => "aarch64-unknown-linux-musl"
    "Package x86_64-unknown-linux-musl" => "x86_64-unknown-linux-musl"
    else => { fail "unexpected XSH package target" }
  }
  let target = if triple.starts_with("aarch64") { "linux-arm64" } else { "linux-amd64" }
  let pins = [line.words() for line in (evidence / "crabc.lock").read_lines()? if line.starts_with(triple + " ")]
  fail "expected one Crabc pin" unless pins.len() == 1 and pins[0].len() == 5
  let pin = pins[0]
  let url = f"https://github.com/joshuarli/crabc/releases/download/release-{pin[4]}/crabc-static-{triple}.tar.xz"
  let log = (evidence / "native.log").read_lines()?
  let builds = [line for line in log if "[docker-dist target=" in line and "XSH_SOURCE_REVISION=" in line]
  fail "XSH build revision mismatch" unless builds.len() == 1 and f"[docker-dist target={triple}]" in builds[0] and f"XSH_SOURCE_REVISION={job.head_sha}" in builds[0].words()
  let installs = [line for line in log if "[crabc-install target=" in line]
  fail "Crabc installation differs from lock" unless pin[1] == url and installs.len() == 1 and installs[0].ends_with(f"[crabc-install target={triple}] {url}")
  let records = [item for item in policy.artifacts if item.job == job.html_url]
  let traces = [line for line in log if "[verify-crabc-link target=" in line]
  fail "expected two XSH observations and traces" unless records.len() == 2 and traces.len() == 2
  for binary in ["xsh", "xsht"] {
    let matches = [item for item in records if item.binary == binary]
    fail f"expected one {binary} observation" unless matches.len() == 1
    let item = matches[0]
    let source = f"https://github.com/laputa-systems/xsh/blob/{job.head_sha}/dev/crabc.lock"
    fail f"{binary} job mismatch" unless item.repository == "laputa-systems/xsh" and item.revision == job.head_sha and item.source == source and item.build_class == kind and item.target == target
    fail f"{binary} provider mismatch" unless item.runtime == "Crabc" and item.linkage == "static PIE" and item.runtime_revision == pin[4] and item.sysroot_sha256 == pin[3]
    let digest = hash.sha256(evidence / binary)?.hex()
    fail f"{binary} digest mismatch" unless digest == item.sha256
    let prefix = f"[verify-crabc-link target={triple}] {binary} sha256={digest} libc.a "
    let links = [line for line in traces if prefix in line]
    fail f"{binary} linker proof mismatch" unless links.len() == 1
    let words = links[0].words()
    fail f"invalid {binary} linker receipt" unless words.len() == 8 and rx"^members=[1-9][0-9]*$".matches(words[6]) and words[7].starts_with("trace=/") and words[7].ends_with(f"/{binary}.crabc-link-trace")
  }
}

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
