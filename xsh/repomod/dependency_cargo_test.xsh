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
  assert found.edges[0].constraint == "1" and found.edges[0].evidence == [{path: "Cargo.toml", locator: "dependencies.serde"}]
  assert [item.kind for item in found.issues] == ["missing_lock"]
  assert found.issues[0].path == "Cargo.lock"
}

test unsupported_graphs_fail_closed {
  let manifest = model.input_content("Cargo.toml", "[package]\nname = \"app\"\n[dependencies]\na = { workspace = true }\n")
  assert cargo.extract([manifest], null, null) is Err(_)
  let lock = model.input_content("Cargo.lock", "version = 4\n[[package]]\nname = \"x\"\nversion = \"1\"\n")
  assert cargo.extract([lock], null, null) is Err(_)
}

test invalid_lock_reports_coverage [error] {
  let found = cargo.extract([model.input_content("Cargo.lock", "version = 4\n")], null, null)?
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
