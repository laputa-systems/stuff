##! Fleet request dispatch and desired-state computation.

use facts
use intent
use views

## The command status and its wire response.
export type Reply = {status: Int, body: intent.Object}

## Construct a structured failure response.
export pure rejected(status: Int, code: Str, message: Str) -> Reply {
  let body: intent.Object = {schema: views.response, error: {code, message}}
  {status, body}
}

pure accepted(body: intent.Object) -> Reply {
  {status: 0, body}
}

pure revision_conflict(current: Str) -> Reply {
  let body: intent.Object = {
    schema: views.response,
    error: {
      code: "revision_conflict",
      message: "expected intent revision does not match the current catalog",
      current_intent_revision: current,
    },
  }
  {status: 3, body}
}

pure identifier(name: Str, kind: Str) -> Result[Unit] {
  fail f"invalid {kind} '{name}'" when name in [".", ".."] or ! rx"^[A-Za-z0-9_.-]+$".matches(name)
  Ok()
}

pure has_primary(tags: List[Str]) -> Bool {
  ! [tag for tag in tags if tag in intent.primary_tags].is_empty()
}

pure validate_ignore(name: Str, code: Str) -> Result[Unit] {
  return when intent.scoped_ignore(code)
  let families = [
    {
      prefix: "laputa-rustix:",
      kind: "manifest",
      usage: "laputa-rustix:manifest:PATH with PATH a repository-relative Cargo.toml",
    },
    {
      prefix: "audit-upgrades:",
      kind: "dependency",
      usage: "audit-upgrades:ECOSYSTEM:NAME with pypi, npm, crates, or go",
    },
    {
      prefix: "audit-banned:transitive:",
      kind: "banned transitive",
      usage: "audit-banned:transitive:NAME",
    },
    {
      prefix: "audit-banned:direct:",
      kind: "banned direct",
      usage: "audit-banned:direct:NAME",
    },
    {
      prefix: "audit-banned:",
      kind: "banned",
      usage: "audit-banned:transitive:NAME or audit-banned:direct:NAME",
    },
    {
      prefix: "registry-sources:git:",
      kind: "git source",
      usage: "registry-sources:git:NAME",
    },
    {
      prefix: "registry-sources:path:",
      kind: "local source",
      usage: "registry-sources:path:NAME",
    },
    {
      prefix: "registry-sources:vendored:",
      kind: "vendored source",
      usage: "registry-sources:vendored:DIR with DIR relative to the repository root",
    },
    {
      prefix: "rust-project:lockfile:",
      kind: "lockfile",
      usage: "rust-project:lockfile:DIR with DIR relative to the repository root",
    },
  ]
  for {prefix, kind, usage} in families {
    fail f"invalid {kind} ignore '{code}' for {name}; use {usage}" when code.starts_with(prefix)
  }

  identifier(code.split(":", maxsplit: 1).join("-"), "ignored rule code")
}

pure validate_paths(active: List[Str], personal: Str, archived: intent.Object) -> Result[Unit] {
  var roots: Map[Str, Str] = {}
  for key in active {
    continue when key in archived
    let parts = key.split("/")
    let direct = parts[0].lower() == personal.lower()
    let top = if direct { parts[1] } else { parts[0] }
    let path = if direct { parts[1] } else { key }
    if let Ok(prior) = roots.get(top.lower()) {
      fail f"checkout path overlaps another repository: {prior} and {path}" when direct or ! ("/" in prior)
    } else {
      roots = roots.set(top.lower(), path)
    }
  }

  Ok()
}

