##! Display curated views over the verified Stuff work projection.

use portfolio

cli main(manifest: Path, definitions = p"xsh/work-pilot/views.json", query_packet = "") [fs, error, io] with {
  name: "work-portfolio-pilot",
  help: "Read one local snapshot manifest and render the selected portfolio views.",
} {
  let report = portfolio.render(manifest, definitions, query_packet)?
  print (codec.encode("json", report.body)?)
  exit report.exit_code when report.exit_code != 0
}
