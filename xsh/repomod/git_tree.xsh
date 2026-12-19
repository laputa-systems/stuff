##! Read committed Git trees and blob contents without lazy fetching.

use diagnostic
use ownedpolicy

const object_id = rx"^[0-9a-f]{40}(?:[0-9a-f]{24})?$"

## A selected Git tree entry, its object kind (blob, symlink or gitlink) and whether its mode is 100755.
export type TreeEntry = {path: Str, object_id: Str, kind: Str, executable: Bool}

pure status_code(status: Status) -> Int {
  if status.signaled() { 0 - (status.signal_number() ?? 0) } else { status.exit_code() ?? 1 }
}

pure detail(status: Status, stderr: Bytes) -> Str {
  let message = diagnostic.lossy(stderr).trim()
  if message == "" { f"exit {status_code(status)}" } else { message }
}

## Resolve the origin default branch to a full commit object ID.
export proc default_commit(root: Path) [process, error] -> Result[Str, Error] {
  let result = try {
    run.capture --bytes --timeout=120s GIT_NO_LAZY_FETCH=1 git -C $root rev-parse --verify \
      "refs/remotes/origin/HEAD^{commit}"
  } ?? { fail f"git rev-parse failed: {.message}" }
  if ! result.status.ok { fail f"cannot resolve refs/remotes/origin/HEAD: {detail(result.status, result.stderr)}" }
  let value = diagnostic.lossy(result.stdout).trim()
  fail "git returned an invalid origin/HEAD object id" unless object_id.matches(value)
  Ok(value)
}

pure path_key(entry: TreeEntry) -> Str { entry.path }

## Parse NUL-delimited ls-tree records, skipping non-UTF-8 paths.
export pure parse_tree(data: Bytes) -> Result[List[TreeEntry], Error] {
  let entries: List[TreeEntry] = collect {
    for record in data.split(b"\0") {
      continue when record.is_empty()
      let tab = record.find(b"\t")
      fail "git ls-tree returned a record without a path" when tab == null
      let metadata = record[..tab].split(b" ")
      fail "git ls-tree returned invalid metadata" unless metadata.len() == 3
      guard let entry_path = record[tab + 1..].utf8() else { continue }
      let mode = diagnostic.lossy(metadata[0])
      let kind = if mode == "160000" {
        "gitlink"
      } else if mode == "120000" {
        "symlink"
      } else if metadata[1] == b"blob" {
        "blob"
      } else {
        ""
      }
      let id = diagnostic.lossy(metadata[2])
      fail "git ls-tree returned an invalid object id" unless object_id.matches(id)
      yield TreeEntry(path: entry_path, object_id: id, kind:, executable: mode == "100755") when kind != ""
    }
  }
  Ok(entries |> sort-by(path_key) |> collect())
}

## Read the recursive tree at a commit without fetching missing objects.
export proc tree_entries(root: Path, commit: Str) [process, error] -> Result[List[TreeEntry], Error] {
  let result = try {
    run.capture --bytes --timeout=120s GIT_NO_LAZY_FETCH=1 git -C $root ls-tree -r -z --full-tree $commit
  } ?? { fail f"git ls-tree failed: {.message}" }
  if ! result.status.ok { fail f"git ls-tree -r failed: {detail(result.status, result.stderr)}" }
  parse_tree(result.stdout)
}

## Decode an ordered cat-file batch response and reject malformed or missing objects.
export pure parse_batch(data: Bytes, requested: List[Str]) -> Result[Map[Str, Bytes], Error] {
  var contents: Map[Str, Bytes] = {}
  var offset = 0
  for id in requested {
    let newline = data.find(b"\n", start: offset)
    fail "git cat-file returned a truncated header" when newline == null
    let header = diagnostic.lossy(data[offset..newline])
    offset = newline + 1
    let fields = [item.text for item in rx"(?u)\S+".find(header)]
    if fields.len() == 2 and fields[1] == "missing" { fail f"missing Git object: {fields[0]}" }
    fail f"git cat-file returned an unexpected header: {header}" unless fields.len() == 3 and fields[0] == id and fields[1] == "blob"
    fail f"git cat-file returned an invalid size: {header}" unless rx"^[0-9]+$".matches(fields[2])
    let size = fields[2].parse_int() ?? -1
    fail f"git cat-file returned an invalid size: {header}" when size < 0
    fail f"git cat-file returned a truncated object: {id}" when size > data.len() - offset
    let contents_end = offset + size
    let content = data[offset..contents_end]
    offset = contents_end
    fail f"git cat-file returned a malformed object: {id}" unless data.byte_at(offset) == 10
    offset += 1
    contents = contents.set(id, content)
  }

  Ok(contents)
}

