##! Discovery reconciliation and catalog mutation behavior.

use discover
use fleet.api
use fleet.intent

const catalog = """
  version = 4
  [workspace]
  root = "~/repos"
  personal_owner = "acme"
  [repos."acme"]
  keep = ["tool"]
  old = ["IGNORE"]
  waiting = []
  # retained description
  """

test reconciles_case_and_owners [error] {
  let data: intent.Object = {repos: {acme: {keep: ["tool"], old: ["IGNORE"], waiting: []}, beta: {other: ["tool"]}}}
  let result = discover.reconcile(data, ["acme"], ["ACME/keep", "acme/OLD", "acme/new"], [])?
  assert result.uncatalogued == ["acme/new"]
  assert result.missing == []
  assert result.pending == ["acme/new", "acme/waiting"]
  assert discover.render(result, false) == "added to pending (1):\n  acme/new\npending review (2):\n  acme/new\n  acme/waiting"
}

test updates_catalog_and_retains_comments [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let file = root / "catalog.toml"
  file.write_atomic(catalog)
  let result = discover.update(file, ["ACME/KEEP", "acme/new"], ["acme/old"])?
  assert result.uncatalogued == ["acme/new"]
  assert result.removed == ["acme/old"]
  let text = file.read_text()?
  assert "# retained description" in text
  let data = api.load_catalog(file)?
  let repos = intent.object_at(data, "repos")?
  let acme = intent.object_at(repos, "acme")?
  assert intent.field(acme, "new").require(List[Str])? == []
  assert intent.field(intent.object_at(data, "archived")?, "acme/old") is true
  let again = discover.update(file, ["ACME/NEW"], ["ACME/OLD"])?
  assert again.uncatalogued == [] and again.removed == []
  assert file.read_text()? == text
}

test refuses_legacy_archival_without_mutation [fs, env, error] { |ctx|
  let file = ctx.temp_root / "catalog.toml"
  let source = catalog.replace("version = 4", with: "version = 3")
  file.write_atomic(source)
  assert discover.update(file, [], ["acme/old"]) is Err(_)
  assert file.read_text()? == source
}

test adds_new_owner_without_losing_existing_catalog [fs, env, error] { |ctx|
  let file = ctx.temp_root / "catalog.toml"
  file.write_atomic(catalog)
  let result = discover.update(file, ["beta/new"], [])?
  assert result.uncatalogued == ["beta/new"]
  let data = api.load_catalog(file)?
  assert intent.field(intent.object_at(intent.object_at(data, "repos")?, "beta")?, "new").require(List[Str])? == []
}
