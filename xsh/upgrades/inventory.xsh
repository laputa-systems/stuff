##! Assemble the upgrade graph from the committed dependency inventory.

use graph
use manifest
use values

const github = rx"^(git\+)?(https?://|ssh://git@|git@)(codeload\.)?github\.com[/:]"
const repo_prefix = rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+"
const package_separator = rx"[-_.]+"
const words_separator = rx"[^A-Za-z0-9]+"

type Component = {ecosystem: Str, name: Str}

type Instance = {
  component: Str,
  purl: Str,
  context: Str,
  version: Str?,
  commit: Str?,
  repository_url: Str?,
  vcs_url: Str?,
  first_party: Bool,
  source_kind: Str,
}

type Dependency = {target: Str, scope: Str, direct: Bool, condition: Str?, path: Str, locator: Str}

type Captured = {
  repo: Str,
  tags: List[Str],
  components: Map[Str, Component],
  instances: Map[Str, Instance],
  edges: List[Dependency],
  issues: List[values.Object],
  blobs: Map[Str, Str],
}

type Providers = {
  canonical: Map[Str, Str],
  owners: Set[Str],
  packages: Map[Str, Set[Str]],
  products: Map[Str, Str],
  images: Map[Str, Str],
  substitutes: Map[Str, values.Object],
}

type Observed = {
  edges: List[graph.Edge],
  warnings: List[Str],
  upstream: List[values.Object],
  substitutes: Map[Str, values.Object],
  lookup: Map[Str, Str],
}

pure words(name: Str) -> List[Str] {
  [word for word in words_separator.replace(name.lower(), with: " ").split(" ") if ! (word in [
    "",
    "a",
    "an",
    "and",
    "for",
    "of",
    "or",
    "the",
  ])]
}

pure manifest_key(ecosystem: Str, name: Str) -> Str {
  if ecosystem == "npm" {
    name
  } else if ecosystem == "cargo" {
    name.trim().lower().replace("_", with: "-")
  } else {
    package_key(name.trim())
  }
}

# A registry package is matched only by its own ecosystem's rules: the cmake crate isn't CMake.
pure manifest_rule(row: values.Object, ecosystem: Str, name: Str) -> Result[Bool] {
  let empty: List[Str] = []
  let rules = (values.table(row, "manifests")?.get(ecosystem) ?? empty).require(List[Str])?
  Ok(manifest_key(ecosystem, name) in [manifest_key(ecosystem, rule) for rule in rules])
}

pure substitute_rules(row: values.Object, name: Str) -> Result[Bool] {
  let wanted = name.trim().lower()
  let empty: List[Str] = []
  for entry in values.table(row, "packages")? {
    for rule in entry.value.require(List[Str])? {
      return Ok(true) when rule.lower() == wanted
      if rule.starts_with("^") {
        if let Ok(pattern) = regex.compile(rule) {
          return Ok(true) when pattern.matches(wanted)
        }
      }
    }
  }

  let action = wanted.split("@")[0]
  return Ok(true) when action in [rule.lower() for rule in (row.get("actions") ?? empty).require(List[Str])?]
  let url = wanted.split("://")[-1]
  for rule in (row.get("urls") ?? empty).require(List[Str])? {
    let prefix = rule.lower()
    return Ok(true) when url == prefix or url.starts_with(prefix + "/")
  }

  for entry in values.table(row, "manifests")? { return Ok(true) when manifest_rule(row, entry.key, name) }

  let wanted_words = words(wanted)
  let label = words(values.text(row, "label") ?? "")
  Ok(! wanted_words.is_empty() and [word for word in wanted_words if ! (word in label)].is_empty())
}

pure node(component: manifest.Component) -> Str {
  f"{component.repository}#{component.name}"
}

pure package_key(name: Str) -> Str {
  package_separator.replace(name.lower(), with: "-")
}

pure split_fields(source: Str, separator: Str) -> Map[Str, Str] {
  {[fields[0]]: fields[1..].join("=") for item in source.split(separator) for fields in [item.split("=")] if fields.len() > 1}
}

type Claims = {products: Map[Str, Str], images: Map[Str, Str], diagnostics: List[graph.Diagnostic]}

