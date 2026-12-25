##! Owned repositories that a producer's installer sources name.
##! Two forms count: a literal or github.com `owner/name`, and the owner table usr's sync writes as
##! `if tool in ["a", "b"] { return "owner" }`, with the renames on its `let repo =` line.

use casefold

const named = rx"(?:\x22|github\.com/)([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)"
const owner_table = rx"\bin \[([^\]]*)\] \{ return \x22([^\x22]+)\x22 \}"
const owner_return = rx"\breturn \x22([^\x22]+)\x22"
const renamed = rx"== \x22([^\x22]+)\x22 \{ \x22([^\x22]+)\x22 \}"

## One repository reference, as owner and name.
export type Reference = {owner: Str, name: Str}

pure repository(name: Str) -> Str {
  let trimmed = rx"\.+$".replace(name, with: "")
  if trimmed.ends_with(".git") { trimmed[0..trimmed.byte_len() - 4] } else { trimmed }
}

pure references(source: Str, file: Str, owners: List[Str]) -> Result[List[Reference], Error] {
  var found: List[Reference] = []
  for hit in named.find(source) {
    let parts = named.captures(hit.text)
    if casefold.fold(parts[1]) in owners { found += [{owner: parts[1], name: repository(parts[2])}] }
  }

  var renames: Map[Str] = {}
  for line in source.split("\n") {
    continue unless line.trim().starts_with("let repo = ")
    for hit in renamed.find(line) {
      let parts = renamed.captures(hit.text)
      renames = renames.set(parts[1], parts[2])
    }
  }
  var listed = 0
  for hit in owner_table.find(source) {
    let parts = owner_table.captures(hit.text)
    continue unless casefold.fold(parts[2]) in owners
    listed += 1
    for tool in rx"\x22([^\x22]+)\x22".find(parts[1]) {
      let name = tool.text[1..tool.text.byte_len() - 1]
      found += [{owner: parts[2], name: renames.get(name) ?? name}]
    }
  }

  let returned = [
    hit for hit in owner_return.find(source) if casefold.fold(owner_return.captures(hit.text)[1]) in owners
  ]
  fail f"{file} selects an owner without listing its tools" unless returned.len() == listed
  Ok(found)
}

pure key(item: Reference) -> Str { casefold.fold(f"{item.owner}/{item.name}") }

## Repositories under the owners named by the JSON and XSH files in the installer directory,
## except its `test_` files, one row each, sorted.
export proc repositories(root: Path, installer: Str, owners: List[Str]) [fs, error] -> Result[List[Reference], Error] {
  let directory = root / installer
  fail f"{installer} is not a directory" unless directory.is_dir() ?? false
  let folded = [casefold.fold(owner) for owner in owners]
  var found: Map[Reference] = {}
  var sources = 0
  for child in fs.children(directory)? {
    continue when child.name.starts_with("test_") or ! (child.name.ends_with(".json") or child.name.ends_with(".xsh"))
    let file = directory / child.name
    fail f"{installer}/{child.name} is not a regular file" when (file.is_symlink() ?? false) or ! (file.is_file() ?? false)
    sources += 1
    for item in references(file.read_text()?, f"{installer}/{child.name}", folded)? { found = found.set(key(item), item) }
  }

  fail f"{installer} has no installer source" when sources == 0
  Ok(found.values() |> sort-by(key) |> collect())
}
