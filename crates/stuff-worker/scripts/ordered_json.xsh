##! Ordered JSON rendering that matches JavaScript JSON.stringify.

const hex_digits = "0123456789abcdef"

## One member of an ordered JSON object whose value is already rendered.
export type Member = {key: Str, value: Str}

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

pure hex4(value: Int) -> Str {
  hex_digits[value / 4096 % 16..value / 4096 % 16 + 1] + hex_digits[value / 256 % 16..value / 256 % 16 + 1]
    + hex_digits[value / 16 % 16..value / 16 % 16 + 1] + hex_digits[value % 16..value % 16 + 1]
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
  } else if character == "\u{8}" {
    "\\b"
  } else if character == "\u{c}" {
    "\\f"
  } else {
    let value = codepoint(character)
    if value < 32 {
      "\\u" + hex4(value)
    } else {
      character
    }
  }
}

## Quote and escape text like JavaScript JSON.stringify.
export pure string(text: Str) -> Str {
  var result = "\""
  for character in text {
    result += escaped(character)
  }

  result + "\""
}

## Render a Boolean as JSON text.
export pure boolean(value: Bool) -> Str {
  if value {
    "true"
  } else {
    "false"
  }
}

## Render an integer as JSON text.
export pure integer(value: Int) -> Str {
  f"{value}"
}

pure pad(level: Int) -> Str {
  var result = ""
  for _ in range(level * 2) {
    result += " "
  }

  result
}

## Render an array of rendered values with no whitespace.
export pure compact_array(items: List[Str]) -> Str {
  "[" + items.join(",") + "]"
}

## Render an object of rendered members with no whitespace, in member order.
export pure compact_object(members: List[Member]) -> Str {
  "{" + [string(item.key) + ":" + item.value for item in members].join(",") + "}"
}

## Replace one member's rendered value or append it at the end.
export pure set_member(members: List[Member], key: Str, value: Str) -> List[Member] {
  var found = false
  let result: List[Member] = collect {
    for item in members {
      if item.key == key {
        yield Member(key:, value:)
        found = true
      } else {
        yield item
      }
    }

    yield Member(key:, value:) unless found
  }

  result
}

## Render an array of rendered values with two-space indentation at the given depth.
export pure pretty_array(level: Int, items: List[Str]) -> Str {
  return "[]" when items.is_empty()
  let inner = pad(level + 1)
  "[\n" + [inner + item for item in items].join(",\n") + "\n" + pad(level) + "]"
}

## Render an object of rendered members with two-space indentation at the given depth.
export pure pretty_object(level: Int, members: List[Member]) -> Str {
  return "{}" when members.is_empty()
  let inner = pad(level + 1)
  "{\n" + [inner + string(item.key) + ": " + item.value for item in members].join(",\n") + "\n" + pad(level) + "}"
}