pure claims(components: List[manifest.Component]) -> Claims {
  var products: Map[Str, Str] = {}
  var images: Map[Str, Str] = {}
  let diagnostics: List[graph.Diagnostic] = collect {
    for component in components {
      let where = f"components.{component.repository}.{component.name}"
      let owner = node(component)
      for product in component.products {
        if let Ok(previous) = products.get(product) {
          if previous != owner {
            yield {
              level: "error",
              where: f"{where}.products",
              message: f"product '{product}' is also claimed by {previous}; a product needs one producer",
            }
          }
        } else {
          products = products.set(product, owner)
        }
      }

      for image in component.images {
        if let Ok(previous) = images.get(image) {
          if previous != owner {
            yield {level: "error", where: f"{where}.images", message: f"image '{image}' is also claimed by {previous}"}
          }
        } else {
          images = images.set(image, owner)
        }
      }

      for other in components {
        continue when component.repository != other.repository or component.name == other.name
        for left in component.paths {
          for right in other.paths {
            continue unless right.starts_with(left)
            continue when left == right and component.name > other.name
            yield {
              level: "error",
              where: f"components.{component.repository}",
              message: f"path '{right}' of {other.name} lies inside '{left}' of {component.name}; component paths must not overlap",
            }
          }
        }
      }
    }
  }
  {products, images, diagnostics}
}

pure consumes(repo: Captured, input: Str) -> Bool {
  for component in repo.components { return true when component.value.name == input }
  for item in repo.instances {
    if let Ok(product) = split_fields(item.value.context, ";").get("product") { return true when product == input }
  }

  false
}

pure qualifiers(purl: Str) -> Result[Map[Str, Str]] {
  let query = purl.split("?")
  return Ok({}) when query.len() < 2
  Ok(
    {
      [entry.key.percent_decode(plus_as_space: true)?]: entry.value.percent_decode(plus_as_space: true)?.percent_decode()?
      for entry in split_fields(query[1].split("#")[0], "&")
    },
  )
}

pure trimmed_repo(url: Str) -> Str? {
  guard github.matches(url) else {
    return null
  }
  let tail = github.replace(url, with: "")
  let matches = regex.find_bytes("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", bytes.from_text(tail), extended: true) ?? []
  return null when matches.is_empty() or ! repo_prefix.matches(tail)
  let name = tail[..matches[0].end]
  if name.ends_with(".git") { name[..name.count_chars() - 4] } else { name }
}

pure registry_providers(rows: List[Captured]) -> Result[Map[Str, Set[Str]]] {
  var by_package: Map[Str, Set[Str]] = {}
  let empty: Set[Str] = set.empty()
  let tags = {cargo: "crates-io", pypi: "pypi", npm: "npm"}
  for repo in rows {
    continue when "fork" in repo.tags
    for entry in repo.instances {
      let item = entry.value
      continue when ! item.first_party or ! (item.source_kind in ["workspace", "path"])

      if let Ok(component) = repo.components.get(item.component) {
        let ecosystem = component.ecosystem
        let item_key = package_key(component.name)
        var registries = []
        if let Ok(tag) = tags.get(ecosystem) {
          if tag in repo.tags {
            registries = [ecosystem]
          }
        }

        if ecosystem in ["local", "pypi"] {
          registries = [@registries, "stuff-wheel"]
        }

        for registry in registries {
          let key = f"{registry}/{item_key}"
          by_package = by_package.set(key, (by_package.get(key) ?? empty).add(repo.repo))
        }
      }
    }
  }

  Ok(by_package)
}

type Provider = {repo: Str?, product: Str?, warning: Str?}

# What one repository's edges share for the same target instance; edges outnumber targets
# more than two to one.
type Target = {context: Map[Str, Str], query: Map[Str, Str], component: Component?, found: Provider}

pure owned(providers: Providers, candidate: Str, product: Str?) -> Provider {
  let key = candidate.lower()
  if ! (key.split("/")[0] in providers.owners) {
    return {repo: null, product: null, warning: null}
  }

  if let Ok(repo) = providers.canonical.get(key) {
    return {repo, product, warning: null}
  }

  {repo: null, product: null, warning: f"owned provider {candidate} is not catalogued"}
}

