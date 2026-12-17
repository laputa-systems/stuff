##! Detect repeated make lint invocations across workflows sharing triggers.

use finding
use workflows

const id = "workflow-redundancy"
const on_line = rx"""^(?:on|'on'|"on")\s*:[ \t]*(.*)$"""
const event_key = rx"""^( +)['"]?([A-Za-z0-9_-]+)['"]?\s*:"""
const run_line = rx"^( *)(?:- +)?run\s*:[ \t]*(.*)$"
const block = rx"^[|>][+-]?\d*$"
const lint_command = rx"(?:^|&&|\|\||;)\s*make\s+(?:-\S+\s+)*lint(?:[^\w-]|$)"
const inline_comment = rx"\s+#.*$"

pure unquote(value: Str) -> Str {
  var result = value
  while result.starts_with("'") or result.starts_with("\"") { result = result[1..] }
  while result.ends_with("'") or result.ends_with("\"") { result = result[..result.count_chars() - 1] }
  result
}

pure significant(line: Str) -> Bool { line.trim() != "" and ! line.trim().starts_with("#") }

pure events(lines: List[Str]) -> List[Str]? {
  for index, line in lines {
    let text = rx"\s+$".replace(line, with: "")
    continue unless on_line.matches(text)
    let value = on_line.captures(text)[1].split("#")[0].trim()
    if value != "" {
      if value.starts_with("[") and value.ends_with("]") {
        return [unquote(part.trim()) for part in value[1..value.count_chars() - 1].split(",") if part.trim() != ""]
      }

      return null when value[0..1] in ["{", "&", "*", "!", "|", ">"]
      return [unquote(value)]
    }

    var names = []
    var minimum = 2147483647
    for child in lines[index + 1..] {
      break when significant(child) and ! child.starts_with(" ")
      if significant(child) and event_key.matches(child) {
        let groups = event_key.captures(child)
        let indent = groups[1].count_chars()
        if indent < minimum {
          minimum = indent
          names = []
        }

        if indent == minimum { names = [@names, groups[2]] }
      }
    }

    return if names.is_empty() { null } else { names }
  }

  null
}

pure runs_lint(lines: List[Str]) -> Bool {
  var index = 0
  while index < lines.len() {
    let line = lines[index]
    index += 1
    continue unless significant(line) and run_line.matches(rx"\s+$".replace(line, with: ""))
    let groups = run_line.captures(rx"\s+$".replace(line, with: ""))
    let indent = groups[1].count_chars()
    let value = groups[2].trim()
    if block.matches(value) {
      while index < lines.len() {
        let child = lines[index]
        let stripped = rx"^\s+".replace(child, with: "")
        break when child.trim() != "" and child.count_chars() - stripped.count_chars() <= indent
        return true when lint_command.matches(child.trim())
        index += 1
      }
    } else {
      let command = unquote(inline_comment.replace(value, with: ""))
      return true when lint_command.matches(command)
    }
  }

  false
}

## Check workflow triggers and report duplicate lint invocations and unsafe workflow paths.
export proc check(root: Path, repository: Str, tags: List[Str]) [fs, error] -> Result[List[finding.Finding], Error] {
  let found = workflows.files(root, repository, id, "fork" in tags)?
  var problems = found.problems
  var sources: Map[Str, Str] = {}
  var paths = []
  for relative in found.paths {
    let source = (root / relative).read_text()
    if let Ok(text) = source {
      sources = sources.set(relative, text)
      paths = [@paths, relative]
    } else if let Err(problem) = source {
      problems = [
        @problems,
        finding.finding(repository, id, relative, f"cannot read workflow: {problem.message}", "operational"),
      ]
    }
  }

  var standard = null
  for name in [".github/workflows/lint.yml", ".github/workflows/lint.yaml"] {
    if name in sources {
      standard = name
      break
    }
  }

  guard let selected = standard else { return Ok(problems) }
  let source = sources.get(selected)?
  return Ok(problems) unless runs_lint(source.split("\n"))
  guard let standard_events = events(source.split("\n")) else { return Ok(problems) }
  for path in paths {
    continue when path == selected
    let lines = sources.get(path)?.split("\n")
    continue unless runs_lint(lines)
    let other = events(lines) ?? []
    let shared = [name for name in set.from(standard_events) if name in other] |> sort |> collect()
    if ! shared.is_empty() {
      let message = f"runs make lint, which {selected} already runs on {shared.join(", ")}; remove the make lint step from this workflow"
      problems = [@problems, finding.finding(repository, id, path, message)]
    }
  }

  Ok(problems)
}
