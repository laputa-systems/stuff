##! Pure helpers and watch selections for the development server.

const env_prefix = rx"^(RIVET_|S3_|R2_S3_|AWS_|ORANGE_|APPLICATION_EVENTS_|STUFF_COORDINATOR_|STUFF_S3_)"

## Tree and selected-file targets watched by development.
export type WatchTargets = {trees: List[Path], files: List[Path]}

## Identity of one owned child process group leader.
export type ChildRecord = {
  pid: Int,
  parent_pid: Int,
  group: Int,
  session: Int,
  start_ticks: Int,
}

## Confirmed child groups and those with live members.
export type ChildCheck = {groups: List[Int], live_groups: List[Int]}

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

## Create one unique private scratch directory under the repository's `.work/tmp`.
export proc create_dev_root(scratch: Path) -> Result[FsRoot, Error] {
  fs.tempdir_in(scratch)
}

## Bounded exponential delay between watch stream failures.
export pure watch_retry_delay(failures: Int) -> Duration {
  var delay = 100ms
  var stages = 1
  while stages < failures and delay < 2s {
    delay = delay * 2
    stages += 1
  }
  if delay > 2s { 2s } else { delay }
}

## Keep previously selected watch targets and append newly discovered ones.
export pure merge_watch_targets(previous: WatchTargets, fresh: WatchTargets) -> WatchTargets {
  var trees = previous.trees
  for tree in fresh.trees {
    if !(tree in trees) {
      trees += [tree]
    }
  }
  var files = previous.files
  for file in fresh.files {
    if !(file in files) {
      files += [file]
    }
  }
  WatchTargets(trees:, files:)
}

pure record_uint(text: Str) -> Int? {
  if let Ok(value) = text.parse_uint() {
    value
  } else {
    null
  }
}

## Serialize one child identity record.
export pure render_child_record(record: ChildRecord) -> Str {
  f"{record.pid} {record.parent_pid} {record.group} {record.session} {record.start_ticks}\n"
}

## Parse one child identity record, rejecting malformed or non-leader data.
export pure parse_child_record(text: Str) -> ChildRecord? {
  let parts = text.trim().split(" ")
  return null unless parts.len() == 5
  guard let pid = record_uint(parts[0]) else { return null }
  guard let parent_pid = record_uint(parts[1]) else { return null }
  guard let group = record_uint(parts[2]) else { return null }
  guard let session = record_uint(parts[3]) else { return null }
  guard let start_ticks = record_uint(parts[4]) else { return null }
  return null when pid == 0 or parent_pid == 0 or session == 0 or group != pid
  ChildRecord(pid:, parent_pid:, group:, session:, start_ticks:)
}

## Record the live identity of a spawned direct child and its process group.
export proc child_record(pid: Int) -> Result[ChildRecord, Error] {
  let current = process.current_pid()?
  let current_session = process.session_id(0)?
  for entry in process.list()? {
    if entry.pid == pid {
      guard let group = entry.pgrp else { fail "child has no process group" }
      guard let session = entry.session else { fail "child has no session" }
      guard let start_ticks = entry.start_ticks else { fail "child has no start time" }
      fail "child is not a direct process group leader" unless entry.parent_pid == current and group == pid and session == current_session
      return Ok(ChildRecord(
        pid:,
        parent_pid: current,
        group:,
        session:,
        start_ticks:,
      ))
    }
  }
  fail f"child process {pid} is not running"
}

## Confirm records still name this process's direct child group leaders.
export proc inspect_child_records(records: List[ChildRecord]) -> Result[ChildCheck, Error] {
  let current = process.current_pid()?
  let current_session = process.session_id(0)?
  var groups = []
  for record in records {
    continue unless record.parent_pid == current and record.group == record.pid and record.session == current_session
    continue when record.group in groups
    var confirmed = false
    for entry in process.list()? {
      if entry.pid == record.pid and entry.parent_pid == current {
        if let group = entry.pgrp {
          if let session = entry.session {
            if let start_ticks = entry.start_ticks {
              if group == record.group and session == record.session and start_ticks == record.start_ticks {
                confirmed = true
              }
            }
          }
        }
      }
    }
    if confirmed {
      groups += [record.group]
    }
  }
  let live = live_members(groups)?
  Ok(ChildCheck(groups:, live_groups: live))
}

pure process_is_live(status: Str) -> Bool {
  !(status in ["Z", "X", "x"])
}

## Process groups among these that still have a live member.
export proc live_members(groups: List[Int]) -> Result[List[Int], Error] {
  var live = []
  return Ok(live) when groups.is_empty()
  for entry in process.list()? {
    if let group = entry.pgrp {
      if group in groups and process_is_live(entry.status) and !(group in live) {
        live += [group]
      }
    }
  }
  Ok(live)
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