## Read each distinct blob in one cat-file batch without fetching missing objects.
export proc read_blobs(root: Path, object_ids: List[Str]) [process, error] -> Result[Map[Str, Bytes], Error] {
  let requested = set.from(object_ids) |> sort |> collect()
  return Ok({}) when requested.is_empty()
  for id in requested {
    guard object_id.matches(id) else {
      let shown = ownedpolicy.repr(id)
      fail f"invalid Git object id: {shown}"
    }
  }

  let request = bytes.from_text([id + "\n" for id in requested].join(""))
  let result = try { run.capture --bytes --timeout=120s GIT_NO_LAZY_FETCH=1 git -C $root cat-file --batch < $request } ?? {
    fail f"git cat-file failed: {.message}"
  }
  if ! result.status.ok { fail f"git cat-file --batch failed: {detail(result.status, result.stderr)}" }
  parse_batch(result.stdout, requested)
}

## Parse a cat-file --batch-check response into the sizes of the blobs that are present. An object
## that is missing, such as one a partial clone left on the remote, has no entry.
export pure parse_sizes(data: Bytes, requested: List[Str]) -> Result[Map[Str, Int], Error] {
  let lines = diagnostic.lossy(data).split("\n")
  fail "git cat-file returned a truncated size listing" unless lines.len() > requested.len()
  var sizes: Map[Str, Int] = {}
  for index, id in requested {
    let fields = [item.text for item in rx"(?u)\S+".find(lines[index])]
    fail f"git cat-file returned an unexpected size line: {lines[index]}" unless fields.len() >= 2 and fields[0] == id
    continue when fields.len() == 2 and fields[1] == "missing"
    fail f"git cat-file returned an unexpected size line: {lines[index]}" unless fields.len() == 3 and fields[1] == "blob"
    fail f"git cat-file returned an invalid size: {lines[index]}" unless rx"^[0-9]+$".matches(fields[2])
    sizes = sizes.set(id, fields[2].parse_int() ?? 0)
  }

  Ok(sizes)
}

## Fetch the given blobs a partial clone left on its remote, in one request. This only adds objects to
## the object store; it returns false when git reports the fetch failed, and the blobs then stay absent.
## A git that cannot be run, or that times out, is an error.
export proc fetch_blobs(root: Path, object_ids: List[Str]) [process, error] -> Result[Bool, Error] {
  let requested = set.from(object_ids) |> sort |> collect()
  return Ok(true) when requested.is_empty()
  for id in requested {
    guard object_id.matches(id) else {
      let shown = ownedpolicy.repr(id)
      fail f"invalid Git object id: {shown}"
    }
  }

  let request = bytes.from_text([id + "\n" for id in requested].join(""))
  let result = try {
    run.capture --bytes --timeout=300s GIT_TERMINAL_PROMPT=0 git -C $root fetch --quiet --no-tags \
      --no-write-fetch-head --no-auto-gc --filter=blob:none --stdin origin < $request
  } ?? {
    fail f"git fetch failed: {.message}"
  }
  Ok(result.status.ok)
}

## Read the size of each distinct present blob in one cat-file batch without fetching missing objects.
export proc blob_sizes(root: Path, object_ids: List[Str]) [process, error] -> Result[Map[Str, Int], Error] {
  let requested = set.from(object_ids) |> sort |> collect()
  return Ok({}) when requested.is_empty()
  for id in requested {
    guard object_id.matches(id) else {
      let shown = ownedpolicy.repr(id)
      fail f"invalid Git object id: {shown}"
    }
  }

  let request = bytes.from_text([id + "\n" for id in requested].join(""))
  let result = try {
    run.capture --bytes --timeout=120s GIT_NO_LAZY_FETCH=1 git -C $root cat-file --batch-check < $request
  } ?? {
    fail f"git cat-file failed: {.message}"
  }
  if ! result.status.ok { fail f"git cat-file --batch-check failed: {detail(result.status, result.stderr)}" }
  parse_sizes(result.stdout, requested)
}
