##! Shell-style patterns for file scopes and release-age exemptions.

type GlobClass = {text: Str, next: Int}

pure glob_class(characters: List[Str], start: Int) -> GlobClass? {
  var index = start + 1
  if index < characters.len() and characters[index] == "!" { index = index + 1 }
  if index < characters.len() and characters[index] == "]" { index = index + 1 }
  while index < characters.len() and characters[index] != "]" { index = index + 1 }
  return null when index >= characters.len()
  var inner = [character for character in characters[start + 1..index]].join("")
  if inner.starts_with("!") {
    inner = "^" + inner[1..]
  } else if inner.starts_with("^") {
    inner = "\\" + inner
  }

  GlobClass("[" + inner.replace("\\", with: "\\\\") + "]", index + 1)
}

## Translate an fnmatch pattern to an anchored regex, as Python's `fnmatch.translate` does:
## `*` and `?` match `/` too, `[...]` is a class and `[!...]` its complement.
export pure glob_regex(pattern: Str) -> Str {
  let characters = [character for character in pattern]
  var parts = []
  var index = 0
  while index < characters.len() {
    let character = characters[index]
    if character == "*" {
      parts = [@parts, ".*"]
      index = index + 1
    } else if character == "?" {
      parts = [@parts, "."]
      index = index + 1
    } else if character == "[" {
      if let class = glob_class(characters, index) {
        parts = [@parts, class.text]
        index = class.next
      } else {
        parts = [@parts, "\\["]
        index = index + 1
      }
    } else {
      let special = character in [".", "^", "$", "+", "{", "}", "(", ")", "|", "\\", "]"]
      parts = [@parts, if special { "\\" + character } else { character }]
      index = index + 1
    }
  }

  "(?s)^(?:" + parts.join("") + ")$"
}
