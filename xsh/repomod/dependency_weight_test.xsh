##! Dependency weight accounting, platform selection and removal impact.
use audit_catalog as audit
use dependency_graph as graph
use dependency_load as load
use dependency_model as model
use dependency_weight as weight
use dependency_world as world
use fleet.intent

pure instance(name: Str, ecosystem = "cargo", context = "") -> model.Instance {
  let component = f"pkg:{ecosystem}/{name}"
  let purl = component + "@1"
  model.instance(purl + "#" + context, purl, component, "1", "registry", context:)
}

pure edge(source: Str, target: Str, scope = "runtime", optional = false, direct = false) -> model.Edge {
  model.Edge(
    from_id: source,
    to_id: target,
    relation: if direct {
      "direct"
    } else {
      "transitive"
    },
    scope:,
    optional:,
    constraint: null,
    resolved_version: null,
    condition: null,
    source_kind: "registry",
    resolution: "resolved",
    evidence: [],
  )
}

pure repository(
  name: Str,
  instances: List[model.Instance],
  edges: List[model.Edge],
  ecosystem = "cargo",
) -> model.RepositoryData {
  let components = [
    model.Component(
      purl: item.component,
      ecosystem:,
      name: item.component.split("/")[-1],
      display_name: item.component.split("/")[-1],
    )
    for item in instances
  ]
  model.RepositoryData(
    repository: name,
    tags: [],
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [model.Project(id: ".:root", ecosystem:, directory: ".")],
    components:,
    instances:,
    edges:,
    issues: [],
    schema: 1,
  )
}

pure build(
  data: model.RepositoryData,
  results: Map[Str, intent.Object],
  yours: List[model.Component] = [],
) -> Result[weight.Repository, Error] {
  let inventory = load.Inventory(path: p".", repositories: {[data.repository]: data}, entries: {})
  let source = graph.build_graph(inventory, {}, set.empty())?
  let owned = [
    world.Package(
      component: item,
      owner: null,
      origin: .Yours,
      in_repo: false,
      direct: false,
      repositories: [],
      mirror: .Unchecked,
      unmirrored_versions: [],
    )
    for item in yours
  ]
  let context = world.World(packages: owned, repositories: [data.repository], owners: set.empty(), mirrors: {})
  Ok(weight.build(source, [data.repository], results, context)?[0])
}

pure size(value: Int?) -> intent.Object { {size: {bytes: value, kind: "crate"}} }

pure variant(platform: Str, dev = false) -> weight.Variant { weight.Variant(platform:, dev:) }

test formats_decimal_bytes {
  let values = [0, 999, 1000, 1234, 9949, 9950, 123456, 999499, 999500, 31200000, 2500000000]
  let expected = [
    "0 B",
    "999 B",
    "1.0 kB",
    "1.2 kB",
    "9.9 kB",
    "10 kB",
    "123 kB",
    "999 kB",
    "1.0 MB",
    "31 MB",
    "2.5 GB",
  ]
  assert [weight.format_bytes(value) for value in values] == expected
}

test npm_platform_allow_and_deny {
  let mac = weight.PLATFORMS[0]
  let linux = weight.PLATFORMS[1]
  let linux_only = audit.PackageSize(
    bytes: 1,
    kind: "unpacked",
    files: null,
    platform: null,
    os: ["linux", "!win32"],
    cpu: ["x64"],
    libc: ["musl"],
  )
  assert ! weight.npm_allows(mac, linux_only) and weight.npm_allows(linux, linux_only)
  let denies = audit.PackageSize(
    bytes: 1,
    kind: "unpacked",
    files: null,
    platform: null,
    os: ["!win32"],
    cpu: [],
    libc: ["glibc"],
  )
  assert weight.npm_allows(mac, denies) and ! weight.npm_allows(linux, denies)
  assert weight.npm_allows(linux, null)
  assert weight.kind_label(linux_only.kind) == "unpacked"
  assert weight.kind_label("crate") == "crate archive"
  assert weight.kind_label(null) == ""
}

