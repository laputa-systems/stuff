##! Report workflow steps that need a checkout before using repository files.

use finding
use workflows

const id = "workflow-script-checkout"
const review = "; review repository, ref, path, conditions, workspace, and step effects before adding or changing checkout"
const job_key = rx"^  [A-Za-z0-9_-]+:\s*$"
const key_line = rx"^( *)([A-Za-z0-9_-]+):(?:[ \t]*(.*))?$"
const checkout = rx"^[\w.-]+/checkout(?:@|$)"
const opaque_action = rx"^actions/(?:download-artifact|cache(?:/restore)?)(?:@|$)"
const opaque_command = rx"\b(?:git\s+(?:clone|checkout|init|worktree|switch|restore|archive)|tar\s+(?:-\w*x|x)|unzip|bsdtar|7z|gh\s+(?:release|run)\s+download|wget|curl\s[^\n]*(?:-O\b|--remote-name)|rsync|cp\s+-\w*[rR]|ln\s)"
const assignment = rx"^[A-Za-z_][A-Za-z0-9_]*="
const shell_names = ["bash", "sh", "dash", "zsh", "ksh"]
const interpreters = ["bash", "sh", "dash", "zsh", "ksh", "python", "python3", "node", "ruby", "perl", "source", "."]
const prefixes = ["then", "do", "else", "elif", "if", "while", "until", "time", "exec", "sudo", "env", "command"]
const separators = [";", "&&", "||", "|", "&", "(", ")", "{", "}", "!", ";;", "|&"]
const suffixes = [".sh", ".bash", ".zsh", ".py", ".pl", ".rb", ".js", ".mjs", ".cjs", ".ts"]

type Step = {line: Int, text: Str, keys: Map[Str, Str], script: Str?}

pure indentation(line: Str) -> Int {
  let matched = rx"^ *".find(line)
  if matched.is_empty() { 0 } else { matched[0].text.count_chars() }
}

pure scalar(value: Str) -> Str {
  let text = rx"\s+#.*$".replace(value, with: "").trim()
  if text.count_chars() >= 2 and text.starts_with("'") and text.ends_with("'") {
    return text[1..text.count_chars() - 1].replace("''", with: "'")
  }

  if text.starts_with("\"") and text.ends_with("\"") {
    if let Ok(decoded) = codec.decode("json", text) {
      if let Ok(decoded_text) = decoded.require(Str) { return decoded_text }
    }
  }

  text
}

pure key(line: Str) -> Map[Str, Str] {
  let text = rx"\s+$".replace(line, with: "")
  return {} unless key_line.matches(text)
  let groups = key_line.captures(text)
  {name: groups[2], value: scalar(groups[3]), indent: f"{groups[1].count_chars()}"}
}

pure step(lines: List[Str], start: Int, end: Int) -> Step {
  let indent = indentation(lines[start])
  let first = lines[start][..indent] + " " + lines[start][indent + 1..]
  let key_indent = indentation(first)
  var keys: Map[Str, Str] = {}
  var script: Str? = null
  for index in range(start, end) {
    let line = if index == start { first } else { lines[index] }
    let parsed = key(line)
    continue when parsed.is_empty() or (parsed.get("indent") ?? "") != f"{key_indent}"
    let name = parsed.get("name") ?? ""
    let value = parsed.get("value") ?? ""
    keys = keys.set(name, value)
    if name == "run" {
      var body = []
      for following in lines[index + 1..end] {
        break when following.trim() != "" and indentation(following) <= key_indent
        body = [@body, following]
      }

      script = if value.starts_with("|") or value.starts_with(">") {
        body.join("\n")
      } else {
        [value, @[item.trim() for item in body]].join("\n")
      }
    }
  }

  Step(line: start + 1, text: lines[start..end].join("\n"), keys:, script:)
}

pure tokens(line: Str) -> List[Str]? {
  let workspace = rx"\$\{\{\s*github\.workspace\s*\}\}".replace(line, with: "$$GITHUB_WORKSPACE")
  let text = rx"\$\{\{[^}]*\}\}".replace(workspace, with: "$$__EXPRESSION__")
  var words = []
  var word = ""
  var started = false
  var quote = ""
  var escape = false
  var punctuation = ""
  for ch in text {
    if escape {
      if quote == "\"" and ! (ch in ["\"", "\\"]) { word += "\\" }
      word += ch
      started = true
      escape = false
      continue
    }

    if ch == "\\" and quote != "'" {
      escape = true
      continue
    }

    if quote != "" {
      if ch == quote { quote = "" } else { word += ch }
      continue
    }

    if ch in ["'", "\""] {
      quote = ch
      started = true
      continue
    }

    break when ch == "#"
    if ch in [";", "&", "|", "(", ")", "!"] {
      if started {
        words = [@words, word]
        word = ""
        started = false
      }

      punctuation += ch
      continue
    }

    if punctuation != "" {
      words = [@words, punctuation]
      punctuation = ""
    }

    if ch.trim() == "" {
      if started {
        words = [@words, word]
        word = ""
        started = false
      }
    } else {
      word += ch
      started = true
    }
  }

  return null when quote != "" or escape
  if punctuation != "" { words = [@words, punctuation] }
  if started { words = [@words, word] }
  words
}

