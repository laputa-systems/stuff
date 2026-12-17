##! Plan Alpine package closure fills and preserve retired mirror entries.
use alpine_manifest as manifest
use fleet.intent

## Upstream Alpine package origin.
export const alpine_cdn = "https://dl-cdn.alpinelinux.org/alpine/"

const arches = ["x86_64", "aarch64"]
const repositories = ["main", "community"]

## Requested package and architecture.
export type Request = {arch: Str, pin: manifest.Pin}

## A request or closure member that could not be filled.
export type Lost = {arch: Str, pin: manifest.Pin, reason: Str}

## One apk resolution, with either pins or an error.
export type Plan = {request: Request, pins: List[manifest.Pin]?, error: Str?}

## Index keyed by repository, architecture, and name=version.
export type Index = Map[Str, Map[Str, Set[Str]]]

## New package drafts awaiting hashes, and resolution failures.
export type Prepared = {drafts: List[manifest.Package], lost: List[Lost]}

## Final manifest, additions, moves and unresolved demand.
export type Fill = {
  manifest: manifest.Manifest,
  added: List[manifest.Package],
  moved: List[manifest.Package],
  lost: List[Lost],
}

pure request_key(item: Request) -> Str { f"{item.arch}\0{item.pin.name}\0{item.pin.version}" }

pure pin_key(pin: manifest.Pin) -> Str { f"{pin.name}\0{pin.version}" }

pure package_key(item: manifest.Package) -> Str {
  f"{item.arch}\0{item.name}\0{item.version}\0{item.repository}\0{item.url}\0{item.sha256}"
}

pure lost_key(item: Lost) -> Str { f"{item.arch}\0{item.pin.name}\0{item.pin.version}\0{item.reason}" }

## Return unserved requests from catalog pins and the per-architecture lock.
export pure requests(
  pins: List[manifest.Pin],
  lock: Map[Str, Map[Str, Str]],
  current: manifest.Manifest,
) -> List[Request] {
  let served = manifest.served(current)
  var wanted: Map[Str, Request] = {}
  for pin in pins {
    for arch in arches {
      let item = Request(arch:, pin:)
      wanted = wanted.set(request_key(item), item)
    }
  }

  for {key: arch, value: packages} in lock {
    for {key: name, value: version} in packages {
      let item = Request(arch:, pin: {name, version})
      wanted = wanted.set(request_key(item), item)
    }
  }

  [wanted[key] for key in intent.sorted(wanted.keys()) if wanted[key].arch not in (served.get(
    manifest.pin_text(wanted[key].pin),
  ) ?? [])]
}

## Generate apk simulation script with request markers.
export pure resolution_script(wanted: List[Request], urls: List[Str], key_name: Str, key_pem: Str) -> Str {
  var key = key_pem
  while key.ends_with("\n") { key = key[..key.byte_len() - 1] }
  var lines = [
    "set -eu",
    "mkdir -p /fill",
    "cat > /fill/repositories <<'REPOSITORIES'",
    @urls,
    "REPOSITORIES",
    "cat > /fill/key <<'KEY'",
    key,
    "KEY",
    "options() {",
    "  printf \"%s\\n\" --arch \"$1\" --root \"/fill/$1/root\" --keys-dir \"/fill/$1/keys\" \\",
    "    --repositories-file /fill/repositories --cache-dir \"/fill/$1/cache\" --no-interactive",
    "}",
  ]
  for arch in intent.sorted(set.from([item.arch for item in wanted]).to_list()) {
    lines += [
      f"mkdir -p /fill/{arch}/root /fill/{arch}/keys /fill/{arch}/cache",
      f"cp /usr/share/apk/keys/{arch}/* /fill/{arch}/keys/",
      f"cp /fill/key /fill/{arch}/keys/{key_name}",
      f"apk $(options {arch}) --initdb add >/dev/null",
      f"apk $(options {arch}) update >/dev/null 2>&1 || true",
    ]
  }

  for item in wanted {
    let pin = manifest.pin_text(item.pin)
    lines += [
      f"echo '@@request {item.arch} {pin}'",
      f"if apk $(options {item.arch}) --no-scripts add --simulate '{pin}' 2>&1; then echo '@@ok'; else echo '@@failed'; fi",
    ]
  }

  lines.join("\n") + "\n"
}

