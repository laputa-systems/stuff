##! Pure helpers and watch selections for the development server.

const env_prefix = rx"^(RIVET_|S3_|R2_S3_|AWS_|ORANGE_|APPLICATION_EVENTS_|STUFF_COORDINATOR_|STUFF_S3_)"

## Tree and selected-file targets watched by development.
export type WatchTargets = {trees: List[Path], files: List[Path]}

pure ascii_digit(code: Int) -> Int? {
  if code >= 48 and code <= 57 {
    code - 48
  } else if code >= 97 and code <= 122 {
    code - 87
  } else if code >= 65 and code <= 90 {
    code - 55
  } else {
    null
  }
}

pure parse_radix(text: Str, radix: Int) -> Int? {
  return null when text == ""
  var value = 0
  for character in text {
    let encoded = bytes.from_text(character)
    let code = if encoded.len() == 1 { encoded.byte_at(0) ?? 0 } else { 0 }
    guard let digit = ascii_digit(code) else { return null }
    return null when digit >= radix
    value = value * radix + digit
    return null when value > 65535
  }

  value
}

pure decimal_syntax(text: Str) -> Bool {
  return false when text == ""
  let encoded = bytes.from_text(text)
  var index = 0
  let length = encoded.len()
  if encoded.byte_at(index) == 43 or encoded.byte_at(index) == 45 {
    index += 1
  }
  var digits = 0
  var fraction = false
  while index < length {
    guard let code = encoded.byte_at(index) else { break }
    if code >= 48 and code <= 57 {
      digits += 1
      index += 1
    } else if code == 46 and !fraction {
      fraction = true
      index += 1
    } else {
      break
    }
  }
  return false when digits == 0
  if index < length and (encoded.byte_at(index) == 101 or encoded.byte_at(index) == 69) {
    index += 1
    if index < length and (encoded.byte_at(index) == 43 or encoded.byte_at(index) == 45) {
      index += 1
    }
    var exponent_digits = 0
    while index < length {
      guard let code = encoded.byte_at(index) else { break }
      if code >= 48 and code <= 57 {
        exponent_digits += 1
        index += 1
      } else {
        break
      }
    }
    return false when exponent_digits == 0
  }

  index == length
}

## Convert a PORT environment value using JavaScript Number integer semantics.
export pure port_value(raw: Str) -> Int? {
  let text = raw.trim()
  return 0 when text == ""
  let unsigned = !text.starts_with("+") and !text.starts_with("-")
  if unsigned and text.byte_len() >= 2 {
    let prefix = text[0..2].lower()
    return parse_radix(text[2..], 16) when prefix == "0x"
    return parse_radix(text[2..], 8) when prefix == "0o"
    return parse_radix(text[2..], 2) when prefix == "0b"
  }
  return null unless decimal_syntax(text)
  let parsed = text.parse_float()
  if let Err(_) = parsed {
    return null
  }
  let value_float = parsed?
  let rounded = try { value_float.floor()? }
  if let Err(_) = rounded {
    return null
  }
  let value = rounded?
  return null when value < 0 or value > 65535
  return null when value.float() != value_float

  value
}

## Read cryptographically random bytes encoded as lowercase hexadecimal.
export proc random_hex(byte_count: Int) -> Result[Str, Error] {
  let descriptor = unix.open_fd(p"/dev/urandom")?
  var remaining = byte_count
  let chunks: List[Bytes] = collect {
    while remaining > 0 {
      let chunk = unix.read_fd(descriptor, remaining)?
      if chunk.is_empty() {
        let _ = unix.close_fd(descriptor)?
        fail "unexpected end of /dev/urandom"
      }
      yield chunk
      remaining -= chunk.len()
    }
  }
  let _ = unix.close_fd(descriptor)?
  Ok(bytes.concat(chunks).hex())
}

## Create one unique scratch directory under the repository's `.work/tmp`.
export proc create_dev_root(scratch: Path) -> Result[Path, Error] {
  for _ in range(16) {
    let suffix = random_hex(4)?
    let candidate = fp"{scratch}/stuff-dev-{suffix}"
    let attempt = try { candidate.mkdir()? }
    if let Ok(_) = attempt {
      return Ok(candidate)
    }
  }

  fail "could not create development directory"
}

## Copy the process environment, replacing TMPDIR and dropping development secrets.
export proc build_environment(scratch: Path) -> Result[Map[Str, Bytes], Error] {
  var environment: Map[Str, Bytes] = {}
  for entry in env.entries()? {
    if let Ok(name) = entry.name.utf8() {
      continue when name == "GATEWAY_SECRET" or env_prefix.matches(name)
      environment = environment.set(name, entry.value)
    }
  }
  environment = environment.set("TMPDIR", scratch.bytes())
  Ok(environment)
}

## Select the recursive trees and named files that trigger development rebuilds.
export proc watch_targets(repository: Path, worker: Path) -> Result[WatchTargets, Error] {
  var trees = []
  var files = []
  for crate in fs.children(fp"{repository}/crates")? {
    let directory = crate.path
    for name in ["src", "assets"] {
      let source = fp"{directory}/{name}"
      if source.exists() {
        trees += [source]
      }
    }
    let cargo = fp"{directory}/Cargo.toml"
    if cargo.exists() {
      files += [cargo, fp"{directory}/build.rs"]
    }
  }
  files += [
    fp"{worker}/entry.ts",
    fp"{worker}/orange.jsonc",
    fp"{worker}/tsconfig.json",
  ]
  trees += [fp"{worker}/scripts"]
  files += [fp"{repository}/Cargo.toml", fp"{repository}/Cargo.lock"]
  Ok({trees: trees, files: files})
}
