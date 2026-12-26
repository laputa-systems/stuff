##! Offline preflight for a staged mirror generation against captured consumer locks.

## One checksum captured from an exact consumer source revision.
export type Pin = {consumer: Str, revision: Str, source: Str, file: Str, sha256: Str}
type Artifact = {file: Str, sha256: Str, bytes: Int}
type Catalog = {registry: Str, schemaVersion: Int, generation: Str, artifacts: List[Artifact]}

pure digest(text: Str) -> Bool {
  rx"^[0-9a-f]{64}$".matches(text)
}

pure filename(text: Str) -> Bool {
  rx"^[A-Za-z0-9][A-Za-z0-9._+-]*$".matches(text)
}

## Verify exactly the captured pins against both the catalog and staged packed bytes.
export proc verify(stage: Path, pins: List[Pin]) -> Result[Int, Error] {
  fail "no consumer pins supplied" when pins.is_empty()
  let catalog_path = stage / "catalog.json"
  fail "staged catalog is not a regular file" unless fs.stat(catalog_path, follow_symlinks: false)?.kind == "file"
  let catalog = codec.decode("json", catalog_path.read_text()?)?.require(Catalog)?
  fail "unsupported mirror catalog" unless catalog.registry == "mirror" and catalog.schemaVersion == 1 and catalog.generation != ""
  var seen: Map[Artifact] = {}
  for row in catalog.artifacts {
    fail f"duplicate mirror artifact {row.file}" when row.file in seen
    seen = seen.set(row.file, row)
  }
  var checked: Set[Str] = set.from([])
  for pin in pins {
    let from = f"{pin.consumer}@{pin.revision}:{pin.source}"
    fail f"invalid consumer pin: {from}" unless pin.consumer != "" and pin.source != "" and rx"^[0-9a-f]{40}$".matches(pin.revision) and filename(pin.file) and digest(pin.sha256)
    guard let row = seen.get(pin.file) else { fail f"{from}: staged catalog lacks {pin.file}" }
    fail f"{from}: {pin.file}: packed digest {row.sha256} does not match consumer lock {pin.sha256}" unless row.sha256 == pin.sha256
    continue when pin.file in checked
    let path = stage / pin.file
    let info = fs.stat(path, follow_symlinks: false)?
    fail f"{pin.file}: staged artifact is not a regular file" unless info.kind == "file"
    fail f"{pin.file}: staged artifact size does not match catalog" unless info.size == row.bytes
    fail f"{pin.file}: staged artifact digest does not match catalog" unless hash.sha256(path)?.hex() == pin.sha256
    checked = checked.add(pin.file)
  }

  Ok(checked.len())
}