## Parse apk output into plans and errors, retaining the last result for duplicate requests.
export pure parse_resolution(output: Str) -> List[Plan] {
  var results: Map[Str, Plan] = {}
  var current: Request? = null
  var planned: Set[Int] = set.from([])
  var pins: List[manifest.Pin] = []
  var errors = []
  for raw in output.split("\n") {
    let line = if raw.ends_with("\r") { raw[..raw.byte_len() - 1] } else { raw }
    let marker = rx"^@@request (\S+) (\S+)=(\S+)$".captures(line)
    if ! marker.is_empty() {
      current = Request(marker[1], {name: marker[2], version: marker[3]})
      planned = set.from([])
      pins = []
      errors = []
      continue
    }

    guard let request = current else { continue }
    if line == "@@ok" {
      let sorted = pins |> sort-by(pin_key) |> collect()
      var problem = null
      if planned != set.from([pins.len()]) {
        let values = planned.to_list() |> sort |> collect()
        let labels = [f"{value}" for value in values].join(", ")
        problem = f"apk planned [{labels}] packages but {pins.len()} were read"
      }

      let result = if problem == null {
        Plan(request:, pins: sorted, error: null)
      } else {
        Plan(request:, pins: null, error: problem)
      }
      results = results.set(request_key(request), result)
      current = null
    } else if line == "@@failed" {
      let detail = errors.join(" ")
      results = results.set(
        request_key(request),
        Plan(request:, pins: null, error: if detail == "" { "apk cannot resolve it" } else { detail }),
      )
      current = null
    } else {
      let hit = rx"^\( *\d+/(\d+)\) Installing (\S+) \((\S+)\)$".captures(line)
      if ! hit.is_empty() {
        planned = planned.add(hit[1] as Int)
        pins += [manifest.Pin(name: hit[2], version: hit[3])]
      } else if ! line.starts_with("WARNING:") {
        errors += [line.trim()]
      }
    }
  }

  [results[key] for key in intent.sorted(results.keys())]
}

## Test whether upstream has the exact package for this architecture.
export pure available(item: Request, index: Index) -> Bool {
  let pin = manifest.pin_text(item.pin)
  for name in repositories { return true when pin in ((index.get(name) ?? {}).get(item.arch) ?? set.from([])) }
  false
}

## Requests that should be sent to apk's resolver.
export pure fillable(wanted: List[Request], index: Index) -> List[Request] {
  [item for item in wanted if available(item, index)]
}

## Construct the canonical Alpine CDN package URL.
export pure upstream_url(branch: Str, repository: Str, arch: Str, pin: manifest.Pin) -> Str {
  f"{alpine_cdn}{branch}/{repository}/{arch}/{pin.name}-{pin.version}.apk"
}

## Make unsigned drafts from resolved closure members and record lost requests.
export pure prepare(current: manifest.Manifest, wanted: List[Request], index: Index, plans: List[Plan]) -> Prepared {
  var present: Set[Str] = set.from([])
  for pkg in current.packages {
    present = present.add(request_key(Request(pkg.arch, {name: pkg.name, version: pkg.version})))
  }

  var by_request: Map[Str, Plan] = {}
  for plan in plans { by_request = by_request.set(request_key(plan.request), plan) }
  var needed: Map[Str, manifest.Package] = {}
  var lost: List[Lost] = []
  for request in wanted {
    guard available(request, index) else {
      lost += [Lost(...request, reason: "upstream Alpine no longer serves it; repin it")]
      continue
    }
    let plan = by_request.get(request_key(request)) ?? Plan(request:, pins: null, error: "apk printed no plan for it")
    if let problem = plan.error {
      lost += [Lost(...request, reason: problem)]
      continue
    }

    let members = plan.pins ?? []
    if request.pin not in members {
      lost += [Lost(...request, reason: "apk installs another package for it")]
      continue
    }

    for member in members {
      let key = request_key(Request(request.arch, member))
      continue when key in present or key in needed
      var origin = null
      for name in repositories {
        if manifest.pin_text(member) in ((index.get(name) ?? {}).get(request.arch) ?? set.from([])) {
          origin = name
          break
        }
      }

      if let source = origin {
        needed = needed.set(
          key,
          manifest.Package(
            arch: request.arch,
            ...member,
            repository: source,
            url: upstream_url(current.branch, source, request.arch, member),
            sha256: "",
          ),
        )
      } else {
        lost += [
          Lost(
            arch: request.arch,
            pin: member,
            reason: f"{manifest.pin_text(request.pin)} needs it and upstream Alpine does not serve it",
          ),
        ]
      }
    }
  }

  Prepared(drafts: [needed[key] for key in intent.sorted(needed.keys())], lost:)
}

## URLs whose retired upstream entries need a mirror availability probe.
export pure retired_urls(repo: manifest.AlpineRepository, index: Index) -> List[Str] {
  collect {
    for package in repo.manifest.packages {
      let pins = (index.get(package.repository) ?? {}).get(package.arch) ?? set.from([])
      if package.url.starts_with(alpine_cdn) and manifest.pin_text({name: package.name, version: package.version}) not in pins {
        yield manifest.package_url(repo, package)
      }
    }
  }
}

