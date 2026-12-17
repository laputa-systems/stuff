##! Lossless Alpine mirror manifest metadata and consumer URLs.

type Object = Map[Str, Any]

type PackageRank = {a_arch: Str, b_name: Str, c_version: Str, d_repository: Str, e_url: Str, f_sha256: Str}

## One exact Alpine package pin.
export type Pin = {name: Str, version: Str}

## One package artifact in a mirror generation.
export type Package = {arch: Str, name: Str, version: Str, repository: Str, url: Str, sha256: Str}

## The complete parsed Alpine mirror manifest.
export type Manifest = {branch: Str, key: Str, packages: List[Package]}

## A mirror repository with its manifest and public-key digest.
export type AlpineRepository = {base: Str, manifest: Manifest, key_sha256: Str}

## Supported package architectures in reporting order.
export const ARCHES = ["x86_64", "aarch64"]

## Published repository sections.
export const REPOSITORIES = ["main", "community"]

## Package signing key directory on consumer images.
export const KEYS_DIRECTORY = "/etc/apk/keys"

pure field(row: Object, key: Str) -> Any { row.get(key) ?? null }

pure keys(row: Object) -> List[Str] { row.keys() |> sort |> collect() }

pure package_rank(item: Package) -> PackageRank {
  PackageRank(
    a_arch: item.arch,
    b_name: item.name,
    c_version: item.version,
    d_repository: item.repository,
    e_url: item.url,
    f_sha256: item.sha256,
  )
}

## Render one exact pin as apk expects it.
export pure pin_text(pin: Pin) -> Str { f"{pin.name}={pin.version}" }

## Return the artifact filename for a package.
export pure file_name(package: Package) -> Str { f"{package.name}-{package.version}.apk" }

## Return the signing key's basename.
export pure key_name(manifest: Manifest) -> Str { manifest.key.split("/")[-1] }

## Index served architectures by `name=version`.
export pure served(manifest: Manifest) -> Map[Str, List[Str]] {
  var result: Map[Str, List[Str]] = {}
  for package in manifest.packages {
    let pin = pin_text(Pin(name: package.name, version: package.version))
    let old = result.get(pin) ?? []
    if package.arch not in old { result = result.set(pin, [@old, package.arch]) }
  }

  result
}

## Return missing architectures in the fleet's configured order.
export pure missing_arches(manifest: Manifest, pin: Pin) -> List[Str] {
  let available = served(manifest).get(pin_text(pin)) ?? []
  [arch for arch in ARCHES if arch not in available]
}

## Return the public key URL for a repository.
export pure key_url(repository: AlpineRepository) -> Str { f"{repository.base}keys/{key_name(repository.manifest)}" }

## Return the public key destination in consumer images.
export pure key_destination(repository: AlpineRepository) -> Str { f"{KEYS_DIRECTORY}/{key_name(repository.manifest)}" }

## Return the two published repository URLs.
export pure repository_urls(repository: AlpineRepository) -> List[Str] {
  [f"{repository.base}{repository.manifest.branch}/{name}" for name in REPOSITORIES]
}

## Return the URL where a package is served by the mirror.
export pure package_url(repository: AlpineRepository, package: Package) -> Str {
  f"{repository.base}{repository.manifest.branch}/{package.repository}/{package.arch}/{file_name(package)}"
}

pure parse_package(entry: Object, label: Str) -> Result[Package, Error] {
  let fields = ["arch", "name", "repository", "sha256", "url", "version"]
  fail f"{label} must contain only string repository, arch, name, version, url, sha256" unless keys(entry) == fields and [name for name in fields if ! (field(
    entry,
    name,
  ) is Str)].is_empty()
  let arch = field(entry, "arch").require(Str)?
  let name = field(entry, "name").require(Str)?
  let version = field(entry, "version").require(Str)?
  let repository = field(entry, "repository").require(Str)?
  let url = field(entry, "url").require(Str)?
  let sha256 = field(entry, "sha256").require(Str)?
  fail f"{label} repository must be main or community" unless repository in REPOSITORIES
  fail f"{label} arch must be x86_64 or aarch64" unless arch in ARCHES
  fail f"{label} is not an Alpine package name and version" unless rx"^[A-Za-z0-9][A-Za-z0-9+._-]*$".matches(name) and rx"^[0-9][A-Za-z0-9+._~-]*$".matches(
    version,
  )
  fail f"{label} url must be an https URL" unless url.starts_with("https://") and ! rx"(?u)[\s\x1c-\x1f]".matches(url)
  fail f"{label} sha256 must be 64 lowercase hexadecimal characters" unless rx"^[0-9a-f]{64}$".matches(sha256)
  Ok(Package(arch:, name:, version:, repository:, url:, sha256:))
}

