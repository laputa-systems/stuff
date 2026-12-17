##! PEP 440 version ordering and requirement specifier matching.

type Version = {
  epoch: Str,
  release: List[Str],
  pre_rank: Int,
  pre: Str,
  post_rank: Int,
  post: Str,
  dev_rank: Int,
  dev: Str,
  local: List[Str],
}

pure number(value: Str) -> Str {
  let stripped = rx"^0+".replace(value, with: "")
  if stripped == "" { "0" } else { stripped }
}

pure cmp_number(a: Str, b: Str) -> Int {
  let left = number(a)
  let right = number(b)
  if left.byte_len() != right.byte_len() { return if left.byte_len() < right.byte_len() { -1 } else { 1 } }
  if left == right { 0 } else if left < right { -1 } else { 1 }
}

pure cmp_release(a: List[Str], b: List[Str]) -> Int {
  let length = if a.len() > b.len() { a.len() } else { b.len() }
  for index in range(length) {
    let left = if index < a.len() { a[index] } else { "0" }
    let right = if index < b.len() { b[index] } else { "0" }
    let comparison = cmp_number(left, right)
    return comparison when comparison != 0
  }

  0
}

pure parse(value: Str) -> Version? {
  let pattern = rx"^v?(?:([0-9]+)!)?([0-9]+(?:\.[0-9]+)*)(?:[-_.]?(a|b|c|rc|alpha|beta|pre|preview)[-_.]?([0-9]*))?(?:(?:-([0-9]+))|(?:[-_.]?(post|rev|r)[-_.]?([0-9]*)))?(?:[-_.]?(dev)[-_.]?([0-9]*))?(?:\+([a-z0-9]+(?:[-_.][a-z0-9]+)*))?$"
  let groups = pattern.captures(value.trim().lower())
  return null when groups.is_empty()
  let pre_kind = groups[3]
  let post_kind = groups[5] != "" or groups[6] != ""
  let dev_kind = groups[8] != ""
  let pre_rank = if pre_kind == "" {
    if ! post_kind and dev_kind { -1 } else { 3 }
  } else if pre_kind in ["a", "alpha"] {
    0
  } else if pre_kind in ["b", "beta"] {
    1
  } else {
    2
  }
  let post = if groups[5] != "" { groups[5] } else { groups[7] }
  let local = if groups[10] == "" { [] } else { rx"[-_]".replace(groups[10], with: ".").split(".") }
  Version(
    epoch: groups[1],
    release: groups[2].split("."),
    pre_rank:,
    pre: groups[4],
    post_rank: if post_kind {
      1
    } else {
      0
    },
    post:,
    dev_rank: if dev_kind {
      0
    } else {
      1
    },
    dev: groups[9],
    local:,
  )
}

## Numeric release components without epoch, pre-release or local labels.
export pure release(value: Str) -> List[Str]? {
  guard let parsed = parse(value) else { return null }
  [number(piece) for piece in parsed.release]
}

pure compare_local(a: List[Str], b: List[Str]) -> Int {
  let length = if a.len() > b.len() { a.len() } else { b.len() }
  for index in range(length) {
    return -1 when index >= a.len()
    return 1 when index >= b.len()
    let left = a[index]
    let right = b[index]
    let left_numeric = rx"^[0-9]+$".matches(left)
    let right_numeric = rx"^[0-9]+$".matches(right)
    if left_numeric and right_numeric {
      let comparison = cmp_number(left, right)
      return comparison when comparison != 0
    } else if left_numeric != right_numeric {
      return if left_numeric { 1 } else { -1 }
    } else if left != right {
      return if left < right { -1 } else { 1 }
    }
  }

  0
}

pure compare(a: Version, b: Version) -> Int {
  let epoch = cmp_number(a.epoch, b.epoch)
  return epoch when epoch != 0
  let order_release = cmp_release(a.release, b.release)
  return order_release when order_release != 0
  return if a.pre_rank < b.pre_rank { -1 } else { 1 } when a.pre_rank != b.pre_rank
  let pre = cmp_number(a.pre, b.pre)
  return pre when pre != 0
  return if a.post_rank < b.post_rank { -1 } else { 1 } when a.post_rank != b.post_rank
  let post = cmp_number(a.post, b.post)
  return post when post != 0
  return if a.dev_rank < b.dev_rank { -1 } else { 1 } when a.dev_rank != b.dev_rank
  let dev = cmp_number(a.dev, b.dev)
  return dev when dev != 0
  compare_local(a.local, b.local)
}

## Compare PEP 440 versions; return null if either version is invalid.
export pure order(left: Str, right: Str) -> Int? {
  let a = parse(left)
  let b = parse(right)
  if a == null or b == null { null } else { compare(a, b) }
}

