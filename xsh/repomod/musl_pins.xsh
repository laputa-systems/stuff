##! Observe and plan canonical musl toolchain lock updates.

use fleet.intent
use musl

## Refreshed lock text and informational observations.
export type Report = {after: Str, observations: List[Str]}

## Inputs collected from upstream for a single refresh.
export type Observed = {version: Str, released: Str, index: Str, amd64: Str, arm64: Str, release: Str, branch_release: Str, x86_main: Str, x86_community: Str, arm_main: Str, arm_community: Str}

type Version = {numbers: List[Int], revision: Int, base: Str}

pure version(value: Str) -> Version {
  let pieces = value.split("-r")
  let base = pieces[0]
  let numbers = [entry.text as Int for entry in rx"[0-9]+".find(base)]
  let suffix = if pieces.len() > 1 { pieces[1..].join("-r") } else { "" }
  let revision = if rx"^[0-9]+$".matches(suffix) { suffix.parse_int() ?? 0 } else { 0 }
  Version(numbers:, revision:, base:)
}

pure newer(left: Str, right: Str) -> Bool {
  let a = version(left)
  let b = version(right)
  let count = if a.numbers.len() < b.numbers.len() { a.numbers.len() } else { b.numbers.len() }
  for index in range(count) {
    return a.numbers[index] > b.numbers[index] when a.numbers[index] != b.numbers[index]
  }
  return a.numbers.len() > b.numbers.len() when a.numbers.len() != b.numbers.len()
  return a.revision > b.revision when a.revision != b.revision
  a.base > b.base
}

pure commit_record(packages: Map[Str, Str], record: Map[Str, Str]) -> Result[Map[Str, Str], Error] {
  return Ok(packages) when record.is_empty()
  let name = record.get("P") ?? ""
  let value = record.get("V") ?? ""
  fail "APKINDEX contains a record without package name and version" when name == "" or value == ""
  let previous = packages.get(name) ?? ""
  if previous == "" or newer(value, previous) { Ok(packages.set(name, value)) } else { Ok(packages) }
}

## Parse Alpine package records, keeping the newest duplicate version.
export pure parse_index(source: Str) -> Result[Map[Str, Str], Error] {
  var packages: Map[Str, Str] = {}
  var record: Map[Str, Str] = {}
  var count = 0
  for line in source.lines() {
    if line == "" {
      if ! record.is_empty() { count = count + 1 }
      packages = commit_record(packages, record)?
      record = {}
      continue
    }
    let fields = line.split(":")
    if fields.len() >= 2 and fields[0] in ["P", "V", "S"] {
      record = record.set(fields[0], fields[1..].join(":"))
    }
  }
  if ! record.is_empty() { count = count + 1 }
  packages = commit_record(packages, record)?
  fail "APKINDEX contains no package records" when count == 0
  Ok(packages)
}

pure package_versions(approved: intent.Object, main: Str, community: Str, branch: Str, arch: Str) -> Result[Map[Str, Str], Error] {
  let first = parse_index(main)?
  let second = parse_index(community)?
  var versions: Map[Str, Str] = {}
  for name in approved.keys() {
    let value = first.get(name) ?? second.get(name) ?? ""
    fail f"Alpine v{branch} {arch} has no package named {name}" when value == ""
    versions = versions.set(name, value)
  }
  Ok(versions)
}

pure quoted(value: Str) -> Result[Str, Error] { json.encode(value) }

pure line_key(key: Str) -> Result[Str, Error] {
  if rx"^[A-Za-z0-9_-]+$".matches(key) { Ok(key) } else { quoted(key) }
}

pure render_table(header: Str, fields: List[Str], data: intent.Object) -> Result[Str, Error] {
  var output = f"[{header}]\n"
  for field in fields {
    let key = line_key(field)?
    let value = quoted(musl.text(data, field)?)?
    output = output + f"{key} = {value}\n"
  }
  Ok(output + "\n")
}