## Apply fetched digests and mirror availability to a prepared plan.
export pure finish(
  repo: manifest.AlpineRepository,
  prepared: Prepared,
  index: Index,
  digests: Map[Str, Str],
  served: Set[Str],
) -> Result[Fill, Error] {
  let added: List[manifest.Package] = collect {
    for draft in prepared.drafts {
      guard let digest = digests.get(draft.url) else { fail f"missing digest for {draft.url}" }
      yield {...draft, sha256: digest}
    }
  }
  var kept: List[manifest.Package] = []
  var moved: List[manifest.Package] = []
  var lost = prepared.lost
  for package in repo.manifest.packages {
    let pin = manifest.Pin(name: package.name, version: package.version)
    let indexed = (index.get(package.repository) ?? {}).get(package.arch) ?? set.from([])
    if ! package.url.starts_with(alpine_cdn) or manifest.pin_text(pin) in indexed {
      kept += [package]
      continue
    }

    let url = manifest.package_url(repo, package)
    if url in served {
      moved += [{...package, url}]
    } else {
      kept += [package]
      lost += [Lost(arch: package.arch, pin:, reason: "Alpine retired it and the stuff repository does not serve it")]
    }
  }

  var distinct: Map[Str, Lost] = {}
  for item in lost { distinct = distinct.set(lost_key(item), item) }
  let packages = kept + moved + added |> sort-by(package_key) |> collect()
  Ok(
    Fill(
      manifest: {...repo.manifest, packages},
      added:,
      moved:,
      lost: [
        distinct[key]
        for key in intent.sorted(distinct.keys())
      ],
    ),
  )
}

## Decode an APKINDEX.tar.gz and return all package pins.
export proc parse_apkindex(data: Bytes) [fs, error] -> Result[Set[Str], Error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let dest = temp.host_path()? / "unpacked"
  guard let _ = archive.extract(data, dest, format: .Tar, compression: .Gzip, members: [p"APKINDEX"]) else { |problem|
    fail f"unreadable APKINDEX.tar.gz: {problem.message}"
  }
  let file = dest / "APKINDEX"
  fail "APKINDEX.tar.gz has no APKINDEX member" unless file.is_file() ?? false
  guard let source = file.read_text() else { |problem| fail f"unreadable APKINDEX.tar.gz: {problem.message}" }
  var pins: Set[Str] = set.from([])
  for record in source.split("\n\n") {
    var name = null
    var version = null
    for line in record.split("\n") {
      if line.starts_with("P:") { name = line[2..] }
      if line.starts_with("V:") { version = line[2..] }
    }

    if name != null and version != null { pins = pins.add(f"{name}={version}") }
  }

  fail "APKINDEX lists no packages" when pins.is_empty()
  Ok(pins)
}

## Fetch the upstream indexes for both repositories and architectures.
export proc upstream_index(branch: Str) [fs, net, error] -> Result[Index, Error] {
  var index: Index = {}
  for repository in repositories {
    var by_arch: Map[Str, Set[Str]] = {}
    for arch in arches {
      let url = f"{alpine_cdn}{branch}/{repository}/{arch}/APKINDEX.tar.gz"
      let temp = fs.tempdir()?
      defer { temp.close() }
      let file = temp.host_path()? / "APKINDEX.tar.gz"
      let _ = net.download({url, dest: file, timeout: 60s, fail_status: true})?
      by_arch = by_arch.set(arch, parse_apkindex(file.read_bytes()?)?)
    }

    index = index.set(repository, by_arch)
  }

  Ok(index)
}

## Run apk resolution in Docker on the host's native platform.
export proc run_resolution(image: Str, script: Str) [fs, process, env, error] -> Result[Str, Error] {
  let machine = (system.uname()?).machine.lower()
  let native = if machine in ["arm64", "aarch64"] { "linux/arm64" } else { "linux/amd64" }
  let temp = fs.tempdir()?
  defer { temp.close() }
  let input = temp.host_path()? / "script"
  input.write_atomic(script)
  let result = run.capture --text docker run --rm -i --platform $native $image sh -s < $input
  if ! result.status.ok {
    let detail = if result.stderr.trim() != "" { result.stderr.trim() } else { result.stdout.trim() }
    fail f"apk resolution in {image} failed: {detail}"
  }

  Ok(result.stdout)
}

## Download and hash an APK, retrying transient failures four times.
export proc sha256_of(url: Str) [fs, net, time, error] -> Result[Str, Error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let dest = temp.host_path()? / "package.apk"
  for attempt in range(4) {
    if attempt == 1 { time.sleep(2s) }
    if attempt == 2 { time.sleep(4s) }
    if attempt == 3 { time.sleep(8s) }
    let response = net.download({url, dest, timeout: 120s, fail_status: false, overwrite: true})
    if let Ok(value) = response {
      if value.status >= 200 and value.status < 300 {
        let digest = hash.sha256(dest)?
        return Ok(digest.hex())
      }

      fail f"cannot fetch {url}: HTTP {value.status}" when (value.status != 408 and value.status != 429 and value.status < 500) or attempt == 3
    } else if let Err(problem) = response {
      return Err(problem) when problem is Canceled or attempt == 3
    }
  }

  fail "download attempts exhausted"
}