pure provider(
  providers: Providers,
  consumer: Str,
  item: Instance,
  component: Component?,
  context: Map[Str, Str],
  query: Map[Str, Str],
) -> Provider {
  let ecosystem = component?.ecosystem ?? ""
  let name = component?.name ?? ""
  var product = null
  if let Ok(value) = context.get("product") {
    product = value
  }

  if ecosystem == "github" and item.purl.starts_with("pkg:github/") {
    let fields = name.split("/")
    if fields.len() >= 2 {
      let fragment = item.purl.split("#")
      if product == null and fragment.len() > 1 and fragment[1] != "" {
        product = fragment[1]
      }

      return owned(providers, fields[..2].join("/"), product)
    }
  }

  if ecosystem == "docker" {
    let url = query.get("repository_url") ?? ""
    let fields = url.split("://")
    let reference = if fields.len() < 2 { name } else { fields[1].split("/")[0] + "/" + name }
    if let Ok(owner) = providers.images.get(reference) {
      return {repo: owner.split("#")[0], product: reference, warning: null}
    }

    return {repo: null, product: null, warning: null}
  }

  let urls = [
    item.repository_url ?? "",
    item.vcs_url ?? "",
    query.get("download_url") ?? "",
    query.get("vcs_url") ?? "",
  ]
  for url in urls {
    continue when url == ""
    let candidate = trimmed_repo(url)
    if candidate != null {
      return owned(providers, candidate, if name == "" { product } else { product ?? name })
    }
  }

  if ecosystem in ["cargo", "pypi", "npm"] {
    let key = package_key(name)
    let empty: Set[Str] = set.empty()
    let registry = providers.packages.get(f"{ecosystem}/{key}") ?? empty
    var producers = registry.remove(consumer)
    if ecosystem == "pypi" and "://pypi.17166969.xyz/" in (query.get("download_url") ?? "") {
      let wheel = providers.packages.get(f"stuff-wheel/{key}") ?? empty
      producers = set.from([@producers.to_list(), @wheel.remove(consumer).to_list()])
    }

    let names = producers.to_list()
    return {repo: names[0], product: name, warning: null} when names.len() == 1
    if names.len() > 1 {
      return {
        repo: null,
        product: null,
        warning: f"{ecosystem} package {name} has several producers: {names.join(", ")}",
      }
    }
  }

  {repo: null, product: null, warning: null}
}

pure consumer_node(repo: Str, source: Str, components: List[manifest.Component]) -> Str {
  var best = repo
  var length = 0
  for component in components {
    if component.repository == repo {
      for prefix in component.paths {
        let exact = if prefix.ends_with("/") { prefix[..prefix.count_chars() - 1] } else { prefix }
        if (source == exact or source.starts_with(prefix)) and prefix.count_chars() > length {
          best = node(component)
          length = prefix.count_chars()
        }
      }
    }
  }

  best
}

# `known` maps each package name already matched against the substitute rules, in any
# repository, to its single producer or "". Registry packages are keyed by ecosystem too.
pure observed(
  repo: Captured,
  providers: Providers,
  policy: manifest.Manifest,
  known: Map[Str, Str],
) -> Result[Observed] {
  var edges: List[graph.Edge] = []
  var warnings = []
  var upstream: List[values.Object] = []
  var substitutes: Map[Str, values.Object] = {}
  var lookup = known
  var targets: Map[Str, Target] = {}
  for row in repo.edges {
    guard let item = repo.instances.get(row.target) else { continue }
    let target = if let Ok(seen) = targets.get(row.target) {
      seen
    } else {
      let context = split_fields(item.context, ";")
      var resolved = Target(
        context:,
        query: {},
        component: null,
        found: Provider(repo: null, product: null, warning: null),
      )
      if (context.get("role") ?? "") != "reference" {
        let query = qualifiers(item.purl)?
        var component: Component? = null
        if let Ok(value) = repo.components.get(item.component) {
          component = value
        }

        let found = provider(providers, repo.repo, item, component, context, query)
        resolved = {context, query, component, found}
      }

      targets = targets.set(row.target, resolved)
      resolved
    }
    let {context, query, component, found} = target
    let role = context.get("role") ?? ""
    continue when role == "reference"
    let purl = item.purl
    let {path: source, locator: location, ..} = row
    let warning = found.warning
    if warning != null {
      warnings = [@warnings, f"warning: {repo.repo}:{source}: {warning}"]
    }

    let provider_repo = found.repo
    if provider_repo == null {
      guard component != null else { continue }
      if role in ["source", "bootstrap-oracle"] {
        let upstream_row: values.Object = {
          repository: repo.repo,
          name: component.name,
          version: item.version,
          url: query.get("download_url") ?? purl,
          role,
          path: source,
        }
        upstream = [@upstream, upstream_row]
      } else if component.ecosystem in ["apk", "system", "github"] or (row.direct and component.ecosystem in ["cargo", "npm", "pypi"]) {
        let name = component.name
        let packaged = component.ecosystem in ["cargo", "npm", "pypi"]
        let key = if packaged { component.ecosystem + "\0" + name } else { name }
        if ! (key in lookup) {
          let matches = [
            entry.key
            for entry in providers.substitutes
            if if packaged { manifest_rule(entry.value, component.ecosystem, name)? } else { substitute_rules(entry.value, name)? }
          ]
          lookup = lookup.set(key, if matches.len() == 1 { matches[0] } else { "" })
        }

        let producer = lookup.get(key)?
        if producer != "" and producer != repo.repo {
          let match_row: values.Object = {consumer: repo.repo, name, producer}
          substitutes = substitutes.set(repo.repo + "\0" + name, match_row)
        }
      }

      continue
    }

    let product = found.product
    var producer = provider_repo
    if product != null {
      let owner = providers.products.get(product) ?? providers.images.get(product) ?? ""
      if owner.split("#")[0] == provider_repo and owner != "" {
        producer = owner
      }
    }

    let consumer = consumer_node(repo.repo, source, policy.components)
    continue when consumer == producer
    let scope = row.scope
    let kind = if role == "bootstrap-oracle" {
      "bootstrap"
    } else if scope in ["test", "dev"] {
      "test"
    } else if scope in ["runtime", "peer"] {
      "runtime"
    } else {
      "build"
    }
    let digests = set.from(
      [
        if value.starts_with("sha256:") { value[7..] } else { value }
        for entry in query
        for value in [entry.value]
        if entry.key in ["checksum", "digest"]
      ],
    )
      .to_list()
    let condition = row.condition
    let clauses = if condition == null { [] } else { [condition] }
    let locator_fields = location.split(".assets.")
    let locator = if "target" in context and locator_fields.len() > 1 {
      locator_fields[..locator_fields.len() - 1].join(".assets.")
    } else {
      location
    }
    edges = [
      @edges,
      {
        provider: producer,
        consumer,
        kind,
        status: "observed",
        product,
        path: source,
        locator,
        resolved: item.version,
        revision: item.commit,
        digests,
        conditions: clauses,
        reason: null,
      },
    ]
  }

  Ok({edges, warnings, upstream, substitutes, lookup})
}