pure validate_catalog(source: Str, data: intent.Object, root: Str?) -> Result[Unit] {
  let version = intent.field(data, "version")
  fail "catalog version must be 1, 2, 3, or 4" unless version is 1 or version is 2 or version is 3 or version is 4
  let base = ["version", "workspace", "repos", "overrides"]
  let allowed = if version is 4 { [@base, "archived", "policy", "campaigns"] } else { base }
  let unknown = [key for key in data.keys() if ! (key in allowed)]
  fail f"unknown catalog keys: {unknown.join(", ")}" when ! unknown.is_empty()
  let workspace = intent.object_at(data, "workspace") ?? {}
  fail "[workspace] must contain only root and personal_owner" unless workspace.keys() == ["personal_owner", "root"]
  let workspace_root = intent.field(workspace, "root")
  let owner = intent.field(workspace, "personal_owner")
  fail "workspace root and personal_owner must be strings" unless workspace_root is Str and owner is Str
  identifier(owner, "owner")
  let repos = intent.object_at(data, "repos") ?? {}
  fail "[repos] must contain at least one owner" when repos.is_empty()
  var owners: Map[Str, Str] = {}
  var ids: Map[Str, List[Str]] = {}
  var missing = []
  let active = collect {
    for name in toml.declared_keys(source, path: ["repos"])? {
      identifier(name, "owner")
      if let Ok(prior) = owners.get(name.lower()) {
        fail f"duplicate owner ignoring case: '{name}' and '{prior}'"
      }

      owners = owners.set(name.lower(), name)
      guard let entries = repos.get(name)?.require(intent.Object) else {
        fail f"repositories for '{name}' must be a table"
      }
      var names: Map[Str, Str] = {}
      for repository in toml.declared_keys(source, path: ["repos", name])? {
        identifier(repository, "repository")
        let key = repository.lower()
        if let Ok(prior) = names.get(key) {
          fail f"duplicate repository ignoring case under {name}: '{repository}' and '{prior}'"
        }

        names = names.set(key, repository)
        let id = f"{name}/{repository}"
        let raw = entries.get(repository)?
        fail f"tags for {id} must be an array" unless raw is List[Any]
        guard let tags = raw.require(List[Str]) else { fail f"tags for {id} must be strings" }
        let distinct = {tag: true for tag in tags}
        fail f"duplicate tags for {id}" when distinct.len() != tags.len()
        let unknown_tags = intent.sorted([tag for tag in tags if ! (tag in intent.tags)])
        fail f"unknown tags for {id}: {unknown_tags.join(", ")}" when ! unknown_tags.is_empty()
        fail f"{id}: fork-diverged requires the fork tag" when "fork-diverged" in tags and ! ("fork" in tags)
        if ! tags.is_empty() and ! ("IGNORE" in tags) and ! has_primary(tags) {
          missing = [@missing, f"{id} must have at least one primary tag"]
        }

        yield id when ! tags.is_empty() and "IGNORE" not in tags
        ids = ids.set(id, tags)
      }
    }
  }

  fail missing.join("\n") when ! missing.is_empty()
  guard let overrides = intent.object_at(data, "overrides") else { fail "[overrides] must be a table" }
  let managed = {[item.key.lower()]: true for item in ids if ! item.value.is_empty()}
  for item in overrides {
    let name = item.key
    let parts = name.split("/")
    fail f"expected OWNER/REPO, got '{name}'" unless parts.len() == 2 and ! ("" in parts)
    identifier(parts[0], "owner")
    identifier(parts[1], "repository")
    fail f"override refers to uncatalogued repository {name}" unless name.lower() in managed
    guard let override = item.value.require(intent.Object) else {
      fail f"override for {name} must be a non-empty table"
    }
    fail f"override for {name} must be a non-empty table" when override.is_empty()
    let basic = ["autofix", "reason"]
    let keys = if version is 1 or version is 2 { basic } else { [@basic, "ignore", "ignore_reason"] }
    let extras = [key for key in override.keys() if ! (key in keys)]
    fail f"override for {name} has unknown keys: {extras.join(", ")}" when ! extras.is_empty()
    if intent.field(override, "autofix") is false {
      guard let _ = intent.string(intent.field(override, "reason"), "reason") else {
        fail f"override for {name} must disable autofix with a reason"
      }
    } else if "autofix" in override or "reason" in override {
      fail f"override for {name} can only disable autofix with a reason"
    }

    let empty: List[Str] = []
    let value = override.get("ignore") ?? empty
    guard let ignore = value.require(List[Str]) else {
      fail f"ignored rule codes for {name} must be an array of strings"
    }
    let unique = {code: true for code in ignore}
    fail f"duplicate ignored rule codes for {name}" when unique.len() != ignore.len()
    for code in ignore { validate_ignore(name, code) }
    if ! ignore.is_empty() {
      guard let _ = intent.string(intent.field(override, "ignore_reason"), "ignore_reason") else {
        fail f"override for {name} must explain ignored rules with ignore_reason"
      }
    } else if "ignore" in override {
      fail f"override for {name} must ignore at least one rule code"
    } else if "ignore_reason" in override {
      fail f"override for {name} has ignore_reason without ignore"
    }
  }

  let configured = root ?? workspace_root
  fail "workspace root must resolve to an absolute path" unless configured.starts_with("/") or configured == "~" or configured.starts_with(
    "~/",
  )
  intent.validate_intent(data, ids.keys())
  validate_paths(active, owner, intent.object_at(data, "archived") ?? {})
}

