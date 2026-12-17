##! Resolve released producer identities and consumer handoff inputs.
use audit_cargo as cargo
use audit_publications as publications
use audit_registry as registry
use casefold
use fleet.github
use fleet.intent
use handoff_model as model
use ownedpolicy

type Object = intent.Object

## Offline inputs for every remote lookup. A 404 release reply represents an unpublished release.
export type Fixtures = {release: github.Reply?, registry: List[publications.Reply], archive: Bytes?}

const crates_index = "sparse+https://index.crates.io/"

## Select approved tools belonging to the producer, ignoring repository name case.
export pure approved_tools(repository: Str, approved: Map[Str, Object]) -> Map[Str, Object] {
  var result: Map[Str, Object] = {}
  for entry in approved {
    let owner = intent.field(entry.value, "repository").require(Str) ?? ""
    if casefold.fold(owner) == casefold.fold(repository) { result = result.set(entry.key, entry.value) }
  }

  result
}

## Prefer the one approved release revision, refusing conflicting or malformed tags.
export pure handoff_revision(released: Str, tools: Map[Str, Object]) -> Result[Str, Error] {
  var tags: Set[Str] = set.empty()
  for entry in tools {
    let tag = intent.field(entry.value, "tag").require(Str)?
    tags = tags.add(tag)
  }

  let sorted = tags.to_list() |> sort |> collect()
  return Ok(released) when sorted.is_empty()
  fail f"fleet/policy/tools-lock.toml approves several releases of one producer: {sorted.join(", ")}" when sorted.len() > 1
  let tag = sorted[0]
  fail f"fleet/policy/tools-lock.toml approves {tag}, which is not a release-<commit> tag" unless rx"^release-[0-9a-f]{40}$".matches(
    tag,
  )
  Ok(tag[8..])
}

## Discover publishable Cargo package names from the producer checkout.
export proc producer_of(
  root: Path,
  repository: Str,
  tags: List[Str],
  tools: Map[Str, Object],
) [fs, error] -> Result[model.Producer, Error] {
  var packages: Map[Str, Str] = {}
  for manifest in cargo.manifests(root)? {
    let doc: Object = toml.decode(manifest.read_text()?)?.require()?
    guard let package = intent.field(doc, "package").require(Object) else { continue }
    let published = intent.field(package, "publish")
    continue when published is false or published is 0 or published == []
    if let Ok(name) = intent.field(package, "name").require(Str) {
      if name != "" { packages = packages.set(casefold.fold(name.replace("_", with: "-")), name) }
    }
  }

  Ok(model.Producer(repository:, packages:, publishes_to_crates_io: "crates-io" in tags and "fork" not in tags, tools:))
}

## Read Cargo package versions from the released commit, including workspace inheritance.
export proc package_versions_at(root: Path, revision: Str) [fs, process, error] -> Result[Map[Str, Str], Error] {
  let target = revision + "^{commit}"
  let verify = run.capture --bytes git -C $root rev-parse --verify --quiet $target
  fail f"the {root.name()} checkout does not have commit {revision}; sync it first" unless verify.status.ok
  let documents: List[Object] = collect {
    for manifest in cargo.manifests(root)? {
      let relative = manifest.strip_prefix(root)?
      let ref = f"{revision}:{relative}"
      let shown = run.capture --bytes git -C $root show $ref
      continue unless shown.status.ok
      let text = shown.stdout as Str
      let doc: Object = toml.decode(text)?.require()?
      yield doc
    }
  }
  var shared = null
  for document in documents {
    let workspace = intent.field(document, "workspace").require(Object) ?? {}
    let package = intent.field(workspace, "package").require(Object) ?? {}
    if let Ok(version) = intent.field(package, "version").require(Str) { shared = version }
  }

  var versions: Map[Str, Str] = {}
  for document in documents {
    guard let package = intent.field(document, "package").require(Object) else { continue }
    guard let name = intent.field(package, "name").require(Str) else { continue }
    let value = intent.field(package, "version")
    var version = null
    if let Ok(text) = value.require(Str) {
      version = text
    } else if let Ok(inherited) = value.require(Object) {
      if intent.field(inherited, "workspace") is true { version = shared }
    }

    if let selected = version { versions = versions.set(casefold.fold(name.replace("_", with: "-")), selected) }
  }

  Ok(versions)
}

pure crate_order(item: model.CrateSource) -> Str {
  let index = if let value = item.index { ownedpolicy.repr(value) } else { "None" }
  "CrateSource(name=" + ownedpolicy.repr(item.name) + ", index=" + index + ")"
}

