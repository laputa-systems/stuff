##! Workflow cache read and write policy.

use finding
use ownedpolicy

const id = "cache-read-without-write"

pure field(nodes: List[YamlNode], index: Int, name: Str) -> Int {
  if index < 0 or nodes[index].kind != "mapping" { return -1 }
  for entry in nodes[index].entries {
    if nodes[entry.key].text == name { return entry.value }
  }
  -1
}

pure specs(nodes: List[YamlNode], index: Int) -> List[Str] {
  if index < 0 { return [] }
  var result: List[Str] = []
  if nodes[index].kind == "scalar" {
    for line in nodes[index].text.split("\n") {
      let value = line.trim()
      if value != "" { result = [@result, value] }
    }
  } else if nodes[index].kind == "sequence" {
    for item in nodes[index].items {
      if nodes[item].kind == "scalar" {
        let value = nodes[item].text.trim()
        if value != "" { result = [@result, value] }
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
  let documents = match yaml.compose(source) {
    Ok(value) => value,
    Err(problem) => {
      let message = problem.message
      return [finding.finding(repository, id, relative, f"cannot parse workflow YAML: {message}", "operational")]
    },
  }
  if documents.len() == 0 or documents[0].len() == 0 { return [] }
  let nodes = documents[0]
  let jobs = field(nodes, 0, "jobs")
  if jobs < 0 or nodes[jobs].kind != "mapping" { return [] }
  var result: List[finding.Finding] = []
  for entry in nodes[jobs].entries {
    let name = ownedpolicy.repr(nodes[entry.key].text)
    let steps = field(nodes, entry.value, "steps")
    if steps < 0 or nodes[steps].kind != "sequence" { continue }
    var reads: List[Str] = []
    var writes: List[Str] = []
    var restores = false
    var saves = false
    for step in nodes[steps].items {
      let uses = field(nodes, step, "uses")
      if uses >= 0 {
        let action = nodes[uses].text.split("@")[0].lower()
        if action == "actions/cache/restore" { restores = true }
        if action == "actions/cache/save" { saves = true }
      }
      let inputs = field(nodes, step, "with")
      reads = reads + specs(nodes, field(nodes, inputs, "cache-from"))
      writes = writes + specs(nodes, field(nodes, inputs, "cache-to"))
      let command = field(nodes, step, "run")
      if command >= 0 and nodes[command].kind == "scalar" {
        let pattern = rx"""(^|[\s;&|])--cache-(from|to)(=|\s+)("[^"]*"|'[^']*'|\S+)"""
        for item in pattern.find(nodes[command].text) {
          let groups = pattern.captures(item.text)
          var value = groups[4]
          if value.starts_with("\"") or value.starts_with("'") { value = value[1..value.byte_len() - 1] }
          if groups[2] == "from" { reads = [@reads, value] } else { writes = [@writes, value] }
        }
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
