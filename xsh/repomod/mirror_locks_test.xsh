##! Offline registry lock and hold parsing.
use mirror_locks as mirror

pure pkg(ecosystem: mirror.Ecosystem, name: Str, version: Str) -> mirror.Package { mirror.Package(ecosystem:, name:, version:) }

test cargo_and_uv [error] {
  let cargo = """
    version = 4
    [[package]]
    name = "one"
    version = "1"
    source = "registry+https://github.com/rust-lang/crates.io-index"
    checksum = "a"
    [[package]]
    name = "unverified"
    version = "2"
    source = "registry+https://github.com/rust-lang/crates.io-index"
    [[package]]
    name = "local"
    version = "3"
    source = "git+https://example.com"
    """
  assert mirror.parse_cargo_lock(cargo)? == [pkg(.Cargo, "one", "1"), pkg(.Cargo, "unverified", "2")]
  let checked = mirror.cargo_check(cargo)?
  assert checked.packages == [pkg(.Cargo, "one", "1")]
  assert checked.unverified == [pkg(.Cargo, "unverified", "2")]
  assert checked.verified_text != null
  let uv = """
    version = 1
    requires-python = ">=3.13, <3.16"
    [[package]]
    name = "Requests_HTTP"
    version = "2.0"
    source = {registry = "https://example.com"}
    [[package]]
    name = "local"
    version = "1"
    source = {editable = "."}
    """
  assert mirror.parse_uv_lock(uv)? == [pkg(.Pypi, "requests-http", "2.0")]
  assert mirror.uv_lock_requires_python(uv)? == ">=3.13, <3.16"
  assert mirror.admits_fleet_python(">3.15")?
  assert !mirror.admits_fleet_python("<3.15")?
  assert mirror.uv_lock_requires_python("requires-python = 315") is Err(_)
  assert mirror.uv_lock_requires_python("requires-python = '>=3.x'") is Err(_)
}

test pnpm_documents_targets_and_tarballs [error] {
  let text = """
    ---
    lockfileVersion: '9.0'
    importers: {}
    ---
    packages:
      '@scope/a@1.0.0':
        resolution: {integrity: sha512-a}
        os: [linux]
        cpu: [arm64]
      android@1.0.0:
        resolution: {integrity: sha512-b}
        os: [android]
      neither@1.0.0:
        resolution: {integrity: sha512-c}
        os: ['!darwin', '!linux']
      okay@https://npm.example/t.tgz:
        resolution: {integrity: sha512-d, tarball: 'https://npm.example/t.tgz'}
        version: 2.0.0
      external@1.0.0:
        resolution: {integrity: sha512-e, tarball: 'https://evil.example/x'}
      missing@1.0.0:
        resolution: {tarball: 'https://npm.example/x'}
    """
  let expected = [pkg(.Npm, "@scope/a", "1.0.0"), pkg(.Npm, "okay", "2.0.0")]
  assert mirror.parse_pnpm_lock(text, ["https://npm.example/"])? == expected
  assert mirror.parse_pnpm_lock("packages: [", []) is Err(_)
}

test holds_and_served [error] {
  let holds = """
    [[pypi]]
    name = "Requests_HTTP"
    version = "1.0RC1"
    reason = "waiting"
    """
  let parsed = mirror.parse_holds(holds, "mirror-holds.toml")?
  assert parsed.len() == 1
  assert parsed[0].package == pkg(.Pypi, "requests-http", "1.0rc1")
  let served = [mirror.Served(ecosystem: .Pypi, name: "requests-http", versions: set.from(["1.0rc1"]))]
  assert mirror.is_served(pkg(.Pypi, "requests_http", "1.0RC1"), served)
  let duplicate = holds + "\n[[pypi]]\nname='requests-http'\nversion='1.0rc1'\nreason='another'\n"
  assert mirror.parse_holds(duplicate, "holds") is Err(_)
  assert mirror.parse_holds("[[pypi]]\nname='a'\nversion='1'", "holds") is Err(_)
  assert mirror.parse_holds("[[golang]]\nname='a'\nversion='1'\nreason='x'", "holds") is Err(_)
}