## Decode and validate catalog intent before operational use.
export proc load_catalog(file: Path) [fs, env, error] -> Result[intent.Object, Error] {
  guard let source = file.read_text() else { |problem|
    fail f"cannot read catalog {file}: {problem.message}"
  }
  decode_catalog(file, source)
}

## Parse and validate catalog contents before committing an edit.
export proc decode_catalog(file: Path, source: Str) [env, error] -> Result[intent.Object, Error] {
  guard let raw = codec.decode("toml", source) else { |problem|
    fail f"cannot read catalog {file}: {problem.message}"
  }
  let data = raw.require(intent.Object)?
  let root: Str? = if let Ok(configured) = e"REPOMOD_ROOT" { configured } else { null }
  validate_catalog(source, data, root)
  Ok(data)
}

## A changed repository, policy, or campaign in a desired-state plan.
export type Change = {kind: Str, id: Str, desired: intent.Object}

pure existing(data: intent.Object, kind: Str, target: Str) -> Result[Any] {
  if kind == "repository" {
    let parts = target.split("/")
    let repos = intent.object_at(data, "repos")?
    let owner = intent.object_at(repos, parts[0])?
    return Ok({tags: owner.get(parts[1])?})
  }

  let entries = intent.object_at(data, if kind == "campaign" { "campaigns" } else { "policy" })?
  Ok(intent.field(entries, target))
}

## Compute changes relative to validated catalog intent.
export pure desired_state(data: intent.Object, request: intent.Object) -> Result[List[Change], Error] {
  let _ = intent.record(request, "apply", ["schema", "op", "expected_intent_revision", "changes"])?
  let revision = intent.string(intent.field(request, "expected_intent_revision"), "expected_intent_revision")?
  fail "expected intent revision does not match the current catalog" unless revision == intent.intent_revision(data)?
  fail "apply requires catalog version 4" unless intent.field(data, "version") is 4
  let raw = intent.field(request, "changes")
  guard let changes = raw.require(List[Any]) else { fail "changes must be an array" }
  let repositories = views.inventory(data)?
  let overrides = intent.object_at(data, "overrides")?
  let overridden = [name.lower() for name in overrides.keys()]
  var plans: Map[Str, Change] = {}
  var policy = intent.object_at(data, "policy")?
  var campaigns = intent.object_at(data, "campaigns")?
  for item in changes {
    let row = intent.record(item, "change", ["kind", "id", "desired"])?
    let kind = intent.string(intent.field(row, "kind"), "change.kind")?
    let target = intent.string(intent.field(row, "id"), "change.id")?
    var desired = intent.record(intent.field(row, "desired"), "change.desired")?
    fail "change.kind must be policy, campaign, or repository" unless kind in ["policy", "campaign", "repository"]
    fail f"unknown repository {target}" when kind != "campaign" and ! (target in repositories)
    if kind == "repository" {
      let _ = intent.record(desired, "repository desired state", ["tags"])?
      let tags = intent.sorted(intent.strings(intent.field(desired, "tags"), "repository.tags")?)
      fail f"{target} has unknown tags" when ! [tag for tag in tags if ! (tag in intent.tags)].is_empty()
      fail f"{target}: fork-diverged requires the fork tag" when "fork-diverged" in tags and ! ("fork" in tags)
      fail f"{target} requires a primary tag" when ! tags.is_empty() and ! ("IGNORE" in tags) and ! has_primary(tags)
      fail f"{target} cannot be pending with existing overrides" when tags.is_empty() and target.lower() in overridden
      let original = existing(data, kind, target)?.require(intent.Object)?
      let previous = intent.field(original, "tags").require(List[Str])?
      desired = if tags == intent.sorted(previous) { original } else { {tags} }
    } else if kind == "campaign" {
      campaigns = campaigns.set(target, desired)
    } else {
      policy = policy.set(target, desired)
    }

    let key = f"{kind}/{target}"
    if let Ok(prior) = plans.get(key) {
      fail f"conflicting desired states for {kind} {target}" unless intent.fingerprint(prior.desired)? == intent.fingerprint(
        desired,
      )?
    }

    plans = plans.set(key, {kind, id: target, desired})
  }

  intent.validate_intent(data.set("policy", policy).set("campaigns", campaigns), repositories.keys())
  for entry in plans {
    let change = entry.value
    if change.kind == "campaign" and ! ("pause" in change.desired) {
      let previous = intent.object_at(intent.object_at(data, "campaigns")?, change.id)?
      let decision = intent.field(change.desired, "decision")
      let id = change.id
      fail f"campaigns.{id} requires an explicit resumption decision to clear its pause" when "pause" in previous
        and (decision is null or intent.fingerprint(decision)? == intent.fingerprint(intent.field(previous, "decision"))?)
    }
  }

  Ok(
    [
      change.value
      for change in plans
      if intent.fingerprint(change.value.desired)? != intent.fingerprint(
        existing(data, change.value.kind, change.value.id)?,
      )?
    ],
  )
}

