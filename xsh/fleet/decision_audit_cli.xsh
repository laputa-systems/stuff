##! Emit a location-only candidate receipt for an exact Git commit.
use decision_audit

cli main(root: Path, revision: Str) {
  let receipt = decision_audit.tracked(root, revision)?
  let candidates = [ {path: item.path, line: item.line, kind: label(item.kind)} for item in receipt.candidates ]
  print (json.encode({revision: receipt.revision, surface: receipt.surface, complete: receipt.complete, candidates: candidates})?)
}

pure label(kind: decision_audit.Kind) -> Str {
  match kind {
    decision_audit.OwnerCandidate => "owner-candidate"
    decision_audit.HoldCandidate => "hold-candidate"
    decision_audit.DecisionCandidate => "decision-candidate"
  }
}
