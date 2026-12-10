##! Deterministic ordering of captured upgrade relationships.

use values

## Provider-to-consumer relationship, with the evidence that established it.
export type Edge = {
  provider: Str,
  consumer: Str,
  kind: Str,
  status: Str,
  product: Str?,
  path: Str,
  locator: Str,
  resolved: Str?,
  revision: Str?,
  digests: List[Str],
  conditions: List[Str],
  reason: Str?,
}

## A reason the inventory cannot establish a repository's dependencies.
export type Coverage = {repository: Str, state: Str, detail: Str, blocks_ordering: Bool}

## A localized graph validation finding.
export type Diagnostic = {level: Str, where: Str, message: Str}

## The normalized inputs to the dependency planner.
export type Graph = {
  repositories: Map[Str, Str],
  boundary: Set[Str],
  edges: List[Edge],
  coverage: Map[Str, Coverage],
  unresolved: List[Str],
  fingerprints: Map[Str, Str],
  diagnostics: List[Diagnostic],
  upstream: List[values.Object],
  substitutions: List[values.Object],
}

## Render one graph diagnostic for command-line readers.
export pure diagnostic(item: Diagnostic) -> Str {
  f"{item.level}: {item.where}: {item.message}"
}

## Render the upgrade protocol's edge schema, including captured evidence.
export pure edge_json(edge: Edge) -> values.Object {
  let row: values.Object = {
    provider: edge.provider,
    consumer: edge.consumer,
    kind: edge.kind,
    status: edge.status,
    product: edge.product,
    evidence: {path: edge.path, locator: edge.locator},
    resolved: edge.resolved,
    revision: edge.revision,
    digests: edge.digests,
    conditions: edge.conditions,
  }
  let reason = edge.reason
  if reason == null { row } else { row.set("reason", reason) }
}

## Select the relationships that impose ordering for the requested platform.
export pure ordering(edges: List[Edge], platform: Str?) -> List[Edge] {
  [edge for edge in edges if ! (edge.kind in ["canary", "upstream"]) if platform == null or edge.conditions.is_empty()
    or ! [condition for condition in edge.conditions if ! condition.starts_with("target == ") or condition == "target == " + platform].is_empty()]
}

pure adjacency(edges: List[Edge]) -> Map[Str, Set[Str]] {
  let empty: Set[Str] = set.empty()
  var children: Map[Str, Set[Str]] = {}
  for edge in edges {
    let consumers = children.get(edge.provider) ?? empty
    children = children.set(edge.provider, consumers.add(edge.consumer))
  }

  children
}

## Compute reachable nodes and their immediate reachable providers.
export pure descendants(start: List[Str], edges: List[Edge]) -> Map[Str, Set[Str]] {
  let children = adjacency(edges)
  let empty: Set[Str] = set.empty()
  var reached: Map[Str, Set[Str]] = {node: empty for node in start}
  var pending = start
  while ! pending.is_empty() {
    let last = pending.len() - 1
    let node = pending[last]
    pending = pending[..last]
    for consumer in (children.get(node) ?? empty).to_list() {
      if ! (consumer in reached) {
        pending = [@pending, consumer]
      }

      let providers = reached.get(consumer) ?? empty
      reached = reached.set(consumer, providers.add(node))
    }
  }

  reached
}

type Frame = {node: Str, remaining: List[Str]}

## Find strongly connected components with iterative Tarjan traversal.
export pure components(nodes: List[Str], edges: List[Edge]) -> Result[List[List[Str]], Error] {
  let children = adjacency(edges)
  let empty: Set[Str] = set.empty()
  var index: Map[Str, Int] = {}
  var low: Map[Str, Int] = {}
  var stack = []
  var on_stack = empty
  var groups: Map[Str, List[Str]] = {}
  var open: List[Frame] = []
  for root in set.from(nodes).to_list() {
    continue when root in index
    let first: Frame = Frame(root, (children.get(root) ?? empty).to_list())
    open = [first]
    while ! open.is_empty() {
      let end = open.len() - 1
      let frame = open[end]
      let {node, remaining: pending, ..} = frame
      if ! (node in index) {
        let ordinal = index.len()
        index = index.set(node, ordinal)
        low = low.set(node, ordinal)
        stack = [@stack, node]
        on_stack = on_stack.add(node)
      }

      let current = low.get(node)?
      if ! pending.is_empty() {
        let child = pending[0]
        let rest: Frame = Frame(node:, remaining: pending[1..])
        open = [@open[..end], rest]
        if ! (child in index) {
          let next: Frame = Frame(child, (children.get(child) ?? empty).to_list())
          open = [@open, next]
        } else if child in on_stack {
          let target = index.get(child)?
          if target < current {
            low = low.set(node, target)
          }
        }

        continue
      }

      open = open[..end]
      if current == index.get(node)? {
        var members = empty
        loop {
          let last = stack.len() - 1
          let member = stack[last]
          stack = stack[..last]
          on_stack = on_stack.remove(member)
          members = members.add(member)
          break when member == node
        }

        let sorted = members.to_list()
        groups = groups.set(sorted[0], sorted)
      }

      if ! open.is_empty() {
        let parent = open[-1].node
        if current < low.get(parent)? {
          low = low.set(parent, current)
        }
      }
    }
  }

  Ok([entry.value for entry in groups])
}

## Assign each selected node a wave after condensing strongly connected components.
export pure waves(nodes: List[Str], edges: List[Edge], groups: List[List[Str]]) -> Result[Map[Str, Int], Error] {
  let representatives = {
    node: members[0]
    for members in groups
    for node in members
  }
  let empty: Set[Str] = set.empty()
  var remaining: Map[Str, Set[Str]] = {
    representative: empty
    for node in nodes
    for representative in [representatives.get(node) ?? node]
  }
  for edge in edges {
    let provider = representatives.get(edge.provider) ?? edge.provider
    let consumer = representatives.get(edge.consumer) ?? edge.consumer
    if provider != consumer and provider in remaining and consumer in remaining {
      remaining = remaining.set(consumer, remaining.get(consumer)?.add(provider))
    }
  }

  var levels: Map[Str, Int] = {}
  var wave = 0
  while ! remaining.is_empty() {
    let ready = [
      entry.key
      for entry in remaining
      if [provider for provider in entry.value.to_list() if ! (provider in levels)].is_empty()
    ]
    fail "ordering graph still has a cycle after condensation" when ready.is_empty()
    for node in ready {
      levels = levels.set(node, wave)
      remaining = remaining.remove(node)
    }

    wave = wave + 1
  }

  Ok({node: levels.get(representatives.get(node) ?? node)? for node in nodes})
}