# Decode the release record, refusing missing digests or malformed metadata.
pure assets_from_reply(repository: Str, tag: Str, reply: github.Reply) -> Result[Map[Str, model.ReleaseAsset]?, Error] {
  return Ok(null) when reply.status == 404
  fail reply.problem ?? f"GitHub HTTP {reply.status}" unless reply.status == 200 and reply.problem == null
  guard let document = reply.value.require(Object) else { fail f"release {tag} of {repository} is malformed" }
  fail f"release {tag} of {repository} is malformed" unless intent.field(document, "tag_name") is Str
  guard let records = intent.field(document, "assets").require(List[Any]) else {
    fail f"release {tag} of {repository} is malformed"
  }
  var assets: Map[Str, model.ReleaseAsset] = {}
  for raw in records {
    guard let row = raw.require(Object) else { fail f"release {tag} of {repository} is malformed" }
    guard let name = intent.field(row, "name").require(Str) else { fail f"release {tag} of {repository} is malformed" }
    guard let size = intent.field(row, "size").require(Int) else { fail f"release {tag} of {repository} is malformed" }
    let digest = intent.field(row, "digest").require(Str) ?? ""
    fail f"{repository} {tag} publishes {name} without a SHA-256 digest" unless digest.starts_with("sha256:")
    assets = assets.set(name, model.ReleaseAsset(name:, size:, sha256: digest[7..]))
  }

  Ok(assets)
}

proc published_assets(
  repository: Str,
  revision: Str,
  connection: github.Client,
  fixtures: Fixtures?,
) -> Result[Map[Str, model.ReleaseAsset]?, Error] {
  let tag = "release-" + revision
  let reply = if let fake = fixtures {
    guard let reply = fake.release else { fail "missing release fixture" }
    reply
  } else {
    let url = connection.base + f"/repos/{repository}/releases/tags/{tag}"
    let headers = [{name: "Accept", value: "application/vnd.github+json"}] + github.authorization(connection)?
    let response = net.request(
      {method: "GET", url, headers, timeout: 30s, redirects: 10, max_body_bytes: 9223372036854775807},
    )?
    let value: Any = if response.status == 200 { json.decode(response.body as Str)? } else { null }
    github.Reply(
      status: response.status,
      value:,
      problem: if response.status == 200 {
        null
      } else {
        f"GitHub HTTP {response.status}"
      },
    )
  }
  assets_from_reply(repository, tag, reply)
}

proc archive_sha256(repository: Str, revision: Str, fixtures: Fixtures?) -> Result[Str, Error] {
  if let fake = fixtures {
    guard let content = fake.archive else { fail "missing source archive fixture" }
    return Ok(content.sha256().hex())
  }

  let temp = fs.tempdir()?
  defer { temp.close() }
  let file = temp.host_path()? / "archive"
  let url = f"https://codeload.github.com/{repository}/tar.gz/{revision}"
  let _ = net.download(
    {url, dest: file, headers: [{name: "User-Agent", value: "repomod"}], timeout: 120s, redirects: 10, fail_status: true},
  )?
  Ok(hash.digest_file(file, "sha256")?.hex())
}

## Resolve only the release inputs actually required by observed consumer pins.
export proc resolve(
  producer: model.Producer,
  revision: Str,
  found: List[model.Pins],
  producer_root: Path,
  connection: github.Client,
  fixtures: Fixtures? = null,
) [fs, net, process, time, error, io] -> Result[model.Handoff, Error] {
  var kinds: Set[Str] = set.empty()
  var crates: List[model.CrateSource] = []
  for pins in found {
    for kind in pins.kinds { kinds = kinds.add(kind) }
    for item in pins.crates { if item not in crates { crates += [item] } }
  }

  var assets: Map[Str, model.ReleaseAsset]? = null
  if "release-asset" in kinds { assets = published_assets(producer.repository, revision, connection, fixtures)? }
  var pacer = publications.Pacer(0)
  let sorted = crates |> sort-by(crate_order) |> collect()
  let versions: List[model.CrateVersion] = collect {
    for item in sorted {
      let index = item.index ?? crates_index
      let replies = if let fake = fixtures { fake.registry } else { null }
      let outcome = registry.latest(
        "crates",
        item.name,
        registry.RegistrySources(cargo: index, npm: null, python: null),
        pacer,
        replies,
      )?
      pacer = outcome.pacer
      guard let version = outcome.version else { fail f"{item.name} has no release on {index}" }
      yield model.CrateVersion(source: item, version:)
    }
  }
  var package_versions: Map[Str, Str] = {}
  var archive = null
  if "source-archive" in kinds {
    package_versions = package_versions_at(producer_root, revision)?
    archive = archive_sha256(producer.repository, revision, fixtures)?
  }

  Ok(model.Handoff(producer:, revision:, assets:, crate_versions: versions, package_versions:, archive_sha256: archive))
}
