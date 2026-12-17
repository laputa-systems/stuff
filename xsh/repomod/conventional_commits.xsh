##! Check open pull request titles against Conventional Commit subject rules.

use finding
use fleet.github
use fleet.intent

const id = "conventional-commits"
const types = ["feat", "fix", "perf", "refactor", "docs", "test", "build", "ci", "chore", "revert"]
const digits = "0123456789abcdef"
const subject = rx"(?u)^([a-z]+)(\([^()\n]+\))?(!)?(: )(\S.*)$"

## The title and state of an open pull request.
export type Pull = {number: Int, title: Str, url: Str, draft: Bool}

pure byte(character: Str) -> Int { bytes.from_text(character).byte_at(0) ?? 0 }

pure codepoint(character: Str) -> Int {
  let encoded = bytes.from_text(character)
  let first = encoded.byte_at(0) ?? 0
  return first when first < 128
  return (first - 192) * 64 + (encoded.byte_at(1) ?? 128) - 128 when first < 224
  if first < 240 { return (first - 224) * 4096 + ((encoded.byte_at(1) ?? 128) - 128) * 64 + (encoded.byte_at(2) ?? 128) - 128 }
  (first - 240) * 262144 + ((encoded.byte_at(1) ?? 128) - 128) * 4096 + ((encoded.byte_at(2) ?? 128) - 128) * 64 + (encoded.byte_at(3) ?? 128) - 128
}

pure hex(value: Int, count: Int) -> Str {
  var result = ""
  var rest = value
  for _ in range(count) {
    let part = rest % 16
    result = digits[part..part + 1] + result
    rest = rest / 16
  }
  result
}

pure strip(value: Str) -> Str {
  var start = 0
  var end = value.count_chars()
  while start < end {
    let char = value[start..start + 1]
    let code = byte(char)
    break unless rx"(?u)^\s$".matches(char) or (code >= 28 and code <= 31)
    start = start + 1
  }
  while end > start {
    let char = value[end - 1..end]
    let code = byte(char)
    break unless rx"(?u)^\s$".matches(char) or (code >= 28 and code <= 31)
    end = end - 1
  }
  value[start..end]
}

pure repr(text: Str) -> Str {
  let quote = if "'" in text and "\"" not in text { "\"" } else { "'" }
  var output = quote
  for char in text {
    let code = codepoint(char)
    if char == quote {
      output = output + "\\" + quote
    } else if char == "\\" {
      output = output + "\\\\"
    } else if char == "\n" {
      output = output + "\\n"
    } else if char == "\r" {
      output = output + "\\r"
    } else if char == "\t" {
      output = output + "\\t"
    } else if code < 32 or (code >= 127 and code <= 159) or (char != " " and rx"(?u)^\s$".matches(char)) or (code >= 8203 and code <= 8207) or (code >= 8234 and code <= 8238) or (code >= 8288 and code <= 8303) or code == 65279 {
      let prefix = if code <= 255 { "\\x" } else if code <= 65535 { "\\u" } else { "\\U" }
      let width = if code <= 255 { 2 } else if code <= 65535 { 4 } else { 8 }
      output = output + prefix + hex(code, width)
    } else {
      output = output + char
    }
  }
  output + quote
}

## Return the problem with a pull request title, if it violates the subject rules.
export pure subject_problem(title: Str) -> Str? {
  let text = strip(title)
  return "PR title is empty; use a Conventional Commit subject like 'fix(scope): what changed'" when text == ""
  let parts = subject.captures(text)
  if parts.is_empty() {
    return f"PR title {repr(title)} is not a Conventional Commit subject (type[(scope)][!]: description with type in {types.join(", ")})"
  }
  let kind = parts[1]
  if kind not in types {
    return f"PR title type {repr(kind)} is not conventional (use one of {types.join(", ")})"
  }
  let scope = parts[2]
  if scope != "" and strip(scope[1..scope.count_chars() - 1]) == "" {
    return f"PR title scope {repr(scope)} must be a non-empty name"
  }
  return "PR title description must not end with a period" when parts[5].ends_with(".")
  null
}

pure before(a: Pull, b: Pull) -> Bool {
  return a.number < b.number when a.number != b.number
  return a.title < b.title when a.title != b.title
  return a.url < b.url when a.url != b.url
  ! a.draft and b.draft
}

pure sorted(pulls: List[Pull]) -> List[Pull] {
  var result: List[Pull] = []
  for pull in pulls {
    var index = 0
    while index < result.len() and ! before(pull, result[index]) { index = index + 1 }
    result = [@result[..index], pull, @result[index..]]
  }
  result
}

## Produce findings from a complete batched pull request observation.
export pure titles_findings(repository: Str, pulls: List[Pull], problem: Str?) -> List[finding.Finding] {
  return [finding.finding(repository, id, null, f"cannot read open pull requests: {problem}", "operational")] when problem != null
  var rows = []
  for pull in sorted(pulls) {
    continue when pull.draft
    let message = subject_problem(pull.title)
    if message != null {
      rows = [@rows, finding.finding(repository, id, null, f"PR #{pull.number} {pull.url}: {message}")]
    } else if strip(pull.title).count_chars() > 72 {
      let row = finding.finding(repository, id, null, f"PR #{pull.number} {pull.url}: title exceeds 72 characters")
      rows = [@rows, {...row, severity: "warning"}]
    }
  }
  rows
}

## Convert one repository's shared GitHub batch result into title findings.
export pure from_batch(repository: Str, batch: github.Pulls) -> Result[List[finding.Finding], Error] {
  if let Ok(problem) = batch.errors.get(repository) { return Ok(titles_findings(repository, [], problem)) }
  guard let values = batch.rows.get(repository) else { return Ok(titles_findings(repository, [], "missing result")) }
  var pulls = []
  for row in values {
    pulls = [@pulls, Pull(number: intent.field(row, "number").require()?, title: intent.field(row, "title").require()?, url: intent.field(row, "url").require()?, draft: intent.field(row, "draft").require()?)]
  }
  Ok(titles_findings(repository, pulls, null))
}

## Local check is empty; remote title observations are handled by the batched rule.
export pure check(_root: Path, _repository: Str, _tags: List[Str]) -> List[finding.Finding] { [] }