pure upstream_key(item: values.Object) -> Str {
  [values.text(item, key) ?? "" for key in ["repository", "path", "name", "url"]].join("\0")
}

pure edge_key(edge: graph.Edge) -> Str {
  [edge.provider, edge.consumer, edge.kind, edge.product ?? "", edge.path].join("\0")
}

pure merge(left: graph.Edge, right: graph.Edge) -> graph.Edge {
  {
    provider: left.provider,
    consumer: left.consumer,
    kind: left.kind,
    status: left.status,
    product: left.product,
    path: left.path,
    locator: set.from(left.locator.split(", ") + right.locator.split(", ")).to_list().join(", "),
    resolved: left.resolved,
    revision: left.revision,
    reason: left.reason,
    digests: set.from(left.digests + right.digests).to_list(),
    conditions: set.from(left.conditions + right.conditions).to_list(),
  }
}

type ComponentRow = {purl: Str, name: Str, ecosystem: Str}

type InstanceRow = {
  id: Str,
  component: Str,
  purl: Str,
  context: Str,
  version: Str?,
  commit: Str?,
  repository_url: Str?,
  vcs_url: Str?,
  first_party: Bool,
  source_kind: Str,
}

type InputRow = {path: Str, blob: Str}

type Evidence = {path: Str, locator: Str}

type EdgeRow = {to: Str, scope: Str, relation: Str, condition: Str?, evidence: List[Evidence]}

pure instance(row: values.Object) -> Result[Instance] {
  Ok({
    component: values.field(row, "component").require()?,
    purl: values.field(row, "purl").require()?,
    context: values.field(row, "context").require()?,
    version: values.field(row, "version").require()?,
    commit: values.field(row, "commit").require()?,
    repository_url: values.field(row, "repository_url").require()?,
    vcs_url: values.field(row, "vcs_url").require()?,
    first_party: values.field(row, "first_party").require()?,
    source_kind: values.field(row, "source_kind").require()?,
  })
}

pure dependency(row: values.Object) -> Result[Dependency] {
  let evidence = values.rows(row, "evidence")?
  Ok({
    target: values.field(row, "to").require()?,
    scope: values.field(row, "scope").require()?,
    direct: values.field(row, "relation") is "direct",
    condition: values.field(row, "condition").require()?,
    path: if evidence.is_empty() { "" } else { values.field(evidence[0], "path").require()? },
    locator: if evidence.is_empty() { "" } else { values.field(evidence[0], "locator").require()? },
  })
}

