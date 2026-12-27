##! Print the reviewed index plus declarations available in an explicit crates.io source directory.
use dependency_license_evidence as evidence
use dependency_load

cli main(directory: Path) [fs, error, io] {
  let inventory = dependency_load.load_inventory(p"fleet/dependencies/v1")?
  let path = p"fleet/policy/cargo-licenses.json"
  var rows = evidence.load(path)?
  var seen: Set[Str] = set.empty()
  for {key: _, value: repo} in inventory.repositories {
    let names = {item.purl: item.name for item in repo.components}
    for item in repo.instances {
      continue unless evidence.eligible(item) and item.purl not in seen
      seen = seen.add(item.purl)
      let name = names.get(item.component)?
      let version = item.version ?? ""
      continue unless rx"^[A-Za-z0-9_-]+$".matches(name) and rx"^[A-Za-z0-9.+_-]+$".matches(version)
      let manifest = directory / f"{name}-{version}" / "Cargo.toml"
      continue unless manifest.exists()
      guard let entry = evidence.declaration(manifest.read_text()?, item.purl)? else { continue }
      if let Ok(old) = rows.get(item.purl) {
        fail f"conflicting manifest for {item.purl}" unless old == entry
      }
      rows = rows.set(item.purl, entry)
    }
  }

  let lines = [f"  {json.encode(key)?}: {json.encode(rows.get(key)?)?}" for key in rows.keys() |> sort |> collect()]
  let document = "{\n" + lines.join(",\n") + "\n}"
  print $document
}
