##! Turn a captured dependency graph into a qualified upgrade plan.

use baseline
use graph
use manifest
use values

const sha = rx"^[0-9a-f]{40}$"
const upgrade_steps = [
  "researched",
  "source-prepared",
  "candidate-built",
  "producer-validated",
  "canaries-passed",
  "landed",
  "published-verified",
  "pins-promoted",
  "consumers-verified",
]
const propagate_steps = ["source-prepared", "validated", "landed", "consumers-verified"]

## A concrete candidate revision for a graph node.
export type Target = {node: Str, revision: Str, source: Str, reason: Str}

type Cycle = {nodes: List[Str], edges: List[graph.Edge], name: Str?, seed: Str?}

## Parse an explicit target without accepting moving revisions.
export pure parse_target(value: Str) -> Result[Target, Error] {
  let fields = value.split("=")
  fail f"--target '{value}': expected NODE=REVISION with a commit SHA or exact version" when fields.len() < 2 or fields[0] == "" or fields[1..].join(
    "=",
  ) == ""
  let revision = fields[1..].join("=")
  fail f"--target '{value}': name a concrete commit SHA or version, not a moving reference" when revision in [
    "latest",
    "HEAD",
    "main",
    "master",
  ]
  Ok({node: fields[0], revision, source: "explicit", reason: "selected on the command line"})
}

pure cycles(nodes: List[Str], edges: List[graph.Edge], policy: manifest.Manifest) -> Result[List[Cycle]] {
  var result: List[Cycle] = []
  for members in graph.components(nodes, edges)? {
    guard members.len() >= 2 else {
      continue
    }
    var name = null
    var seed = null
    for declared in policy.bootstraps {
      if declared.nodes == members {
        name = declared.name
        seed = declared.seed
      }
    }

    let internal = [edge for edge in edges if edge.provider in members and edge.consumer in members]
    result = [@result, {nodes: members, edges: internal, name, seed}]
  }

  Ok(result)
}

## The cycles that no bootstrap entry explains, and the bootstrap entries that explain no cycle.
export pure cycle_diagnostics(input: graph.Graph, policy: manifest.Manifest) -> Result[List[graph.Diagnostic], Error] {
  let found = cycles(input.repositories.keys(), graph.ordering(input.edges, null), policy)?
  let explained = [cycle.name for cycle in found]
  let unexplained: List[graph.Diagnostic] = [
    {level: "error", where: "graph", message: f"no bootstrap entry names exactly this cycle: {cycle.nodes.join(", ")}"}
    for cycle in found if cycle.name == null
  ]
  let unused: List[graph.Diagnostic] = [
    {level: "error", where: f"bootstrap {declared.name}", message: "its nodes are not a cycle of the graph"}
    for declared in policy.bootstraps if ! (declared.name in explained)
  ]
  Ok([@unexplained, @unused])
}

pure cycle_json(cycle: Cycle) -> values.Object {
  {nodes: cycle.nodes, explained_by: cycle.name, edges: [graph.edge_json(edge) for edge in cycle.edges]}
}

## Project the fully ordered graph and its captured input diagnostics.
export pure describe(input: graph.Graph, policy: manifest.Manifest, platform: Str?) -> Result[values.Object, Error] {
  let ordering = graph.ordering(input.edges, platform)
  let found = cycles(input.repositories.keys(), ordering, policy)?
  let wave = graph.waves(input.repositories.keys(), ordering, [cycle.nodes for cycle in found])?
  var nodes: List[values.Object] = []
  for node in input.repositories.keys() {
    let level = wave.get(node)?
    let counts = graph.descendants([node], ordering).len() - 1
    let record: values.Object = {node, wave: level, transitive_consumers: counts, boundary: node in input.boundary}
    nodes = [@nodes, record]
  }

  Ok({
    nodes,
    fingerprints: input.fingerprints,
    edges: [graph.edge_json(edge) for edge in input.edges],
    cycles: [cycle_json(cycle) for cycle in found],
    upstream: input.upstream,
    substitutions: input.substitutions,
    coverage: [entry.value for entry in input.coverage],
    unresolved: input.unresolved,
    diagnostics: [graph.diagnostic(item) for item in input.diagnostics],
  })
}