# Snapshots write every field, so each list is first checked against its schema in one step,
# which is many times faster than reading it field by field. A list that fails the check, such
# as a hand-written fixture that leaves out a null field, is read field by field as before.
proc instances_of(rows: Any) -> Result[Map[Str, Instance]] {
  if let Ok(typed) = rows.require(List[InstanceRow]) {
    return Ok(
      {
        row.id: {
          component: row.component,
          purl: row.purl,
          context: row.context,
          version: row.version,
          commit: row.commit,
          repository_url: row.repository_url,
          vcs_url: row.vcs_url,
          first_party: row.first_party,
          source_kind: row.source_kind,
        }
        for row in typed
      },
    )
  }

  let loose: List[values.Object] = rows.require()?
  Ok({[values.field(entry, "id").require(Str)?]: instance(entry)? for entry in loose})
}

proc dependencies_of(rows: Any) -> Result[List[Dependency]] {
  if let Ok(typed) = rows.require(List[EdgeRow]) {
    return Ok(
      [
        {
          target: row.to,
          scope: row.scope,
          direct: row.relation == "direct",
          condition: row.condition,
          path: if row.evidence.is_empty() { "" } else { row.evidence[0].path },
          locator: if row.evidence.is_empty() { "" } else { row.evidence[0].locator },
        }
        for row in typed
      ],
    )
  }

  let loose: List[values.Object] = rows.require()?
  Ok([dependency(edge)? for edge in loose])
}

proc capture(file: Path, repo: Str, tags: List[Str]) -> Result[Captured] {
  let document = codec.read("json", file)?.require(values.Object)?
  let empty: List[Any] = []
  let component_rows = (document.get("components") ?? empty).require(List[ComponentRow])?
  let input_rows = (document.get("inputs") ?? empty).require(List[InputRow])?
  let components: Map[Str, Component] = {row.purl: {name: row.name, ecosystem: row.ecosystem} for row in component_rows}
  let instances = instances_of(document.get("instances") ?? empty)?
  let edges = dependencies_of(document.get("edges") ?? empty)?
  Ok({
    repo,
    tags,
    components,
    instances,
    blobs: {row.path: row.blob for row in input_rows},
    edges,
    issues: values.rows(document, "issues")?,
  })
}

pure coverage(
  name: Str,
  state: Str,
  tags: List[Str],
  held: Set[Str],
  policy: values.Object,
  issues: List[values.Object],
) -> graph.Coverage {
  let fork = if "fork" in tags and ! ("tracking" in policy) { "; fork without a tracking policy" } else { "" }
  if "IGNORE" in tags {
    return {repository: name, state: "excluded", detail: "catalog IGNORE tag", blocks_ordering: false}
  }

  if name in held {
    return {repository: name, state: "held", detail: "whole-repository hold in the manifest", blocks_ordering: false}
  }

  if state == "" {
    return {
      repository: name,
      state: "missing",
      detail: "no inventory record; run repomod deps snapshot",
      blocks_ordering: true,
    }
  }

  if state == "unavailable" {
    return {repository: name, state, detail: "checkout unavailable to the inventory", blocks_ordering: true}
  }

  if state == "failed" {
    let errors = [
      issue
      for issue in issues
      if (values.text(issue, "kind") ?? "") in [
        "checkout_missing",
        "origin_mismatch",
        "default_ref_missing",
        "git_failure",
        "parse_error",
        "lock_mismatch",
      ]
    ]
    var detail = "failed"
    if ! errors.is_empty() {
      let location = values.text(errors[0], "path") ?? ""
      let kind = values.text(errors[0], "kind") ?? ""
      detail = f"{errors.len()} extraction errors, first: {location}: {kind}"
    }

    return {repository: name, state, detail: detail + fork, blocks_ordering: true}
  }

  if state == "partial" {
    return {repository: name, state, detail: "covered with recorded extraction gaps" + fork, blocks_ordering: false}
  }

  {repository: name, state: "covered", detail: "complete" + fork, blocks_ordering: false}
}

proc policy_fingerprint(files: List[Path]) -> Result[Str] {
  let zero = bytes.from_text("\0")
  var parts = []
  for file in files {
    let contents = if file.exists() { file.read_bytes()? } else { bytes.from_text("<absent>") }
    parts = [@parts, bytes.from_text(file.name()), zero, contents, zero]
  }

  Ok(hash.sha256(bytes.concat(parts)).hex())
}

pure require_node(nodes: Map[Str, Str], name: Str) -> Result[Unit] {
  guard name in nodes else {
    let fields = name.split("#")
    fail f"{fields[0]} is not a catalogued repository" unless fields[0] in nodes
    fail f"{fields[0]} has no component '{fields[1]}'"
  }
  Ok()
}

