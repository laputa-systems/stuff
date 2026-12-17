##! Alpine mirror metadata parsing and rendering fixtures.
use alpine_manifest as alpine

const sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

pure package(arch: Str, name: Str, version: Str, repository = "main") -> alpine.Package {
  alpine.Package(
    arch:,
    name:,
    version:,
    repository:,
    url: f"https://example.invalid/{repository}/{arch}/{name}-{version}.apk",
    sha256: sha,
  )
}

pure fixture() -> alpine.Manifest {
  alpine.Manifest(
    branch: "v3.24",
    key: "keys/stuff-1234abcd.rsa.pub",
    packages: [package("x86_64", "make", "4.4.1-r4"), package("aarch64", "make", "4.4.1-r4")],
  )
}

test manifest_roundtrip_and_urls {
  let expected = fixture()
  let encoded = alpine.render_manifest(expected)
  let parsed = alpine.parse_manifest(encoded)?
  assert parsed.packages == [expected.packages[1], expected.packages[0]]
  assert alpine.render_manifest(parsed) == encoded
  assert alpine.key_name(parsed) == "stuff-1234abcd.rsa.pub"
  let repository = alpine.AlpineRepository(base: "https://mirror.invalid/alpine/", manifest: parsed, key_sha256: sha)
  assert alpine.key_url(repository) == "https://mirror.invalid/alpine/keys/stuff-1234abcd.rsa.pub"
  assert alpine.key_destination(repository) == "/etc/apk/keys/stuff-1234abcd.rsa.pub"
  assert alpine.repository_urls(repository) == [
    "https://mirror.invalid/alpine/v3.24/main",
    "https://mirror.invalid/alpine/v3.24/community",
  ]
  assert alpine.package_url(repository, parsed.packages[0]) == "https://mirror.invalid/alpine/v3.24/main/aarch64/make-4.4.1-r4.apk"
  assert alpine.missing_arches(parsed, alpine.Pin(name: "make", version: "4.4.1-r4")).is_empty()
  let one = {...parsed, packages: [parsed.packages[1]]}
  assert alpine.missing_arches(one, alpine.Pin(name: "make", version: "4.4.1-r4")) == ["aarch64"]
}

test validation_refuses_bad_or_duplicate_packages {
  let encoded = alpine.render_manifest(fixture())
  for broken in [
    encoded.replace("v3.24", with: "edge"),
    encoded.replace("main", with: "testing"),
    encoded.replace(sha, with: "bad"),
    encoded.replace("x86_64", with: "armv7"),
    encoded + "unknown = 1\n",
  ] {
    assert alpine.parse_manifest(broken) is Err(_), broken
  }

  let duplicate = {...fixture(), packages: [fixture().packages[0], fixture().packages[0]]}
  let result = alpine.parse_manifest(alpine.render_manifest(duplicate))
  assert result is Err(_)
  if let Err(problem) = result { assert "twice" in problem.message }
  assert alpine.parse_manifest(encoded.replace("https://", with: "http://")) is Err(_)
  assert alpine.parse_manifest(encoded.replace("https://", with: "https://bad ")) is Err(_)
  assert alpine.parse_manifest(encoded.replace("https://", with: "https://bad\\u001c")) is Err(_)
}

test package_sort_follows_version_before_repository {
  let rows = [package("x86_64", "pkg", "2.0", "community"), package("x86_64", "pkg", "1.0", "main")]
  let parsed = alpine.parse_manifest(alpine.render_manifest({...fixture(), packages: rows}))?
  assert [item.version for item in parsed.packages] == ["1.0", "2.0"]
}

test schema_numeric_equivalence_and_invalid_structures {
  let text = alpine.render_manifest(fixture())
  assert alpine.parse_manifest(text.replace("schema_version = 1", with: "schema_version = true")) is Ok(_)
  assert alpine.parse_manifest(text.replace("schema_version = 1", with: "schema_version = 1.0")) is Ok(_)
  assert alpine.parse_manifest(text.replace("schema_version = 1", with: "schema_version = 2")) is Err(_)
  assert alpine.parse_manifest(
    "schema_version = 1\nbranch = 'v3.24'\nkey = 'keys/stuff-1234abcd.rsa.pub'\npackage = 'x'\n",
  ) is Err(_)
}

proc write(root: Path, relative: Str, text: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write_atomic(text)
  Ok()
}

test load_checks_key_and_leaf_symlinks [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let text = alpine.render_manifest(fixture())
  write(root, "alpine.toml", text)
  write(root, "keys/stuff-1234abcd.rsa.pub", "fixture key\n")
  let loaded = alpine.load("https://mirror.invalid/", root / "alpine.toml")?
  assert loaded.key_sha256 == hash.sha256(bytes.from_text("fixture key\n")).hex()
  let file = root / "alpine.toml"
  let key = root / "keys/stuff-1234abcd.rsa.pub"
  file.unlink()
  write(root, "real.toml", text)
  let original = root / "real.toml"
  let link = run.capture --text ln -s $original $file
  assert link.status.ok
  assert alpine.load("https://mirror.invalid/", file) is Err(_)
  file.unlink()
  write(root, "alpine.toml", text)
  key.unlink()
  write(root, "real.pub", "fixture key\n")
  let target = root / "real.pub"
  let key_link = run.capture --text ln -s $target $key
  assert key_link.status.ok
  assert alpine.load("https://mirror.invalid/", file) is Err(_)
}
