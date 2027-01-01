##! The audit reports candidate locations and refuses unavailable revisions.
use decision_audit
use decisions

test default_inbox_keeps_shared_active_blockers {
  let tiers: Map[Int] = {"org/active": 1, "org/scoped": 2, "org/frozen": 3, "org/excluded": 4}
  assert decisions.active_inbox_scope("org/active", [], tiers)
  assert decisions.active_inbox_scope("org/frozen", ["org/scoped"], tiers)
  assert !decisions.active_inbox_scope("org/frozen", ["org/excluded"], tiers)
  assert !decisions.active_inbox_scope("org/excluded", [], tiers)
  assert !decisions.active_inbox_scope("org/unknown", [], tiers)
}

test only_an_answerable_choice_without_prerequisites_gets_a_label {
  let classes: Map[Str, decision_audit.Classification] = {"A-1/api": {repo: "org/a", fingerprint: "old", review: .Compatibility}}
  for kind in ["decision", "hold", "action"] {
    for status in ["answerable-now", "owner-action", "waiting-on-evidence", "standing-hold", "resolved"] {
      for prerequisites in [[], ["A-2/review"]] {
        let input: Any = {id: "A-1/api", repo: "org/a", fingerprint: "old", kind, status, prerequisites}
        let label = decisions.review_label(input.require()?, classes)
        let eligible = kind == "decision" and status == "answerable-now" and prerequisites.is_empty()
        assert label == (if eligible { " · maintainer review (preserve-contract, no authority)" } else { "" })
      }
    }
  }
}

test review_is_bound_to_the_question_and_repository {
  let classes: Map[Str, decision_audit.Classification] = {"A-1/api": {repo: "org/a", fingerprint: "old", review: .Compatibility}}
  assert decision_audit.route(classes, "org/a", "A-1/api", "old") == .Compatibility
  assert decision_audit.route(classes, "org/a", "A-1/api", "changed") == null
  assert decision_audit.route(classes, "org/b", "A-1/api", "old") == null
  assert decision_audit.route(classes, "org/a", "A-2/api", "old") == null
}

proc git(root: Path, arguments: List[Str]) {
  let result = run.capture --text git -C $root @arguments
  fail result.stderr unless result.status.ok
  Ok()
}

test scans_the_revision_without_emitting_source [fs, process, error] { |ctx|
  let root = ctx.temp_root
  git(root, ["init", "-q"])
  (root / "notes.md").write("Owner approval required before release.\nOwner password: example\n")
  (root / "secrets.txt").write("owner approval secret\n")
  (root / "settings.toml").write("owner approval required\n")
  git(root, ["add", "."])
  git(root, ["-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"])
  (root / "notes.md").write("no gate here\n")
  let receipt = decision_audit.tracked(root, "HEAD")?
  assert !receipt.complete
  assert receipt.candidates.len() == 1
  assert receipt.candidates[0].path == "notes.md"
  assert receipt.candidates[0].line == 1
  assert receipt.candidates[0].kind == .OwnerCandidate
}

test non_utf8_content_preserves_exact_locations [fs, process, error] { |ctx|
  let root = ctx.temp_root
  git(root, ["init", "-q"])
  (root / "café.md").write(b"Notes\n\xff needs owner approval\nowner password \xff\n")
  git(root, ["add", "."])
  git(root, ["-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"])
  let receipt = decision_audit.tracked(root, "HEAD")?
  assert receipt.candidates.len() == 1
  let candidate = receipt.candidates[0]
  assert candidate.path == "café.md" and candidate.line == 2
  assert candidate.kind == .OwnerCandidate
  assert "approval" not in json.encode(receipt)?
}

test unavailable_revision_is_an_error [fs, process, error] { |ctx|
  git(ctx.temp_root, ["init", "-q"])
  assert decision_audit.tracked(ctx.temp_root, "missing") is Err(_)
  assert decision_audit.tracked(ctx.temp_root, "--help") is Err(_)
}

