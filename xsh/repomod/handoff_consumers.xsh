##! Prepare release handoff consumers after the producer release gate.
use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views
use handoff
use handoff_model as model
use handoff_resolve as resolve
use rule
use selection
use sync
use tools_lock

## Resolved release and the consumers that pin it, with partial failures retained.
export type Prepared = {resolved: model.Handoff?, repositories: List[rule.Repo], failed: Bool}

## Offline observations for qualification without checkout synchronization or network.
export type Fixtures = {remotes: intent.Object, sync_failed: Bool, resolution: resolve.Fixtures}

type Object = intent.Object

pure nothing(failed: Bool) -> Prepared { {resolved: null, repositories: [], failed} }

proc failure(name: Str, message: Str) [io] { io.write_stderr(f"{name}: hand-off failed: {message}\n") }

## Sync selected repositories, collect producer pins and resolve required release inputs.
export proc prepare(
  data: Object,
  name: Str,
  released: Str,
  consumers: List[Str],
  workers: Int,
  connection: github.Client,
  fixtures: Fixtures? = null,
) [fs, net, process, env, time, error, io] -> Result[Prepared, Error] {
  let inventory = views.inventory(data)?
  let producer_row = inventory.get(name)?
  let tags = intent.field(producer_row, "tags").require(List[Str])?
  let policy_result = tools_lock.read_policy(tools_lock.policy_file())
  if let Err(problem) = policy_result {
    failure(name, problem.message)
    return Ok(nothing(true))
  }

  var approved: Map[Str, Object] = {}
  for entry in policy_result? { approved = approved.set(entry.key, entry.value.require()?) }
  let tools = resolve.approved_tools(name, approved)
  let revision_result = resolve.handoff_revision(released, tools)
  if let Err(problem) = revision_result {
    failure(name, problem.message)
    return Ok(nothing(true))
  }

  let revision = revision_result?
  if revision != released {
    io.write_stderr(
      f"{name}: fleet/policy/tools-lock.toml approves release-{revision}; approve release-{released} there to hand it off\n",
    )
  }

  let filters = selection.Filters(repos: consumers, owners: [], tags: [], rules: [], include_private: true)
  let candidates = [candidate for candidate in selection.tiered(inventory, selection.repositories(inventory, filters)?, .Maintenance, ! consumers.is_empty())? if candidate != name]
  let remotes = if let fake = fixtures { fake.remotes } else { github.metadata([name, @candidates], connection)? }
  # Python resolves visibility for each candidate before synchronization.
  for candidate in candidates {
    let remote = intent.object_at(remotes, candidate)?
    if ! (intent.field(remote, "private") is Bool) {
      let problem = intent.field(remote, "error").require(Str) ?? "GitHub did not report it"
      fail f"cannot read the visibility of {candidate}: {problem}" unless problem == github.inaccessible
    }
  }

  var failed = if let fake = fixtures {
    fake.sync_failed
  } else {
    sync.run_checkouts(data, [name, @candidates], workers, connection)? != 0
  }
  let producer_location = checkout.location(data, name)
  if let Err(problem) = producer_location {
    failure(name, problem.message)
    return Ok(nothing(true))
  }

  let producer_root = producer_location?
  let producer_result = resolve.producer_of(producer_root, name, tags, tools)
  if let Err(problem) = producer_result {
    failure(name, problem.message)
    return Ok(nothing(true))
  }

  let producer = producer_result?
  var found: List[rule.Repo] = []
  var pin_data: List[model.Pins] = []
  for candidate in candidates {
    let remote = intent.object_at(remotes, candidate)?
    continue when intent.field(remote, "archived") is true
    let problem = intent.field(remote, "error").require(Str) ?? ""
    let location = checkout.location(data, candidate)
    if let Err(issue) = location {
      io.write_stderr(f"{candidate}: cannot read pins of {name}: {issue.message}\n")
      failed = true
      continue
    }

    let root = location?
    if problem != "" or ! (root.is_dir() ?? false) {
      let reason = if problem != "" { problem } else { "no synced checkout" }
      io.write_stderr(f"{candidate}: cannot read pins of {name}: {reason}\n")
      failed = true
      continue
    }

    let pins_result = handoff.pins(root, producer)
    if let Err(issue) = pins_result {
      io.write_stderr(f"{candidate}: cannot read pins of {name}: {issue.message}\n")
      failed = true
      continue
    }

    let pins = pins_result?
    continue when pins.kinds.is_empty() and pins.crates.is_empty()
    let row = inventory.get(candidate)?
    let override = intent.object_at(row, "overrides")?
    found += [
      rule.Repo(
        name: candidate,
        tags: intent.field(row, "tags").require()?,
        private: intent.field(remote, "private").require(Bool) ?? false,
        ignored: intent.field(override, "ignore").require(List[Str]) ?? [],
      ),
    ]
    pin_data += [pins]
  }

  if found.is_empty() {
    print f"{name}: no catalogued repository pins it"
    return Ok(nothing(failed))
  }

  let names = [item.name for item in found] |> sort |> collect()
  let short = if revision.byte_len() <= 12 { revision } else { revision[..12] }
  print f"{name}: handing off release-{short} to {names.join(", ")}"
  let resolution = if let fake = fixtures { fake.resolution } else { null }
  let result = resolve.resolve(producer, revision, pin_data, producer_root, connection, resolution)
  if let Err(problem) = result {
    failure(name, problem.message)
    return Ok(nothing(true))
  }

  Ok(Prepared(resolved: result?, repositories: found, failed:))
}
