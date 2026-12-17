##! Inspect and plan release handoff updates for source locks.
use casefold
use finding
use fleet.intent
use handoff_model as model
use jsonout
use ownedpolicy

type Object = Map[Str, Any]

enum PinKind { Asset, Archive }

type Match = {kind: PinKind, repository: Str, revision: Str, asset: Str}

type Hit = {relative: Str, entry: Object, matched: Match}

type Document = {value: Any, nodes: List[YamlNode]}

const rule = "release-handoff"
const unscanned = [".git", ".work", ".venv", "node_modules", "target", "__pycache__", "fixtures", "testdata"]

pure field(row: Object, name: Str) -> Any { intent.field(row, name) }

pure text(value: Any) -> Str? { if let Ok(v) = value.require(Str) { v } else { null } }

pure kind_name(kind: PinKind) -> Str { if kind == .Asset { "release-asset" } else { "source-archive" } }

pure pinned(value: Any, producer: model.Producer) -> Match? {
  guard let url = text(value) else { return null }
  let asset = rx"^https://github\.com/([^/]+/[^/]+)/releases/download/release-([0-9a-f]{40})/([^/?#]+)$".captures(url)
  if ! asset.is_empty() and casefold.fold(asset[1]) == casefold.fold(producer.repository) {
    return Match(kind: .Asset, repository: asset[1], revision: asset[2], asset: asset[3])
  }

  let archive = rx"^https://codeload\.github\.com/([^/]+/[^/]+)/tar\.gz/([0-9a-f]{40})$".captures(url)
  if ! archive.is_empty() and casefold.fold(archive[1]) == casefold.fold(producer.repository) {
    return Match(kind: .Archive, repository: archive[1], revision: archive[2], asset: "")
  }

  null
}

pure path_key(path: Path) -> Str { f"{path}" }

proc walk(root: Path) -> Result[List[Path], Error] {
  let children = fs.children(root)? |> collect()
  var result = []
  var directories = []
  for child in children {
    let entry = child.path
    if entry.is_dir() ?? false {
      if entry.name() not in unscanned and ! (entry.is_symlink() ?? false) { directories += [entry] }
    } else if entry.name() == "sources.lock.json" and ! (entry.is_symlink() ?? false) {
      result += [entry]
    }
  }

  for entry in (directories |> sort-by(path_key) |> collect()) { result += walk(entry)? }
  Ok(result)
}

proc source_locks(root: Path) -> Result[List[Path], Error] { walk(root) }

# JSON's surrogate-pair escapes are valid but unsupported by yaml.compose. Decode
# each already-validated JSON string token with the native codec, retaining order.
pure yaml_compatible_json(source: Str) -> Result[Str, Error] {
  let input = bytes.from_text(source)
  let tokens = rx"\x22(?:\\.|[^\x22\\])*\x22".find(source)
  var cursor = 0
  var output = ""
  for token in tokens {
    output += input[cursor..token.start] as Str
    let raw = input[token.start..token.end] as Str
    let decoded = codec.decode("json", raw)?.require(Str)?
    output += codec.encode("json", decoded)?
    cursor = token.end
  }

  output += input[cursor..] as Str
  Ok(output)
}

pure document(source: Str) -> Result[Document, Error] {
  let value = codec.decode("json", source)?
  let documents = yaml.compose(yaml_compatible_json(source)?)?
  fail "invalid JSON document structure" unless documents.len() == 1 and ! documents[0].is_empty()
  Ok(Document(value:, nodes: documents[0]))
}

pure collect_hits(nodes: List[YamlNode], index: Int, raw: Any, relative: Str, producer: model.Producer) -> List[Hit] {
  let node = nodes[index]
  var result: List[Hit] = []
  if node.kind == "mapping" {
    guard let row = raw.require(Object) else { return [] }
    if let matched = pinned(field(row, "url"), producer) { result = [@result, Hit(relative:, entry: row, matched:)] }
    for pair in node.entries {
      let name = nodes[pair.key].text
      result = [@result, @collect_hits(nodes, pair.value, field(row, name), relative, producer)]
    }
  } else if node.kind == "sequence" {
    guard let items = raw.require(List[Any]) else { return [] }
    for position, child in node.items {
      result = [@result, @collect_hits(nodes, child, items[position], relative, producer)]
    }
  }

  result
}

