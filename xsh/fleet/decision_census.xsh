##! Emit location-only receipts for available catalog checkout default revisions.
use api
use checkout
use decision_audit
use intent
use views

cli main(catalog: Path) {
  let data = api.load_catalog(catalog)?
  let inventory = views.inventory(data)?
  for item in inventory {
    let name = item.key
    guard let directory = checkout.location(data, name) else {
      print (json.encode({repo: name, status: "unavailable-location"})?)
      continue
    }
    guard let root = checkout.validated(directory, name) else {
      print (json.encode({repo: name, status: "unavailable-checkout"})?)
      continue
    }
    guard let receipt = decision_audit.tracked(root, "refs/remotes/origin/HEAD") else {
      print (json.encode({repo: name, status: "unavailable-revision-or-scan"})?)
      continue
    }
    let candidates = [ {path: candidate.path, line: candidate.line, kind: decision_audit_cli_label(candidate.kind)} for candidate in receipt.candidates ]
    print (json.encode({repo: name, status: "scanned", revision: receipt.revision, surface: receipt.surface, complete: receipt.complete, candidates: candidates})?)
  }
}

pure decision_audit_cli_label(kind: decision_audit.Kind) -> Str {
  match kind {
    decision_audit.OwnerCandidate => "owner-candidate"
    decision_audit.HoldCandidate => "hold-candidate"
    decision_audit.DecisionCandidate => "decision-candidate"
  }
}
