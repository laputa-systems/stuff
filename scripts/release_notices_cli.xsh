##! Report the licence notices, source information and component inventory that released
##! artifacts lack. It downloads the newest release of each repository, or reads local assets.
use finding
use fleet.github
use fleet.intent
use release_notices

type Options = {repositories: List[Str], assets: Path?, tag: Str?, work: Path, machine: Bool}

type Remote = {name: Str, url: Str, size: Int, digest: Str?}

const help = "usage: release-notices OWNER/REPO... [--tag TAG] [--assets DIR] [--work DIR] [--json]\n\nCheck every asset of each repository's newest published release, or of --tag. With --assets, check the\nfiles and OCI layouts in DIR as one repository's release and download nothing. Findings are reports; the\nexit status is 1 for an unreadable asset, a bad policy or an enforced finding.\n"

pure parse(arguments: List[Str]) -> Result[Options, Error] {
  var assets = null
  var tag = null
  var work = p".work/release-notices"
  var machine = false
  var index = 0
  let repositories: List[Str] = collect {
    while index < arguments.len() {
      let value = arguments[index]
      if value == "--json" {
        machine = true
      } else if value in ["--assets", "--tag", "--work"] {
        index += 1
        fail f"{value} requires a value" when index >= arguments.len()
        if value == "--assets" { assets = fp"{arguments[index]}" }
        if value == "--tag" { tag = arguments[index] }
        if value == "--work" { work = fp"{arguments[index]}" }
      } else {
        fail f"expected OWNER/REPO, found {value}" unless rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(value)
        yield value
      }

      index += 1
    }
  }

  fail "expected at least one OWNER/REPO" when repositories.is_empty()
  fail "--assets and --tag take exactly one OWNER/REPO" when repositories.len() != 1 and (assets != null or tag != null)
  Ok({repositories, assets, tag, work, machine})
}

proc released(connection: github.Client, repository: Str, tag: Str?) -> Result[intent.Object?, Error] {
  let route = if let name = tag {
    f"repos/{repository}/releases/tags/{name}"
  } else {
    f"repos/{repository}/releases?per_page=20"
  }
  let reply = github.exchange(connection, [github.Call(path: route, query: null)])?[0]
  if let problem = reply.error { fail problem }
  return Ok(reply.value.require(intent.Object)?) when tag != null
  let published = [
    item
    for item in reply.value.require(List[intent.Object])?
    if ! (intent.field(item, "draft") is true)
  ]
  Ok(if published.is_empty() { null } else { published[0] })
}

proc fetch(connection: github.Client, asset: Remote, dest: Path) {
  dest.parent().mkdir()
  let headers = [{name: "Accept", value: "application/octet-stream"}] + github.authorization(connection)?
  let request = {url: asset.url, dest, headers, timeout: 900s, max_body_bytes: asset.size + 1, fail_status: true}
  let _ = net.download(request)?
  let digest = f"sha256:{hash.sha256(dest)?.hex()}"
  fail f"{asset.name}: SHA-256 does not match the release's record" when asset.digest != null and asset.digest != digest
}

proc remote(
  connection: github.Client,
  repository: Str,
  tag: Str?,
  work: Path,
) -> Result[List[release_notices.Asset], Error] {
  guard let release = released(connection, repository, tag)? else {
    io.write_stderr(f"release-notices: {repository} has no published release\n")
    return Ok([])
  }
  io.write_stderr(f"release-notices: {repository} {intent.field(release, "tag_name").require(Str)?}\n")
  var assets: List[release_notices.Asset] = []
  for index, asset in intent.field(release, "assets").require(List[Remote])? {
    let name = fp"{asset.name}".name()
    fail f"unsafe release asset name {asset.name}" unless name == asset.name and name not in ["", ".", ".."]
    let file = work / f"asset-{index}" / name
    fetch(connection, asset, file)
    assets += [release_notices.Asset(name:, file:)]
  }

  Ok(assets)
}

proc execute(options: Options) -> Result[List[finding.Finding], Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let policy = catalog.parent() / "policy/licensing.toml"
  let base = if options.work.starts_with(p"/") { options.work } else { fs.cwd()? / options.work }
  let results: List[finding.Finding] = collect {
    for repository in options.repositories {
      let work = base / repository.replace("/", with: "__")
      work.remove()
      work.mkdir()
      let assets = if let directory = options.assets {
        [release_notices.Asset(name: entry.name, file: entry.path) for entry in fs.children(directory)?]
      } else {
        remote(github.client(), repository, options.tag, work)?
      }
      yield @release_notices.check(repository, assets, policy, work)?
      work.remove()
    }
  }
  Ok(results)
}

if args.is_empty() or "-h" in args or "--help" in args {
  io.write_stdout(help)
  exit 0
}

let options = parse(args)

if let Err(problem) = options {
  io.write_stderr(f"release-notices: {problem.message}\n")
  exit 2
}

let outcome = execute(options?)

if let Err(problem) = outcome {
  io.write_stderr(f"release-notices: {problem.message}\n")
  exit 1
}

let findings = outcome?

if options?.machine {
  print (json.encode(findings)?)
} else {
  for item in findings {
    print f"{item.severity} {item.repository} {item.file ?? "-"}: [{item.code ?? "-"}] {item.message}"
  }
}

exit 1 when ! [item for item in findings if item.severity == "error"].is_empty()