pure path_of(token: Str, command: Bool) -> Str? {
  var path = token
  if path.starts_with(r"${GITHUB_WORKSPACE}/") {
    path = path[20..]
  } else if path.starts_with("$GITHUB_WORKSPACE/") {
    path = path[18..]
  } else if path.starts_with("./") {
    path = path[2..]
  } else if [suffix for suffix in suffixes if path.ends_with(suffix)].is_empty() or (command and ! ("/" in path)) {
    return null
  }

  if path.starts_with("./") { path = path[2..] }
  return null when path == "" or path.starts_with("/") or path.starts_with("~") or path.starts_with("-") or path.starts_with(
    "../",
  ) or "/../" in path or rx"[$*?\[`=:]".matches(path)
  path
}

pure mentioned(path: Str, text: Str) -> Bool {
  let parts = path.split("/")
  for name in [parts[0], parts[-1]] {
    continue when name == ""
    let pieces = text.split(name)
    for index in range(pieces.len() - 1) {
      let previous = pieces[index]
      let next = pieces[index + 1]
      let left = previous == "" or ! rx"[\w.-]$".matches(previous)
      let right = next == "" or ! rx"^[\w-]".matches(next)
      return true when left and right
    }
  }

  false
}

type Logical = {line: Str, before: Str}

pure logical_lines(script: Str) -> List[Logical] {
  let raw = script.split("\n")
  var index = 0
  var result = []
  while index < raw.len() {
    let start = index
    var parts = [raw[index]]
    while rx"\\\s*$".matches(parts[-1]) and index + 1 < raw.len() {
      let last = rx"\s+$".replace(parts[-1], with: "")
      parts = [@parts[..parts.len() - 1], last[..last.count_chars() - 1]]
      index += 1
      parts = [@parts, raw[index]]
    }

    let line = [part.trim() for part in parts].join(" ")
    result = [@result, Logical(line:, before: raw[..start].join("\n"))]
    index += 1
    let marker = rx"""<<-?\s*['"]?([A-Za-z_][A-Za-z0-9_]*)['"]?"""
    if marker.matches(line) {
      let stop = marker.captures(line)[1]
      while index < raw.len() and raw[index].trim() != stop { index += 1 }
      index += 1
    }
  }

  result
}

pure runs_script(script: Str, prior: Str, unknown: Bool) -> Bool? {
  for logical in logical_lines(script) {
    let {line, before} = logical
    return null when opaque_command.matches(line)
    guard let words = tokens(line) else { continue }
    var at_command = true
    var moved = rx"(?:^|[;&|(]\s*|\bthen\s+|\bdo\s+)(?:cd|pushd)\b".matches(before)
    for index, word in words {
      if word in separators {
        at_command = true
        continue
      }

      continue when ! at_command or word in prefixes or assignment.matches(word)
      at_command = false
      if word in ["cd", "pushd", "popd"] {
        moved = true
        continue
      }

      var argument = word
      var command = true
      if word in interpreters {
        command = false
        argument = ""
        var cursor = index + 1
        while cursor < words.len() {
          let item = words[cursor]
          break when item in separators
          if (! item.starts_with("-") and ! item.starts_with("+")) or item in ["-", "--"] {
            argument = item
            break
          }

          break when item in ["-c", "-m", "-e", "--command", "--eval"] or (word in shell_names and ! item.starts_with(
            "--",
          ) and "c" in item[1..])
          cursor += if word in shell_names and ! item.starts_with("--") and (item.ends_with("o") or item.ends_with("O")) {
            2
          } else {
            1
          }
        }
      }

      let anchored = argument.starts_with("$GITHUB_WORKSPACE/") or argument.starts_with(r"${GITHUB_WORKSPACE}/")
      if let path = path_of(argument, command) {
        if (anchored or ! (moved or unknown)) and ! mentioned(path, prior + "\n" + before) { return true }
      }
    }
  }

  false
}

pure scoped(keys: Map[Str, Str], name: Str, header: Str, prelude: Str) -> Str? {
  if let Ok(value) = keys.get(name) { return value }
  for source in [header, prelude] {
    for line in source.split("\n") {
      let parsed = key(line)
      if (parsed.get("name") ?? "") == name and indentation(line) > 0 and (parsed.get("value") ?? "") != "" {
        return parsed.get("value") ?? ""
      }
    }
  }

  null
}

pure unknown_directory(keys: Map[Str, Str], header: Str, prelude: Str) -> Bool {
  let value = scoped(keys, "working-directory", header, prelude)
  return false when value == null
  let clean = rx"/+$".replace(value, with: "")
  ! (clean in [r"${{ github.workspace }}", "$GITHUB_WORKSPACE", r"${GITHUB_WORKSPACE}"])
}

pure is_shell(keys: Map[Str, Str], header: Str, prelude: Str) -> Bool {
  let value = scoped(keys, "shell", header, prelude)
  return true when value == null
  let words = rx"\S+".find(value)
  return false when words.is_empty()
  words[0].text.split("/")[-1] in shell_names
}

