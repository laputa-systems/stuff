##! Resolve current Git work trees and optionally revalidate a saved query.
use fleet.work_reader
use provenance

type Checkout = {repo: Str, directory: Str}

proc current(item: Checkout) -> Result[provenance.Source, Error] {
  let directory = path.absolute(fp"{item.directory}")?
  let revision = (run.text git --no-replace-objects -C $directory rev-parse --verify HEAD).trim()
  let changes = run.text GIT_OPTIONAL_LOCKS=0 git --no-replace-objects -C $directory -c core.fsmonitor=false status --porcelain --untracked-files=all -- work/tickets work/decisions
  fail "dirty work records" unless changes.is_empty()
  Ok(provenance.Source(repo: item.repo, revision:, directory:))
}

cli main(sources = "", verify = "") with {
  name: "work-replay",
  help: "Query local Git work records. --sources supplies trusted checkouts. --verify rechecks a previous report. No dispatch authority.",
} {
  let checkouts = if sources == "" {
    [Checkout(repo: "laputa-systems/stuff", directory: ".")]
  } else {
    json.read(fp"{sources}")?.require_exact(List[Checkout])?
  }
  let inputs = [current(item)? for item in checkouts]
  let usr = env.get_or("FLEET_WORK_READER_CHECKOUT", f"{e"HOME"?}/usr")?
  let object = f"{work_reader.reader_commit}:tools/work/work.xsh"
  let reader = run.text GIT_NO_LAZY_FETCH=1 git --no-replace-objects -C $usr show $object
  let previous = if verify == "" { null } else { fp"{verify}".read_text()? }
  let bundle = if let raw = previous { json.decode(raw)?.require_exact(provenance.Report)?.bundle } else { null }
  let output = json.encode(provenance.replay(reader, inputs, bundle, local_only: sources == "")?)?
  fail "modified work projection" when previous != null and previous != output + "\n"
  fail "work inputs changed during replay" unless inputs == [current(item)? for item in checkouts]
  print $output
}