pure updated_catalog(data: intent.Object, changes: List[Change]) -> Result[intent.Object] {
  var repos = intent.object_at(data, "repos")?
  var policy = intent.object_at(data, "policy")?
  var campaigns = intent.object_at(data, "campaigns")?
  for change in changes {
    if change.kind == "repository" {
      let parts = change.id.split("/")
      let owner = intent.object_at(repos, parts[0])?
      repos = repos.set(parts[0], owner.set(parts[1], intent.field(change.desired, "tags")))
    } else if change.kind == "policy" {
      policy = policy.set(change.id, change.desired)
    } else {
      campaigns = campaigns.set(change.id, change.desired)
    }
  }

  var updated = data.set("repos", repos)
  updated = updated.set("policy", policy) when ! policy.is_empty()
  updated = updated.set("campaigns", campaigns) when ! campaigns.is_empty()
  Ok(updated)
}

pure nested(value: Any) -> Bool {
  return true when value is intent.Object
  guard let items = value.require(List[Any]) else { return false }
  ! [item for item in items if item is intent.Object].is_empty()
}

# Stand a scalar in for each object or array-of-objects field that a change adds to an existing
# campaign or policy record. The source-preserving TOML encoder inserts a new nested table at a
# position taken from its own re-encoding, which can put it far from its parent, even after
# `[archived]` (STUF-212). A new scalar goes inside the parent table, and encoding the real value
# over it then writes an inline table there, the form every existing pause and reconciliation uses.
pure placeholders(data: intent.Object, changes: List[Change]) -> Result[intent.Object] {
  var policy = intent.object_at(data, "policy")?
  var campaigns = intent.object_at(data, "campaigns")?
  for change in changes {
    continue when change.kind == "repository"
    let records = if change.kind == "campaign" { campaigns } else { policy }
    guard let current = intent.field(records, change.id).require(intent.Object) else { continue }
    var record = current
    for entry in change.desired {
      record = record.set(entry.key, "") when ! (entry.key in current) and nested(entry.value)
    }

    if change.kind == "campaign" {
      campaigns = campaigns.set(change.id, record)
    } else {
      policy = policy.set(change.id, record)
    }
  }

  var seeded = data
  seeded = seeded.set("policy", policy) when ! policy.is_empty()
  seeded = seeded.set("campaigns", campaigns) when ! campaigns.is_empty()
  Ok(seeded)
}

# Encode the updated catalog over its source, writing new nested fields of existing records
# inline in their own table rather than as tables the encoder places elsewhere.
pure encode_catalog(original: Str, data: intent.Object, changes: List[Change]) -> Result[Str] {
  let seeded = placeholders(data, changes)?
  let base = if seeded == data { original } else { codec.encode("toml", seeded, source: original)? }
  codec.encode("toml", updated_catalog(data, changes)?, source: base)
}

