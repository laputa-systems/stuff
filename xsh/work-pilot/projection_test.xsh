use projection

type Object = Map[Str, Any]

const fixtures = p"xsh/work-pilot/fixtures"

proc fixture(name: Str) -> Result[Object] {
  codec.read("json", fp"{fixtures}/{name}.json")?.require()
}

proc stage(root: Path, name: Str, data: Any) {
  let file = fp"{root}/{name}.json"
  file.write(codec.encode("json", data)?)
}

test pilot_matches_one_worker_packet_and_preserves_reasons [fs, error] {
  let report = projection.project_manifest(fp"{fixtures}/manifest.json")?
  assert report.exit_code == 0
  assert report.body.get("status")? is "complete"
  let expected = fixture("worker-packet")?
  let packets = report.body.get("packets")?.require(List[Object])?
  assert codec.encode("json", packets)? == codec.encode("json", [expected])?
  assert codec.encode("json", report.body.get("ready")?)? == codec.encode("json", [expected.get("ticket")?])?

  let blocked = report.body.get("blocked")?.require(List[Object])?
  let reasons = [row.get("readiness")? for row in blocked]
  let paused: List[Object] = [
    {code: "campaign_paused"},
    {code: "stale_evidence", ref: {repo: "example/bravo", id: "BRAVO-4"}},
  ]
  let expected_reasons: List[Object] = [
    {status: "blocked", reasons: [{code: "dependency_missing", ref: {repo: "example/bravo", id: "BRAVO-9"}}]},
    {status: "blocked", reasons: [{code: "dependency_not_accepted", ref: {repo: "example/bravo", id: "BRAVO-4"}}]},
    {status: "not-eligible", reasons: paused},
  ]
  assert codec.encode("json", reasons)? == codec.encode("json", expected_reasons)?
}

test pilot_ignores_manifest_and_ticket_order [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "work-permutation")?
  let manifest = fixture("manifest")?
  let entries = manifest.get("projects")?.require(List[Any])?
  let alpha = fixture("alpha")?
  let tickets = alpha.get("tickets")?.require(List[Any])?
  stage(root, "manifest", {projects: [entries[1], entries[0]]})
  stage(root, "alpha", alpha.set("tickets", [tickets[2], tickets[0], tickets[1]]))
  stage(root, "bravo", fixture("bravo")?)
  let original = projection.project_manifest(fp"{fixtures}/manifest.json")?
  let permuted = projection.project_manifest(fp"{root}/manifest.json")?
  assert permuted.exit_code == 0
  assert codec.encode("json", permuted.body)? == codec.encode("json", original.body)?
}

test pilot_rejects_duplicate_projects_in_any_order [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "duplicate-project")?
  stage(root, "alpha", fixture("alpha")?)
  stage(root, "bravo", fixture("bravo")?)
  let entries = fixture("manifest")?.get("projects")?.require(List[Object])?
  let duplicate = entries[1].set("file", "other.json")
  stage(root, "manifest", {projects: [entries[0], entries[1], duplicate]})
  let first = projection.project_manifest(fp"{root}/manifest.json")?
  stage(root, "manifest", {projects: [duplicate, entries[0], entries[1]]})
  let second = projection.project_manifest(fp"{root}/manifest.json")?
  assert first.exit_code == 1
  assert codec.encode("json", first.body)? == codec.encode("json", second.body)?
  let errors = first.body.get("errors")?.require(List[Object])?
  assert errors.len() == 1
  assert errors[0].get("repo")? is "example/alpha"
  assert errors[0].get("code")? is "duplicate_project"
  assert first.body.get("ready")?.require(List[Any])?.is_empty()
  assert first.body.get("packets")?.require(List[Any])?.is_empty()
  assert first.body.get("projects")?.require(List[Any])?.len() == 1
}

proc assert_incomplete(manifest: Path, code: Str) {
  let report = projection.project_manifest(manifest)?
  let errors = report.body.get("errors")?.require(List[Object])?
  assert report.exit_code == 1
  assert report.body.get("status")? is "incomplete"
  assert errors.len() == 1
  assert errors[0].get("repo")? is "example/bravo"
  assert errors[0].get("code")?.require(Str)? == code
  assert report.body.get("ready")?.require(List[Any])?.len() == 1
  assert report.body.get("packets")?.require(List[Any])?.is_empty()
}

test pilot_reports_unusable_snapshots_without_packets [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "work-coverage")?
  stage(root, "manifest", fixture("manifest")?)
  stage(root, "alpha", fixture("alpha")?)
  let manifest = fp"{root}/manifest.json"
  assert_incomplete(manifest, "missing_snapshot")

  let bravo = fixture("bravo")?
  stage(root, "bravo", bravo.set("revision", "old"))
  assert_incomplete(manifest, "stale_snapshot")
  stage(root, "bravo", bravo.set("schema", "work-snapshot/3"))
  assert_incomplete(manifest, "unknown_snapshot_schema")
  stage(root, "bravo", bravo.set("repo", "example/other"))
  assert_incomplete(manifest, "mismatched_snapshot_repo")
  stage(root, "bravo", bravo.set("extra", true))
  assert_incomplete(manifest, "corrupt_snapshot")
  stage(root, "bravo", bravo.remove("schema"))
  assert_incomplete(manifest, "corrupt_snapshot")
  let tickets = bravo.get("tickets")?.require(List[Object])?
  stage(root, "bravo", bravo.set("tickets", tickets + tickets))
  assert_incomplete(manifest, "duplicate_ticket")
  let unsupported = tickets[0].set("readiness", {status: "unknown", reasons: []})
  stage(root, "bravo", bravo.set("tickets", [unsupported]))
  assert_incomplete(manifest, "corrupt_snapshot")
  let file = fp"{root}/bravo.json"
  file.write("{")
  assert_incomplete(manifest, "corrupt_snapshot")
  file.write("{\"schema\":\"work-snapshot/1\",\"schema\":\"work-snapshot/1\"}")
  assert_incomplete(manifest, "corrupt_snapshot")
  let declarations = fixture("manifest")?.get("projects")?.require(List[Object])?
  let directory = fp"{root}/directory.json"
  directory.mkdir()
  stage(root, "manifest", {projects: [declarations[0].set("file", "directory.json"), declarations[1]]})
  assert_incomplete(manifest, "unreadable_snapshot")
}

test pilot_requires_declarations_and_rejects_nonlocal_paths [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "invalid-manifest")?
  let manifest = fp"{root}/manifest.json"
  stage(root, "manifest", {projects: []})
  let empty = projection.project_manifest(manifest)?
  assert empty.exit_code == 2
  assert empty.body.get("status")? is "incomplete"
  assert empty.body.get("packets")?.require(List[Any])?.is_empty()
  stage(root, "manifest", {projects: [{repo: "example/alpha", revision: "rev", file: "../alpha.json"}]})
  let traversal = projection.project_manifest(manifest)?
  assert traversal.exit_code == 2
  assert codec.encode("json", empty.body)? == codec.encode("json", traversal.body)?
}
