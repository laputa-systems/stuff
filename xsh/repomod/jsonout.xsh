##! Ordered JSON text laid out like Python's json.dumps(indent=2).

const needs_escape = rx"[^ !#-\[\]-~]"
const hex_digits = "0123456789abcdef"

## One member of a JSON object whose value is already rendered.
export type Member = {key: Str, value: Str}

pure hex4(value: Int) -> Str {
  hex_digits[value / 4096 % 16..value / 4096 % 16 + 1] + hex_digits[value / 256 % 16..value / 256 % 16 + 1]
    + hex_digits[value / 16 % 16..value / 16 % 16 + 1] + hex_digits[value % 16..value % 16 + 1]
}

pure codepoint(character: Str) -> Int {
  let encoded = bytes.from_text(character)
  let first = encoded.byte_at(0) ?? 0
  if first < 128 {
    first
  } else if first < 224 {
    (first - 192) * 64 + (encoded.byte_at(1) ?? 128) - 128
  } else if first < 240 {
    (first - 224) * 4096 + ((encoded.byte_at(1) ?? 128) - 128) * 64 + (encoded.byte_at(2) ?? 128) - 128
  } else {
    (first - 240) * 262144 + ((encoded.byte_at(1) ?? 128) - 128) * 4096 + ((encoded.byte_at(2) ?? 128) - 128) * 64
      + (encoded.byte_at(3) ?? 128) - 128
  }
}

pure escaped(character: Str) -> Str {
  if character == "\"" {
    "\\\""
  } else if character == "\\" {
    "\\\\"
  } else if character == "\n" {
    "\\n"
  } else if character == "\r" {
    "\\r"
  } else if character == "\t" {
    "\\t"
  } else {
    let value = codepoint(character)
    if value == 8 {
      "\\b"
    } else if value == 12 {
      "\\f"
    } else if value < 65536 {
      "\\u" + hex4(value)
    } else {
      let high = 55296 + (value - 65536) / 1024
      let low = 56320 + (value - 65536) % 1024
      "\\u" + hex4(high) + "\\u" + hex4(low)
    }
  }
}

## Render a string like Python with ensure_ascii.
export pure string(text: Str) -> Str {
  return "\"" + text + "\"" unless needs_escape.matches(text)
  var result = "\""
  for character in text {
    result += if needs_escape.matches(character) { escaped(character) } else { character }
  }

  result + "\""
}

## Render an optional string.
export pure optional(text: Str?) -> Str {
  if text == null { "null" } else { string(text) }
}

pure pad(level: Int) -> Str {
  var result = ""
  for _ in range(level * 2) {
    result += " "
  }

  result
}

## Render an array of rendered values whose members sit one level below `level`.
export pure array(level: Int, items: List[Str]) -> Str {
  return "[]" when items.is_empty()
  let inner = pad(level + 1)
  "[\n" + [inner + item for item in items].join(",\n") + "\n" + pad(level) + "]"
}

## Render an array of strings.
export pure strings(level: Int, items: List[Str]) -> Str {
  array(level, [string(item) for item in items])
}

## Render an object with members in the order given.
export pure object(level: Int, members: List[Member]) -> Str {
  return "{}" when members.is_empty()
  let inner = pad(level + 1)
  "{\n" + [inner + string(item.key) + ": " + item.value for item in members].join(",\n") + "\n" + pad(level) + "}"
}

## Render a JSON value with sorted object keys and two-space indentation.
export pure sorted_value(raw: Any, level: Int) -> Result[Str, Error] {
  if let Ok(fields) = raw.require(Map[Str, Any]) {
    var members: List[Member] = []
    for key in fields.keys() |> sort() |> collect() {
      members = [@members, Member(key:, value: sorted_value(fields.get(key)?, level + 1)?)]
    }
    return Ok(object(level, members))
  }
  if let Ok(items) = raw.require(List[Any]) {
    var rendered = []
    for item in items { rendered = [@rendered, sorted_value(item, level + 1)?] }
    return Ok(array(level, rendered))
  }
  if let Ok(text) = raw.require(Str) { return Ok(string(text)) }
  codec.encode("json", raw)
}
