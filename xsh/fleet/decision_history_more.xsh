##! Extend full first pages with a bounded GitHub request allowance.
use decision_history
use github
use intent

type Item = {id: Int, number: Int?, updated_at: Str?, url: Str, body_sha256: Str?}
enum ReadStatus: Str { Observed = "observed", Unavailable = "unavailable", Invalid = "invalid-response" }
enum Surface: Str { Issues = "issues-and-pulls", Comments = "issue-comments", ReviewComments = "review-comments" }
type First = {repo: Str, surface: Surface, status: ReadStatus, complete: Bool, items: List[Item]?}

cli main(receipt: Path) {
  let connection = github.client()
  var requests = 0
  for line in receipt.lines()? {
    let first = json.decode(line)?.require(First)?
    continue unless first.status == .Observed and !first.complete
    let route = match first.surface {
      Issues => f"repos/{first.repo}/issues?state=all&per_page=100"
      Comments => f"repos/{first.repo}/issues/comments?per_page=100"
      ReviewComments => f"repos/{first.repo}/pulls/comments?per_page=100"
    }
    fail "invalid repository name" unless rx"^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$".matches(first.repo) and first.repo.split("/")[1] not in [".", ".."]
    var page = 1
    while true {
      if requests + 2 > 1000 {
        print (json.encode({repo: first.repo, surface: first.surface, page, status: "budget-exhausted", complete: false})?)
        return
      }
      let rate_reply = github.fetch(connection, ["rate_limit"])?[0]
      requests += 1
      guard rate_reply.status == 200 else { fail "rate limit unavailable" }
      let rate = rate_reply.value.require(intent.Object)?
      let resources = intent.field(rate, "resources").require(intent.Object)?
      let core = intent.field(resources, "core").require(intent.Object)?
      fail "rate reserve reached" when intent.field(core, "remaining").require(Int)? < 1002
      let reply = github.fetch(connection, [f"{route}&page={page}"], body_limit: 10485760)?[0]
      requests += 1
      if reply.status != 200 {
        print (json.encode({repo: first.repo, surface: first.surface, page, status: "unavailable", http_status: reply.status, complete: false})?)
        break
      }
      guard let rows = decision_history.summarize(reply.value) else {
        print (json.encode({repo: first.repo, surface: first.surface, page, status: "invalid-response", complete: false})?)
        break
      }
      if page == 1 {
        guard first.items == rows else {
          print (json.encode({repo: first.repo, surface: first.surface, page, status: "stale-first-page", complete: false})?)
          break
        }
      } else {
        print (json.encode({repo: first.repo, surface: first.surface, page, status: "observed", complete: rows.len() < 100, items: rows})?)
        break when rows.len() < 100
      }
      page += 1
    }
  }
}
