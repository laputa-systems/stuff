##! The audit reports candidate locations and refuses unavailable revisions.
use decision_audit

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

test unavailable_revision_is_an_error [fs, process, error] { |ctx|
  git(ctx.temp_root, ["init", "-q"])
  assert decision_audit.tracked(ctx.temp_root, "missing") is Err(_)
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
