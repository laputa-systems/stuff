##! Cargo dependency extraction from in-memory source inputs.

use dependency_cargo as cargo
use dependency_model as model

test matches_cargo_names {
  for path in ["Cargo.toml", "a/Cargo.toml", "Cargo.lock", "vendor/x/Cargo.lock"] { assert cargo.matches(path), path }
  for path in ["Cargo.toml.bak", "cargo.lock", "pyproject.toml"] { assert ! cargo.matches(path), path }
}

test unlocked_registry_declarations [error] {
  let manifest = "[package]\nname = \"app\"\nversion = \"0.1.0\"\n[dependencies]\nserde = \"1\"\n"
  let found = cargo.extract([model.input_content("Cargo.toml", manifest)], null, null)?
  assert found.projects == [{id: ".:cargo", ecosystem: "cargo", directory: "."}]
  assert found.components == [{purl: "pkg:cargo/serde", ecosystem: "cargo", name: "serde", display_name: "serde"}]
  assert found.instances == [model.instance("pkg:cargo/serde#", "pkg:cargo/serde", "pkg:cargo/serde", null, "registry")]
  assert found.edges.len() == 1
  assert found.edges[0].from_id == ".:cargo" and found.edges[0].to_id == "pkg:cargo/serde#"
  assert found.edges[0].scope == "runtime" and found.edges[0].resolution == "declared_only"
  assert found.edges[0].constraint == "1" and found.edges[0].evidence == [
    {path: "Cargo.toml", locator: "dependencies.serde"},
  ]
  assert [item.kind for item in found.issues] == ["missing_lock"]
  assert found.issues[0].path == "Cargo.lock"
}

test invalid_lock_reports_coverage [error] {
  let found = cargo.extract([model.input_content("Cargo.lock", "not_a_lock = true\n")], null, null)?
  assert found.issues == [model.issue("parse_error", "Cargo.lock has no package list", path: "Cargo.lock")]
}

test unlocked_git_pins_redact_and_resolve [error] {
  let manifest = "[package]\nname = \"app\"\n[dependencies]\npinned = { git = \"https://u:p@github.com/acme/pinned?secret=x\", rev = \"0123456789012345678901234567890123456789\" }\nfloating = { git = \"https://github.com/acme/floating\", branch = \"main\" }\n"
  let found = cargo.extract([model.input_content("Cargo.toml", manifest)], null, null)?
  let pinned = [item for item in found.instances if item.commit != null]
  assert pinned.len() == 1 and pinned[0].vcs_url == "https://github.com/acme/pinned"
  assert pinned[0].commit == "0123456789012345678901234567890123456789"
  assert [edge.resolution for edge in found.edges if edge.to_id == pinned[0].id] == ["resolved"]
  assert [edge.resolution for edge in found.edges if edge.to_id != pinned[0].id] == ["declared_only"]
}

test optional_feature_condition [error] {
  let manifest = "[package]\nname = \"app\"\n[features]\nz = [\"dep:serde\"]\na = [\"dep:serde\"]\n[dependencies]\nserde = { version = \"1\", optional = true }\n"
  let found = cargo.extract([model.input_content("Cargo.toml", manifest)], null, null)?
  assert found.edges.len() == 1
  assert found.edges[0].optional and found.edges[0].condition == "feature:a"
  assert found.edges[0].resolution == "declared_only"
}

test workspace_inheritance_targets_and_paths [error] {
  let root = model.input_content(
    "Cargo.toml",
    "[workspace]\nmembers = [\"app\", \"lib\"]\n[workspace.dependencies]\nserde = \"1\"\n",
  )
  let app = model.input_content(
    "app/Cargo.toml",
    "[package]\nname = \"app\"\n[dependencies]\nserde = { workspace = true }\nlocal = { package = \"lib\", path = \"../lib\" }\n[target.'cfg(unix)'.dev-dependencies]\nserde = \"1\"\n",
  )
  let library = model.input_content("lib/Cargo.toml", "[package]\nname = \"lib\"\nversion = \"1.0\"\n")
  let result = cargo.extract([root, app, library], null, null)?
  assert [item.id for item in result.projects] == ["app:cargo", "lib:cargo"]
  assert [item.path ?? "" for item in result.issues] == ["Cargo.lock"]
  let path_edges = [edge for edge in result.edges if edge.source_kind == "workspace"]
  assert path_edges.len() == 1 and path_edges[0].to_id == "pkg:local/lib@1.0#"
  assert path_edges[0].resolution == "resolved"
  let target_edges = [edge for edge in result.edges if edge.scope == "dev"]
  assert target_edges.len() == 1 and target_edges[0].condition == "cfg(unix)"
  assert target_edges[0].evidence[0].locator == "target.'cfg(unix)'.dev-dependencies.serde"
}