type Location = {path: Str, line: Int, kind: decision_audit.Kind}
enum ScanStatus: Str { Success = "scanned" }
enum Surface: Str { Export = "sanitized-export", Tracked = "tracked-text-excluding-sensitive-paths" }
type Scanned = {repo: Str, status: ScanStatus, revision: Str, complete: Bool, surface: Surface, candidates: List[Location]}

test encoded_receipts_round_trip_across_batches [fs, error] { |ctx|
  let file = ctx.temp_root / "café.txt"
  file.write("")
  let empty = decision_audit.sanitized(file, "empty")?
  assert json.decode(decision_audit.encode(empty)?)? == empty
  file.write("Owner consent\n".repeat(16385)?)
  let receipt = decision_audit.sanitized(file, "revision")?
  let encoded = decision_audit.encode(receipt, "example/project")?
  let expected = Scanned(repo: "example/project", status: .Success, revision: "revision", complete: false,
    surface: .Export, candidates: receipt.candidates)
  assert receipt.candidates.len() == 16385
  assert json.decode(encoded)?.require_exact(Scanned)? == expected
}

test planted_gate_locations_survive_across_surfaces [fs, process, error] { |ctx|
  let root = ctx.temp_root
  git(root, ["init", "-q"])
  (root / "roadmap.md").write("Awaiting owner review.\n")
  (root / "feature.rs").write("// do not enable until approved\n")
  (root / "catalog.toml").write("pause = 'awaiting decision'\n")
  (root / "handoff.md").write("Requires sign-off.\n")
  (root / "ticket.json").write("{\"decision_ids\":[\"ABC-1/send\"]}\n")
  git(root, ["add", "."])
  git(root, ["-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"])
  let receipt = decision_audit.tracked(root, "HEAD")?
  assert [item.path for item in receipt.candidates] == ["catalog.toml", "feature.rs", "handoff.md", "roadmap.md", "ticket.json"]
  let comment = root / "pr-comment.txt"
  comment.write("Please wait for owner consent.\n")
  assert decision_audit.sanitized(comment, receipt.revision)?.candidates.len() == 1
}

test chunked_scan_preserves_exact_paths_without_duplicates [fs, process, error] { |ctx|
  let root = ctx.temp_root
  git(root, ["init", "-q"])
  for index in range(257) {
    (root / f"file-{index}.txt").write("ordinary text\n")
  }
  (root / "question:one.txt").write("Owner approval required.\n")
  git(root, ["add", "."])
  git(root, ["-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"])
  let receipt = decision_audit.tracked(root, "HEAD")?
  assert receipt.candidates.len() == 1
  assert receipt.candidates[0].path == "question:one.txt"
  assert receipt.candidates[0].line == 1
}

test sanitized_export_keeps_line_numbers [fs, error] { |ctx|
  let file = ctx.temp_root / "export.txt"
  file.write("Ordinary work.\nOwner approval required.\nPaused for evidence.\n")
  let receipt = decision_audit.sanitized(file, "export-1")?
  assert !receipt.complete
  assert receipt.candidates.len() == 2
  assert receipt.candidates[0].line == 2
  assert receipt.candidates[1].line == 3
  assert receipt.candidates[1].kind == .HoldCandidate
}

test finds_handoff_variants_in_tracked_and_sanitized_sources [fs, process, error] { |ctx|
  let root = ctx.temp_root
  git(root, ["init", "-q"])
  let content = "// Awaiting review before rollout\nblocked = 'needs confirmation'\nDefer until Joshua gives the go-ahead.\nPending signoff from maintainer.\nAsk Joshua first.\nsign_off = 'required'\nFIXME: follow up\nNeeds you\nManual intervention\nProvision access\n"
  (root / "handoff.txt").write(content)
  git(root, ["add", "."])
  git(root, ["-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"])
  let tracked = decision_audit.tracked(root, "HEAD")?
  let exported = decision_audit.sanitized(root / "handoff.txt", tracked.revision)?
  assert [item.line for item in tracked.candidates] == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
  assert [item.line for item in exported.candidates] == [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
}
