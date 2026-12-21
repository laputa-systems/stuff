##! The clone URLs a forge reports for each repository, read from explicit configuration.

use github
use intent

## The clone URLs one forge reports, by lowercase OWNER/REPO. The first URL is the one to clone from.
export type Remotes = Map[Str, List[Str]]

## The configuration file: one `[forge."API ORIGIN"]` table per forge, each `"OWNER/REPO" = [clone URLs]`.
export proc file() [env] -> Path {
  let home = e"HOME" ?? ""
  let root = e"XDG_CONFIG_HOME" ?? home + "/.config"
  fp"{root}/repomod/forge-remotes.toml"
}

## Read the clone URLs `source` lists for the forge whose API origin is `api`.
export pure parse(source: Str, api: Str) -> Result[Remotes, Error] {
  guard let raw = codec.decode("toml", source) else { |problem| fail f"cannot decode forge remotes: {problem.message}" }
  let document = intent.record(raw, "forge remotes", ["forge"])?
  let table = intent.object_at(intent.object_at(document, "forge")?, api)?
  var remotes: Remotes = {}
  for {key: name, value: urls} in table {
    let where = f"forge remotes for {api}: {name}"
    fail f"{where} is not OWNER/REPO" unless rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(name)
    fail f"{where} is listed twice" when name.lower() in remotes
    let listed = intent.strings(urls, where)?
    fail f"{where} lists no clone URL" when listed.is_empty()
    for url in listed {
      fail f"{where} lists a clone URL that is not ssh://, https:// or git@" unless rx"^(ssh://|https://|git@)[^ \t\r\n]+$".matches(
        url,
      )
    }

    remotes = remotes.set(name.lower(), listed)
  }

  Ok(remotes)
}

## The clone URLs configured for the forge `GITHUB_API_URL` selects. Empty for github.com and for a
## forge without a table; a file that cannot be read or decoded is an error.
export proc configured() [fs, env, error] -> Result[Remotes, Error] {
  let none: Remotes = {}
  let api = github.api_base()
  return Ok(none) when api == github.public_api
  let location = file()
  return Ok(none) unless location.exists() ?? false
  guard let source = location.read_text() else { |problem| fail f"cannot read {location}: {problem.message}" }
  guard let remotes = parse(source, api) else { |problem| fail f"{location}: {problem.message}" }
  Ok(remotes)
}

## The lowercase repositories the forge reports `url` for.
export pure claimants(url: Str, remotes: Remotes) -> List[Str] {
  var found = []
  for {key: repository, value: urls} in remotes {
    if url in urls {
      found = [@found, repository]
    }
  }

  intent.sorted(found)
}

## Why a forge's configured clone URLs do not make a remote an origin of a repository.
export enum Refusal {
    Unconfigured,
    Unreported,
    ReportedFor(Str),
    Ambiguous(List[Str]),
}

## Why `url` is not a clone URL the forge reports for `name` alone, or null when it is.
export pure refusal(name: Str, url: Str, remotes: Remotes) -> Refusal? {
  let found = claimants(url, remotes)
  return null when found == [name.lower()]
  return Ambiguous(found) when found.len() > 1
  return ReportedFor(found[0]) when found.len() == 1
  if remotes.is_empty() { Unconfigured } else { Unreported }
}

## The refusal as the checkout's error.
export pure describe(why: Refusal, name: Str) -> Str {
  match why {
    Unconfigured => "origin is not a github.com remote or a forge path, and no clone URLs are configured for this forge"
    Unreported => f"origin is not a clone URL the forge reports for {name}"
    ReportedFor(owner) => f"origin is the forge's clone URL for {owner}, not {name}"
    Ambiguous(owners) => f"origin is a clone URL the forge reports for more than one repository: {owners.join(", ")}"
  }
}

## Where to clone or probe `name` from: github.com's address, or the forge's first configured clone URL
## once no other repository claims it.
export proc clone_url(name: Str) [fs, env, error] -> Result[Str, Error] {
  return Ok(f"https://github.com/{name}.git") when github.api_base() == github.public_api
  let remotes = configured()?
  guard let urls = remotes.get(name.lower()) else {
    fail f"no clone URL is configured for {name} on {github.api_base()}; list its ssh_url or clone_url in {file()}"
  }

  if let why = refusal(name, urls[0], remotes) {
    fail f"cannot clone {name}: {describe(why, name)}"
  }

  Ok(urls[0])
}