test lock_resolution_and_transitive_edges [error] {
  let manifest = model.input_content(
    "Cargo.toml",
    "[package]\nname = \"app\"\nversion = \"0.1.0\"\n[dependencies]\nfoo = \"1\"\nsyn = \"2\"\n",
  )
  let lock = model.input_content(
    "Cargo.lock",
    "version = 4\n[[package]]\nname = \"app\"\nversion = \"0.1.0\"\ndependencies = [\"foo\", \"syn 2.0.0\"]\n[[package]]\nname = \"foo\"\nversion = \"1.0.0\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\ndependencies = [\"syn 1.0.0\"]\n[[package]]\nname = \"syn\"\nversion = \"1.0.0\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\n[[package]]\nname = \"syn\"\nversion = \"2.0.0\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\n",
  )
  let found = cargo.extract([manifest, lock], null, null)?
  assert found.issues.is_empty()
  assert [edge.to_id for edge in found.edges if edge.relation == "direct"] == [
    "pkg:cargo/foo@1.0.0#",
    "pkg:cargo/syn@2.0.0#",
  ]
  let transitive = [edge for edge in found.edges if edge.relation == "transitive"]
  assert transitive.len() == 1 and transitive[0].from_id == "pkg:cargo/foo@1.0.0#" and transitive[0].to_id == "pkg:cargo/syn@1.0.0#"
  assert transitive[0].evidence[0].locator == "package[name=foo,version=1.0.0].dependencies[0]"
}

test lock_mismatch_and_registry_qualifiers [error] {
  let manifest = model.input_content(
    "Cargo.toml",
    "[package]\nname = \"app\"\nversion = \"1\"\n[dependencies]\nmissing = \"1\"\nprivate = { version = \"1\", registry = \"other\" }\n",
  )
  let lock = model.input_content(
    "Cargo.lock",
    "[[package]]\nname = \"app\"\nversion = \"1\"\ndependencies = [\"private\"]\n[[package]]\nname = \"private\"\nversion = \"1.2\"\nsource = \"registry+https://u:p@example.org/index?secret=hidden\"\n",
  )
  let found = cargo.extract([manifest, lock], null, null)?
  assert [item.kind for item in found.issues] == ["dynamic_value", "lock_mismatch"]
  let missing = [edge for edge in found.edges if edge.to_id == "pkg:cargo/missing#"]
  assert missing.len() == 1 and missing[0].resolution == "unknown"
  let private = [item for item in found.instances if item.component.starts_with("pkg:cargo/private")]
  assert private.len() == 1
  assert private[0].repository_url == "https://example.org/index"
  assert private[0].component == "pkg:cargo/private?repository_url=https%3A%2F%2Fexample.org%2Findex"
}

test workspace_lock_resolution [error] {
  let root = model.input_content(
    "Cargo.toml",
    "[workspace]\n[workspace.package]\nversion = \"1.0\"\n[workspace.dependencies]\nserde = \"1\"\n",
  )
  let app = model.input_content(
    "app/Cargo.toml",
    "[package]\nname = \"app\"\nversion.workspace = true\n[dependencies]\nserde.workspace = true\n",
  )
  let lock = model.input_content(
    "Cargo.lock",
    "[[package]]\nname = \"app\"\nversion = \"1.0\"\ndependencies = [\"serde\"]\n[[package]]\nname = \"serde\"\nversion = \"1.2\"\nsource = \"sparse+https://index.crates.io/\"\n",
  )
  let found = cargo.extract([root, app, lock], null, null)?
  assert found.issues.is_empty()
  assert found.edges.len() == 1 and found.edges[0].resolution == "resolved" and found.edges[0].resolved_version == "1.2"
  assert [item.source_kind for item in found.instances if item.component == "pkg:local/app"] == ["workspace"]
  assert found.edges[0].evidence.len() == 2
}