pure declared(policy: manifest.Manifest, nodes: Map[Str, Str]) -> Result[List[graph.Edge]] {
  var edges: List[graph.Edge] = []
  for row in policy.edges {
    let {provider: producer, consumer, ..} = row
    require_node(nodes, producer)
    require_node(nodes, consumer)
    fail "provider and consumer are the same node" when producer == consumer
    edges = [
      @edges,
      {
        provider: producer,
        consumer,
        kind: row.kind,
        status: "declared",
        product: row.product,
        path: row.path,
        locator: f"contains '{row.contains}'",
        resolved: null,
        revision: null,
        digests: [],
        conditions: [],
        reason: row.reason,
      },
    ]
  }

  for entry in policy.repositories {
    require_node(nodes, entry.key)
    for index, canary in values.rows(entry.value.require()?, "canaries")? {
      let consumer = values.field(canary, "consumer").require(Str)?
      require_node(nodes, consumer)
      fail "a producer cannot be its own canary" when nodes.get(consumer)? == entry.key
      let empty: List[Str] = []
      let platforms = (canary.get("platforms") ?? empty).require(List[Str])?
      edges = [
        @edges,
        {
          provider: entry.key,
          consumer,
          kind: "canary",
          status: "declared",
          product: null,
          path: policy.name,
          locator: f"repos.{entry.key}.canaries[{index}]",
          resolved: null,
          revision: null,
          conditions: [f"target == {platform}" for platform in platforms],
          digests: [],
          reason: values.text(canary, "reason"),
        },
      ]
    }
  }

  Ok(edges)
}

pure apply_overrides(
  policy: manifest.Manifest,
  nodes: Map[Str, Str],
  captures: List[Captured],
  observed_edges: Map[Str, graph.Edge],
) -> Result[Map[Str, graph.Edge]] {
  let inputs = {item.repo: item.blobs for item in captures}
  var edges = observed_edges
  for index, override in policy.overrides {
    let {consumer, provider: producer, path: source, input_blob: expected} = override
    require_node(nodes, consumer)
    require_node(nodes, producer)
    let empty: Map[Str, Str] = {}
    let blob = (inputs.get(consumer) ?? empty).get(source) ?? "absent"
    fail f"overrides[{index}]: stale: {source} in {consumer} is now blob {blob}, not {expected}; recheck the relationship and update or remove the override" when blob != expected
    let keys = [
      item.key
      for item in edges
      if item.value.path == source
        and item.value.consumer.split("#")[0] == consumer and item.value.provider.split("#")[0] == producer
    ]
    fail f"overrides[{index}]: stale: no observed edge from {producer} to {consumer} at {source}" when keys.is_empty()
    for key in keys {
      edges = edges.remove(key)
    }
  }

  Ok(edges)
}

proc committed_text(root: Str, personal_owner: Str, repository: Str, commit: Str, source: Str) -> Result[Str?] {
  let fields = repository.split("/")
  let folder = if fields[0].lower() == personal_owner.lower() {
    fields[1]
  } else {
    let owner_dir = fp"{root}/{fields[0]}"
    return Ok(null) when ! (owner_dir.exists() ?? false) or (owner_dir.is_symlink() ?? true)
    repository
  }
  let checkout = fp"{root}/{folder}"
  return Ok(null) when ! (checkout.exists() ?? false) or (checkout.is_symlink() ?? true)
  let marker = fp"{checkout}/.git"
  return Ok(null) when ! (marker.exists() ?? false) or (marker.is_symlink() ?? true)
  let blob = f"{commit}:{source}"
  let captured = run.capture --text --timeout=5s GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 git -C $checkout cat-file \
    blob $blob
  Ok(if captured.status.ok { captured.stdout } else { null })
}