pure render(source: Str, lock: intent.Object, observed: Observed, x86: Map[Str, Str], arm: Map[Str, Str]) -> Result[Str, Error] {
  let upstream: intent.Object = {version: observed.version, released: observed.released}
  let channels = musl.table(lock, "channels")?
  let stable = musl.table(channels, "stable")?
  let branch = musl.text(stable, "branch")?
  let stable_updated: intent.Object = {branch, image: musl.text(stable, "image")?, index_digest: observed.index, release: observed.release}
  let manifests: intent.Object = {amd64: observed.amd64, arm64: observed.arm64}
  var output = "version = 1\n\n"
  output = output + render_table("upstream", ["version", "released"], upstream)?
  output = output + render_table("channels.stable", ["branch", "image", "index_digest", "release"], stable_updated)?
  output = output + render_table("channels.stable.manifests", ["amd64", "arm64"], manifests)?
  for arch in ["x86_64", "aarch64"] {
    let order = toml.declared_keys(source, path: ["channels", "stable", "packages", arch])?
    let selected = if arch == "x86_64" { x86 } else { arm }
    let values: intent.Object = {pair.key: pair.value for pair in selected}
    output = output + render_table(f"channels.stable.packages.{arch}", order, values)?
  }
  let tools = musl.table(lock, "toolchain")?
  let rendered_tools = tools.set("musl_sha256", musl.text(tools, "musl_sha256")?.lower())
  output = output + render_table("toolchain", ["llvm_version", "llvm_release", "mold_version", "mold_release", "rustup_version", "musl_sha256"], rendered_tools)?
  let archives = musl.table(tools, "archives")?
  for tool in ["llvm", "mold", "rustup"] {
    for arch in ["x86_64", "aarch64"] {
      let entry = musl.table(musl.table(archives, tool)?, arch)?
      let rendered_entry = entry.set("sha256", musl.text(entry, "sha256")?.lower())
      output = output + render_table(f"toolchain.archives.{tool}.{arch}", ["url", "sha256"], rendered_entry)?
    }
  }
  let adapters = musl.table(lock, "adapters")?
  let adapter_names = toml.declared_keys(source, path: ["adapters"])?
  if adapter_names.is_empty() { output = output + "[adapters]\n\n" }
  for name in adapter_names {
    let entry = musl.table(adapters, name)?
    let fields = [field for field in ["kind", "lock", "workflow", "dockerfile", "zig_version", "zig_archive_sha256"] if field in entry]
    var rendered_entry = entry
    if "zig_archive_sha256" in entry { rendered_entry = entry.set("zig_archive_sha256", musl.text(entry, "zig_archive_sha256")?.lower()) }
    output = output + render_table(f"adapters.{quoted(name)?}", fields, rendered_entry)?
  }
  for name in ["image", "alpine_image"] {
    if name in lock { output = output + render_table(name, ["reference", "digest"], musl.table(lock, name)?)? }
  }
  if "owner_rebuilds" in lock {
    let owners = musl.table(lock, "owner_rebuilds")?
    for owner in toml.declared_keys(source, path: ["owner_rebuilds"])? {
      let entry = musl.table(owners, owner)?
      let fields = toml.declared_keys(source, path: ["owner_rebuilds", owner])?
      output = output + render_table(f"owner_rebuilds.{quoted(owner)?}", fields, entry)?
    }
  }
  if "stock_alpine_exemptions" in lock {
    let exemptions = intent.field(lock, "stock_alpine_exemptions").require(List[intent.Object])?
    for entry in exemptions {
      let paths = intent.field(entry, "paths").require(List[Str])?
      var formatted = []
      for item in paths { formatted = [@formatted, quoted(item)?] }
      let repository = quoted(musl.text(entry, "repository")?)?
      let reason = quoted(musl.text(entry, "reason")?)?
      output = output + f"[[stock_alpine_exemptions]]\nrepository = {repository}\npaths = [{formatted.join(", ")}]\nreason = {reason}\n\n"
    }
  }
  Ok(output[..output.count_chars() - 1])
}