type Walk = {node: Str, edges: List[graph.Edge]}

pure matches(node: Str, wanted: Str) -> Bool {
  node == wanted or node.split("#")[0] == wanted
}

## Explain recorded paths and canaries between a producer and consumer.
export pure explain(input: graph.Graph, producer: Str, consumer: Str) -> values.Object {
  let ordering = graph.ordering(input.edges, null)
  var pending: List[Walk] = []
  let empty: List[graph.Edge] = []
  let nodes = input.repositories.keys()
  for index, _ in nodes {
    let node = nodes[nodes.len() - index - 1]
    if matches(node, producer) {
      pending = [@pending, {node, edges: empty}]
    }
  }

  var paths: List[List[values.Object]] = []
  while ! pending.is_empty() and paths.len() < 20 {
    let walk = pending[-1]
    pending = pending[..pending.len() - 1]
    for index, _ in ordering {
      let edge = ordering[ordering.len() - index - 1]
      if edge.provider != walk.node or matches(edge.consumer, producer) or edge.consumer in [step.provider for step in walk.edges] {
        continue
      }

      let extended = [@walk.edges, edge]
      if matches(edge.consumer, consumer) {
        paths = [@paths, [graph.edge_json(step) for step in extended]]
      } else if extended.len() < 8 {
        pending = [@pending, {node: edge.consumer, edges: extended}]
      }
    }
  }

  let canary = [
    graph.edge_json(edge)
    for edge in input.edges
    if edge.kind == "canary" and matches(edge.provider, producer) and matches(edge.consumer, consumer)
  ]
  let substitution_only = [
    values.field(item, "name")
    for item in input.substitutions
    if values.text(item, "producer") == producer and matches(values.text(item, "consumer") ?? "", consumer)
  ]
  {producer, consumer, related: ! paths.is_empty() or ! canary.is_empty(), paths, canary, substitution_only}
}

pure blockers(
  captured: Bool,
  repositories: values.Object,
  repository: Str,
  alternative: Str?,
  label: Str,
  target: Target?,
) -> Result[List[Str]] {
  return Ok([f"{label}no baseline: run fleet-green and `repomod upgrades baseline`"]) unless captured
  return Ok([f"{label}baseline has no entry for {repository}"]) unless repository in repositories
  let row = values.table(repositories, repository)?
  let state = values.text(row, "state") ?? ""
  var problems = []
  if ! baseline.qualified(row, alternative) {
    let detail = values.text(row, "detail") ?? ""
    let suffix = if state == "exempt" {
      "; declare alternative_validation in fleet/upgrades.toml to qualify it"
    } else {
      ""
    }
    problems = [@problems, f"{label}baseline {state}: {detail}{suffix}"]
  }

  let empty: List[Int] = []
  let conflicts = (row.get("conflicts") ?? empty).require(List[Int])?
  if ! conflicts.is_empty() {
    let numbers = [f"#{number}" for number in conflicts].join(", ")
    problems = [@problems, f"{label}conflicting pull requests: {numbers}"]
  }

  let head = values.text(row, "default_sha")
  if target != null and head != null and target.source != "upstream-refresh" and sha.matches(target.revision) and head != target.revision {
    problems = [
      @problems,
      f"{label}target {target.revision[..12]} is not the observed default-branch head {head[..12]}",
    ]
  }

  Ok(problems)
}

pure tracking(row: values.Object) -> Result[Any] {
  return Ok(null) unless "tracking" in row
  let data = values.table(row, "tracking")?
  let normalized: values.Object = {
    strategy: values.text(data, "strategy"),
    upstream: values.text(data, "upstream"),
    history: values.text(data, "history") ?? "preserve",
    reason: values.text(data, "reason"),
    recovery_ref: values.text(data, "recovery_ref"),
    lock: values.text(data, "lock"),
    input: values.text(data, "input"),
  }
  Ok(normalized)
}

