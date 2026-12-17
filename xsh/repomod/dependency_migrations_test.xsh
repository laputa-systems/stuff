##! Fleet migration routing and ordering.
use dependency_insights as insights
use dependency_migrations as migrations
use dependency_model as model

pure row(ecosystem: Str, name: Str) -> insights.Outdated {
  insights.Outdated(model.Component(purl: f"pkg:{ecosystem}/{name}", ecosystem:, name:, display_name: name), "9", [])
}

test partitions_and_casefolds {
  let found = migrations.split(
    [row("cargo", "Rustix"), row("npm", "OXLINT-TSGOLINT"), row("cargo", "oxlint-tsgolint"), row("npm", "rustix")],
  )
  assert [item.migration.name for item in found.migrating] == ["rustix", "oxlint-tsgolint"]
  assert found.migrating[0].migration.target == "laputa-rustix"
  assert found.migrating[0].migration.command == "fleet/repomod fix --rule laputa-rustix"
  assert found.migrating[1].migration.target == null and found.migrating[1].migration.command == null
  assert [item.component.name for item in found.rest] == ["oxlint-tsgolint", "rustix"]
}
