##! Python 3 compatibility ranges shared by the project and lockfile checks.

use pins

## The oldest Python 3 minor a fleet project may support, which is also the one fleet tooling runs on.
export const floor = "3.15"

## The floor as Ruff's target-version names it.
export pure ruff_target() -> Str { "py" + floor.replace(".", with: "") }

type Bound = {version: Str, inclusive: Bool}

type Range = {lower: Bound?, upper: Bound?}

## Whether any constraint sets a lower bound at or above the fleet floor.
export pure has_floor(value: Str) -> Bool {
  for part in value.split(",") {
    let hit = rx"(?u)^(?:>=|>|~=|==)\s*([0-9]+(?:\.[0-9]+){0,2})(?:\.\*)?$".captures(part.trim())
    return true unless hit.is_empty() or pins.older(hit[1], floor)
  }

  false
}

## Preserve the project's other constraints when replacing a numeric lower bound.
export pure update(value: Str?) -> Str {
  guard let text = value else { return f">={floor}" }
  return text when has_floor(text)
  let parts = text.split(",")
  for i, part in parts {
    if rx"(?u)^>=?\s*[0-9]+(?:\.[0-9]+){1,2}$".matches(part.trim()) {
      return [@parts[..i], f">={floor}", @parts[i + 1..]].join(",")
    }
  }

  if text.trim() == "" { f">={floor}" } else { f">={floor},{text}" }
}

pure number(text: Str) -> Str {
  let stripped = rx"^0+".replace(text, with: "")
  if stripped == "" { "0" } else { stripped }
}

pure successor(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text[end - 1..end] == "9" { end -= 1 }
  let zeros = ["0" for _ in range(text.byte_len() - end)].join("")
  return "1" + zeros when end == 0
  let digit = text[end - 1..end] as Int
  text[..end - 1] + f"{digit + 1}" + zeros
}

pure bounds(value: Str) -> Range? {
  var lower: Bound? = null
  var upper: Bound? = null
  for part in value.split(",") {
    let hit = rx"(?u)^(>=|>|<=|<|==)\s*(3\.[0-9]+(?:\.[0-9]+)?)(\.\*)?$".captures(part.trim())
    return null when hit.is_empty()
    let op = hit[1]
    let wildcard = part.trim().ends_with(".*")
    return null when wildcard != (op == "==")
    let parts = hit[2].split(".")
    let minor = number(parts[1])
    let patch = if parts.len() == 3 { number(parts[2]) } else { "0" }
    let version = f"3.{minor}.{patch}"
    if wildcard or op.starts_with(">") {
      let inclusive = op != ">"
      if lower == null or pins.older(lower.version, version) or (lower.version == version and (wildcard or ! inclusive)) {
        lower = Bound(version:, inclusive:)
      }
    }

    if wildcard or op.starts_with("<") {
      let limit = if ! wildcard {
        version
      } else if parts.len() == 2 {
        f"3.{successor(minor)}.0"
      } else {
        f"3.{minor}.{successor(patch)}"
      }
      let inclusive = op == "<="
      if upper == null or pins.older(limit, upper.version) or (upper.version == limit and ! inclusive) {
        upper = Bound(version: limit, inclusive:)
      }
    }
  }

  Range(lower:, upper:)
}

## A single incompatible ceiling rules out every interpreter at or above the floor.
export pure below_floor(value: Str) -> Bool {
  for part in value.split(",") {
    let clause = part.trim()
    let exact = rx"(?u)^==\s*(3\.[0-9]+(?:\.[0-9]+)?)$".captures(clause)
    if ! exact.is_empty() { return true when pins.older(exact[1], floor) }
    let compatible = rx"(?u)^~=\s*(3\.[0-9]+)\.[0-9]+$".captures(clause)
    let limit = if compatible.is_empty() { clause } else { f"=={compatible[1]}.*" }
    guard let parsed = bounds(limit) else { continue }
    guard let upper = parsed.upper else { continue }
    return true when pins.older(upper.version, floor) or (! upper.inclusive and ! pins.older(floor, upper.version))
  }

  false
}

## Opaque constraints match only when unchanged.
export pure same(left: Str, right: Str) -> Bool {
  return true when left == right
  guard let range_left = bounds(left) else { return false }
  range_left == bounds(right)
}
