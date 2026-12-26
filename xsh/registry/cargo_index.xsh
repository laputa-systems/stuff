##! Cargo sparse index layout shared with read-only registry consumers.

## Match stuff-cargo-shard on already lowercased input. The caller validates names.
export pure shard_for_name(name: Str) -> Str? {
  let size = name.byte_len()
  if size != name.count_chars() { return null }
  if size == 0 { return "1" }
  if size <= 2 { return f"{size}/{name}" }
  if size == 3 { return f"3/{name[..1]}/{name}" }
  f"{name[..2]}/{name[2..4]}/{name}"
}