## Compute a complete refresh from already observed sources.
export pure plan(source: Str, observed: Observed) -> Result[Report, Error] {
  musl.reject_temporal_values(source)
  let lock = musl.object(toml.decode(source)?, "musl-toolchain.toml")?
  fail "musl-toolchain.toml version must be 1" unless intent.field(lock, "version") is 1
  musl.validate_lock(lock)
  let sha = musl.text(musl.table(lock, "toolchain")?, "musl_sha256")?
  fail "toolchain.musl_sha256 must be a sha256" unless rx"^[0-9a-f]{64}$".matches(sha.lower())
  for digest in [observed.index, observed.amd64, observed.arm64] {
    fail "docker returned invalid image digest" unless rx"^sha256:[0-9a-f]{64}$".matches(digest)
  }
  let stable = musl.table(musl.table(lock, "channels")?, "stable")?
  let branch = musl.text(stable, "branch")?
  let approved = musl.table(stable, "packages")?
  let x86 = package_versions(musl.table(approved, "x86_64")?, observed.x86_main, observed.x86_community, branch, "x86_64")?
  let arm = package_versions(musl.table(approved, "aarch64")?, observed.arm_main, observed.arm_community, branch, "aarch64")?
  let after = render(source, lock, observed, x86, arm)?
  let revised = musl.object(toml.decode(after)?, "musl-toolchain.toml")?
  musl.validate_lock(revised)
  fail "rendered musl lock does not round-trip" unless render(after, revised, observed, x86, arm)? == after
  Ok({after, observations: [f"alpine:{branch} currently releases Alpine {observed.branch_release}"]})
}

type Release = {version: Str, date: Str}
type Digests = {index: Str, amd64: Str, arm64: Str}

pure upstream_release(source: Str) -> Result[Release, Error] {
  let pattern = rx"""(?s)href="releases/musl-([0-9]+\.[0-9]+\.[0-9]+)\.tar\.gz"[^>]*>[^<]*</a>.{0,400}?-\s*([A-Z][a-z]+) ([0-9]{1,2}), ([0-9]{4})"""
  let captures = pattern.captures(source)
  fail "musl release page has no parseable release" when captures.len() < 5
  let months = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
  var month = 0
  for index, name in months { if name == captures[2] { month = index + 1 } }
  fail "musl release page has an invalid release date" when month == 0
  let month_text = if month < 10 { f"0{month}" } else { f"{month}" }
  let day = captures[3] as Int
  let day_text = if day < 10 { f"0{day}" } else { f"{day}" }
  Ok({version: captures[1], date: f"{captures[4]}-{month_text}-{day_text}"})
}

proc download(url: Str) -> Result[Bytes] {
  guard let response = net.request({method: "GET", url, timeout: 30s, max_body_bytes: 67108864}) else { |problem| fail f"cannot fetch {url}: {problem.message}" }
  fail f"cannot fetch {url}: HTTP {response.status}" when response.status < 200 or response.status >= 300
  Ok(response.body)
}

proc apkindex(url: Str) -> Result[Str] {
  let data = download(url)?
  let scratch = fs.tempdir()?
  defer { scratch.close() }
  let dest = fp"{scratch.host_path()?}/extract"
  guard let _ = archive.extract(data, dest, format: .Tar, compression: .Gzip, members: [p"APKINDEX"]) else { |problem| fail f"cannot read APKINDEX from {url}: {problem.message}" }
  let index = dest / "APKINDEX"
  fail f"{url} contains no APKINDEX" unless index.is_file() ?? false
  guard let source = index.read_text() else { |problem| fail f"cannot read APKINDEX from {url}: {problem.message}" }
  Ok(source)
}

proc docker(arguments: List[Str]) -> Result[Str] {
  guard let executable = process.which("docker") else { fail "docker is required to refresh the musl lock" }
  let attempt = try run.capture --text --timeout=120s $executable @arguments
  guard let result = attempt else { |problem|
    fail "docker timed out while refreshing the musl lock" when problem is Timeout
    fail f"cannot run docker: {problem.message}"
  }
  if ! result.status.ok {
    let detail = if result.stderr.trim() != "" { result.stderr.trim() } else if result.stdout.trim() != "" { result.stdout.trim() } else { f"docker exited {result.status.shell_code()?}" }
    fail f"docker failed while refreshing the musl lock: {detail}"
  }
  Ok(result.stdout)
}

