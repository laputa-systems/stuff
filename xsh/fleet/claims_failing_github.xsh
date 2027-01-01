##! A loopback GitHub stand-in whose answers depend on the repository owner, for native tests
##! of what the fleet commands print when GitHub refuses or truncates an answer.
##!
##! `good` answers in full: issue 7 of `good/tool` holds a live claim. `empty` answers in full
##! and holds none. Claim searches fail for `denied` (401), `forbidden` (403) and `down` (502),
##! are cut off inside the body for `cut`, and leave items out for `short` and `late`. The
##! comments on the one claimed issue of `mute` cannot be read. Every repository has one open
##! pull request, which GraphQL refuses to list for `hidden`.

use claims
use intent
use test_support.fake_http as fake

const head_sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

type Answer = {status: Int, value: Any}

pure claimed_item(base: Str, repository: Str) -> intent.Object {
  {number: 7, repository_url: f"{base}/repos/{repository}"}
}

pure search(base: Str, owner: Str) -> Answer {
  let item = claimed_item(base, f"{owner}/tool")
  let none: List[intent.Object] = []
  let found: intent.Object = {total_count: 1, incomplete_results: false, items: [item]}
  match owner {
    "denied" => Answer(status: 401, value: {message: "Bad credentials"}),
    "forbidden" => Answer(status: 403, value: {message: "Resource not accessible"}),
    "down" => Answer(status: 502, value: {message: "Server Error"}),
    "short" => Answer(status: 200, value: {total_count: 2, incomplete_results: false, items: [item]}),
    "late" => Answer(status: 200, value: {total_count: 0, incomplete_results: true, items: none}),
    "good" => Answer(status: 200, value: found),
    "mute" => Answer(status: 200, value: found),
    else => Answer(status: 200, value: {total_count: 0, incomplete_results: false, items: none}),
  }
}

proc comments(repository: Str) -> Result[Answer] {
  return Answer(status: 502, value: {message: "Server Error"}) when repository == "mute/tool"
  let now = time.now() / 1000
  let claim = claims.Claim(
    schema: claims.schema,
    target: claims.Subject(repository:, kind: .Issue, number: 7),
    state: .Held,
    claimant: "claude:aaaa:one",
    branch: null,
    summary: null,
    acquired_at: claims.stamp(now)?,
    renewed_at: claims.stamp(now)?,
    expires_at: claims.stamp(now + claims.default_lease)?,
  )
  let note: intent.Object = {
    id: 1,
    body: claims.comment_body(claim)?,
    author_association: "OWNER",
    user: {login: "fleet-bot"},
  }
  Ok(Answer(status: 200, value: [note]))
}

pure pull(repository: Str) -> intent.Object {
  let checks: intent.Object = {state: "SUCCESS", contexts: {
    totalCount: 1, checkRunCountsByState: [{state: "SUCCESS", count: 1}], statusContextCountsByState: [],
  }}
  {
    number: 12,
    url: f"https://github.com/{repository}/pull/12",
    title: "One open change",
    isDraft: false,
    isInMergeQueue: false,
    mergeable: "MERGEABLE",
    mergeStateStatus: "CLEAN",
    createdAt: "2026-12-01T00:00:00Z",
    baseRefName: "main",
    headRefName: "feat/change",
    headRepository: {nameWithOwner: repository},
    author: {login: "someone"},
    commits: {nodes: [{commit: {oid: head_sha, committedDate: "2026-12-01T00:00:00Z", statusCheckRollup: checks}}]},
  }
}

pure graphql(query: Str) -> Answer {
  let alias_form = rx"""(r\d+): *repository\(owner: *"([^"]+)", *name: *"([^"]+)"\)"""
  var data: intent.Object = {}
  var errors: List[intent.Object] = []
  for hit in alias_form.find(query) {
    let parts = alias_form.captures(hit.text)
    let repository = f"{parts[2]}/{parts[3]}"
    if "pullRequests(states" in query {
      if parts[2] == "hidden" {
        data = data.set(parts[1], null)
        errors = [@errors, {path: [parts[1]], message: "pull requests are refused"}]
      } else {
        let page = {hasNextPage: false, endCursor: null}
        data = data.set(parts[1], {pullRequests: {pageInfo: page, nodes: [pull(repository)]}})
      }
    } else {
      let head = {oid: head_sha, committedDate: "2026-12-01T00:00:00Z"}
      let branch = {name: "main", target: head}
      data = data.set(parts[1], {isArchived: false, isPrivate: false, defaultBranchRef: branch, parent: null})
    }
  }

  Answer(status: 200, value: {data, errors})
}

proc route(base: Str, request: fake.Request) -> Result[Answer] {
  let split = request.path.split("?")
  let parts = [part for part in split[0].split("/") if part != ""]
  if parts == ["search", "issues"] {
    let owner = rx"q=user:([a-z]+)\+".captures(split[1])[1]
    return Ok(search(base, owner))
  }

  return Ok(graphql(intent.field(request.body, "query").require()?)) when parts == ["graphql"]
  return Ok(Answer(status: 200, value: {login: "fleet-bot"})) when parts == ["user"]
  return comments(f"{parts[1]}/{parts[2]}") when parts.len() == 6 and parts[5] == "comments"
  Ok(Answer(status: 404, value: {message: "Not Found"}))
}

cli main(port_file: Path) {
  let listener = fake.listen(port_file)?
  let base = f"http://127.0.0.1:{listener.port}"
  loop {
    let connection = listener.accept()?
    let request = fake.receive(connection)?
    if "q=user:cut+" in request.path {
      # The headers promise more than the body delivers before the connection closes.
      connection.send(
        bytes.from_text(
          "HTTP/1.1 200 Fake\r\nContent-Type: application/json\r\nContent-Length: 500\r\nConnection: close\r\n\r\n{\"total_count\": 0, \"items\": [",
        ),
      )
      connection.close()
      continue
    }

    let answer = route(base, request)?
    fake.reply(connection, fake.json_response(answer.status, answer.value)?)
  }
}
