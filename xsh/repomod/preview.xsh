##! Render the frozen fleet dashboard without live checkout or network access.

use dependency_preview as preview
use dependency_render as dashboard
use deps
use fleet_preview
use registry_policy

cli main(out = p".work/preview/dashboard") [fs, process, env, time, error, io] {
  let root = p"."
  let policy = registry_policy.current()?
  let data = preview.load(root / "tests/fixtures/dashboard", set.from([policy.cargo_native]))?
  let changes = deps.dashboard_diff(root, data.inventory, data.previous)?
  let result = dashboard.render(
    root,
    out,
    data.inventory,
    data.graph,
    data.enrichment,
    data.loc,
    data.rendered_at,
    changes,
    data.status,
    set.empty(),
    fleet_preview.load(root / "tests/fixtures/dashboard", data.graph.repositories)?,
  )?
  print f"wrote {result.pages.len()} pages to {out}"
}