test removal_impact_and_dev_reach [error] {
  let heavy = instance("heavy")
  let light = instance("light")
  let shared = instance("shared")
  let a = instance("deep-a")
  let b = instance("deep-b")
  let c = instance("deep-c")
  let inner = instance("inner")
  let tool = instance("tool")
  let items = [heavy, light, shared, a, b, c, inner, tool]
  let edges = [
    edge(".:root", heavy.id, direct: true),
    edge(".:root", light.id, direct: true),
    edge(".:root", inner.id, direct: true),
    edge(".:root", tool.id, scope: "dev", direct: true),
    edge(heavy.id, shared.id),
    edge(heavy.id, a.id),
    edge(a.id, b.id),
    edge(b.id, c.id),
    edge(heavy.id, inner.id),
    edge(light.id, shared.id),
    edge(tool.id, c.id),
  ]
  let results: Map[Str, intent.Object] = {
    [heavy.purl]: size(1000),
    [light.purl]: size(10),
    [shared.purl]: size(200),
    [a.purl]: size(300),
    [b.purl]: size(400),
    [c.purl]: size(50),
    [inner.purl]: size(5),
    [tool.purl]: size(7),
  }
  let row = build(repository("owner/app", items, edges), results)?
  let dependencies = {item.package.name: item for item in row.dependencies}
  let root = weight.variant_key(variant("darwin-arm64"))
  let dev = weight.variant_key(variant("darwin-arm64", true))
  assert dependencies.get("heavy")?.frees.get(root)?.bytes == 1750
  assert dependencies.get("heavy")?.shared.get(root)?.bytes == 200
  assert dependencies.get("light")?.frees.get(root)?.bytes == 10
  assert dependencies.get("inner")?.frees.get(root)?.bytes == 5
  assert ! weight.dependency_counts(dependencies.get("tool")?, weight.DEFAULT_VARIANT)
  assert weight.dependency_counts(dependencies.get("tool")?, variant(weight.DEFAULT_PLATFORM, true))
  assert dependencies.get("tool")?.frees.get(root)?.packages == 0
  assert dependencies.get("tool")?.frees.get(dev)?.bytes == 7
  assert dependencies.get("tool")?.shared.get(dev)?.bytes == 50
  assert dependencies.get("heavy")?.frees.get(dev)?.bytes == 1700
  assert dependencies.get("heavy")?.shared.get(dev)?.bytes == 250
}

test groups_versions_and_omits_owned [error] {
  let first = instance("alpha", ecosystem: "npm", context: "a")
  let again = instance("alpha", ecosystem: "npm", context: "b")
  let owned = instance("mine", ecosystem: "npm")
  let unknown = instance("unknown", ecosystem: "npm")
  let data = repository(
    "owner/app",
    [first, again, owned, unknown],
    [edge(".:root", again.id, direct: true)],
    ecosystem: "npm",
  )
  let yours = [model.Component(purl: owned.component, ecosystem: "npm", name: "mine", display_name: "mine")]
  let row = build(data, {[first.purl]: size(123)}, yours)?
  let total = weight.total(row, ["npm"])?
  assert total == weight.Total(bytes: 123, packages: 2, unknown: 1)
  assert row.heaviest.len() == 1 and row.heaviest[0].name == "alpha" and row.heaviest[0].direct
}

test optional_platform_and_shared_scope [error] {
  let app = instance("app", ecosystem: "npm")
  let tool = instance("tool", ecosystem: "npm")
  let darwin = instance("darwin", ecosystem: "npm")
  let linux = instance("linux", ecosystem: "npm")
  let shared = instance("shared", ecosystem: "npm")
  let native = instance("native", ecosystem: "npm")
  let devonly = instance("devonly", ecosystem: "npm")
  let data = repository(
    "owner/app",
    [app, tool, darwin, linux, shared, native, devonly],
    [
      edge(".:root", app.id, direct: true),
      edge(".:root", tool.id, scope: "dev", direct: true),
      edge(app.id, darwin.id, optional: true),
      edge(app.id, linux.id, optional: true),
      edge(app.id, shared.id, optional: true),
      edge(tool.id, shared.id),
      edge(app.id, native.id),
      edge(tool.id, devonly.id),
    ],
    ecosystem: "npm",
  )
  let results: Map[Str, intent.Object] = {
    [app.purl]: {size: {bytes: 10, kind: "unpacked"}},
    [tool.purl]: {size: {bytes: 20, kind: "unpacked"}},
    [darwin.purl]: {size: {bytes: 30, kind: "unpacked", os: ["darwin"]}},
    [linux.purl]: {size: {bytes: 40, kind: "unpacked", os: ["linux"], cpu: ["x64"], libc: ["musl"]}},
    [shared.purl]: {size: {bytes: 50, kind: "unpacked", os: ["win32"]}},
    [native.purl]: {size: {bytes: 60, kind: "unpacked", os: ["win32"]}},
    [devonly.purl]: {size: {bytes: 70, kind: "unpacked"}},
  }
  let row = build(data, results)?
  let mac = weight.total(row, ["npm"], variant("darwin-arm64"))?
  let x64 = weight.total(row, ["npm"], variant("linux-x64-musl"))?
  let arm = weight.total(row, ["npm"], variant("linux-arm64-musl"))?
  assert mac == weight.Total(bytes: 150, packages: 4, unknown: 0)
  assert x64 == weight.Total(bytes: 160, packages: 4, unknown: 0)
  assert arm == weight.Total(bytes: 120, packages: 3, unknown: 0)
  assert weight.total(row, ["npm"], variant("all", true))?.packages == 7
  let by_name = {item.name: item for item in row.heaviest}
  assert by_name.get("tool")?.dev_only and by_name.get("devonly")?.dev_only
  assert ! by_name.get("shared")?.dev_only and ! by_name.get("native")?.dev_only
  let dependencies = {item.package.name: item for item in row.dependencies}
  let runtime_key = weight.variant_key(variant("darwin-arm64"))
  let dev = weight.variant_key(variant("darwin-arm64", true))
  assert dependencies.get("app")?.shared.get(runtime_key)?.packages == 0
  assert dependencies.get("app")?.shared.get(dev)?.bytes == 50
}