## Read a local catalog, inventory, and upgrade policy into the planning graph.
export proc load(
  catalog: Path,
  index_root: Path,
  manifest_file: Path,
  policy: manifest.Manifest,
) [fs, process, env, time, error] -> Result[graph.Graph, Error] {
  let root = codec.read("toml", catalog)?.require(values.Object)?
  let archived = values.table(root, "archived")?
  let owners = values.table(root, "repos")?
  var repo_tags: Map[Str, List[Str]] = {}
  for owner in owners {
    for item in owner.value.require(values.Object)? {
      let name = f"{owner.key}/{item.key}"
      let tags = item.value.require(List[Str])?
      if ! tags.is_empty() and ("IGNORE" in tags or ! (name in archived)) {
        repo_tags = repo_tags.set(name, tags)
      }
    }
  }

  let canonical = {[name.lower()]: name for name in repo_tags.keys()}
  var repositories = {name: name for name in repo_tags.keys()}
  for component in policy.components {
    require_node(repositories, component.repository)
    repositories = repositories.set(node(component), component.repository)
  }

  let index_header = codec.read("json", fp"{index_root}/index.json")?.require(values.Object)?
  fail "cannot read dependency inventory index" unless values.field(index_header, "schema") is 1
  let entries = values.table(index_header, "repositories")?
  let held = set.from([hold.repository for hold in policy.holds if hold.input == null])
  var captures: List[Captured] = []
  var coverage_rows: Map[Str, graph.Coverage] = {}
  for entry in repo_tags {
    let name = entry.key
    let record = values.table(entries, name)?
    let repo_policy = values.table(policy.repositories, name)?
    let state = values.text(record, "state") ?? ""
    let empty_issues: List[values.Object] = []
    var issues = empty_issues
    if name in entries {
      let captured = capture(fp"{index_root}/repos/{name}.json", name, entry.value)?
      captures = [@captures, captured]
      issues = captured.issues
    }

    coverage_rows = coverage_rows.set(name, coverage(name, state, entry.value, held, repo_policy, issues))
  }

  let parent = catalog.parent()
  let tools = codec.read("toml", fp"{parent}/policy/owned-tools.toml")?.require(values.Object)?
  let owned_names = values.field(tools, "owners").require(List[Str])?
  let substitute_file = fp"{parent}/policy/owned-substitutes.toml"
  var substitutes_policy: Map[Str, values.Object] = {}
  if substitute_file.exists() {
    let data = codec.read("toml", substitute_file)?.require(values.Object)?
    substitutes_policy = {entry.key: entry.value.require(values.Object)? for entry in values.table(data, "producers")?}
  }

  let claimed = claims(policy.components)
  let providers: Providers = Providers(
    canonical:,
    owners: set.from([owner.lower() for owner in owned_names]),
    packages: registry_providers(captures)?,
    products: claimed.products,
    images: claimed.images,
    substitutes: substitutes_policy,
  )
  var edges: Map[Str, graph.Edge] = {}
  var unresolved: Set[Str] = set.empty()
  var upstream: List[values.Object] = []
  var substitutes: Map[Str, values.Object] = {}
  var lookup: Map[Str, Str] = {}
  for captured in captures {
    let result = observed(captured, providers, policy, lookup)?
    lookup = result.lookup
    unresolved = set.from([@unresolved.to_list(), @result.warnings])
    upstream = [@upstream, @result.upstream]
    for entry in result.substitutes {
      substitutes = substitutes.set(entry.key, entry.value)
    }

    for edge in result.edges {
      let key = edge_key(edge)
      let combined = if let Ok(previous) = edges.get(key) { merge(previous, edge) } else { edge }
      edges = edges.set(key, combined)
    }
  }

  edges = apply_overrides(policy, repositories, captures, edges)?
  for bootstrap in policy.bootstraps {
    for member in bootstrap.nodes {
      require_node(repositories, member)
    }
  }

  for hold in policy.holds {
    require_node(repositories, hold.repository)
  }

  for rollout in policy.rollouts {
    for member in rollout.order {
      require_node(repositories, member)
    }
  }

  var diagnostics = claimed.diagnostics
  let today = time.format(time.now() * 1000000, "%Y-%m-%d")?
  for index, hold in policy.holds {
    let expires = hold.expires
    if expires != null and expires < today {
      diagnostics = [
        @diagnostics,
        {level: "error", where: f"holds[{index}]", message: f"expired on {expires}; reassess: {hold.reassess}"},
      ]
    }

    let input = hold.input
    if input != null {
      for repo in captures {
        if repo.repo == hold.repository and ! consumes(repo, input) {
          diagnostics += [
            {
              level: "error",
              where: f"holds[{index}].input",
              message: f"stale: {repo.repo} no longer consumes '{input}'",
            },
          ]
        }
      }
    }
  }

  let workspace = values.table(root, "workspace")?
  var checkout_root = e"REPOMOD_ROOT" ?? values.text(workspace, "root") ?? ""
  if checkout_root.starts_with("~/") {
    checkout_root = (e"HOME" ?? "") + checkout_root[1..]
  }

  let personal = values.text(workspace, "personal_owner") ?? ""
  var declared_index = 0
  for edge in declared(policy, repositories)? {
    if edge.kind != "canary" {
      let consumer_repo = repositories.get(edge.consumer)?
      let source = edge.path
      let where = f"edges[{declared_index}]"
      let contains = policy.edges[declared_index].contains
      let commit = values.text(values.table(entries, consumer_repo)?, "commit")
      var content = null
      if commit != null and checkout_root.starts_with("/") {
        content = committed_text(checkout_root, personal, consumer_repo, commit, source)?
      }

      if content == null {
        diagnostics = [
          @diagnostics,
          {
            level: "warning",
            where,
            message: f"unverified: cannot read {source} from {consumer_repo}'s inventoried commit",
          },
        ]
      } else if ! (contains in content) {
        diagnostics = [
          @diagnostics,
          {level: "error", where, message: f"stale: {consumer_repo}:{source} no longer contains '{contains}'"},
        ]
        declared_index = declared_index + 1
        continue
      }

      if ! [item for item in edges if item.value.provider == edge.provider and item.value.consumer == edge.consumer and item.value.kind == edge.kind and item.value.status == "observed"].is_empty() {
        diagnostics = [
          @diagnostics,
          {
            level: "warning",
            where,
            message: "redundant: the inventory already observes this relationship; remove the declaration",
          },
        ]
      }

      declared_index = declared_index + 1
    }

    edges = edges.set(edge_key(edge), edge)
  }

  let captured_by_repo = {item.repo: item for item in captures}
  let producers = values.table(tools, "producers")?
  for entry in policy.repositories {
    let repo = entry.key
    let tracking = values.table(entry.value.require()?, "tracking")?
    let upstream_repo = values.text(tracking, "upstream")
    let owned_upstream = values.text(values.table(producers, repo)?, "upstream")
    if upstream_repo != null and owned_upstream != null and upstream_repo.lower() != owned_upstream.lower() {
      diagnostics = [
        @diagnostics,
        {
          level: "error",
          where: f"repos.{repo}.tracking.upstream",
          message: f"{upstream_repo} contradicts fleet/policy/owned-tools.toml upstream {owned_upstream}",
        },
      ]
    }

    let lock = values.text(tracking, "lock")
    continue when lock == null
    if let Ok(captured) = captured_by_repo.get(repo) {
      guard lock in captured.blobs else {
        diagnostics = [
          @diagnostics,
          {
            level: "error",
            where: f"repos.{repo}.tracking.lock",
            message: f"{lock} is not a dependency input of {repo}",
          },
        ]
        continue
      }
    }

    let input_name = values.text(tracking, "input")
    let commit = values.text(values.table(entries, repo)?, "commit")
    continue when input_name == null or commit == null
    var contents = null
    if checkout_root.starts_with("/") {
      contents = committed_text(checkout_root, personal, repo, commit, lock)?
    }

    let where = f"repos.{repo}.tracking.input"
    if contents == null {
      diagnostics = [@diagnostics, {level: "warning", where, message: f"unverified: cannot read {lock} from {repo}"}]
    } else {
      var lock_inputs: List[values.Object] = []
      if let Ok(document) = codec.decode("json", contents) {
        if let Ok(lock_data) = document.require(values.Object) {
          if let Ok(rows) = values.rows(lock_data, "inputs") {
            lock_inputs = rows
          }
        }
      }

      if ! (input_name in [values.text(row, "name") ?? "" for row in lock_inputs]) {
        diagnostics = [@diagnostics, {level: "error", where, message: f"{lock} has no input named '{input_name}'"}]
      }
    }
  }

  let names = [
    "owned-tools.toml",
    "tools-lock.toml",
    "buildlib.toml",
    "owned-tools-image.toml",
    "owned-substitutes.toml",
  ]
  let inventory_hashes = {entry.key: values.field(entry.value.require()?, "inputs_fingerprint") for entry in entries}
  let fingerprints: Map[Str, Str] = {
    inventory: values.fingerprint(inventory_hashes)?,
    policy: policy_fingerprint([manifest_file, catalog, @[fp"{parent}/policy/{file}" for file in names]])?,
  }
  Ok({
    repositories,
    boundary: set.from([entry.key for entry in repo_tags if "IGNORE" in entry.value]),
    edges: [entry.value for entry in edges],
    coverage: coverage_rows,
    unresolved: unresolved.to_list(),
    fingerprints,
    diagnostics,
    upstream: sorted_upstream(upstream),
    substitutions: [entry.value for entry in substitutes],
  })
}

pure sorted_upstream(items: List[values.Object]) -> List[values.Object] {
  items |> sort-by(upstream_key) |> collect()
}