test multiple_source_contexts [error] {
  let manifest = model.input_content(
    "Cargo.toml",
    "[package]\nname = \"app\"\nversion = \"1\"\n[dependencies]\nfoo = \"1\"\n",
  )
  let lock = model.input_content(
    "Cargo.lock",
    "[[package]]\nname = \"app\"\nversion = \"1\"\ndependencies = [\"foo\"]\n[[package]]\nname = \"foo\"\nversion = \"1\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\n[[package]]\nname = \"foo\"\nversion = \"1\"\nsource = \"sparse+https://index.crates.io/\"\n",
  )
  let found = cargo.extract([manifest, lock], null, null)?
  let foos = [item for item in found.instances if item.component == "pkg:cargo/foo"]
  assert foos.len() == 2 and foos[0].id != foos[1].id
  assert [item.context for item in foos] == ["66234cb77eedd414", "72d26e008b1d618c"]
  assert found.edges.len() == 1 and found.edges[0].to_id == foos[0].id
}

test preserves_declaration_order [error] {
  let input = model.input_content(
    "Cargo.toml",
    "[package]\nname = \"app\"\n[dependencies]\nzeta = \"1\"\nalpha = \"2\"\nmid = \"3\"\n",
  )
  let found = cargo.extract([input], null, null)?
  assert [item.name for item in found.components] == ["zeta", "alpha", "mid"]
  assert [edge.to_id for edge in found.edges] == ["pkg:cargo/zeta#", "pkg:cargo/alpha#", "pkg:cargo/mid#"]
}

test workspace_inherited_path_context [error] {
  let root = model.input_content("Cargo.toml", "[workspace]\n[workspace.dependencies]\nlib = { path = \"../lib\" }\n")
  let app = model.input_content("app/Cargo.toml", "[package]\nname = \"app\"\n[dependencies]\nlib.workspace = true\n")
  let lib = model.input_content("lib/Cargo.toml", "[package]\nname = \"lib\"\n")
  let found = cargo.extract([root, app, lib], null, null)?
  assert [edge.to_id for edge in found.edges] == ["pkg:local/lib@0.0.0#"]
  assert found.edges[0].source_kind == "workspace"
}

test diagnostic_phase_order [error] {
  let b = model.input_content("b/Cargo.toml", "[package]\nname = \"b\"\n[dependencies]\nx = {}\n")
  let a = model.input_content("a/Cargo.toml", "[package]\nname = \"a\"\n[dependencies]\ny = {}\n")
  let found = cargo.extract([b, a], null, null)?
  assert [item.message for item in found.issues] == [
    "dependency has no version, path, or Git source",
    "dependency has no version, path, or Git source",
    "no lockfile at a/Cargo.lock",
    "cannot establish a version for y",
    "no lockfile at b/Cargo.lock",
    "cannot establish a version for x",
  ]
  assert [item.path ?? "" for item in found.issues] == [
    "b/Cargo.toml",
    "a/Cargo.toml",
    "a/Cargo.lock",
    "a/Cargo.toml",
    "b/Cargo.lock",
    "b/Cargo.toml",
  ]
}

test versioned_empty_lock_and_malformed_lock [error] {
  let empty = cargo.extract([model.input_content("Cargo.lock", "# This file is automatically @generated by Cargo.\n# It is not intended for manual editing.\nversion = 4\n")], null, null)?
  assert empty.issues.is_empty() and empty.instances.is_empty() and empty.edges.is_empty()
  for invalid in ["", "version = '4'\n", "version = 0\n", "version = 4\npackage = false\n", "version = 4\n[[package]]\nname = 'broken'\n"] {
    let found = cargo.extract([model.input_content("Cargo.lock", invalid)], null, null)?
    assert [item.kind for item in found.issues] == ["parse_error"], invalid
  }
}
