##! Verify the portfolio CLI against pinned usr stdout fixtures.

use acceptance

type Object = Map[Str, Any]

type Fixture = {file: Str, repo: Str, revision: Str, ready: List[Str]}

const standalone = Fixture(
  file: "standalone-v2.json",
  repo: "fixture/usr",
  revision: "306751c454af5f2898e980921de7a5a0f657aff8",
  ready: ["WRK-1"],
)
const named = Fixture(
  file: "named-shadow-v2.json",
  repo: "laputa-systems/xsh",
  revision: "f4656e8e74c97c3d517bb743f34314e5a8d1ee91",
  ready: ["XSH-233", "XSH-305", "XSH-310", "XSH-311", "XSH-319"],
)

proc manifest(file: Path, fixture: Fixture, revision: Str, source: Str) {
  file.write(codec.encode("json", {projects: [{repo: fixture.repo, revision, file: source}]})?)
}

proc render(runtime: Path, file: Path, expected: Int) -> Result[Str] {
  let result = run.capture --text --timeout=15s $runtime xsh/work-pilot/portfolio_cli.xsh $file --query-packet ready
  fail f"portfolio exit differs from {expected}: {result.stderr} {result.stdout}" unless result.status.exited_with(
    expected,
  )
  fail f"portfolio stderr: {result.stderr}" unless result.stderr == ""
  Ok(result.stdout)
}

pure rows(views: Object, name: Str) -> Result[List[Object]] {
  let view = views.get(name)?.require(Object)?
  view.get("rows")?.require()
}

proc verify(runtime: Path, directory: Path, fixture: Fixture) -> Result[Str] {
  let declaration = fp"{directory}/manifest.json"
  manifest(declaration, fixture, fixture.revision, fixture.file)
  let first = render(runtime, declaration, 0)?
  fail f"nondeterministic report for {fixture.file}" unless first == render(runtime, declaration, 0)?
  let report = codec.decode("json", first)?.require(Object)?
  let snapshot = codec.read("json", fp"{directory}/{fixture.file}")?.require(Object)?
  let views = report.get("views")?.require(Object)?
  let ready = rows(views, "ready")?
  let triage = rows(views, "triage")?
  let blocked = rows(views, "blocked")?
  let campaigns = rows(views, "campaigns")?
  let refs = [row.get("ref")?.require(Object)?.get("id")?.require(Str)? for row in ready]
  let tickets = snapshot.get("tickets")?.require(List[Object])?
  let expected_ready = [row for row in tickets if row.get("readiness")?.require(Object)?.get("status")? is "ready"]
  let expected_blocked = [
    row
    for row in tickets
    if row.get("readiness")?.require(Object)?.get("status")?.require(Str)? != "ready"
  ]
  fail "changed readiness projection" unless ready == expected_ready and blocked == expected_blocked and refs == fixture.ready
  fail "report may imply dispatch" unless report.get("status")? is "complete" and report.get("dispatch_authorized")? is false
  let packet = report.get("query_packet")?.require(Object)?
  fail "incorrect query packet" unless packet.get("revision")?.require(Str)? == fixture.revision and packet.get(
    "ticket",
  )?.require(Object)? == ready[0]

  if fixture.repo == standalone.repo {
    fail "changed standalone triage" unless triage == blocked and triage.len() == 1 and triage[0].get("title")? is "A title is enough"
    fail "standalone ticket acquired campaign or priority" unless ready[0].get("campaign")? == null and ready[0].get(
      "priority",
    )? == null and campaigns.is_empty()
    fail "standalone scope changed" unless ready[0].get("scope")?.require(List[Str])? == [
      "tools/work/fixture-check.txt",
    ]
  } else {
    fail "changed named campaign" unless triage.is_empty() and campaigns.len() == 1 and campaigns[0].get("campaign")? is "xsh-structural-performance"
  }

  for code in ["stale_snapshot", "missing_snapshot"] {
    let revision = if code == "stale_snapshot" { "0000000000000000000000000000000000000000" } else { fixture.revision }
    let source = if code == "missing_snapshot" { "absent-snapshot.json" } else { fixture.file }
    manifest(declaration, fixture, revision, source)
    let rejected = codec.decode("json", render(runtime, declaration, 1)?)?.require(Object)?
    let errors = rejected.get("errors")?.require(List[Object])?
    fail "coverage failure retained views or a packet" unless rejected.get("status")? is "incomplete" and rejected.get(
      "dispatch_authorized",
    )? is false and rejected.get("views")? == null and rejected.get("query_packet")? == null
    fail f"expected {code} for {fixture.repo}" unless errors.len() == 1 and errors[0].get("code")?.require(Str)? == code and errors[0].get(
      "repo",
    )?.require(Str)? == fixture.repo
  }

  print f"{fixture.file}: byte-stable query report, stale and missing controls refused"
  Ok(bytes.from_text(first).sha256().hex())
}

cli main(runtime: Path, fixtures: Path) [fs, process, env, error, io] with {
  name: "verify-work-pilot-replay",
  help: "Verify the pinned portfolio snapshots in a disposable directory.",
} {
  with scratch = fs.tempdir()? {
    let directory = scratch.host_path()?
    for fixture in [standalone, named] {
      fp"{fixtures}/{fixture.file}".copy(to: fp"{directory}/{fixture.file}")
    }

    let standalone_report = verify(runtime, directory, standalone)?
    let named_report = verify(runtime, directory, named)?
    let receipt = env.get_or("WORK_PILOT_RECEIPT", "")?
    if receipt != "" {
      acceptance.retain(fp"{receipt}", {standalone_sha256: standalone_report, named_sha256: named_report})
    }
  }
}