proc release(image: Str) -> Result[Str] {
  let value = docker(["run", "--rm", "--platform", "linux/amd64", image, "cat", "/etc/alpine-release"])?.trim()
  fail f"docker did not report one Alpine release for {image}" when value == "" or "\n" in value
  Ok(value)
}

proc inspect_image(image: Str) -> Result[Digests] {
  let output = docker(["buildx", "imagetools", "inspect", image, "--format", "{{json .}}"])?
  guard let decoded = json.decode(output) else { |problem| fail f"docker returned invalid image metadata for {image}: {problem.message}" }
  let document = decoded.require(intent.Object) ?? {}
  let manifest = intent.field(document, "manifest").require(intent.Object) ?? {}
  guard let index = intent.field(manifest, "digest").require(Str) else { fail f"docker returned incomplete image metadata for {image}" }
  guard let entries = intent.field(manifest, "manifests").require(List[Any]) else { fail f"docker returned incomplete image metadata for {image}" }
  var manifests: Map[Str, Str] = {}
  for value in entries {
    guard let entry = value.require(intent.Object) else { continue }
    let platform = intent.field(entry, "platform").require(intent.Object) ?? {}
    continue unless intent.field(platform, "os") is "linux"
    let arch = intent.field(platform, "architecture").require(Str) ?? ""
    if arch in ["amd64", "arm64"] {
      if let Ok(digest) = intent.field(entry, "digest").require(Str) { manifests = manifests.set(arch, digest) }
    }
  }
  fail f"docker did not report amd64, arm64 manifests for {image}" unless "amd64" in manifests and "arm64" in manifests
  let amd64 = manifests.get("amd64")?
  let arm64 = manifests.get("arm64")?
  for value in [index, amd64, arm64] { fail f"docker returned invalid digest for {image}" unless rx"^sha256:[0-9a-f]{64}$".matches(value) }
  Ok({index, amd64, arm64})
}

## Observe sources at supplied HTTP origins and calculate lock text without writing it.
export proc refresh_from(source: Str, upstream_url: Str, alpine_origin: Str) [fs, net, process, env, error] -> Result[Report, Error] {
  musl.reject_temporal_values(source)
  let lock = musl.object(toml.decode(source)?, "musl-toolchain.toml")?
  fail "musl-toolchain.toml version must be 1" unless intent.field(lock, "version") is 1
  musl.validate_lock(lock)
  let sha = musl.text(musl.table(lock, "toolchain")?, "musl_sha256")?
  fail "toolchain.musl_sha256 must be a sha256" unless rx"^[0-9a-f]{64}$".matches(sha.lower())
  let stable = musl.table(musl.table(lock, "channels")?, "stable")?
  let branch = musl.text(stable, "branch")?
  let image = musl.text(stable, "image")?
  let page = download(upstream_url)? as Str
  let upstream = upstream_release(page)?
  let digests = inspect_image(image)?
  let stable_release = release(image)?
  let branch_release = release(f"alpine:{branch}")?
  let prefix = f"{alpine_origin}/v{branch}"
  let urls = [f"{prefix}/main/x86_64/APKINDEX.tar.gz", f"{prefix}/community/x86_64/APKINDEX.tar.gz", f"{prefix}/main/aarch64/APKINDEX.tar.gz", f"{prefix}/community/aarch64/APKINDEX.tar.gz"]
  let indexes = urls |> par-map(jobs: 4) { |url| apkindex(url) } |> collect()
  let observed = Observed(
    version: upstream.version,
    released: upstream.date,
    ...digests,
    release: stable_release,
    branch_release:,
    x86_main: indexes[0]?,
    x86_community: indexes[1]?,
    arm_main: indexes[2]?,
    arm_community: indexes[3]?,
  )
  plan(source, observed)
}

## Observe the official sources and calculate the lock text without writing it.
export proc refresh(source: Str) [fs, net, process, env, error] -> Result[Report, Error] {
  refresh_from(source, "https://musl.libc.org/releases.html", "https://dl-cdn.alpinelinux.org/alpine")
}
