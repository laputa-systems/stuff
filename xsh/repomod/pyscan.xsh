##! Static scan of a Python installer for owned repository references.

const token_pattern = rx"[rRbBuUfF]{0,2}(?:'''(?:\\(?s:.)|[^\\])*?'''|\x22\x22\x22(?:\\(?s:.)|[^\\])*?\x22\x22\x22|'(?:\\(?s:.)|[^\\'\n])*'|\x22(?:\\(?s:.)|[^\\\x22\n])*\x22)|#[^\n]*|\\\r?\n[ \t]*|\n[ \t\f]*|(?:[A-Za-z_]|[^\x00-\x7f])(?:[A-Za-z0-9_]|[^\x00-\x7f])*|[0-9][0-9A-Za-z_.]*|:=|\*\*|[^\s]"
const string_start = rx"^[rRbBuUfF]{0,2}['\x22]"
const identifier_start = rx"^(?:[A-Za-z_]|[^\x00-\x7f])"
const number_start = rx"^[0-9]"
const whole_repository = rx"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$"
const embedded_repository = rx"github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)"
const embedded_anchor = rx"^github\.com/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)"
const hex_digits = "0123456789abcdef"
const octal_digits = "01234567"
const control: Map[Int] = {a: 7, b: 8, f: 12, n: 10, r: 13, t: 9, v: 11}
const unprintable = "\u{1}"

type Tokens = {kinds: List[Str], texts: List[Str], constants: List[Str], nested: List[Str]}

type Frame = {indent: Int, names: Map[Str], renames: Map[Str]}

type Pieces = {literals: List[Str], expressions: List[Str], order: List[Str]}

type Pair = {key: Str, value: Str}

type Element = {start: Int, end: Int, colon: Int?}

type Display = {pairs: List[Pair], comprehension: Bool, value: Str?, items: List[Str]}

## One repository reference found in the installer, as owner and name.
export type Reference = {owner: Str, name: Str}

pure digit(character: Str, alphabet: Str) -> Int? {
  alphabet.find(character.lower())
}

pure encoded(value: Int) -> List[Int] {
  if value < 128 {
    [value]
  } else if value < 2048 {
    [192 + value / 64, 128 + value % 64]
  } else if value < 65536 {
    [224 + value / 4096, 128 + value / 64 % 64, 128 + value % 64]
  } else {
    [240 + value / 262144, 128 + value / 4096 % 64, 128 + value / 64 % 64, 128 + value % 64]
  }
}

pure code_of(value: Int) -> Str {
  return unprintable when (value >= 55296 and value < 57344) or value > 1114111
  let made = bytes.from_ints(encoded(value))
  if let Ok(data) = made { data.utf8() ?? unprintable } else { unprintable }
}

pure number(chars: List[Str], from: Int, count: Int, alphabet: Str) -> Int? {
  var value = 0
  var index = from
  while index < from + count {
    guard index < chars.len() else { return null }
    guard let place = digit(chars[index], alphabet) else { return null }
    value = value * alphabet.count_chars() + place
    index += 1
  }

  value
}