proc apply_locked(file: Path, request: intent.Object) -> Result[Reply] {
  guard let original = file.read_text() else { |problem|
    return Ok(rejected(1, "catalog_error", f"cannot read catalog {file}: {problem.message}"))
  }
  guard let data = decode_catalog(file, original) else { |problem|
    return Ok(rejected(1, "catalog_error", problem.message))
  }
  var revision = intent.intent_revision(data)?
  let _ = intent.record(request, "apply", ["schema", "op", "expected_intent_revision", "changes"])?
  let expected = intent.string(intent.field(request, "expected_intent_revision"), "expected_intent_revision")?
  return Ok(revision_conflict(revision)) when expected != revision
  let changes = desired_state(data, request)?
  if ! changes.is_empty() {
    let output = encode_catalog(original, data, changes)?
    revision = intent.intent_revision(decode_catalog(file, output)?)?
    guard let _ = file.write_atomic(output) else { |problem|
      return Ok(rejected(1, "catalog_error", problem.message))
    }
  }

  let entries = [{kind: change.kind, id: change.id} for change in changes]
  Ok(
    accepted(
      {schema: views.response, op: "apply", intent_revision: revision, changed: ! changes.is_empty(), changes: entries},
    ),
  )
}

proc record_locked(file: Path, name: Str) -> Result[Bool] {
  let original = file.read_text()?
  let data = decode_catalog(file, original)?
  let managed = [
    repo.key
    for repo in views.inventory(data)?
    if repo.key.lower() == name.lower() and intent.field(repo.value, "management") is "managed"
      and ! (intent.field(repo.value, "recorded_archived") is true)
  ]
  return Ok(false) when managed.is_empty()

  let output = if "archived" in data {
    let archived = intent.object_at(data, "archived")?
    codec.encode("toml", data.set("archived", archived.set(managed[0], true)), source: original)?
  } else {
    # The TOML encoder places a new table among the existing ones; Python appends it.
    let key = codec.encode("json", managed[0])?
    let gap = if original.ends_with("\n\n") { "" } else { "\n" }
    f"{original}{gap}[archived]\n{key} = true\n"
  }
  let _ = decode_catalog(file, output)?
  file.write_atomic(output)
  Ok(true)
}

## Record one archived repository in the catalog's `[archived]` table, under the catalog lock
## and keeping comments. False means the reloaded catalog no longer tracks it.
export proc record_archived(file: Path, name: Str) [fs, env, error] -> Result[Bool, Error] {
  let lock = fs.lock(file.parent())?
  let recorded = with held = lock {
    record_locked(file, name)?
  }?
  Ok(recorded)
}

proc apply(file: Path, request: intent.Object) -> Result[Reply] {
  guard let lock = fs.lock(file.parent()) else { |problem|
    return Ok(rejected(1, "catalog_error", problem.message))
  }
  let reply = with held = lock {
    apply_locked(file, request)?
  }?
  Ok(reply)
}

## Dispatch a request against local catalog intent and observations.
export proc dispatch(file: Path, fleet: Path, value: Any) [fs, net, process, env, time, error] -> Result[Reply, Error] {
  let request = intent.record(value, "request")?
  let operation = intent.field(request, "op")
  let schema = intent.field(request, "schema").require(Str) ?? ""
  fail f"expected {views.schema} with snapshot or apply operation" unless schema == views.schema and (operation is "snapshot" or operation is "apply" or operation is "validate")
  return apply(file, request) when operation is "apply"
  guard let data = load_catalog(file) else { |problem|
    return Ok(rejected(1, "catalog_error", problem.message))
  }
  let revision = intent.intent_revision(data)?

  if operation is "validate" {
    return Ok(accepted({schema: views.response, op: "validate", intent_revision: revision, valid: true}))
  }

  let snapshot = views.normalize_snapshot(request, views.inventory(data)?)?
  let observations = facts.collect(data, snapshot, fleet, time.now() * 1000000)?
  let as_of = facts.timestamp(time.now() * 1000000)?
  Ok(accepted(views.project(data, revision, observations, snapshot, as_of)?))
}
