##! Run the bounded GitHub history census.
use decision_history
use github
use intent

type Observation = {repo: Str}
type Coverage = {observations: List[Observation]}
type Inventory = {coverage: Coverage}
cli main(inventory: Path) {
  let input = json.read(inventory)?.require(Inventory)?
  fail "inventory exceeds request budget" when input.coverage.observations.len() > 363
  let connection = github.client()
  var offset = 0
  while offset < input.coverage.observations.len() {
    let limit = github.fetch(connection, ["rate_limit"])?[0]
    guard limit.status == 200 else { fail "rate limit unavailable" }
    let rate = limit.value.require(intent.Object)?
    let resources = intent.field(rate, "resources").require(intent.Object)?
    let core = intent.field(resources, "core").require(intent.Object)?
    let remaining = intent.field(core, "remaining").require(Int)?
    fail "rate reserve reached" when remaining < 1025
    let end = if offset + 8 < input.coverage.observations.len() { offset + 8 } else { input.coverage.observations.len() }
    let batch = input.coverage.observations[offset..end]
    let routes = collect {
      for item in batch {
        fail "invalid repository name" unless rx"^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$".matches(item.repo) and item.repo.split("/")[1] not in [".", ".."]
        yield f"repos/{item.repo}/issues?state=all&per_page=100"
        yield f"repos/{item.repo}/issues/comments?per_page=100"
        yield f"repos/{item.repo}/pulls/comments?per_page=100"
      }
    }
    let replies = github.fetch(connection, routes, body_limit: 10485760)?
    fail "all repository reads failed" when [reply for reply in replies if reply.status == 200].is_empty()
    for index, reply in replies {
      let repo = batch[index / 3].repo
      let surface = ["issues-and-pulls", "issue-comments", "review-comments"][index % 3]
      if reply.status == 200 {
        guard let rows = decision_history.summarize(reply.value) else {
          print (json.encode({repo, surface, status: "invalid-response", complete: false})?)
          continue
        }
        print (json.encode({repo, surface, status: "observed", complete: rows.len() < 100, items: rows})?)
      } else {
        print (json.encode({repo, surface, status: "unavailable", http_status: reply.status, complete: false})?)
      }
    }
    offset = end
  }
}