pure unique(items: List[Str]) -> List[Str] {
  var seen: Set[Str] = set.empty()
  var result = []
  for item in items {
    if ! (item in seen) {
      result = [@result, item]
      seen = seen.add(item)
    }
  }

  result
}

type Planning = {
  input: graph.Graph,
  policy: manifest.Manifest,
  captured: Bool,
  baseline_rows: values.Object,
  edges: List[graph.Edge],
  wave: Map[Str, Int],
  affected: Map[Str, Set[Str]],
  in_cycle: Map[Str, Cycle],
  target_by_node: Map[Str, Target],
  kinds: Map[Str, Str],
  holds: Map[Str, manifest.Hold],
}

pure id_for(data: Planning, node: Str) -> Result[Str] {
  let kind = data.kinds.get(node)?
  Ok(f"{kind}:{node}")
}

pure action(data: Planning, node: Str, settled: values.Object) -> Result[values.Object] {
  let repo = data.input.repositories.get(node)?
  let policy = values.table(data.policy.repositories, repo)?
  let wave = data.wave.get(node)?
  let kind = data.kinds.get(node)?
  let current = id_for(data, node)?
  var target: Target? = null
  var revision = null
  if let Ok(candidate) = data.target_by_node.get(node) {
    target = candidate
    revision = candidate.revision
  }

  let canaries = set.from(
    [
      edge.consumer
      for edge in data.input.edges
      if edge.kind == "canary" and edge.provider == repo
    ],
  )
    .to_list()
  let foundational = values.field(policy, "critical") is true
    or graph.descendants([node], data.edges).len() - 1 >= data.policy.foundational_consumers
  let cycle = data.in_cycle.get(node)
  var ignored = [node]
  var stages = []
  var problems = []
  let hold = data.holds.get(repo)
  let held = repo in data.holds
  if let Ok(item) = hold {
    problems = [@problems, f"held: {item.reason} (reassess: {item.reassess})"]
  }

  if let Ok(entry) = cycle {
    let seed = entry.seed
    if seed != null {
      ignored = entry.nodes
      stages = [
        f"retain seed: {seed}",
        "build the candidate with the retained seed",
        "self-host or qualify consumers with the candidate",
        "replace the seed only after qualification passes",
      ]
    } else {
      let others = [member for member in entry.nodes if member != node].join(", ")
      problems = [@problems, f"unexplained cycle with {others}"]
    }
  }

  let providers = data.affected.get(node)?.to_list()
  var prerequisites = [id_for(data, provider)? for provider in providers if ! (provider in ignored)]
  for rollout in data.policy.rollouts {
    if node in rollout.order {
      for earlier in rollout.order {
        break when earlier == node
        if earlier in data.affected {
          prerequisites = [@prerequisites, id_for(data, earlier)?]
        }
      }
    }
  }

  prerequisites = unique(prerequisites)
  if let Ok(coverage) = data.input.coverage.get(repo) {
    if coverage.blocks_ordering {
      problems = [@problems, f"inventory coverage {coverage.state}: {coverage.detail}"]
    }
  }

  if repo in data.input.boundary {
    problems = [@problems, "boundary repository: catalogued as IGNORE, so the fleet does not upgrade it"]
  }

  if kind != "propagate" and foundational and canaries.is_empty() and target != null {
    problems = [@problems, f"foundational producer has no canaries in {data.policy.name}"]
  }

  problems = [
    @problems,
    @blockers(data.captured, data.baseline_rows, repo, values.text(policy, "alternative_validation"), "", target)?,
  ]
  if kind != "propagate" {
    for canary in canaries {
      let canary_repo = data.input.repositories.get(canary)?
      let canary_policy = values.table(data.policy.repositories, canary_repo)?
      problems = [
        @problems,
        @blockers(
          data.captured,
          data.baseline_rows,
          canary_repo,
          values.text(canary_policy, "alternative_validation"),
          f"canary {canary}: ",
          null,
        )?,
      ]
    }
  }

  let blocking = [
    item
    for item in prerequisites
    if values.field(settled, item) is "held" or values.field(settled, item) is "blocked"
  ]
  if ! blocking.is_empty() {
    problems = [@problems, "blocked by " + blocking.join(", ")]
  }

  let status = if held {
    "held"
  } else if ! problems.is_empty() {
    "blocked"
  } else if prerequisites.is_empty() {
    "eligible"
  } else {
    "waiting"
  }
  let action_tracking = if kind == "refresh" { tracking(policy)? } else { null }
  let empty_canaries: List[Str] = []
  Ok(
    {
      id: current,
      node,
      kind,
      wave,
      revision,
      status,
      prerequisites,
      foundational,
      canaries: if kind == "propagate" { empty_canaries } else { canaries },
      assessment_required: kind == "refresh" or (kind in [
        "upgrade",
        "bootstrap",
      ] and foundational),
      milestones: if kind == "propagate" { propagate_steps } else { upgrade_steps },
      blockers: problems,
      stages,
      tracking: action_tracking,
      because: [
        graph.edge_json(edge)
        for edge in data.edges
        if edge.consumer == node and edge.provider != node and edge.provider in data.affected
      ],
    },
  )
}

