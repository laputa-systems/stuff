##! Resolve local action dependencies and their transitive workflow callers.

use action_uses

## A local action invocation and the workflow or composite that contains it.
export type Migration = {path: Str, invocation: action_uses.Use}

## The reverse edges cover both local reference spellings.
export type Graph = {
  callers: Map[Str, List[Str]],
  remote: List[Str],
  local: Map[Str, List[action_uses.Use]],
  metadata: Map[Str, Str],
}

## Only direct workflow files can lock a remote step by tag.
export pure workflow(path: Str) -> Bool {
  rx"^\.github/workflows/[^/]+\.(?i:ya?ml)$".matches(path)
}

## Build edges after choosing action.yml over action.yaml in each directory.
export pure build(paths: List[Str], uses: Map[Str, List[action_uses.Use]]) -> Graph {
  var metadata: Map[Str, Str] = {}
  for path in paths {
    continue when workflow(path)
    let file = fp"{path}"
    let directory = f"{file.parent()}"
    if ! (directory in metadata) or file.name() == "action.yml" {
      metadata = metadata.set(directory, path)
    }
  }

  var local: Map[Str, List[action_uses.Use]] = {}
  var callers: Map[Str, List[Str]] = {}
  let remote: List[Str] = collect {
    for path in paths {
      let file = fp"{path}"
      let selected = (metadata.get(f"{file.parent()}") ?? "") == path
      for invocation in uses.get(path) ?? [] {
        if let directory = invocation.local_directory {
          local = local.set(path, [@local.get(path) ?? [], invocation])
          if let Ok(target) = metadata.get(directory) {
            callers = callers.set(target, [@callers.get(target) ?? [], path])
          }
        } else if selected and invocation.reference != null {
          yield path
        }
      }
    }
  }
  Graph(callers:, remote:, local:, metadata:)
}

## Walk back from changed actions, visiting each caller once even in cycles.
export pure affected(graph: Graph, changed: List[Str]) -> Set[Str] {
  var seen: Set[Str] = set.empty()
  var pending = changed
  while ! pending.is_empty() {
    let next: List[Str] = collect {
      for path in pending {
        continue when path in seen
        seen = seen.add(path)
        yield @graph.callers.get(path) ?? []
      }
    }
    pending = next
  }

  set.from(seen.to_list())
}

## Keep source order so diagnostics are stable across graph traversal orders.
export pure migrations(graph: Graph, paths: List[Str]) -> List[Migration] {
  let locked = affected(graph, graph.remote)
  collect {
    for path in paths {
      for invocation in graph.local.get(path) ?? [] {
        guard let directory = invocation.local_directory else { continue }
        guard let target = graph.metadata.get(directory) else { continue }
        if target in locked and invocation.value.starts_with("./") { yield Migration(path:, invocation:) }
      }
    }
  }
}

pure descending(invocation: action_uses.Use) -> Int { -invocation.start }

## Rewrite nested action references from right to left, preserving quoting.
export pure rewrite(source: Str, uses: List[action_uses.Use]) -> Result[Str, Error] {
  let edits = [invocation for invocation in uses if invocation.rewritable and invocation.value.starts_with("./")]
  var result = source
  var previous = source.count_chars()
  for invocation in (edits |> sort-by(descending) |> collect()) {
    let start = invocation.start
    continue when start == previous
    previous = start
    let raw = source[start..invocation.end]
    let quote = invocation.quote
    let value = if raw.starts_with(quote + "./") {
      quote + r"$/" + raw[quote.count_chars() + 2..]
    } else {
      json.encode(r"$/" + invocation.value[2..])?
    }
    result = result[..start] + value + result[invocation.end..]
  }

  Ok(result)
}