pure manifest(script: Str, keys: Map[Str, Str], header: Str, prelude: Str) -> Str? {
  let pattern = rx"""^(mkdir -p [\w./-]+\n[ \t]*)?printf[ \t]+'[^'\n]*'[ \t]+'[^'\n]*'[ \t]*>[ \t]*(?:\./)?((?:[\w.-]+/)*)action\.ya?ml$"""
  let text = script.trim()
  return null unless pattern.matches(text)
  let groups = pattern.captures(text)
  return null when groups[1] != "" and ! (keys.get("run") ?? "").starts_with("|")
  let shell = scoped(keys, "shell", header, prelude)
  return null when (shell != null and ! (shell in shell_names)) or "if" in keys or "continue-on-error" in keys
  rx"/+$".replace(groups[2], with: "")
}

pure job_findings(repository: Str, path: Str, header: Str, prelude: Str, steps: List[Step]) -> List[finding.Finding] {
  return [] when rx"(?m)^    uses:".matches(header)
  let later = ! [item for item in steps if checkout.matches(item.keys.get("uses") ?? "")].is_empty()
  let guidance = (if later { "; a later checkout candidate is present in this job" } else { "; no later checkout candidate was recognized in this job" }) + review
  var prior = ""
  var written = []
  var results = []
  for item in steps {
    let action = item.keys.get("uses") ?? ""
    break when checkout.matches(action) or opaque_action.matches(action)
    if action.starts_with("./") and ! (rx"/+$".replace(action[2..], with: "") in written) {
      let message = "workflow step uses a local action before checkout" + guidance
      results = [
        @results,
        finding.Finding(
          repository:,
          rule: id,
          file: path,
          message:,
          severity: "error",
          fixable: false,
          kind: "violation",
          line: item.line,
          column: null,
          code: null,
        ),
      ]
    }

    if let script = item.script {
      if is_shell(item.keys, header, prelude) {
        let unknown = unknown_directory(item.keys, header, prelude)
        let result = runs_script(script, prior, unknown)
        break when result == null
        if result is true {
          let message = "workflow step runs a repository script before checkout" + guidance
          results = [
            @results,
            finding.Finding(
              repository:,
              rule: id,
              file: path,
              message:,
              severity: "error",
              fixable: false,
              kind: "violation",
              line: item.line,
              column: null,
              code: null,
            ),
          ]
        }

        if ! unknown {
          if let directory = manifest(script, item.keys, header, prelude) { written = [@written, directory] }
        }
      }
    }

    prior += "\n" + item.text
  }

  results
}

pure workflow(repository: Str, path: Str, source: Str) -> List[finding.Finding] {
  let lines = [if line.trim().starts_with("#") { "" } else { line } for line in source.split("\n")]
  var jobs = -1
  for index, line in lines {
    if rx"^jobs:\s*$".matches(line) {
      jobs = index
      break
    }
  }

  return [] when jobs < 0
  var end = lines.len()
  for index in range(jobs + 1, lines.len()) {
    let line = lines[index]
    if line != "" and ! line.starts_with(" ") and ! line.starts_with("\t") and ! line.starts_with("#") {
      end = index
      break
    }
  }

  let starts = [index for index in range(jobs + 1, end) if job_key.matches(lines[index])]
  return [] when starts.is_empty()
  let prelude = lines[..starts[0]].join("\n")
  var results = []
  for position, start in starts {
    let finish = if position + 1 < starts.len() { starts[position + 1] } else { end }
    var steps_line = -1
    for index in range(start, finish) {
      if rx"^ +steps:\s*$".matches(lines[index]) {
        steps_line = index
        break
      }
    }

    continue when steps_line < 0
    let steps_indent = indentation(lines[steps_line])
    var steps: List[Step] = []
    var index = steps_line + 1
    while index < finish {
      let stripped = lines[index].trim()
      let indent = indentation(lines[index])
      if stripped == "" {
        index += 1
        continue
      }

      break when indent <= steps_indent and ! stripped.starts_with("-")
      if ! stripped.starts_with("-") {
        index += 1
        continue
      }

      var next = index + 1
      while next < finish {
        let candidate = lines[next]
        break when candidate.trim() != "" and indentation(candidate) == indent and candidate[indent..].starts_with("-")
        next += 1
      }

      steps = [@steps, step(lines, index, next)]
      index = next
    }

    results = results + job_findings(repository, path, lines[start..steps_line].join("\n"), prelude, steps)
  }

  results
}

## Report workflow steps that use repository scripts or actions before checkout.
export proc check(root: Path, repository: Str) [fs, error] -> Result[List[finding.Finding], Error] {
  let found = workflows.files(root, repository, id, false)?
  var results = found.problems
  var rows = []
  for path in found.paths {
    let source = (root / path).read_text()
    if let Ok(text) = source {
      rows = rows + workflow(repository, path, text)
    } else if let Err(problem) = source {
      results = [
        @results,
        finding.finding(repository, id, path, f"cannot read workflow: {problem.message}", "operational"),
      ]
    }
  }

  Ok(results + rows)
}