pure kind_for(node: Str, targets: Map[Str, Target], cycle_map: Map[Str, Cycle], edges: List[graph.Edge]) -> Str {
  if let Ok(cycle) = cycle_map.get(node) {
    return "bootstrap" when cycle.name != null
  }

  if let Ok(target) = targets.get(node) {
    return if target.source == "upstream-refresh" { "refresh" } else { "upgrade" }
  }

  if ! [edge.consumer for edge in edges if edge.provider == node].is_empty() {
    return "rebuild"
  }

  "propagate"
}

## Discover candidates from known pins, approved image digests and captured upstream heads.
export pure discover(
  input: graph.Graph,
  policy: manifest.Manifest,
  captured: values.Object,
  reference: Str,
  approved: Str,
) -> Result[List[Target], Error] {
  let repositories = values.table(captured, "repositories")?
  let digest = if approved.starts_with("sha256:") { approved[7..] } else { approved }
  let empty: Set[Str] = set.empty()
  var stale: Map[Str, Set[Str]] = {}
  var pins: Map[Str, Set[Str]] = {}
  for edge in input.edges {
    guard edge.status == "observed" else {
      continue
    }
    let revision = edge.revision
    if revision != null {
      pins = pins.set(edge.provider, (pins.get(edge.provider) ?? empty).add(revision))
    }

    if edge.product == reference and ! edge.digests.is_empty() and ! (digest in edge.digests) {
      stale = stale.set(edge.provider, (stale.get(edge.provider) ?? empty).add(edge.consumer))
    }
  }

  var found: Map[Str, Target] = {}
  for entry in stale {
    found = found.set(
      entry.key,
      {
        node: entry.key,
        revision: approved,
        source: "image-repin",
        reason: f"approved digest is {approved[..19]}; consumers pinning another: {entry.value.len()}",
      },
    )
  }

  for entry in pins {
    let repo = input.repositories.get(entry.key)?
    let observed = values.table(repositories, repo)?
    let head = values.text(observed, "default_sha")
    if head != null and ! (head in entry.value) {
      let prefixes = [revision[..12] for revision in entry.value.to_list()].join(", ")
      found = found.set(
        entry.key,
        {
          node: entry.key,
          revision: head,
          source: "producer-ahead",
          reason: f"consumers pin {prefixes}; default branch is {head[..12]}",
        },
      )
    }
  }

  for entry in policy.repositories {
    let row = entry.value.require(values.Object)?
    let track = values.table(row, "tracking")?
    let strategy = values.text(track, "strategy") ?? ""
    continue unless strategy in ["fast-forward", "merge", "rebase"]
    let observed = values.table(repositories, entry.key)?
    continue when values.field(observed, "upstream") is null
    let parent = values.table(observed, "upstream")?
    let upstream_sha = values.text(parent, "sha")
    let behind = values.field(parent, "behind").require(Int) ?? 0
    if upstream_sha != null and behind != 0 {
      let parent_name = values.field(parent, "parent").require(Str)?
      found = found.set(
        entry.key,
        {
          node: entry.key,
          revision: upstream_sha,
          source: "upstream-refresh",
          reason: f"{strategy} onto {parent_name}@{upstream_sha[..12]}; {behind} commits behind",
        },
      )
    }
  }

  Ok([entry.value for entry in found])
}

