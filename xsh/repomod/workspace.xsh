##! Cargo workspace exclusions for repository checks.

use fleet.intent
use git_reads

## Read Cargo workspace exclusion prefixes when the manifest is available and valid.
export proc workspace_excluded(root: Path) [fs] -> List[Str] {
  let source = fp"{root}/Cargo.toml".read_text()
  guard let text = source else { return [] }
  guard let document = toml.decode(text) else { return [] }
  guard let table = document.require(intent.Object) else { return [] }
  guard let workspace = intent.object_at(table, "workspace") else { return [] }
  guard let entries = intent.field(workspace, "exclude").require(List[Any]) else { return [] }
  let prefixes = collect {
    for entry in entries {
      if let Ok(value) = entry.require(Str) {
        yield value when value != "" and value != "."
      }
    }
  }
  prefixes
}

## Directories of the checkout that Git ignores in full, as paths with a trailing slash.
## Build output and caches hold other projects' files that no change here can fix.
export proc ignored_directories(root: Path) [fs, process, error] -> List[Str] {
  return [] unless (root / ".git").kind(follow_symlinks: true)? != null
  guard let listed = git_reads.listed(root, ["--others", "--ignored", "--exclude-standard", "--directory"]) else {
    return []
  }
  [item for item in listed if item.ends_with("/")]
}

## Normalize path segments for lexical comparisons.
export pure parts(value: Str) -> List[Str] {
  let root = if value.starts_with("/") { ["/"] } else { [] }
  root + [part for part in value.split("/") if part != "" and part != "."]
}

## Test whether an excluded workspace directory contains a file.
export pure excluded(prefixes: List[Str], relative: Str) -> Bool {
  let segments = parts(relative)
  for prefix in prefixes {
    let fields = parts(prefix)
    if ! fields.is_empty() and fields.len() <= segments.len() and segments[..fields.len()] == fields { return true }
  }

  false
}
