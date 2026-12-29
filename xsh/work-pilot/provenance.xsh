##! Reproduce a read-only projection from independently verified source records.

use fleet.work_reader
use projection

type Object = Map[Str, Any]

## Independently selected checkout and exact commit, never read from a snapshot bundle.
export type Source = {repo: Str, revision: Str, directory: Path}

## Every export shares the same complete set of resolver inputs.
export type Binding = {repo: Str, revision: Str, catalog_sha256: Str, snapshot_sha256: Str}

## Untrusted transport. Verification replays every project before returning any rows.
export type Bundle = {reader: Str, inputs: List[Binding], snapshots: Map[Str, Str]}

## Query results only. A verified replay grants no authority to dispatch or accept work.
export type Report = {bundle: Bundle, projection: Object, dispatch_authorized: Bool}

pure digest(text: Str) -> Str {
  bytes.from_text(text).sha256().hex()
}

proc git(directory: Path, arguments: List[Str]) -> Result[Str] {
  let result = run.capture --text --timeout=5s GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 \
    git --no-replace-objects -C $directory -c core.fsmonitor=false @arguments
  fail "unavailable work source" unless result.status.ok
  Ok(result.stdout)
}

proc stage(directory: Path, source: Source) -> Result[Str] {
  let root = path.absolute(source.directory)?
  let top = git(root, ["rev-parse", "--show-toplevel"])?
  fail "invalid work checkout" unless top == f"{root}\n" and !(root / ".git").is_symlink()
  let origin = git(root, ["config", "--local", "--get-all", "remote.origin.url"])?
  let origins = [
    f"{prefix}{source.repo}{suffix}\n"
    for prefix in ["https://github.com/", "git@github.com:"]
    for suffix in ["", ".git"]
  ]
  fail "unexpected work origin" unless origin in origins
  let revision = source.revision
  fail "invalid work revision" unless rx"^[0-9a-f]{40}$".matches(revision)
  let commit = git(root, ["rev-parse", "--verify", f"{revision}^{{commit}}"])?.trim()
  fail "work revision must identify a commit" unless commit == revision
  let tree = git(root, ["ls-tree", "-r", revision, "--", "work/tickets"])?
  fail "missing work records" when tree.is_empty()
  directory.mkdir()
  var records: Map[Str, Str] = {}
  for line in tree.lines() {
    let fields = line.split("\t")
    guard fields.len() == 2 and rx"^100644 blob [a-f0-9]{40}$".matches(fields[0])
      and rx"^work/tickets/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*[.]json$".matches(fields[1]) else { fail "unexpected work tree entry" }
    let name = fields[1].split("/")[2]
    let contents = git(root, ["cat-file", "blob", fields[0].words()[2]])?
    fail "conflicting work entries" when (directory / name).exists()
    (directory / name).write(contents)
    records = records.set(name, contents)
  }
  if "project.json" not in records {
    let capabilities: List[Str] = []
    let project = {kind: "project", version: 1, repo: source.repo, revision: source.revision, capabilities}
    (directory / "project.json").write(json.encode(project)?)
  }
  Ok(digest(json.encode(records)?))
}

type Ref = {repo: Str, id: Str}
type Row = {ref: Ref, depends_on: List[Ref]}

pure complete(rows: List[Object]) -> Result[Unit] {
  let tickets = [row.require(Row)? for row in rows]
  let declared = set.from([f"{ticket.ref.repo.lower()}:{ticket.ref.id}" for ticket in tickets])
  for ticket in tickets {
    for dependency in ticket.depends_on {
      fail "incomplete work dependency set" unless f"{dependency.repo.lower()}:{dependency.id}" in declared
    }
  }
  Ok()
}

## Resolve all projects together. When replaying a prior export, require identical bytes and inputs.
export proc replay(
  reader_code: Str,
  verified: List[Source],
  prior: Bundle? = null,
) [fs, process, env, error] -> Result[Report, Error] {
  fail "usr work reader digest mismatch" unless digest(reader_code) == work_reader.reader_digest
  fail "empty work source set" when verified.is_empty()
  with scratch = fs.tempdir()? {
    let root = scratch.host_path()?
    let reader = root / "work.xsh"
    reader.write(reader_code)
    let sources = verified |> sort-by .repo
    var directories: Map[Str, Path] = {}
    var catalogs: Map[Str, Str] = {}
    for source in sources {
      let key = source.repo.lower()
      fail "conflicting work sources" when key in directories
      let directory = fp"{root}/source-{directories.len()}"
      catalogs = catalogs.set(key, stage(directory, source)?)
      directories = directories.set(key, directory)
    }

    var projects: List[Object] = []
    var inputs: List[Binding] = []
    var snapshots: Map[Str, Str] = {}
    for source in sources {
      let {repo, revision, ..} = source
      let primary = directories.get(repo.lower())?
      let dependencies = [item.value.display() for item in directories if item.key != repo.lower()]
      let result = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off fleet/xsh $reader "--" \
        snapshot-v2 --source $repo $revision $primary @dependencies
      fail "work resolution failed" unless result.status.ok
      let file = f"snapshot-{projects.len()}.json"
      (root / file).write(result.stdout)
      projects += [{repo, revision, file}]
      snapshots = snapshots.set(repo, result.stdout)
      inputs += [Binding(repo:, revision:, catalog_sha256: catalogs.get(repo.lower())?, snapshot_sha256: digest(result.stdout))]
    }

    let bundle = Bundle(reader: work_reader.reader_commit, inputs:, snapshots:)
    if let previous = prior {
      fail "work export does not match verified replay" unless bundle == previous
    }
    let manifest = root / "manifest.json"
    manifest.write(json.encode({projects})?)
    let report = projection.project_manifest(manifest)?
    fail "invalid work snapshot" unless report.exit_code == 0
    let ready = report.body.get("ready")?.require(List[Object])?
    let blocked = report.body.get("blocked")?.require(List[Object])?
    complete(ready + blocked)
    let packets = report.body.get("packets")?.require(List[Object])?
    let bound = [packet.set("inputs", inputs).set("reader", bundle.reader) for packet in packets]
    return Ok(Report(bundle:, projection: report.body.set("packets", bound), dispatch_authorized: false))
  }
}
