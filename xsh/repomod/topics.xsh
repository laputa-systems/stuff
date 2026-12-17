##! GitHub topic synchronization.
use fleet.github
use fleet.intent

## Topic changes or a read failure for one repository.
export type Row = {name: Str, changed: Bool, additions: List[Str], removals: List[Str], error: Str?}

pure lower(value: Str) -> Str { value.lower() }

pure differences(name: Str, desired: List[Str], actual: List[Str], changed: Bool) -> Row {
  let additions = [item for item in set.from(desired) if item not in actual] |> sort-by(lower) |> collect()
  let removals = [item for item in set.from(actual) if item not in desired] |> sort-by(lower) |> collect()
  {name, changed, additions, removals, error: null}
}

pure failure(name: Str, message: Str) -> Row {
  {name, changed: false, additions: [], removals: [], error: message}
}

pure query(names: List[Str]) -> Result[Str, Error] {
  var clauses = []
  for index, name in names {
    let parts = name.split("/")
    let owner = codec.encode("json", parts[0])?
    let repo = codec.encode("json", parts[1])?
    clauses = [
      @clauses,
      f"r{index}: repository(owner: {owner}, name: {repo}) " + "{ repositoryTopics(first: 20) { nodes { topic { name } } } }",
    ]
  }

  Ok("query { " + clauses.join(" ") + " }")
}

pure topic_names(raw: Any) -> Result[List[Str], Error] {
  let repository: intent.Object = raw.require()?
  let topics: intent.Object = intent.field(repository, "repositoryTopics").require()?
  let nodes: List[intent.Object] = intent.field(topics, "nodes").require()?
  var names = []
  for node in nodes {
    let topic: intent.Object = intent.field(node, "topic").require()?
    names = [@names, intent.field(topic, "name").require(Str)?]
  }

  Ok(names)
}

## Compare desired catalog tags with current GitHub topics without writing.
export proc topic_diff(
  connection: github.Client,
  inventory: Map[Str, List[Str]],
  names: List[Str],
  jobs: Int,
) -> Result[List[Row], Error] {
  let batches = [[names[index] for index in indexes] for indexes in github.batch_indices(names.len())]
  let calls = [github.Call(path: "graphql", query: query(batch)?) for batch in batches]
  let answers = github.exchange_bounded(connection, calls, jobs)?
  var rows: List[Row] = []
  for position, batch in batches {
    let answer = answers[position]
    let document = answer.value.require(intent.Object) ?? {}
    let data = intent.field(document, "data").require(intent.Object) ?? {}
    let reported = intent.field(document, "errors").require(List[intent.Object]) ?? []
    let aliases = [f"r{index}" for index in range(batch.len())]
    for index, name in batch {
      let problem = if answer.error != null { answer.error } else { github.root_errors(reported, f"r{index}", aliases) }
      if problem != null {
        rows = [@rows, failure(name, problem)]
        continue
      }

      let value = intent.field(data, f"r{index}")
      if value == null {
        rows = [@rows, failure(name, github.inaccessible)]
      } else if let Ok(actual) = topic_names(value) {
        rows = [@rows, differences(name, inventory.get(name)?, actual, false)]
      } else {
        rows = [@rows, failure(name, "GitHub returned invalid topics")]
      }
    }
  }

  Ok(rows)
}

## Compare or replace topics for selected repositories.
export proc run_topics(
  connection: github.Client,
  inventory: Map[Str, List[Str]],
  apply: Bool,
  jobs: Int,
) [net, time, error] -> Result[Int, Error] {
  fail "jobs must be at least one" when jobs < 1
  let names = [item.key for item in inventory] |> sort-by(lower) |> collect()
  let rows = if apply {
    apply_topics(connection, inventory, names, jobs)?
  } else {
    topic_diff(connection, inventory, names, jobs)?
  }
  var failed = false
  for row in rows {
    if row.error != null {
      eprint f"{row.name}: failed: {row.error}"
      failed = true
    } else if row.additions.is_empty() and row.removals.is_empty() {
      print f"{row.name}: already compliant"
    } else {
      var changes = []
      if ! row.additions.is_empty() { changes = [@changes, "add " + row.additions.join(", ")] }
      if ! row.removals.is_empty() { changes = [@changes, "remove " + row.removals.join(", ")] }
      let action = if row.changed { "applied" } else { "diff" }
      print f"{row.name}: {action}: {changes.join("; ")}"
    }
  }

  Ok(if failed { 1 } else { 0 })
}

proc apply_topics(
  connection: github.Client,
  inventory: Map[Str, List[Str]],
  names: List[Str],
  jobs: Int,
) -> Result[List[Row], Error] {
  let calls = [github.Call(path: f"repos/{name}/topics", query: null) for name in names]
  let answers = github.exchange_bounded(connection, calls, jobs)?
  var rows: List[Row] = []
  var positions = []
  for index, name in names {
    let answer = answers[index]
    if answer.error != null {
      rows = [@rows, failure(name, answer.error)]
      continue
    }

    let document = answer.value.require(intent.Object) ?? {}
    let parsed = intent.field(document, "names").require(List[Str])
    guard let actual = parsed else {
      rows = [@rows, failure(name, f"GitHub returned invalid topics for {name}")]
      continue
    }
    let row = differences(name, inventory.get(name)?, actual, false)
    if ! row.additions.is_empty() or ! row.removals.is_empty() {
      positions = [@positions, rows.len()]
    }

    rows = [@rows, row]
  }

  finish_writes(connection, inventory, rows, positions, jobs)
}

proc finish_writes(
  connection: github.Client,
  inventory: Map[Str, List[Str]],
  rows: List[Row],
  positions: List[Int],
  jobs: Int,
) -> Result[List[Row], Error] {
  var writes: List[github.Write] = []
  for index in positions {
    let name = rows[index].name
    let body: intent.Object = {names: inventory.get(name)?}
    writes = [@writes, github.Write(path: f"repos/{name}/topics", body:)]
  }

  let results = github.write_bounded(connection, writes, jobs)?
  var completed: List[Row] = []
  var write_index = 0
  for index, row in rows {
    if index in positions {
      let result = results[write_index]
      write_index += 1
      if result.error == null {
        completed = [
          @completed,
          Row(name: row.name, changed: true, additions: row.additions, removals: row.removals, error: null),
        ]
      } else {
        completed = [@completed, failure(row.name, result.error)]
      }
    } else {
      completed = [@completed, row]
    }
  }

  Ok(completed)
}