pure unescape(body: Str) -> Str {
  return body unless body.find("\\") != null
  let chars = [character for character in body]
  var result = ""
  var index = 0
  while index < chars.len() {
    let character = chars[index]
    if character != "\\" or index + 1 >= chars.len() {
      result += character
      index += 1
      continue
    }

    let escape = chars[index + 1]
    index += 2
    if escape == "\n" {
      continue
    } else if escape == "x" {
      if let value = number(chars, index, 2, hex_digits) {
        result += code_of(value)
        index += 2
      } else {
        result += "\\x"
      }
    } else if escape == "u" or escape == "U" {
      let width = if escape == "u" { 4 } else { 8 }
      if let value = number(chars, index, width, hex_digits) {
        result += code_of(value)
        index += width
      } else {
        result += "\\" + escape
      }
    } else if escape == "N" {
      var closing = index
      while closing < chars.len() and chars[closing] != "}" {
        closing += 1
      }

      result += unprintable
      index = if closing < chars.len() { closing + 1 } else { index }
    } else if octal_digits.find(escape) != null {
      var value = octal_digits.find(escape) ?? 0
      var used = 1
      while used < 3 and index < chars.len() and octal_digits.find(chars[index]) != null {
        value = value * 8 + (octal_digits.find(chars[index]) ?? 0)
        index += 1
        used += 1
      }

      result += code_of(value)
    } else if escape == "\\" or escape == "'" or escape == "\"" {
      result += escape
    } else if escape in ["a", "b", "f", "n", "r", "t", "v"] {
      result += code_of(control.get(escape) ?? 0)
    } else {
      result += "\\" + escape
    }
  }

  result
}

pure fstring_pieces(body: Str, raw: Bool) -> Pieces {
  let chars = [character for character in body]
  var literals = []
  var expressions = []
  var order = []
  var buffer = ""
  var index = 0
  while index < chars.len() {
    let character = chars[index]
    if character == "{" and index + 1 < chars.len() and chars[index + 1] == "{" {
      buffer += "{"
      index += 2
    } else if character == "}" and index + 1 < chars.len() and chars[index + 1] == "}" {
      buffer += "}"
      index += 2
    } else if character == "{" {
      literals += [if raw { buffer } else { unescape(buffer) }]
      order += ["l"]
      buffer = ""
      var depth = 1
      var expression = ""
      var quote = ""
      index += 1
      while index < chars.len() and depth > 0 {
        let inner = chars[index]
        if quote != "" {
          if inner == quote { quote = "" }
        } else if inner == "'" or inner == "\"" {
          quote = inner
        } else if inner == "{" or inner == "(" or inner == "[" {
          depth += 1
        } else if inner == "}" or inner == ")" or inner == "]" {
          depth -= 1
        }

        if depth > 0 { expression += inner }
        index += 1
      }

      expressions += [expression]
      order += ["e"]
    } else {
      buffer += character
      index += 1
    }
  }

  literals += [if raw { buffer } else { unescape(buffer) }]
  order += ["l"]
  {literals, expressions, order}
}

pure quote_at(text: Str) -> Int {
  let single = text.find("'")
  let double = text.find("\"")
  if single == null {
    double ?? 0
  } else if double == null {
    single
  } else if single < double {
    single
  } else {
    double
  }
}

pure tokenize(source: Str) -> Tokens {
  var kinds = []
  var texts = []
  var constants = []
  var nested = []
  var depth = 0
  var buffer = ""
  var running = false
  for found in token_pattern.find(source) {
    let text = found.text
    let first = text[0..1]
    continue when first == "#" or first == "\\"

    if first == "\n" {
      if depth == 0 {
        if buffer != "" { constants += [buffer] }
        buffer = ""
        running = false
        kinds += ["nl"]
        texts += [f"{text.count_chars() - 1}"]
      }

      continue
    }

    if string_start.matches(text) {
      let at = quote_at(text)
      let flags = text[0..at].lower()
      let triple = text[at..at + 3] == "'''" or text[at..at + 3] == "\"\"\""
      let width = if triple { 3 } else { 1 }
      let body = text[at + width..text.count_chars() - width]
      let raw = flags.find("r") != null
      if flags.find("b") != null {
        if buffer != "" { constants += [buffer] }
        buffer = ""
        running = false
        kinds += ["bytes"]
        texts += [text]
      } else if flags.find("f") != null {
        let pieces = fstring_pieces(body, raw)
        var literal = 0
        var expression = 0
        for step in pieces.order {
          if step == "l" {
            buffer += pieces.literals[literal]
            literal += 1
            if literal < pieces.literals.len() {
              if buffer != "" { constants += [buffer] }
              buffer = ""
            }
          } else {
            nested += [pieces.expressions[expression]]
            expression += 1
          }
        }

        running = true
        kinds += ["fstr"]
        texts += [text]
      } else {
        let value = if raw { body } else { unescape(body) }
        buffer += value
        running = true
        kinds += ["str"]
        texts += [value]
      }

      continue
    }

    if running {
      if buffer != "" { constants += [buffer] }
      buffer = ""
      running = false
    }

    let character = first
    if character == "(" or character == "[" or character == "{" {
      depth += 1
    } else if character == ")" or character == "]" or character == "}" {
      depth -= 1
    }

    kinds += [
      if identifier_start.matches(first) { "name" } else if number_start.matches(first) { "number" } else { "op" },
    ]
    texts += [text]
  }

  if buffer != "" { constants += [buffer] }
  {kinds, texts, constants, nested}
}

