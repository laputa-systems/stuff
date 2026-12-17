##! Preview fixtures and the scripted prior inventory.
use dependency_load as load
use dependency_model as model
use dependency_preview as preview

pure item(name: Str, version: Str?) -> model.Instance {
  model.instance(
    id: name,
    purl: f"pkg:cargo/{name}@9",
    component: f"pkg:cargo/{name}",
    version:,
    source_kind: "registry",
  )
}

pure component(name: Str) -> model.Component {
  {purl: f"pkg:cargo/{name}", ecosystem: "cargo", name, display_name: name}
}

test rewinds_and_omits_only_matching_instances [error] {
  let xsh = model.repository_data("laputa-systems/xsh", [], [], "")
  let old = model.repository_data("unrelated/repo", [], [], "")
  let inventory = load.Inventory(
    path: p"fixture",
    entries: {},
    repositories: {
      "laputa-systems/xsh": {
        ...xsh,
        components: [
          component("serde"),
          component("regex"),
          component("anyhow"),
          component("other"),
        ],
        instances: [
          item("serde", "9"),
          item("regex", null),
          item("anyhow", "1"),
          item("other", "2"),
        ],
      },
      "unrelated/repo": {
        ...old,
        components: [
          component("serde"),
        ],
        instances: [
          item("serde", "9"),
        ],
      },
    },
  )
  let previous = preview.previous(inventory)
  let instances = previous.repositories.get("laputa-systems/xsh")?.instances
  assert instances.len() == 3
  assert instances[0].version == "1.0.210" and instances[0].purl == "pkg:cargo/serde@1.0.210"
  assert instances[1].version == null and instances[1].purl == "pkg:cargo/regex@9"
  assert instances[2].version == "2"
  assert previous.repositories.get("unrelated/repo")?.instances[0].version == "9"
  assert inventory.repositories.get("laputa-systems/xsh")?.instances.len() == 4
}

test status_values_and_invalid_enums [error] {
  let raw = json.decode(
    r"""{"r":[{"area":"CI","label":"ok","level":"32"},{"area":"workflows","label":"run","level":"33","url":"https://example.test","running":true}]}""",
  )?
  let status = preview.status_document(raw)?
  let rows = status.get("r")?
  assert rows.len() == 2 and rows[0].url == null and ! rows[0].running
  assert rows[1].url == "https://example.test" and rows[1].running
  assert preview.status_document(json.decode(r"""{"r":[{"area":"unknown","label":"x","level":"32"}]}""")?) is Err(_)
  assert preview.status_document(json.decode(r"""{"r":[{"area":"CI","label":"x","level":"bad"}]}""")?) is Err(_)
  assert preview.status_document(json.decode(r"""{"r":{}}""")?) is Err(_)
}

test loads_frozen_dashboard [fs, error] { |ctx|
  let fixture = ctx.file.parent().parent().parent() / "tests/fixtures/dashboard"
  let dataset = preview.load(fixture, set.empty())?
  assert dataset.inventory.repositories.len() == 18
  assert dataset.status.len() == 18
  assert dataset.rendered_at == 1794733353.0
  assert dataset.graph.instances.len() == 1648 and dataset.enrichment.results.len() == 1071
  assert dataset.loc.repositories.len() == 18
  let xsh = dataset.inventory.repositories.get("laputa-systems/xsh")?
  let prev = dataset.previous.repositories.get("laputa-systems/xsh")?
  assert prev.instances.len() < xsh.instances.len()
}

test frozen_previous_versions_match_oracle [fs, error] { |ctx|
  let fixture = ctx.file.parent().parent().parent() / "tests/fixtures/dashboard"
  let dataset = preview.load(fixture, set.empty())?
  let expected: Map[Str, Map[Str, Str]] = {
    "laputa-systems/xsh": {serde: "1.0.210", regex: "1.11.1"},
    "joshuarli/lz": {libc: "0.2.160"},
    "laputa-systems/srv": {rustix: "1.0.8"},
    "joshuarli/extensions": {vite: "7.1.4"},
    "laputa-systems/doas-rs": {bitflags: "2.14.0"},
  }
  for row in expected {
    let repo = dataset.previous.repositories.get(row.key)?
    var observed: Map[Str, Str] = {}
    for part in repo.components {
      if part.name in row.value {
        for instance in repo.instances {
          if instance.component == part.purl {
            if let version = instance.version { observed = observed.set(part.name, version) }
          }
        }
      }
    }

    assert observed == row.value, row.key
  }
}
