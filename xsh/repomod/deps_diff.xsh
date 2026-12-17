##! Version direction for dependency inventory diffs.

use scalar

# Unicode 17 decimal sets each contain ten consecutive scalars.
const zeros = [
  1632,
  1776,
  1984,
  2406,
  2534,
  2662,
  2790,
  2918,
  3046,
  3174,
  3302,
  3430,
  3558,
  3664,
  3792,
  3872,
  4160,
  4240,
  6112,
  6160,
  6470,
  6608,
  6784,
  6800,
  6992,
  7088,
  7232,
  7248,
  42528,
  43216,
  43264,
  43472,
  43504,
  43600,
  44016,
  65296,
  66720,
  68912,
  68928,
  69734,
  69872,
  69942,
  70096,
  70384,
  70736,
  70864,
  71248,
  71360,
  71376,
  71386,
  71472,
  71904,
  72016,
  72688,
  72784,
  73040,
  73120,
  73184,
  73552,
  90416,
  92768,
  92864,
  93008,
  93552,
  118000,
  120782,
  120792,
  120802,
  120812,
  120822,
  123200,
  123632,
  124144,
  124401,
  125264,
  130032,
]

const nondecimal = rx"(?u)[²³¹፩-፱᧚⁰⁴-⁹₀-₉①-⑨⑴-⑼⒈-⒐⓪⓵-⓽⓿❶-❾➀-➈➊-➒𐩀-𐩃𐹠-𐹨𑁒-𑁚🄀-🄊]"

# PEP 440 numbers are unbounded, so compare normalized digit strings.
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

pure cmp_release(a: List[Str], b: List[Str], padded: Bool) -> Int {
  let length = if a.len() > b.len() { a.len() } else { b.len() }
  for index in range(length) {
    return -1 when ! padded and index >= a.len()
    return 1 when ! padded and index >= b.len()
    let left = if index < a.len() { a[index] } else { "0" }
    let right = if index < b.len() { b[index] } else { "0" }
    let comparison = cmp_number(left, right)
    return comparison when comparison != 0
  }

  0
}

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

pure pep(value: Str) -> Version? {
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
  {
    epoch: groups[1],
    release: groups[2].split("."),
    pre_rank,
    pre: groups[4],
    post_rank: if post_kind { 1 } else { 0 },
    post,
    dev_rank: if dev_kind { 0 } else { 1 },
    dev: groups[9],
    local,
  }
}

pure local_compare(a: List[Str], b: List[Str]) -> Int {
  let length = if a.len() > b.len() { a.len() } else { b.len() }
  for index in range(length) {
    return -1 when index >= a.len()
    return 1 when index >= b.len()
    let left = a[index]
    let right = b[index]
    let left_numeric = rx"^[0-9]+$".matches(left)
    let right_numeric = rx"^[0-9]+$".matches(right)
    if left_numeric and right_numeric {
      let order = cmp_number(left, right)
      return order when order != 0
    } else if left_numeric != right_numeric {
      return if left_numeric { 1 } else { -1 }
    } else if left != right {
      return if left < right { -1 } else { 1 }
    }
  }

  0
}

pure pep_compare(a: Version, b: Version) -> Int {
  let epoch = cmp_number(a.epoch, b.epoch)
  return epoch when epoch != 0
  let release = cmp_release(a.release, b.release, true)
  return release when release != 0
  return if a.pre_rank < b.pre_rank { -1 } else { 1 } when a.pre_rank != b.pre_rank
  let pre = cmp_number(a.pre, b.pre)
  return pre when pre != 0
  return if a.post_rank < b.post_rank { -1 } else { 1 } when a.post_rank != b.post_rank
  let post = cmp_number(a.post, b.post)
  return post when post != 0
  return if a.dev_rank < b.dev_rank { -1 } else { 1 } when a.dev_rank != b.dev_rank
  let dev = cmp_number(a.dev, b.dev)
  return dev when dev != 0
  local_compare(a.local, b.local)
}

pure numeric(value: Str) -> Result[List[Str]] {
  let source = rx"^v?V?".replace(value.trim(), with: "")
  var result = []
  for piece in source.split(".") {
    var ascii = ""
    var digits = ""
    for char in piece {
      if rx"[0-9]".matches(char) {
        ascii += char
      } else if ! nondecimal.matches(char) {
        let code = scalar.codepoint(char)
        let matches = [z for z in zeros if code >= z and code < z + 10]
        break when matches.is_empty()
        ascii += f"{code - matches[0]}"
      }

      digits += char
    }

    break when digits == ""
    fail f"invalid literal for int() with base 10: '{digits}'" when nondecimal.matches(digits)
    result = [@result, ascii]
  }

  Ok(result)
}

## Return the Python diff direction for two versions.
export pure direction(old: Str, new: Str, ecosystem: Str) -> Result[Str, Error] {
  var order = 0
  if ecosystem == "pypi" {
    guard let left = pep(old) else { return Ok("changed") }
    guard let right = pep(new) else { return Ok("changed") }
    order = pep_compare(left, right)
  } else {
    let left = numeric(old)?
    let right = numeric(new)?
    return Ok("changed") when left.is_empty() or right.is_empty()
    order = cmp_release(left, right, false)
  }

  Ok(if order < 0 { "upgrade" } else if order > 0 { "downgrade" } else { "changed" })
}
