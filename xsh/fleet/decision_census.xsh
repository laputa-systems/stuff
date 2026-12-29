##! Emit location-only receipts for available catalog checkout default revisions.
use api
use checkout
use decision_audit
use intent
use views

type Source = {repo: Str, remote: Str?}
type Coverage = {observations: List[Source]}
type Inventory = {coverage: Coverage}

cli main(catalog: Path, inventory = "") {
  let data = api.load_catalog(catalog)?
  let catalogued = views.inventory(data)?
  let sources = if inventory == "" {
    [Source(repo: item.key, remote: "refs/remotes/origin/HEAD") for item in catalogued]
  } else {
    let rows = json.read(fp"{inventory}")?.require(Inventory)?.coverage.observations
    let names = set.from([row.repo.lower() for row in rows])
    fail "duplicate owner inventory entries" unless names.len() == rows.len()
    fail "incomplete catalog inventory" unless [item.key for item in catalogued if item.key.lower() not in names].is_empty()
    for row in rows {
      if let pin = row.remote {
        fail "invalid inventory pin" unless rx"^[0-9a-f]{40}$".matches(pin)
      }
    }
    rows
  }
  for source in sources {
    let name = source.repo
    guard let revision = source.remote else {
      print (json.encode({repo: name, status: "unavailable-remote"})?)
      continue
    }
    guard let directory = checkout.location(data, name) else {
      print (json.encode({repo: name, status: "unavailable-location"})?)
      continue
    }
    guard let root = checkout.validated(directory, name) else {
      print (json.encode({repo: name, status: "unavailable-checkout"})?)
      continue
    }
    guard let receipt = decision_audit.tracked(root, revision) else {
      print (json.encode({repo: name, status: "unavailable-revision-or-scan"})?)
      continue
    }
    let candidates = receipt.candidates
    print (json.encode({repo: name, status: "scanned", revision: receipt.revision, surface: receipt.surface, complete: receipt.complete, candidates: candidates})?)
  }
}
