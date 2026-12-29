##! Emit a location-only candidate receipt for an exact Git commit.
use decision_audit

cli main(root: Path, revision: Str) {
  let receipt = decision_audit.tracked(root, revision)?
  let candidates = receipt.candidates
  print (json.encode({revision: receipt.revision, surface: receipt.surface, complete: receipt.complete, candidates: candidates})?)
}