pure public(v: Version) -> Version {
  Version(
    epoch: v.epoch,
    release: v.release,
    pre_rank: v.pre_rank,
    pre: v.pre,
    post_rank: v.post_rank,
    post: v.post,
    dev_rank: v.dev_rank,
    dev: v.dev,
    local: [],
  )
}

pure prefix_match(actual: Version, wanted: Version, count: Int) -> Bool {
  return false when cmp_number(actual.epoch, wanted.epoch) != 0
  for index in range(count) {
    let left = if index < actual.release.len() { actual.release[index] } else { "0" }
    let right = if index < wanted.release.len() { wanted.release[index] } else { "0" }
    return false when cmp_number(left, right) != 0
  }

  true
}

## Test a version against a comma-separated set of PEP 440 specifiers.
export pure satisfies(version: Str, specifier: Str) -> Result[Bool, Error] {
  let parsed_version = parse(version)
  for raw in specifier.split(",") {
    let item = raw.trim()
    continue when item == ""
    let expression = rx"^(===|~=|==|!=|<=|>=|<|>)\s*([^\s,]+)$"
    let groups = expression.captures(item)
    fail "invalid version specifier" when groups.is_empty()
    let operator = groups[1]
    let text = groups[2]
    if operator == "===" {
      return Ok(false) unless version.lower() == text.lower()
      continue
    }

    guard let actual = parsed_version else { return Ok(false) }
    let wildcard = text.ends_with(".*")
    fail "invalid version specifier" when wildcard and ! (operator in ["==", "!="])
    let expected = parse(if wildcard { text[..text.count_chars() - 2] } else { text })
    fail "invalid version specifier" when expected == null
    if wildcard {
      let same = prefix_match(actual, expected, expected.release.len())
      return Ok(false) when (operator == "==" and ! same) or (operator == "!=" and same)
      continue
    }

    let compare_actual = if expected.local.is_empty() { public(actual) } else { actual }
    let relation = compare(compare_actual, expected)
    let same_base = cmp_number(actual.epoch, expected.epoch) == 0 and cmp_release(actual.release, expected.release) == 0 and expected.pre_rank == 3 and expected.post_rank == 0 and expected.dev_rank == 1
    let accepted = if operator == "==" {
      relation == 0
    } else if operator == "!=" {
      relation != 0
    } else if operator == ">=" {
      relation >= 0
    } else if operator == "<=" {
      relation <= 0
    } else if operator == "~=" {
      relation >= 0 and expected.release.len() >= 2 and prefix_match(actual, expected, expected.release.len() - 1)
    } else if operator == ">" {
      relation > 0 and ! (same_base and actual.post_rank > 0) and ! (same_base and ! actual.local.is_empty())
    } else {
      relation < 0 and ! (same_base and (actual.pre_rank < 3 or actual.dev_rank == 0))
    }
    return Ok(false) unless accepted
  }

  Ok(true)
}

## Validate a single PEP 440 version specifier.
export pure valid_specifier(operator: Str, text: Str) -> Bool {
  return text != "" and ! rx"[\s;,)]".matches(text) when operator == "==="
  let wildcard = text.ends_with(".*")
  return false when wildcard and ! (operator in ["==", "!="])
  let core = if wildcard { text[..text.count_chars() - 2] } else { text }
  let parsed = parse(core)
  return false when parsed == null
  if wildcard and (parsed.pre_rank != 3 or parsed.post_rank != 0 or parsed.dev_rank != 1 or ! parsed.local.is_empty()) {
    return false
  }

  return false when operator == "~=" and parsed.release.len() < 2
  return false when ! (operator in ["==", "!="]) and ! parsed.local.is_empty()
  true
}

## Whether a version follows PEP 440.
export pure valid(value: Str) -> Bool { parse(value) != null }

## PEP 440 spelling used for mirror keys, preserving the declared release length.
export pure canonical(value: Str) -> Str? {
  guard let v = parse(value) else { return null }
  let epoch = number(v.epoch)
  var result = if epoch == "0" { "" } else { epoch + "!" }
  result += [number(part) for part in v.release].join(".")
  if v.pre_rank >= 0 and v.pre_rank < 3 { result += ["a", "b", "rc"][v.pre_rank] + number(v.pre) }
  if v.post_rank == 1 { result += ".post" + number(v.post) }
  if v.dev_rank == 0 { result += ".dev" + number(v.dev) }
  if ! v.local.is_empty() {
    result += "+" + [if rx"^[0-9]+$".matches(part) { number(part) } else { part } for part in v.local].join(".")
  }

  result
}