## Compute the v1 plan from frozen graph, baseline, and manifest inputs.
export pure build(
  input: graph.Graph,
  policy: manifest.Manifest,
  captured: values.Object?,
  targets: List[Target],
  platform: Str?,
) -> Result[values.Object, Error] {
  for target in targets {
    fail f"target {target.node} is not a graph node; see `repomod upgrades graph`" unless target.node in input.repositories
  }

  let edges = graph.ordering(input.edges, platform)
  let found = cycles(input.repositories.keys(), edges, policy)?
  let in_cycle = {
    node: cycle
    for cycle in found
    for node in cycle.nodes
  }
  let target_by_node = {target.node: target for target in targets}
  let affected = graph.descendants(target_by_node.keys(), edges)
  let wave = graph.waves(affected.keys(), edges, [cycle.nodes for cycle in found])?
  let kinds = {node: kind_for(node, target_by_node, in_cycle, edges) for node in affected.keys()}
  var baseline_rows: values.Object = {}
  if captured != null {
    baseline_rows = values.table(captured, "repositories")?
  }

  let holds = {hold.repository: hold for hold in policy.holds if hold.input == null}
  let data: Planning = {
    input,
    policy,
    captured: captured != null,
    baseline_rows,
    edges,
    wave,
    affected,
    in_cycle,
    target_by_node,
    kinds,
    holds,
  }
  var actions: List[values.Object] = []
  var settled: values.Object = {}
  let records = {[id_for(data, node)?]: node for node in affected.keys()}
  var level = 0
  while actions.len() < records.len() {
    for record in records {
      if wave.get(record.value)? == level {
        let row = action(data, record.value, settled)?
        actions = [@actions, row]
        settled = settled.set(record.key, values.field(row, "status"))
      }
    }

    level = level + 1
  }

  let affected_repos = set.from([input.repositories.get(node)? for node in affected.keys()])
  var unaffected = []
  for entry in baseline_rows {
    if ! (entry.key in affected_repos) {
      let row = entry.value.require(values.Object)?
      let alternative = values.text(values.table(policy.repositories, entry.key)?, "alternative_validation")
      if ! baseline.qualified(row, alternative) {
        let detail = values.text(row, "detail") ?? ""
        unaffected = [@unaffected, f"{entry.key}: {detail}"]
      }
    }
  }

  let gaps = [
    f"{entry.value.repository}: {entry.value.state}: {entry.value.detail}"
    for entry in input.coverage
    if entry.value.state in ["missing", "failed", "unavailable"] or "fork without a tracking policy" in entry.value.detail
  ]
  let baseline_hash = if captured == null { "none" } else { values.fingerprint(captured)? }
  let target_hash_values: List[Any] = [@targets, platform ?? "all"]
  let fingerprints = input.fingerprints.set("baseline", baseline_hash)
    .set("targets", values.fingerprint(target_hash_values)?)
  let id = values.fingerprint(fingerprints)?[..16]
  Ok(
    {
      schema: 1,
      id,
      fingerprints,
      concurrency: policy.concurrency,
      targets,
      actions,
      eligible: [values.field(row, "id") for row in actions if values.field(row, "status") is "eligible"],
      cycles: [
        cycle_json(cycle)
        for cycle in found
        if targets.is_empty() or ! [node for node in cycle.nodes if node in affected].is_empty()
      ],
      unaffected_failures: unaffected,
      coverage_gaps: [
        @gaps,
        @input.unresolved,
      ],
    },
  )
}