test pnpm_merges_typed_values_and_document_replacement [error] {
  let text = """
    defaults: &common
      resolution: {integrity: sha512-x}
      os: [linux]
    packages:
      merged@1.0.0:
        <<: *common
      replaced@1.0.0:
        resolution: {integrity: old}
    ---
    packages:
      replaced@1.0.0:
        resolution: {tarball: https://registry.example/file}
      scalar@1.0.0:
        resolution: {integrity: x}
        os: false
    """
  assert mirror.parse_pnpm_lock(text, ["https://registry.example/"])? == [pkg(.Npm, "merged", "1.0.0"), pkg(.Npm, "scalar", "1.0.0")]
}

test pnpm_rejects_nonstring_package_keys {
  let text = "packages:\n  123: {resolution: {integrity: x}}\n  good@1.0: {resolution: {integrity: x}}\n"
  assert mirror.parse_pnpm_lock(text, []) is Err(_)
}

test normalized_served_and_read_holds [fs, error] {
  let normalized = mirror.normalize_served(.Pypi, {Requests_HTTP: ["1.0RC1", "1.0rc1"], "requests-http": ["2"]})
  assert normalized.len() == 1
  assert mirror.is_served(pkg(.Pypi, "REQUESTS_http", "1.0Rc1"), normalized)
  assert mirror.is_served(pkg(.Pypi, "requests-http", "2"), normalized)
  let temp = fs.tempdir()?
  let file = temp.host_path()? / "holds.toml"
  file.write_atomic("[[cargo]]\nname='a_b'\nversion='1'\nreason='x'\n")?
  let result = mirror.read_holds(file)?
  assert result.len() == 1 and result[0].package == pkg(.Cargo, "a-b", "1")
  assert mirror.read_holds(temp.host_path()? / "absent") is Err(_)
}

test yaml_inline_documents_and_directives [error] {
  let text = "--- {packages: {a@1: {resolution: {integrity: x}}}}\n...\n%YAML 1.2\n--- {packages: {b@2: {resolution: {integrity: y}}}}\n"
  assert mirror.parse_pnpm_lock(text, [])? == [pkg(.Npm, "a", "1"), pkg(.Npm, "b", "2")]
}

test invalid_specifier_is_always_rejected {
  assert mirror.admits_fleet_python(">=99,invalid") is Err(_)
  assert mirror.admits_fleet_python(">=3.15.*") is Err(_)
}

test agrees_with_python_oracle [error] {
  let text = """
    ---
    packages:
      '@scope/a@1.0':
        resolution: {integrity: x}
        os: [linux]
      android@2.0:
        resolution: {integrity: y}
        os: [android]
    ---
    packages:
      tail@3.0:
        resolution: {integrity: z}
    """
  let expected = json.decode("{\"labels\":[\"npm:@scope/a@1.0\",\"npm:tail@3.0\"],\"canonical\":[\"some-pkg\",\"1.0rc1\"],\"admitted\":{\">=3.15\":true,\"<3.15\":false,\"==3.15.*\":true,\">3.15\":true}}")?.require(Map[Str, Any])?
  let labels = [mirror.label(item) for item in mirror.parse_pnpm_lock(text, ["https://example/"])?] |> sort |> collect()
  assert labels == expected.get("labels")?.require(List[Str])?
  let item = mirror.package_key(pkg(.Pypi, "Some_Pkg", "1.0RC01"))
  assert [item.name, item.version] == expected.get("canonical")?.require(List[Str])?
  let admitted = expected.get("admitted")?.require(Map[Str, Bool])?
  for entry in admitted { assert mirror.admits_fleet_python(entry.key)? == entry.value }
}