test unsized_direct_packages_still_have_removal_impacts [error] {
  let root = instance("root")
  let leaf = instance("leaf")
  let data = repository("owner/app", [root, leaf], [edge(".:root", root.id, direct: true), edge(root.id, leaf.id)])
  let row = build(data, {})?
  assert row.heaviest.is_empty()
  assert weight.total(row, ["cargo"])?.unknown == 2
  assert row.dependencies.len() == 1
  let impact = row.dependencies[0].frees.get(weight.variant_key(weight.DEFAULT_VARIANT))?
  assert impact == weight.Total(bytes: 0, packages: 2, unknown: 2)
}

test owned_roots_hold_shared_packages_without_being_listed [error] {
  let mine = instance("mine")
  let other = instance("other")
  let shared = instance("shared")
  let data = repository(
    "owner/app",
    [mine, other, shared],
    [
      edge(".:root", mine.id, direct: true),
      edge(".:root", other.id, direct: true),
      edge(mine.id, shared.id),
      edge(other.id, shared.id),
    ],
  )
  let owned = [model.Component(purl: mine.component, ecosystem: "cargo", name: "mine", display_name: "mine")]
  let row = build(data, {[mine.purl]: size(100), [other.purl]: size(10), [shared.purl]: size(50)}, owned)?
  assert row.dependencies.len() == 1 and row.dependencies[0].package.name == "other"
  let key = weight.variant_key(weight.DEFAULT_VARIANT)
  assert row.dependencies[0].frees.get(key)?.bytes == 10
  assert row.dependencies[0].shared.get(key)?.bytes == 50
  assert weight.total(row, ["cargo"])?.bytes == 60
}

test cycles_do_not_double_count [error] {
  let a = instance("a")
  let b = instance("b")
  let data = repository("owner/app", [a, b], [edge(".:root", a.id, direct: true), edge(a.id, b.id), edge(b.id, a.id)])
  let row = build(data, {[a.purl]: size(10), [b.purl]: size(20)})?
  let impact = row.dependencies[0].frees.get(weight.variant_key(weight.DEFAULT_VARIANT))?
  assert impact == weight.Total(bytes: 30, packages: 2, unknown: 0)
}

test top_twelve_retains_heaviest_without_losing_totals [error] {
  let instances = [instance(f"pkg{index}") for index in range(15)]
  let data = repository("owner/app", instances, [edge(".:root", item.id, direct: true) for item in instances])
  let results: Map[Str, intent.Object] = {[instances[index].purl]: size(index + 1) for index in range(instances.len())}
  let row = build(data, results)?
  assert row.heaviest.len() == 12 and row.dependencies.len() == 12
  assert row.heaviest[0].bytes == 15 and row.heaviest[-1].bytes == 4
  assert row.dependencies[0].package.bytes == 15
  assert weight.total(row, ["cargo"])?.packages == 15 and weight.total(row, ["cargo"])?.bytes == 120
}

test top_selection_unions_variants [error] {
  let mac = [instance(f"mac{index}", ecosystem: "npm") for index in range(12)]
  let linux = instance("linux-only", ecosystem: "npm")
  let instances = [@mac, linux]
  let data = repository(
    "owner/app",
    instances,
    [
      edge(".:root", item.id, optional: true, direct: true)
      for item in instances
    ],
    ecosystem: "npm",
  )
  var results: Map[Str, intent.Object] = {}
  for index in range(mac.len()) {
    let entry: intent.Object = {size: {bytes: 100 + index, kind: "unpacked", os: ["darwin"]}}
    results = results.set(mac[index].purl, entry)
  }

  let linux_entry: intent.Object = {size: {bytes: 1, kind: "unpacked", os: ["linux"]}}
  results = results.set(linux.purl, linux_entry)
  let row = build(data, results)?
  assert row.heaviest.len() == 13 and row.dependencies.len() == 13
  assert weight.total(row, ["npm"], variant("darwin-arm64"))?.packages == 12
  assert weight.total(row, ["npm"], variant("linux-x64-musl"))?.packages == 1
  assert weight.total(row, ["npm"], variant("all"))?.packages == 13
}

test zero_size_is_known_and_sorted [error] {
  let zero_item = instance("zero")
  let negative = instance("negative")
  let missing = instance("missing")
  let data = repository("owner/app", [zero_item, negative, missing], [])
  let row = build(data, {[zero_item.purl]: size(0), [negative.purl]: size(-1)})?
  assert weight.total(row, ["cargo"])? == weight.Total(bytes: -1, packages: 3, unknown: 1)
  assert [item.name for item in row.heaviest] == ["zero", "negative"]
}

test ranking_keeps_name_and_version_as_separate_fields [error] {
  let a = instance("a")
  let b = instance("b")
  var data = repository("owner/app", [a, b], [edge(".:root", a.id, direct: true), edge(".:root", b.id, direct: true)])
  data.components[0].display_name = "name"
  data.components[1].display_name = "name\0suffix"
  let row = build(data, {[a.purl]: size(10), [b.purl]: size(10)})?
  assert [item.name for item in row.heaviest] == ["name", "name\0suffix"]
  assert [item.package.name for item in row.dependencies] == ["name", "name\0suffix"]
}