proc all_hits(root: Path, producer: model.Producer) -> Result[List[Hit], Error] {
  var result: List[Hit] = []
  for path in source_locks(root)? {
    let relative = f"{path.relative_to(root)}"
    let parsed = document(path.read_text()?)?
    result = [@result, @collect_hits(parsed.nodes, 0, parsed.value, relative, producer)]
  }

  Ok(result)
}

## Identify release-asset and source-archive pin kinds present in source locks.
export proc pins(root: Path, producer: model.Producer) [fs, error] -> Result[Set[Str], Error] {
  Ok(set.from([kind_name(hit.matched.kind) for hit in all_hits(root, producer)?]))
}

## Report stale source-lock pins and whether their release metadata is available.
export proc findings(
  root: Path,
  repository: Str,
  handoff: model.Handoff,
) [fs, error] -> Result[List[finding.Finding], Error] {
  let result: List[finding.Finding] = collect {
    for hit in all_hits(root, handoff.producer)? {
      continue when hit.matched.revision == handoff.revision
      let published = if hit.matched.kind == .Asset { handoff.assets != null } else { handoff.archive_sha256 != null }
      let suffix = if published { "" } else { ", which is not published" }
      let url = text(field(hit.entry, "url")) ?? ""
      let tag = "release-" + handoff.revision
      let message = f"{hit.relative} pins {url}; {handoff.producer.repository} released {tag}{suffix}"
      yield finding.finding(repository, rule, hit.relative, message, fixable: published)
    }
  }
  Ok(result)
}

pure asset_for(name: Str, assets: Map[Str, model.ReleaseAsset]) -> Result[model.ReleaseAsset, Error] {
  if let Ok(asset) = assets.get(name) { return Ok(asset) }
  let shape = rx"\d+".replace(name, with: "#")
  let matches = [entry.value for entry in assets if rx"\d+".replace(entry.value.name, with: "#") == shape]
  fail f"the release has {if matches.is_empty() { "no asset" } else { "several assets" }} matching {name}" unless matches.len() == 1
  Ok(matches[0])
}

pure moved_version(version: Str, old_asset: Str, new_asset: Str) -> Result[Str, Error] {
  let old = [entry.text for entry in rx"\d+|\D+".find(old_asset)]
  let new = [entry.text for entry in rx"\d+|\D+".find(new_asset)]
  for begin in range(old.len()) {
    for offset in range(old.len() - begin) {
      let end = begin + offset + 1
      continue unless old[begin..end].join("") == version
      return Ok("") when begin >= new.len()
      let cap = if end < new.len() { end } else { new.len() }
      return Ok(new[begin..cap].join(""))
    }
  }

  fail f"cannot derive the new version of {old_asset}: {version} is not part of its name"
}

pure moved_entry(entry: Object, order: List[Str], hit: Match, handoff: model.Handoff) -> Result[Object, Error] {
  var url = ""
  var digest = ""
  var size = null
  var asset_name = ""
  if hit.kind == .Asset {
    guard let assets = handoff.assets else { fail f"release-{handoff.revision} is not published" }
    let asset = asset_for(hit.asset, assets)?
    asset_name = asset.name
    url = f"https://github.com/{hit.repository}/releases/download/release-{handoff.revision}/{asset.name}"
    digest = asset.sha256
    size = asset.size
  } else {
    guard let value = handoff.archive_sha256 else { fail f"the source archive of {handoff.revision} was not resolved" }
    url = f"https://codeload.github.com/{hit.repository}/tar.gz/{handoff.revision}"
    digest = value
  }

  var updated = entry
  for key in order {
    let value = field(entry, key)
    if key == "url" {
      updated = updated.set(key, url)
    } else if key == "sha256" {
      updated = updated.set(key, digest)
    } else if key == "size" and size != null {
      updated = updated.set(key, size)
    } else if key in ["sha512", "size"] {
      let original = text(field(entry, "url")) ?? ""
      fail f"release metadata cannot verify the {key} pin of {original}"
    } else if value == "release-" + hit.revision {
      updated = updated.set(key, "release-" + handoff.revision)
    } else if value == hit.revision {
      updated = updated.set(key, handoff.revision)
    } else if key == "version" {
      guard let version = value.require(Str) else { continue }
      if hit.kind == .Asset {
        updated = updated.set(key, moved_version(version, hit.asset, asset_name)?)
      } else {
        let name = text(field(entry, "name"))
        let normalized = if name == null { "" } else { casefold.fold(name.replace("_", with: "-")) }
        guard let next = handoff.package_versions.get(normalized) else {
          let shown = if name == null { "None" } else { ownedpolicy.repr(name) }
          let rev = if handoff.revision.byte_len() <= 12 { handoff.revision } else { handoff.revision[..12] }
          fail f"cannot derive the version {version} of {shown} at {rev}"
        }
        updated = updated.set(key, next)
      }
    }
  }

  Ok(updated)
}

