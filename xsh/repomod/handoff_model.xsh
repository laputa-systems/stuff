##! Release identities and resolved consumer pins.
type Object = Map[Str, Any]

## A Cargo package with its registry index, absent for crates.io.
export type CrateSource = {name: Str, index: Str?}

## The repository and its published package and tool identities.
export type Producer = {
  repository: Str,
  packages: Map[Str, Str],
  publishes_to_crates_io: Bool,
  tools: Map[Str, Object],
}

## Pins observed in a consumer checkout.
export type Pins = {crates: List[CrateSource], kinds: Set[Str]}

## Verified metadata for one release attachment.
export type ReleaseAsset = {name: Str, size: Int, sha256: Str}

## A resolved version from the requested registry.
export type CrateVersion = {source: CrateSource, version: Str}

## The release inputs required by the selected consumers.
export type Handoff = {
  producer: Producer,
  revision: Str,
  assets: Map[Str, ReleaseAsset]?,
  crate_versions: List[CrateVersion],
  package_versions: Map[Str, Str],
  archive_sha256: Str?,
}
