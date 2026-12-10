##! Decode and validate the fleet upgrade manifest.

use values

## A component within a repository.
export type Component = {repository: Str, name: Str, paths: List[Str], products: List[Str], images: List[Str]}

## A deliberately staged cycle.
export type Bootstrap = {name: Str, nodes: List[Str], seed: Str}

## An input or repository excluded by an explicit decision.
export type Hold = {repository: Str, input: Str?, reason: Str, reassess: Str, expires: Str?}

## A declared rollout ordering.
export type Rollout = {order: List[Str]}

## A declared relationship with its provenance check.
export type Edge = {provider: Str, consumer: Str, kind: Str, reason: Str, product: Str?, path: Str, contains: Str}

## An observed relationship excluded for a specific input blob.
export type Override = {consumer: Str, provider: Str, path: Str, input_blob: Str}

## Manifest fields consumed by graph assembly and planning.
export type Manifest = {
  name: Str,
  concurrency: Int,
  foundational_consumers: Int,
  components: List[Component],
  repositories: values.Object,
  edges: List[Edge],
  bootstraps: List[Bootstrap],
  holds: List[Hold],
  overrides: List[Override],
  rollouts: List[Rollout],
}

pure shape(row: values.Object, where: Str, allowed: List[Str], required: List[Str]) -> Result[Unit] {
  for key in row.keys() {
    fail f"{where}.{key}: unknown field" unless key in allowed
  }

  for key in required {
    fail f"{where}.{key}: is required" unless key in row
  }

  Ok()
}

pure required_text(row: values.Object, key: Str, where: Str) -> Result[Str] {
  let value = values.text(row, key) ?? ""
  fail f"{where}.{key}: must be a non-empty string" when value.trim() == ""
  Ok(value.trim())
}

pure optional_text(row: values.Object, key: Str, where: Str) -> Result[Unit] {
  if key in row {
    let _ = required_text(row, key, where)?
  }

  Ok()
}

pure texts(row: values.Object, key: Str, where: Str) -> Result[List[Str]] {
  let empty: List[Str] = []
  guard let entries = (row.get(key) ?? empty).require(List[Str]) else {
    fail f"{where}.{key}: must be an array of non-empty strings"
  }
  fail f"{where}.{key}: must be an array of non-empty strings" unless [value for value in entries if value.trim() == ""].is_empty()
  Ok([value.trim() for value in entries])
}

pure positive(row: values.Object, key: Str, default_value: Int) -> Result[Int] {
  guard let number = (row.get(key) ?? default_value).require(Int) else {
    fail f"defaults.{key}: must be a positive integer"
  }
  fail f"defaults.{key}: must be a positive integer" when number < 1
  Ok(number)
}

pure read_components(repositories: values.Object) -> Result[List[Component]] {
  var components: List[Component] = []
  for repository in repositories {
    let items = repository.value.require(values.Object)?
    for item in items {
      let where = f"components.{repository.key}.{item.key}"
      let row = item.value.require(values.Object)?
      shape(row, where, ["summary", "paths", "products", "images"], ["summary", "paths"])
      let _ = required_text(row, "summary", where)?
      let paths = texts(row, "paths", where)?
      fail f"{where}.paths: must name at least one path prefix" when paths.is_empty()
      components = [
        @components,
        {
          repository: repository.key,
          name: item.key,
          paths,
          products: texts(row, "products", where)?,
          images: texts(row, "images", where)?,
        },
      ]
    }
  }

  Ok(components)
}

pure validate_policies(repositories: values.Object) -> Result[Unit] {
  for entry in repositories {
    let where = f"repos.{entry.key}"
    let row = entry.value.require(values.Object)?
    shape(row, where, ["critical", "promotion", "tracking", "canaries", "alternative_validation"], [])
    fail f"{where}.critical: must be a boolean" when "critical" in row and ! (values.field(row, "critical") is Bool)
    optional_text(row, "alternative_validation", where)
    if "promotion" in row {
      let promotion = required_text(row, "promotion", where)?
      fail f"{where}.promotion: unknown promotion {promotion}" unless promotion in [
        "tools-lock",
        "buildlib",
        "owned-tools-image",
        "registry",
        "git-pin",
        "installer",
        "none",
      ]
    }

    if "tracking" in row {
      let field_name = f"{where}.tracking"
      let tracking = values.table(row, "tracking")?
      let required = ["strategy", "upstream", "reason"]
      shape(tracking, field_name, [@required, "lock", "input", "history", "recovery_ref"], required)
      for key in required {
        let _ = required_text(tracking, key, field_name)?
      }

      let strategy = required_text(tracking, "strategy", field_name)?
      fail f"{field_name}.strategy: unknown strategy {strategy}" unless strategy in [
        "fast-forward",
        "merge",
        "rebase",
        "release-source",
        "vendored",
        "hold",
      ]
      for key in ["lock", "input", "recovery_ref"] {
        optional_text(tracking, key, field_name)
      }

      let history = values.text(tracking, "history") ?? "preserve"
      fail f"{field_name}.history: must be preserve or rewrite" unless history in ["preserve", "rewrite"]
      fail f"{field_name}.lock: is required for strategy {strategy}" when strategy in ["release-source", "vendored"] and ! ("lock" in tracking)
      if history == "rewrite" {
        fail f"{field_name}.recovery_ref: is required when history = rewrite" unless "recovery_ref" in tracking
        fail f"{field_name}.history: rewrite is only meaningful for strategy rebase" unless strategy == "rebase"
      }
    }

    for index, canary in values.rows(row, "canaries")? {
      let field_name = f"{where}.canaries[{index}]"
      shape(canary, field_name, ["consumer", "reason", "platforms"], ["consumer", "reason"])
      let _ = required_text(canary, "consumer", field_name)?
      let _ = required_text(canary, "reason", field_name)?
      let _ = texts(canary, "platforms", field_name)?
    }
  }

  Ok()
}