type Transformed = {value: Any, changed: Bool}

pure transform(nodes: List[YamlNode], index: Int, raw: Any, handoff: model.Handoff) -> Result[Transformed, Error] {
  let node = nodes[index]
  if node.kind == "mapping" {
    guard let row = raw.require(Object) else { return Ok(Transformed(value: raw, changed: false)) }
    var updated = row
    var changed = false
    if let pin = pinned(field(row, "url"), handoff.producer) {
      if pin.revision != handoff.revision {
        updated = moved_entry(row, [nodes[pair.key].text for pair in node.entries], pin, handoff)?
        changed = true
      }
    }

    for pair in node.entries {
      let key = nodes[pair.key].text
      let child = transform(nodes, pair.value, field(updated, key), handoff)?
      if child.changed {
        updated = updated.set(key, child.value)
        changed = true
      }
    }

    return Ok(Transformed(value: updated, changed:))
  }

  if node.kind == "sequence" {
    guard let items = raw.require(List[Any]) else { return Ok(Transformed(value: raw, changed: false)) }
    var updated: List[Any] = []
    var changed = false
    for position, child in node.items {
      let found = transform(nodes, child, items[position], handoff)?
      updated = [@updated, found.value]
      if found.changed { changed = true }
    }

    return Ok(Transformed(value: updated, changed:))
  }

  Ok(Transformed(value: raw, changed: false))
}

pure encoded_string(value: Str, ascii: Bool) -> Result[Str, Error] {
  if ascii { Ok(jsonout.string(value)) } else { codec.encode("json", value) }
}

pure padding(level: Int) -> Str {
  var result = ""
  for _ in range(level * 2) { result += " " }
  result
}

pure render(nodes: List[YamlNode], index: Int, raw: Any, level: Int, ascii: Bool) -> Result[Str, Error] {
  let node = nodes[index]
  if node.kind == "mapping" {
    let row = raw.require(Object)?
    var entries = []
    for pair in node.entries {
      let key = nodes[pair.key].text
      let rendered = render(nodes, pair.value, field(row, key), level + 1, ascii)?
      entries += [padding(level + 1) + encoded_string(key, ascii)? + ": " + rendered]
    }

    return Ok("{}") when entries.is_empty()
    return Ok("{\n" + entries.join(",\n") + "\n" + padding(level) + "}")
  }

  if node.kind == "sequence" {
    let values = raw.require(List[Any])?
    let entries = collect {
      for position, child in node.items {
        yield padding(level + 1) + render(nodes, child, values[position], level + 1, ascii)?
      }
    }
    return Ok("[]") when entries.is_empty()
    return Ok("[\n" + entries.join(",\n") + "\n" + padding(level) + "]")
  }

  if let Ok(value) = raw.require(Str) { return encoded_string(value, ascii) }
  codec.encode("json", raw)
}

## Plan safe source-lock updates while retaining supported canonical JSON layout.
export proc plan(root: Path, handoff: model.Handoff) [fs, error] -> Result[Map[Str, Str], Error] {
  var changes: Map[Str, Str] = {}
  for path in source_locks(root)? {
    let relative = f"{path.relative_to(root)}"
    let original = path.read_text()?
    let parsed = document(original)?
    let transformed = transform(parsed.nodes, 0, parsed.value, handoff)?
    continue unless transformed.changed
    let ascii = render(parsed.nodes, 0, parsed.value, 0, true)? + "\n" == original
    if ! ascii {
      fail f"cannot preserve the layout of {relative}" unless render(parsed.nodes, 0, parsed.value, 0, false)? + "\n" == original
    }

    changes = changes.set(relative, render(parsed.nodes, 0, transformed.value, 0, ascii)? + "\n")
  }

  Ok(changes)
}
