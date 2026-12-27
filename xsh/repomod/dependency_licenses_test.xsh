##! Exercise report choices, evidence binding and separation from licensing lint.
use dependency_license_evidence as evidence
use dependency_model as model
use dependency_wire as wire
use licensing

test evaluate_alternatives_and_joint_obligations {
  assert licensing.audit_choice("MIT OR Apache-2.0").terms == "Apache-2.0"
  for item in ["MIT OR GPL-2.0-only", "GPL-2.0-only/MIT", "LGPL-3.0-only AND ISC OR MIT"] {
    assert licensing.audit_choice(item) == licensing.Choice(terms: "MIT", classification: .Permissive), item
  }
  for item in ["MIT AND GPL-2.0-only", "(Apache-2.0 OR MIT) AND MPL-2.0+", "AGPL-3.0-only OR EPL-2.0", "LGPL-2.1-or-later"] {
    assert licensing.audit_choice(item).classification == .Copyleft, item
  }
  let exception = "GPL-2.0-only WITH Classpath-exception-2.0"
  assert licensing.audit_choice(exception) == licensing.Choice(terms: exception, classification: .Copyleft)
  assert licensing.audit_choice("MIT AND LicenseRef-local").classification == .Review
  assert licensing.audit_choice("GPL-3.0-only OR LicenseRef-other").classification == .Review
  for item in ["", "NOASSERTION", "MIT OR", "MIT OR missing", "(MIT WITH LLVM-exception) WITH LLVM-exception"] {
    assert licensing.audit_choice(item).classification == .Unresolved, item
  }
  assert licensing.parse_spdx(exception) is Err(_)
  assert licensing.parse_spdx("EPL-2.0") is Err(_)
}

pure example_instance() -> model.Instance {
  let key = "pkg:cargo/example@1.0.0"
  model.Instance(
    id: key, purl: key, component: "pkg:cargo/example", version: "1.0.0", source_kind: "registry",
    context: "", registry_url: "https://github.com/rust-lang/crates.io-index",
    repository_url: null, vcs_url: null, commit: null, first_party: false,
  )
}

test bind_declarations_to_exact_manifests [error] {
  let header = "[package]\nname='example'\nversion='1.0.0'\n"
  let source = header + "license='MIT'\n"
  let key = "pkg:cargo/example@1.0.0"
  assert evidence.declaration(source, key)? == evidence.Evidence(license: "MIT", sha256: hash.sha256(bytes.from_text(source)).hex())
  assert evidence.declaration(header + "license-file='COPYING'", key)? == null
  assert evidence.declaration(header + "license=' '", key)? == null
  for mismatch in ["pkg:cargo/example@1.0.1", "pkg:cargo/other@1.0.0"] {
    assert evidence.declaration(source, mismatch) is Err(_)
  }
  let public = example_instance()
  assert evidence.eligible(public)
  assert ! evidence.eligible({...public, registry_url: "https://other.example"})
  assert ! evidence.eligible({...public, first_party: true})
  assert ! evidence.eligible({...public, version: "1.0.1"})
  assert ! evidence.eligible({...public, source_kind: "git"})
}

test refuse_invalid_reviewed_evidence [fs, error] { |ctx|
  let path = ctx.temp_root / "licenses.json"
  let key = "pkg:cargo/example@1.0.0"
  let digest = hash.sha256(bytes.from_text("test")).hex()
  for row in [["other@1", "MIT", digest], ["pkg:cargo/example", "MIT", digest], [key, " ", digest], [key, "MIT", "bad"]] {
    let entries: Map[Str, evidence.Evidence] = {}
    path.write(json.encode(entries.set(row[0], evidence.Evidence(license: row[1], sha256: row[2])))?)
    assert evidence.load(path) is Err(_)
  }
}

test refresh_keeps_absent_declarations_and_rejects_conflicts [fs, process, env, time, error] { |ctx|
  let cli = (ctx.file.parent() / "license_snapshot.xsh").resolve()?
  let root = ctx.temp_root
  let folder = root / "fleet/dependencies/v1"
  (folder / "repos/acme").mkdir()
  let entries: Map[Str, model.IndexEntry] = {"acme/app": {commit: "abc", inputs_fingerprint: "fp", state: "complete"}}
  (folder / "index.json").write(wire.serialize(wire.index_dict(entries, 11))?)
  let item = example_instance()
  let component = item.component
  let key = item.purl
  let base = model.repository_data("acme/app", [], [], "fp")
  let repo: model.RepositoryData = {...base, instances: [item], components: [{purl: component, ecosystem: "cargo", name: "example", display_name: "example"}]}
  (folder / "repos/acme/app.json").write(wire.serialize(wire.repository_dict(repo))?)
  let index = root / "fleet/policy/cargo-licenses.json"
  index.parent().mkdir()
  let old = evidence.Evidence(license: "ISC", sha256: hash.sha256(bytes.from_text("other")).hex())
  index.write(json.encode({"pkg:cargo/other@1": old})?)
  let file = root / "cache/example-1.0.0/Cargo.toml"
  file.parent().mkdir()
  let source = "[package]\nname='example'\nversion='1.0.0'\nlicense='MIT'\n"
  file.write(source)
  let result = cd (root) { run.capture --text ${ctx.xsh_bin} $cli -- cache }?
  assert result.status.ok, result.stderr
  index.write(result.stdout)
  let records = evidence.load(index)?
  assert records.get("pkg:cargo/other@1")? == old
  assert records.get(key)? == evidence.declaration(source, key)?
  assert "pkg:cargo/example" in result.stdout.split("pkg:cargo/other")[0]
  file.write(source + "\n")
  let conflict = cd (root) { run.capture --text ${ctx.xsh_bin} $cli -- cache }?
  assert ! conflict.status.ok and "conflicting manifest" in conflict.stderr
}
