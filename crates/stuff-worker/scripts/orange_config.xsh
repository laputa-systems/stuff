##! Orange configuration validation and deterministic JSON rendering.

use ordered_json

const config_fields = [
  "name",
  "main",
  "no_bundle",
  "compatibility_date",
  "compatibility_flags",
  "vars",
  "r2_buckets",
  "durable_objects",
  "migrations",
]
const variable_name = rx"^[A-Z_][A-Z0-9_]*$"

## One ordered text variable binding.
export type Var = {name: Str, value: Str}

## One R2 bucket binding.
export type Bucket = {order: List[Str], binding: Str, bucket_name: Str}

## One Durable Object binding.
export type Binding = {order: List[Str], name: Str, class_name: Str}

## One Durable Object migration.
export type Migration = {order: List[Str], tag: Str, new_sqlite_classes: List[Str]}

## Validated Orange configuration with its source key order.
export type Config = {
  order: List[Str],
  name: Str,
  main: Str,
  no_bundle: Bool,
  compatibility_date: Str,
  compatibility_flags: List[Str],
  vars: List[Var],
  r2_buckets: List[Bucket],
  durable_objects: List[Binding],
  migrations: List[Migration],
}

pure string_field(object: Map[Any], key: Str, message: Str) -> Result[Str, Error] {
  guard let value = object.get(key) else { fail message }
  guard let text = value.require(Str) else { fail message }
  Ok(text)
}

pure bool_field(object: Map[Any], key: Str, message: Str) -> Result[Bool, Error] {
  guard let value = object.get(key) else { fail message }
  guard let flag = value.require(Bool) else { fail message }
  Ok(flag)
}

pure strings_field(object: Map[Any], key: Str, message: Str) -> Result[List[Str], Error] {
  guard let value = object.get(key) else { fail message }
  guard let items = value.require(List[Str]) else { fail message }
  Ok(items)
}

## Default Worker output directory for a checkout root.
export pure default_worker_directory(root: Path) -> Path {
  fp"{root}/build/orange/workers/default"
}

## Set or append one variable, keeping an existing binding in place.
export pure set_var(vars: List[Var], name: Str, value: Str) -> List[Var] {
  var found = false
  let result: List[Var] = collect {
    for item in vars {
      if item.name == name {
        yield Var(name:, value:)
        found = true
      } else {
        yield item
      }
    }

    yield Var(name:, value:) unless found
  }

  result
}

## Replace the Worker entry point while keeping every other field.
export pure with_main(config: Config, main: Str) -> Config {
  Config(
    order: config.order,
    name: config.name,
    main:,
    no_bundle: config.no_bundle,
    compatibility_date: config.compatibility_date,
    compatibility_flags: config.compatibility_flags,
    vars: config.vars,
    r2_buckets: config.r2_buckets,
    durable_objects: config.durable_objects,
    migrations: config.migrations,
  )
}

## Set or append one text variable on a configuration.
export pure with_var(config: Config, name: Str, value: Str) -> Config {
  Config(
    order: config.order,
    name: config.name,
    main: config.main,
    no_bundle: config.no_bundle,
    compatibility_date: config.compatibility_date,
    compatibility_flags: config.compatibility_flags,
    vars: set_var(config.vars, name, value),
    r2_buckets: config.r2_buckets,
    durable_objects: config.durable_objects,
    migrations: config.migrations,
  )
}

## The crates/stuff-worker checkout containing the running script.
export proc worker_root() -> Result[Path, Error] {
  let script = path.absolute(process.script_path()?)?
  Ok(script.parent().parent())
}

