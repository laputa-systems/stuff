##! Ordered JSON rendering that matches JavaScript JSON.stringify.

## One member of an ordered JSON object whose value is already rendered.
export type Member = {key: Str, value: Str}

## Quote and escape text like JavaScript JSON.stringify.
export pure string(text: Str) -> Str {
  json.encode(text) ?? "\"\""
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

pure array_index(key: Str) -> Int? {
  return null when key == ""
  let encoded = bytes.from_text(key)
  return null when encoded.len() > 1 and encoded.byte_at(0) == 48
  return null when encoded.len() > 10
  var value = 0
  for code in encoded {
    return null when code < 48 or code > 57
    value = value * 10 + code - 48
    return null when value > 4294967294
  }

  value
}

## Apply JavaScript own-property order and last-value-wins assignment semantics.
export pure properties(entries: List[Member]) -> List[Member] {
  var unique: List[Member] = []
  for entry in entries {
    var found = false
    let replaced: List[Member] = collect {
      for existing in unique {
        if existing.key == entry.key {
          yield entry
          found = true
        } else {
          yield existing
        }
      }
    }
    unique = if found { replaced } else { [@unique, entry] }
  }

  var indexed: List[Member] = []
  var plain: List[Member] = []
  for item in unique {
    if array_index(item.key) != null {
      indexed += [item]
    } else {
      plain += [item]
    }
  }

  var ordered: List[Member] = []
  for item in indexed {
    let value = array_index(item.key) ?? 0
    var inserted = false
    let next: List[Member] = collect {
      for existing in ordered {
        if !inserted and value < (array_index(existing.key) ?? 0) {
          yield item
          yield existing
          inserted = true
        } else {
          yield existing
        }
      }
    }
    ordered = next
    if !inserted {
      ordered += [item]
    }
  }
  for item in plain {
    ordered += [item]
  }

  ordered
}

## Apply JavaScript property order to decoded object keys.
export pure ordered_keys(keys: List[Str]) -> List[Str] {
  [
    item.key
    for item in properties([Member(key:, value: "") for key in keys])
  ]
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
