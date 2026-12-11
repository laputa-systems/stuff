##! Display the inert Stuff work-snapshot projection.

use projection

cli main(manifest: Path) [fs, error, io] with {
  name: "work-projection-pilot",
  help: "Project the resolved work snapshots in one local fixture manifest.",
} {
  let report = projection.project_manifest(manifest)?
  print (codec.encode("json", report.body)?)
  exit report.exit_code when report.exit_code != 0
}
