##! Read a captured upgrade baseline and evaluate qualification.

use values

const states = ["green", "failing", "historical-failure", "stale", "pending", "missing", "unavailable", "exempt"]

pure upstream(record: values.Object) -> Result[Any] {
  return Ok(null) when values.field(record, "upstream") is null
  let row = values.table(record, "upstream")?
  let parent = values.text(row, "parent")
  return Ok(null) when parent == null
  let normalized: values.Object = {
    parent,
    state: values.text(row, "state") ?? "unknown",
    branch: values.text(row, "branch"),
    sha: values.text(row, "sha"),
    ahead: integer(row, "ahead"),
    behind: integer(row, "behind"),
  }
  Ok(normalized)
}

pure integer(row: values.Object, key: Str) -> Int? {
  if let Ok(value) = values.field(row, key).require(Int) { value } else { null }
}

pure observations(row: values.Object, key: Str) -> Result[List[values.Object]] {
  return Ok([]) when values.field(row, key) is null
  values.rows(row, key)
}

pure workflows(row: values.Object) -> Result[List[values.Object]] {
  var result: List[values.Object] = []
  for item in observations(row, "workflows")? {
    result = [
      @result,
      {name: values.text(item, "name") ?? "", state: values.text(item, "state") ?? "", url: values.text(item, "url")},
    ]
  }

  Ok(result)
}

type Classification = {state: Str, detail: Str}

pure classify(row: values.Object, head: Str?, checked: Str?, runs: List[values.Object]) -> Classification {
  let ci_state = values.text(row, "ci_state") ?? values.text(row, "ci") ?? "none"
  let error = values.text(row, "ci_error")
  if values.field(row, "ci_exempt") is true {
    return {state: "exempt", detail: "catalogued CI exemption"}
  }

  if error != null {
    return {state: "unavailable", detail: f"CI data unavailable: {error}"}
  }

  return {state: "unavailable", detail: "default-branch head unknown"} when head == null
  if checked == null or ci_state in ["none", "missing"] {
    return {state: "missing", detail: "no CI result for the default branch"}
  }

  if checked != head {
    if ci_state == "failed" {
      return {
        state: "historical-failure",
        detail: f"failure recorded on {checked[..12]}; current tip {head[..12]} is unvalidated",
      }
    }

    return {state: "stale", detail: f"CI result is for {checked[..12]}, not the current tip {head[..12]}"}
  }

  let pending = [
    values.text(item, "name") ?? ""
    for item in runs
    if (values.text(item, "state") ?? "") in ["pending", "queued", "in_progress", "cancelled"]
  ]
  if ci_state == "pending" or ! pending.is_empty() {
    return {state: "pending", detail: "pending: " + (if pending.is_empty() { "ci" } else { pending.join(", ") })}
  }

  if ci_state == "failed" {
    let failed = [values.text(item, "name") ?? "" for item in runs if values.field(item, "state") is "failed"]
    return {
      state: "failing",
      detail: "failing on the current tip: " + (if failed.is_empty() { "ci" } else { failed.join(", ") }),
    }
  }

  if ci_state == "cancelled" {
    return {state: "missing", detail: "the CI run on the current tip was cancelled; run it again"}
  }

  return {state: "green", detail: "passed on the current tip"} when ci_state == "passed"
  {state: "unavailable", detail: f"unrecognized CI state '{ci_state}'"}
}

## Classify the captured JSON produced by repomod status without doing live reads.
export pure from_status(document: Any) -> Result[values.Object, Error] {
  guard let rows = document.require(List[values.Object]) else {
    fail "status JSON must be the list that `repomod status --json` prints"
  }
  var repositories: values.Object = {}
  for index, row in rows {
    let name = values.text(row, "repository")
    fail f"status row {index} has no repository" when name == null
    let default_sha = values.text(row, "default_sha")
    let ci_sha = values.text(row, "ci_sha")
    let runs = workflows(row)?
    let outcome = classify(row, default_sha, ci_sha, runs)
    var conflicts = []
    for item in observations(row, "open_prs")? {
      let number = integer(item, "number")
      if number != null and values.field(item, "mergeable") is "CONFLICTING" {
        conflicts = [@conflicts, number]
      }
    }

    let sorted_conflicts = conflicts |> sort |> collect()
    var parent_data: Any = null
    if values.field(row, "upstream") is values.Object {
      let data = values.table(row, "upstream")?
      parent_data = upstream({
        upstream: {
          parent: values.text(data, "parent"),
          branch: values.text(data, "parent_branch"),
          sha: values.text(data, "parent_sha"),
          ahead: integer(data, "ahead_by"),
          behind: integer(data, "behind_by"),
          state: values.text(data, "state"),
        },
      })?
    }

    repositories = repositories.set(
      name,
      {
        default_sha,
        ci_sha,
        state: outcome.state,
        detail: outcome.detail,
        workflows: runs,
        conflicts: sorted_conflicts,
        upstream: parent_data,
      },
    )
  }

  Ok({schema: 1, repositories})
}

pure normalize(repositories: values.Object) -> Result[values.Object] {
  var normalized: values.Object = {}
  for entry in repositories {
    let row = entry.value.require(values.Object)?
    let state = values.text(row, "state")
    fail f"baseline entry {entry.key} has an unknown state" unless state != null and state in states
    let empty: List[Any] = []
    let conflicts = (row.get("conflicts") ?? empty).require(List[Any])?
    let record: values.Object = {
      default_sha: values.text(row, "default_sha"),
      ci_sha: values.text(row, "ci_sha"),
      state,
      detail: values.text(row, "detail") ?? "",
      workflows: workflows(row)?,
      conflicts: [value.require(Int)? for value in conflicts if value is Int],
      upstream: upstream(row)?,
    }
    normalized = normalized.set(entry.key, record)
  }

  Ok(normalized)
}

## Read a v1 baseline and normalize its fields before hashing.
export proc load(file: Path) [fs, error] -> Result[values.Object, Error] {
  let row = codec.read("json", file)?.require(values.Object)?
  fail f"{file}: not an upgrade baseline (expected schema 1)" unless values.field(row, "schema") is 1
  let entries = row.get("repositories")?.require(values.Object)?
  Ok({schema: 1, repositories: normalize(entries)?})
}

## Qualification permits exempt checks only when an alternative is declared.
export pure qualified(row: values.Object, alternative: Str?) -> Bool {
  let state = values.field(row, "state")
  state is "green" or (state is "exempt" and alternative != null)
}