pure read_edges(edges: List[values.Object]) -> Result[List[Edge]] {
  var result: List[Edge] = []
  for index, row in edges {
    let where = f"edges[{index}]"
    let required = ["provider", "consumer", "kind", "reason"]
    shape(row, where, [@required, "product", "evidence"], [@required, "evidence"])
    let provider = required_text(row, "provider", where)?
    let consumer = required_text(row, "consumer", where)?
    let reason = required_text(row, "reason", where)?
    optional_text(row, "product", where)
    let kind = required_text(row, "kind", where)?
    fail f"{where}.kind: must be an ordering relationship" unless kind in [
      "build",
      "runtime",
      "test",
      "distribution",
      "bootstrap",
    ]
    let evidence = values.table(row, "evidence")?
    shape(evidence, f"{where}.evidence", ["path", "contains"], ["path", "contains"])
    let source = required_text(evidence, "path", f"{where}.evidence")?
    let contains = required_text(evidence, "contains", f"{where}.evidence")?
    result = [@result, {provider, consumer, kind, reason, product: values.text(row, "product"), path: source, contains}]
  }

  Ok(result)
}

pure read_overrides(rows: List[values.Object]) -> Result[List[Override]] {
  var result: List[Override] = []
  for index, row in rows {
    let where = f"overrides[{index}]"
    let fields = ["consumer", "path", "provider", "input_blob", "reason"]
    shape(row, where, fields, fields)
    let consumer = required_text(row, "consumer", where)?
    let source = required_text(row, "path", where)?
    let provider = required_text(row, "provider", where)?
    let input_blob = required_text(row, "input_blob", where)?
    let _ = required_text(row, "reason", where)?
    result = [@result, {consumer, path: source, provider, input_blob}]
  }

  Ok(result)
}

pure read_bootstraps(rows: List[values.Object]) -> Result[List[Bootstrap]] {
  var groups: List[Bootstrap] = []
  for index, row in rows {
    let where = f"bootstrap[{index}]"
    let required = ["name", "nodes", "seed", "qualification"]
    shape(row, where, required, required)
    let nodes = texts(row, "nodes", where)? |> sort |> collect()
    fail f"{where}.nodes: must name the nodes of the cycle it explains" when nodes.is_empty()
    let _ = required_text(row, "qualification", where)?
    groups = [@groups, {name: required_text(row, "name", where)?, nodes, seed: required_text(row, "seed", where)?}]
  }

  Ok(groups)
}

pure read_holds(rows: List[values.Object]) -> Result[List[Hold]] {
  var holds: List[Hold] = []
  for index, row in rows {
    let where = f"holds[{index}]"
    let required = ["repository", "reason", "reassess"]
    shape(row, where, [@required, "input", "expires"], required)
    let expires = values.text(row, "expires")
    if "expires" in row {
      fail f"{where}.expires: must be a TOML date such as 2027-01-31" unless expires != null
        and rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}$".matches(expires)
    }

    optional_text(row, "input", where)
    holds = [
      @holds,
      {
        repository: required_text(row, "repository", where)?,
        input: values.text(row, "input"),
        reason: required_text(row, "reason", where)?,
        reassess: required_text(row, "reassess", where)?,
        expires,
      },
    ]
  }

  Ok(holds)
}

pure read_rollouts(rows: List[values.Object]) -> Result[List[Rollout]] {
  var rollouts: List[Rollout] = []
  for index, row in rows {
    let where = f"rollouts[{index}]"
    let required = ["name", "order", "reason"]
    shape(row, where, required, required)
    let _ = required_text(row, "name", where)?
    let _ = required_text(row, "reason", where)?
    let order = texts(row, "order", where)?
    fail f"{where}.order: must name at least two nodes" when order.len() < 2
    rollouts = [@rollouts, {order}]
  }

  Ok(rollouts)
}

## Validate the manifest's version, declarations, and policy field shapes.
export pure decode(name: Str, source: Str) -> Result[Manifest, Error] {
  let row = codec.decode("toml", source)?.require(values.Object)?
  shape(
    row,
    "<root>",
    ["version", "defaults", "components", "repos", "edges", "bootstrap", "holds", "overrides", "rollouts"],
    ["version"],
  )
  let version = values.field(row, "version")
  if ! (version is 1) {
    let received = codec.encode("json", version)?
    fail f"version: unsupported schema version {received}; expected 1"
  }

  let defaults = values.table(row, "defaults")?
  shape(defaults, "defaults", ["concurrency", "foundational_consumers"], [])
  let repositories = values.table(row, "repos")?
  validate_policies(repositories)
  let edges = read_edges(values.rows(row, "edges")?)?
  let overrides = read_overrides(values.rows(row, "overrides")?)?

  Ok({
    name,
    concurrency: positive(defaults, "concurrency", 1)?,
    foundational_consumers: positive(defaults, "foundational_consumers", 5)?,
    components: read_components(values.table(row, "components")?)?,
    repositories,
    edges,
    overrides,
    bootstraps: read_bootstraps(values.rows(row, "bootstrap")?)?,
    holds: read_holds(values.rows(row, "holds")?)?,
    rollouts: read_rollouts(values.rows(row, "rollouts")?)?,
  })
}

## Read the requested TOML file without modifying it.
export proc load(file: Path) [fs, error] -> Result[Manifest, Error] {
  decode(file.name(), file.read_text()?)
}