pure all_strings(kinds: List[Str], texts: List[Str], start: Int, end: Int) -> Str? {
  var low = start
  var high = end
  while high - low >= 2 and kinds[low] == "op" and texts[low] == "(" and kinds[high - 1] == "op" and texts[high - 1] == ")" {
    low += 1
    high -= 1
  }

  return null when high <= low
  var value = ""
  for index in range(high - low) {
    return null unless kinds[low + index] == "str"
    value += texts[low + index]
  }

  value
}

pure opens(kind: Str, text: Str) -> Bool { kind == "op" and (text == "(" or text == "[" or text == "{") }

pure closes(kind: Str, text: Str) -> Bool { kind == "op" and (text == ")" or text == "]" or text == "}") }

pure display_of(kinds: List[Str], texts: List[Str], start: Int, end: Int) -> Display {
  var depth = 0
  var element = start
  var colon = null
  var comprehension = null
  var membership = null
  var stop = null
  var first_colon = null
  let elements: List[Element] = collect {
    for index in range(end - start) {
      let at = start + index
      let kind = kinds[at]
      let text = texts[at]
      if depth == 0 {
        if kind == "op" and text == "," {
          yield {start: element, end: at, colon}
          element = at + 1
          colon = null
        } else if kind == "op" and text == ":" {
          if colon == null { colon = at }
          if first_colon == null { first_colon = at }
        } else if kind == "name" and text == "for" and comprehension == null {
          comprehension = at
        } else if kind == "name" and text == "in" and comprehension != null and membership == null {
          membership = at
        } else if kind == "name" and (text == "for" or text == "if") and membership != null and stop == null {
          stop = at
        }
      }

      if opens(kind, text) { depth += 1 }
      if closes(kind, text) { depth -= 1 }
    }

    yield {start: element, end, colon} when element < end
  }
  let empty: List[Pair] = []
  if let clause = comprehension {
    let value = if let separator = first_colon {
      if separator < clause { all_strings(kinds, texts, separator + 1, clause) } else { null }
    } else {
      null
    }
    let items: List[Str] = collect {
      if let into = membership {
        let last = stop ?? end
        if kinds[into + 1] == "op" and texts[into + 1] == "(" and kinds[last - 1] == "op" and texts[last - 1] == ")" {
          var inner = 0
          var begin = into + 2
          for offset in range(last - 1 - (into + 2)) {
            let at = into + 2 + offset
            if inner == 0 and kinds[at] == "op" and texts[at] == "," {
              if let text = all_strings(kinds, texts, begin, at) { yield text }
              begin = at + 1
            }

            if opens(kinds[at], texts[at]) { inner += 1 }
            if closes(kinds[at], texts[at]) { inner -= 1 }
          }

          if begin < last - 1 {
            if let text = all_strings(kinds, texts, begin, last - 1) { yield text }
          }
        }
      }
    }

    return {pairs: empty, comprehension: true, value, items}
  }

  let pairs: List[Pair] = collect {
    for item in elements {
      continue when item.start >= item.end
      continue when kinds[item.start] == "op" and texts[item.start] == "**"
      guard let separator = item.colon else { continue }
      guard let key = all_strings(kinds, texts, item.start, separator) else { continue }
      guard let value = all_strings(kinds, texts, separator + 1, item.end) else { continue }
      yield {key, value}
    }
  }

  {pairs, comprehension: false, value: null, items: []}
}

