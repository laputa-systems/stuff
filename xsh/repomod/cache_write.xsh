##! Workflow cache read and write policy.

use finding
use ownedpolicy

type Object = Map[Str, Any]

const id = "cache-read-without-write"

pure specs(value: Any) -> List[Str] {
  var result: List[Str] = []
  if value is Str {
    for line in (value.require(Str) ?? "").split("\n") {
      let item = line.trim()
      if item != "" { result = [@result, item] }
    }
  } else if value is List[Any] {
    for item in value.require(List[Any]) ?? [] {
      if item is Str {
        let text = (item.require(Str) ?? "").trim()
        if text != "" { result = [@result, text] }
      }
    }
  }
  result
}

pure scope(spec: Str) -> Str {
  var fields: Map[Str, Str] = {}
  for part in spec.split(",") {
    let pieces = part.split("=")
    if pieces.len() > 1 { fields[pieces[0].trim().lower()] = pieces[1..].join("=").trim() }
  }
  let kind = (fields.get("type") ?? "").lower()
  if kind == "" { return f"ref:{spec}" }
  if kind == "gha" {
    let value = fields.get("scope") ?? ""
    let name = if value == "" { "buildkit" } else { value }
    return f"gha:{name}"
  }
  var parts: List[Str] = []
  var keys: List[Str] = []
  for {key: k, value: v} in fields { keys = [@keys, k] }
  keys = keys |> sort() |> collect()
  for key in keys {
    continue when key in ["type", "mode"] or (kind == "local" and key in ["src", "dest"])
    let value = fields.get(key) ?? ""
    parts = [@parts, f"{key}={value}"]
  }
  let identity = parts.join(",")
  f"{kind}:{identity}"
}

pure warning(repository: Str, relative: Str, message: Str) -> finding.Finding {
  finding.Finding(repository:, rule: id, file: relative, message:, severity: "warning", fixable: false, kind: "violation", line: null, column: null, code: null)
}

## Report cache reads without matching writes in a workflow.
export pure check(repository: Str, relative: Str, source: Str) -> List[finding.Finding] {
  let document = yaml.decode(source) ?? { |problem|
    let message = problem.message
    return [finding.finding(repository, id, relative, f"cannot parse workflow YAML: {message}", "operational")]
  }
  let root = document.require(Object) ?? {}
  let jobs = (root.get("jobs") ?? null).require(Object) ?? {}
  var result: List[finding.Finding] = []
  var names: List[Str] = []
  let documents = yaml.compose(source) ?? []
  if !documents.is_empty() and !documents[0].is_empty() {
    let nodes = documents[0]
    for entry in nodes[0].entries {
      if nodes[entry.key].text == "jobs" and nodes[entry.value].kind == "mapping" {
        for job_entry in nodes[entry.value].entries {
          let candidate = nodes[job_entry.key].text
          if candidate in jobs { names = [@names, candidate] }
        }
      }
    }
  }
  for {key: candidate, value: unused} in jobs {
    if candidate not in names { names = [@names, candidate] }
  }
  for job_name in names {
    let job_value = jobs.get(job_name) ?? null
    let name = ownedpolicy.repr(job_name)
    let job = job_value.require(Object) ?? {}
    let steps = (job.get("steps") ?? null).require(List[Any]) ?? []
    var reads: List[Str] = []
    var writes: List[Str] = []
    var restores = false
    var saves = false
    for step_value in steps {
      let step = step_value.require(Object) ?? {}
      let action = ((step.get("uses") ?? null).require(Str) ?? "").split("@")[0].lower()
      if action == "actions/cache/restore" { restores = true }
      if action == "actions/cache/save" { saves = true }
      let inputs = (step.get("with") ?? null).require(Object) ?? {}
      reads = reads + specs(inputs.get("cache-from") ?? null)
      writes = writes + specs(inputs.get("cache-to") ?? null)
      let command = (step.get("run") ?? null).require(Str) ?? ""
      let pattern = rx"""(^|[\s;&|])--cache-(from|to)(=|\s+)("[^"]*"|'[^']*'|\S+)"""
      for item in pattern.find(command) {
        let groups = pattern.captures(item.text)
        var value = groups[4]
        if value.starts_with("\"") or value.starts_with("'") { value = value[1..value.byte_len() - 1] }
        if groups[2] == "from" { reads = [@reads, value] } else { writes = [@writes, value] }
      }
    }
    let write_scopes = [scope(value) for value in writes]
    var missing: List[Str] = []
    for value in reads {
      if scope(value) not in write_scopes and value not in missing { missing = [@missing, value] }
    }
    if missing.len() > 0 {
      let joined = (missing |> sort() |> collect()).join(", ")
      result = [@result, warning(repository, relative, f"job {name} reads buildx cache {joined} without a matching cache-to")]
    }
    if restores and !saves {
      result = [@result, warning(repository, relative, f"job {name} runs actions/cache/restore without actions/cache/save in the same job")]
    }
  }
  result
}