## Decode and validate the complete manifest without dropping artifact metadata.
export pure parse_manifest(source: Str) -> Result[Manifest, Error] {
  let decoded = codec.decode("toml", source) ?? { fail f"alpine.toml is invalid TOML: {.message}" }
  guard let document = decoded.require(Object) else { fail "alpine.toml must be a table" }
  let unknown = [key for key in keys(document) if key not in ["schema_version", "branch", "key", "package"]]
  fail f"alpine.toml has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  let schema = field(document, "schema_version")
  fail "alpine.toml schema_version must be 1" unless schema is 1 or schema is true or schema is 1.0
  let branch = field(document, "branch").require(Str) ?? ""
  fail "alpine.toml branch must look like v3.24" unless rx"^v[0-9]+\.[0-9]+$".matches(branch)
  let key = field(document, "key").require(Str) ?? ""
  fail "alpine.toml key must be keys/stuff-<8 hex>.rsa.pub" unless rx"^keys/stuff-[0-9a-f]{8}\.rsa\.pub$".matches(key)
  let raw = if "package" in document { field(document, "package") } else { [] }
  guard let entries = raw.require(List[Any]) else { fail "alpine.toml package must be an array of tables" }
  var seen: Set[Str] = set.empty()
  let packages: List[Package] = collect {
    for index, item in entries {
      let label = f"alpine.toml package {index + 1}"
      guard let entry = item.require(Object) else { fail f"{label} must be a table" }
      let package = parse_package(entry, label)?
      let identity = package.arch + "\0" + package.name + "\0" + package.version
      fail f"alpine.toml lists {package.arch} {package.name}={package.version} twice" when identity in seen
      seen = seen.add(identity)
      yield package
    }
  }
  Ok(Manifest(branch:, key:, packages: packages |> sort-by(package_rank) |> collect()))
}

## Render the canonical append-only mirror manifest.
export pure render_manifest(manifest: Manifest) -> Str {
  var rows = [
    "# Generated by `repomod deps apks --write` from every pinned `apk add name=version` in the",
    "# catalog and the musl toolchain lock, plus each pin's dependency closure. Entries are",
    "# append-only: the mirror drop guard refuses a generation that stops serving a version.",
    "# Edit only branch and key by hand.",
    "",
    "schema_version = 1",
    f"branch = \"{manifest.branch}\"",
    f"key = \"{manifest.key}\"",
  ]
  for package in (manifest.packages |> sort-by(package_rank) |> collect()) {
    rows += [
      "",
      "[[package]]",
      f"repository = \"{package.repository}\"",
      f"arch = \"{package.arch}\"",
      f"name = \"{package.name}\"",
      f"version = \"{package.version}\"",
      f"url = \"{package.url}\"",
      f"sha256 = \"{package.sha256}\"",
    ]
  }

  rows.join("\n") + "\n"
}

## Load a manifest and its public key without following a symlink at either leaf.
export proc load(base: Str, file: Path) [fs, error] -> Result[AlpineRepository, Error] {
  fail f"alpine.toml is a symlink: {file}" when file.is_symlink() ?? false
  let source = file.read_text() ?? { fail f"cannot read {file}: {.message}" }
  let manifest = parse_manifest(source)?
  let key_file = file.parent() / manifest.key
  fail f"Alpine public key is a symlink: {key_file}" when key_file.is_symlink() ?? false
  let contents = key_file.read_bytes() ?? { fail f"cannot read the Alpine public key: {.message}" }
  Ok(AlpineRepository(base:, manifest:, key_sha256: hash.sha256(contents).hex()))
}