pure harvest(found: Map[Reference], text: Str, owners: List[Str]) -> Map[Reference] {
  var result = found
  let whole = whole_repository.captures(text)
  if whole.len() > 2 {
    result = remember(result, whole[1], whole[2], owners)
  }

  for hit in embedded_repository.find(text) {
    let parts = embedded_anchor.captures(hit.text)
    result = remember(result, parts[1], parts[2], owners)
  }

  result
}

pure remember(found: Map[Reference], owner: Str, name: Str, owners: List[Str]) -> Map[Reference] {
  return found unless owner.lower() in owners
  let trimmed = if name.ends_with(".git") { name[0..name.count_chars() - 4] } else { name }
  found.set(owner + "\0" + trimmed, {owner, name: trimmed})
}

pure settle(found: Map[Reference], frame: Frame, owners: List[Str]) -> Map[Reference] {
  var result = found
  for entry in frame.names {
    result = remember(result, entry.value, frame.renames.get(entry.key) ?? entry.key, owners)
  }

  result
}

pure extend(frame: Frame, display: Display, owners: List[Str]) -> Frame {
  var names = frame.names
  var renames = frame.renames
  if display.comprehension {
    if let owner = display.value {
      for item in display.items { names = names.set(item, owner) }
    }
  } else {
    for pair in display.pairs {
      if pair.value.lower() in owners {
        names = names.set(pair.key, pair.value)
      } else {
        renames = renames.set(pair.key, pair.value)
      }
    }
  }

  {indent: frame.indent, names, renames}
}

## Repositories under the owners that the installer names, sorted by owner then name.
export pure repositories(source: Str, owners: List[Str]) -> List[Reference] {
  var found: Map[Reference] = {}
  var queue = [source]
  var main = true
  while ! queue.is_empty() {
    let tokens = tokenize(queue[0])
    queue = queue[1..]
    for text in tokens.constants { found = harvest(found, text, owners) }
    queue += tokens.nested
    if main {
      main = false
      var frames: List[Frame] = []
      var starts = []
      var indent = 0
      var fresh = true
      var decorators: List[Display] = []
      var decorating = false
      for index in range(tokens.kinds.len()) {
        let kind = tokens.kinds[index]
        let text = tokens.texts[index]
        if kind == "nl" {
          indent = text.parse_uint() ?? 0
          fresh = true
          continue
        }

        if fresh {
          fresh = false
          while ! frames.is_empty() and frames[-1].indent >= indent {
            found = settle(found, frames[-1], owners)
            frames = frames[0..frames.len() - 1]
          }

          if kind == "name" and text == "def" {
            var frame = Frame(indent:, names: {}, renames: {})
            for display in decorators { frame = extend(frame, display, owners) }
            frames += [frame]
            decorating = false
            decorators = []
          } else if kind == "op" and text == "@" {
            decorating = true
          } else {
            decorating = false
            decorators = []
          }
        }

        if text == "{" and kind == "op" {
          starts += [index]
        } else if text == "}" and kind == "op" and ! starts.is_empty() {
          let open = starts[-1]
          starts = starts[0..starts.len() - 1]
          let display = display_of(tokens.kinds, tokens.texts, open + 1, index)
          if decorating { decorators += [display] }
          frames = [extend(frame, display, owners) for frame in frames]
        }
      }

      for frame in frames { found = settle(found, frame, owners) }
    }
  }

  [entry.value for entry in found] |> sort-by(reference_key) |> collect()
}

pure reference_key(item: Reference) -> Str { item.owner + "\0" + item.name }