## Validate Orange configuration text.
export proc decode_config(text: Str, strict = true) -> Result[Config, Error] {
  let decoded = json.decode(text)?
  guard let object = decoded.require(Map[Any]) else { fail "invalid Orange configuration" }
  let order = ordered_json.ordered_keys(json.declared_keys(text)?)
  if strict {
    for key in order {
      fail f"unmapped Orange configuration field: {key}" unless key in config_fields
    }
  }

  let name = string_field(object, "name", "unsupported registry entry point")?
  let main = string_field(object, "main", "unsupported registry entry point")?
  let no_bundle = bool_field(object, "no_bundle", "unsupported registry entry point")?
  if strict {
    fail "unsupported registry entry point" unless name == "stuff" and main == "entry.ts" and no_bundle
  }

  let compatibility_date = string_field(object, "compatibility_date", "invalid compatibility configuration")?
  let compatibility_flags = strings_field(object, "compatibility_flags", "invalid compatibility configuration")?

  var vars: List[Var] = []
  guard let vars_value = object.get("vars") else { fail "invalid text bindings" }
  guard let vars_object = vars_value.require(Map[Any]) else {
    fail "text bindings must be an object"
  }
  let var_keys = ordered_json.ordered_keys(json.declared_keys(text, path: ["vars"])?)
  for key in var_keys {
    guard let raw = vars_object.get(key) else { fail "invalid text bindings" }
    guard let value = raw.require(Str) else { fail "invalid text bindings" }
    fail "invalid text bindings" unless variable_name.matches(key)
    vars += [Var(name: key, value:)]
  }

  guard let buckets_any = object.get("r2_buckets") else { fail "invalid storage bindings" }
  guard let buckets_list = buckets_any.require(List[Any]) else { fail "invalid storage bindings" }
  guard let durable_any = object.get("durable_objects") else { fail "invalid storage bindings" }
  guard let durable_object = durable_any.require(Map[Any]) else { fail "invalid storage bindings" }
  guard let bindings_any = durable_object.get("bindings") else { fail "invalid storage bindings" }
  guard let bindings_list = bindings_any.require(List[Any]) else { fail "invalid storage bindings" }
  guard let migrations_any = object.get("migrations") else { fail "invalid storage bindings" }
  guard let migrations_list = migrations_any.require(List[Any]) else { fail "invalid storage bindings" }
  for key in json.declared_keys(text, path: ["durable_objects"])? {
    fail f"unmapped Durable Objects field: {key}" unless key == "bindings"
  }

  var r2_buckets: List[Bucket] = []
  for index, item in buckets_list {
    guard let bucket = item.require(Map[Any]) else { fail "invalid bucket" }
    let bucket_order = ordered_json.ordered_keys(json.declared_keys(text, path: ["r2_buckets", index])?)
    for key in bucket_order {
      fail f"unmapped bucket field: {key}" unless key in ["binding", "bucket_name"]
    }

    let binding = string_field(bucket, "binding", "invalid bucket binding")?
    let bucket_name = string_field(bucket, "bucket_name", "invalid bucket binding")?
    r2_buckets += [Bucket(order: bucket_order, binding:, bucket_name:)]
  }

  var migrations: List[Migration] = []
  var classes = []
  for index, item in migrations_list {
    guard let migration = item.require(Map[Any]) else { fail "invalid migration" }
    let migration_order = ordered_json.ordered_keys(json.declared_keys(text, path: ["migrations", index])?)
    for key in migration_order {
      fail f"unmapped migration field: {key}" unless key in ["tag", "new_sqlite_classes"]
    }

    let tag = string_field(migration, "tag", "invalid migration")?
    let names = strings_field(migration, "new_sqlite_classes", "invalid migration")?
    classes += names
    migrations += [Migration(order: migration_order, tag:, new_sqlite_classes: names)]
  }

  var durable_objects: List[Binding] = []
  for index, item in bindings_list {
    guard let binding = item.require(Map[Any]) else { fail "invalid Durable Object binding" }
    let binding_order = ordered_json.ordered_keys(
      json.declared_keys(text, path: ["durable_objects", "bindings", index])?,
    )
    for key in binding_order {
      fail f"unmapped Durable Object binding field: {key}" unless key in ["name", "class_name"]
    }

    let binding_name = string_field(binding, "name", "unmapped Durable Object class")?
    guard let class_raw = binding.get("class_name") else { fail "unmapped Durable Object class" }
    guard let class_name = class_raw.require(Str) else { fail "unmapped Durable Object class" }
    fail "unmapped Durable Object class" unless class_name in classes
    durable_objects += [Binding(order: binding_order, name: binding_name, class_name:)]
  }

  for class_name in classes {
    var matched = false
    for binding in durable_objects {
      if binding.class_name == class_name {
        matched = true
      }
    }

    fail "unbound Durable Object class" unless matched
  }

  Ok(
    Config(
      order:,
      name:,
      main:,
      no_bundle:,
      compatibility_date:,
      compatibility_flags:,
      vars:,
      r2_buckets:,
      durable_objects:,
      migrations:,
    ),
  )
}

## Read and validate `<root>/orange.jsonc`.
export proc configuration(root: Path) -> Result[Config, Error] {
  decode_config(fp"{root}/orange.jsonc".read_text()?)
}

pure bucket_members(bucket: Bucket) -> List[ordered_json.Member] {
  let members: List[ordered_json.Member] = collect {
    for key in bucket.order {
      let value = if key == "binding" { bucket.binding } else { bucket.bucket_name }
      yield ordered_json.Member(key:, value: ordered_json.string(value))
    }
  }
  members
}

pure binding_members(binding: Binding) -> List[ordered_json.Member] {
  let members: List[ordered_json.Member] = collect {
    for key in binding.order {
      let value = if key == "name" { binding.name } else { binding.class_name }
      yield ordered_json.Member(key:, value: ordered_json.string(value))
    }
  }
  members
}

pure migration_members(migration: Migration, level: Int) -> List[ordered_json.Member] {
  let members: List[ordered_json.Member] = collect {
    for key in migration.order {
      if key == "tag" {
        yield ordered_json.Member(key:, value: ordered_json.string(migration.tag))
      } else {
        yield ordered_json.Member(
          key:,
          value: ordered_json.pretty_array(level + 1, [ordered_json.string(name) for name in migration.new_sqlite_classes]),
        )
      }
    }
  }
  members
}

pure compact_migration_members(migration: Migration) -> List[ordered_json.Member] {
  let members: List[ordered_json.Member] = collect {
    for key in migration.order {
      if key == "tag" {
        yield ordered_json.Member(key:, value: ordered_json.string(migration.tag))
      } else {
        yield ordered_json.Member(
          key:,
          value: ordered_json.compact_array([ordered_json.string(name) for name in migration.new_sqlite_classes]),
        )
      }
    }
  }
  members
}

pure pretty_field(config: Config, key: Str) -> ordered_json.Member {
  if key == "name" {
    ordered_json.Member(key:, value: ordered_json.string(config.name))
  } else if key == "main" {
    ordered_json.Member(key:, value: ordered_json.string(config.main))
  } else if key == "no_bundle" {
    ordered_json.Member(key:, value: ordered_json.boolean(config.no_bundle))
  } else if key == "compatibility_date" {
    ordered_json.Member(key:, value: ordered_json.string(config.compatibility_date))
  } else if key == "compatibility_flags" {
    ordered_json.Member(
      key:,
      value: ordered_json.pretty_array(1, [ordered_json.string(flag) for flag in config.compatibility_flags]),
    )
  } else if key == "vars" {
    ordered_json.Member(
      key:,
      value: ordered_json.pretty_object(
        1,
        [
          ordered_json.Member(key: item.name, value: ordered_json.string(item.value))
          for item in config.vars
        ],
      ),
    )
  } else if key == "r2_buckets" {
    ordered_json.Member(
      key:,
      value: ordered_json.pretty_array(
        1,
        [
          ordered_json.pretty_object(2, bucket_members(bucket))
          for bucket in config.r2_buckets
        ],
      ),
    )
  } else if key == "durable_objects" {
    ordered_json.Member(
      key:,
      value: ordered_json.pretty_object(
        1,
        [
          ordered_json.Member(
            key: "bindings",
            value: ordered_json.pretty_array(
              2,
              [
                ordered_json.pretty_object(3, binding_members(binding))
                for binding in config.durable_objects
              ],
            ),
          ),
        ],
      ),
    )
  } else if key == "migrations" {
    ordered_json.Member(
      key:,
      value: ordered_json.pretty_array(
        1,
        [
          ordered_json.pretty_object(2, migration_members(migration, level: 2))
          for migration in config.migrations
        ],
      ),
    )
  } else {
    ordered_json.Member(key:, value: "null")
  }
}

pure compact_field(config: Config, key: Str) -> ordered_json.Member {
  if key == "name" {
    ordered_json.Member(key:, value: ordered_json.string(config.name))
  } else if key == "main" {
    ordered_json.Member(key:, value: ordered_json.string(config.main))
  } else if key == "no_bundle" {
    ordered_json.Member(key:, value: ordered_json.boolean(config.no_bundle))
  } else if key == "compatibility_date" {
    ordered_json.Member(key:, value: ordered_json.string(config.compatibility_date))
  } else if key == "compatibility_flags" {
    ordered_json.Member(
      key:,
      value: ordered_json.compact_array([ordered_json.string(flag) for flag in config.compatibility_flags]),
    )
  } else if key == "vars" {
    ordered_json.Member(
      key:,
      value: ordered_json.compact_object(
        [
          ordered_json.Member(key: item.name, value: ordered_json.string(item.value))
          for item in config.vars
        ],
      ),
    )
  } else if key == "r2_buckets" {
    ordered_json.Member(
      key:,
      value: ordered_json.compact_array(
        [
          ordered_json.compact_object(bucket_members(bucket))
          for bucket in config.r2_buckets
        ],
      ),
    )
  } else if key == "durable_objects" {
    ordered_json.Member(
      key:,
      value: ordered_json.compact_object(
        [
          ordered_json.Member(
            key: "bindings",
            value: ordered_json.compact_array(
              [
                ordered_json.compact_object(binding_members(binding))
                for binding in config.durable_objects
              ],
            ),
          ),
        ],
      ),
    )
  } else if key == "migrations" {
    ordered_json.Member(
      key:,
      value: ordered_json.compact_array(
        [
          ordered_json.compact_object(compact_migration_members(migration))
          for migration in config.migrations
        ],
      ),
    )
  } else {
    ordered_json.Member(key:, value: "null")
  }
}

## Render a configuration with JSON.stringify(value, null, 2) layout and source order.
export pure render_pretty(config: Config) -> Str {
  ordered_json.pretty_object(0, [pretty_field(config, key) for key in config.order])
}

## Render a configuration as compact JSON with source order.
export pure render_compact(config: Config) -> Str {
  ordered_json.compact_object([compact_field(config, key) for key in config.order])
}

## Write a descriptor for the release and return the modified configuration.
export proc generate(root: Path, destination: Path, release: Str, worker_directory: Path) -> Result[Config, Error] {
  fail "expected a release label" when release == ""
  var config = configuration(root)?
  config = with_main(config, fp"{worker_directory}/bundle/entry.js".display())
  let bindings = ordered_json.compact_object(
    ordered_json.properties(
      [
        ordered_json.Member(key: bucket.binding, value: ordered_json.string(bucket.bucket_name))
        for bucket in config.r2_buckets
      ],
    ),
  )
  config = with_var(config, "STUFF_S3_BUCKET_BINDINGS", bindings)
  config = with_var(config, "STUFF_RELEASE", release)
  destination.write(render_pretty(config) + "\n")
  Ok(config)
}
