##! Loopback GitHub fake for merge tests.

use fleet.intent
use test_support.fake_http as fake

type Context = {port: Int, log: Str, log_file: Path}

type Response = {status: Int, value: Any, link: Str?}

proc wire(response: Response) -> Result[fake.Response, Error] {
  let body = if response.status == 204 { "" } else { codec.encode("json", response.value)? }
  var headers: List[Str] = ["Content-Type: application/json"]
  if let link = response.link {
    headers += [f"Link: {link}"]
  }

  let error_row = response.value.require(intent.Object) ?? {}
  let limited = response.status == 429 or intent.field(error_row, "message") is "rate limited"
  if limited {
    headers += ["Retry-After: 0"]
  }

  Ok(fake.Response(status: response.status, body: bytes.from_text(body), headers:))
}

proc route(context: Any, request: fake.Request) -> Result[fake.Reply, Error] {
  let current = context.require(Context)?
  let log = current.log + request.method + " " + request.path + " " + codec.encode("json", request.body)? + "\n"
  current.log_file.write_atomic(log)
  let port = current.port
  let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let sha = "cccccccccccccccccccccccccccccccccccccccc"
  var status = 200
  var value: Any = []
  var link = null
  if request.path == "/repos/acme/demo/pulls?state=open&per_page=100" {
    let pull = {
      number: 7,
      node_id: "node",
      html_url: "https://example.invalid/7",
      draft: false,
      merged_at: null,
      auto_merge: null,
      head: {ref: branch, sha: sha, repo: {full_name: "acme/demo"}},
    }
    value = [pull]
    link = f"<http://127.0.0.1:{port}/page2>; rel=\"next\""
  } else if request.path == "/page2" {
    let pull = {
      number: 8,
      node_id: "node",
      html_url: "https://example.invalid/8",
      draft: true,
      merged_at: null,
      auto_merge: null,
      head: {ref: branch, sha: sha, repo: {full_name: "acme/demo"}},
    }
    value = [pull]
  } else if request.path == "/repos/acme/demo/pulls/7/merge" and request.method == "PUT" {
    if (intent.field(request.body, "sha").require(Str) ?? "") == sha and intent.field(request.body, "merge_method") is "rebase" {
      value = {merged: true, sha: "dddddddddddddddddddddddddddddddddddddddd"}
    } else {
      status = 409
      value = {message: "head changed"}
    }
  } else if request.path in ["/repos/acme/demo/pulls/7", "/repos/acme/reject/pulls/5"] {
    value = {
      state: "open",
      mergeable: true,
      rebaseable: true,
      mergeable_state: "clean",
      base: {ref: "main"},
      head: {sha: sha},
    }
  } else if "/actions/runs?" in request.path {
    let item = {path: ".github/workflows/ci.yml", run_number: 1, status: "completed", conclusion: "success"}
    value = {total_count: 1, workflow_runs: [item]}
  } else if "/actions/workflows?" in request.path {
    value = {total_count: 1, workflows: [{path: ".github/workflows/ci.yml", state: "active"}]}
  } else if "/contents/.github/workflows?" in request.path {
    value = [{path: ".github/workflows/ci.yml"}]
  } else if "/contents/.github/workflows/ci.yml?" in request.path {
    value = {encoding: "base64", content: bytes.from_text("on: pull_request\njobs:\n  test: {}\n").base64()}
  } else if request.path == "/repos/acme/reject/pulls?state=open&per_page=100" {
    let pull = {
      number: 5,
      node_id: "node",
      html_url: "https://example.invalid/5",
      draft: false,
      merged_at: null,
      auto_merge: null,
      head: {ref: branch, sha: sha, repo: {full_name: "acme/reject"}},
    }
    value = [pull]
  } else if request.path.starts_with("/repos/acme/demo/commits/") {
    if request.path.ends_with("/status") {
      value = {state: "success", total_count: 0}
    } else {
      value = {total_count: 1, check_runs: [{status: "completed", conclusion: "success"}]}
    }
  } else if request.path.starts_with("/repos/acme/reject/commits/") {
    if request.path.ends_with("/status") {
      value = {state: "failure", total_count: 0}
    } else {
      value = {total_count: 1, check_runs: [{status: "completed", conclusion: "failure"}]}
    }
  } else if request.path == "/repos/acme/reject/pulls/5/merge" {
    value = {merged: false}
  } else if request.path == "/repos/acme/broken/pulls?state=open&per_page=100" {
    value = {bad: true}
  }

  if request.path.starts_with("/repos/acme/lost/") {
    let landed = "PUT /repos/acme/lost/pulls/6/merge" in current.log
    if request.path == "/repos/acme/lost/pulls?state=open&per_page=100" {
      let pull = {
        number: 6,
        node_id: "node",
        html_url: "https://example.invalid/6",
        draft: false,
        merged_at: null,
        auto_merge: null,
        head: {ref: branch, sha: sha, repo: {full_name: "acme/lost"}},
      }
      value = if landed { [] } else { [pull] }
    } else if request.path == "/repos/acme/lost/pulls/6/merge" {
      # GitHub merges on the first call, but its answer is lost and the retry is refused.
      status = if landed { 405 } else { 502 }
      value = {message: "Pull Request is not mergeable"}
    } else if request.path == "/repos/acme/lost/pulls/6" {
      value = {
        state: if landed { "closed" } else { "open" },
        merged: landed,
        merge_commit_sha: "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
        mergeable: true,
        rebaseable: true,
        mergeable_state: "clean",
        base: {ref: "main"},
        head: {sha: sha},
      }
    } else if request.path.ends_with("/status") {
      value = {state: "success", total_count: 0}
    } else if "/check-runs" in request.path {
      value = {total_count: 1, check_runs: [{status: "completed", conclusion: "success"}]}
    }
  }

  let next = Context(port:, log:, log_file: current.log_file)
  Ok(fake.Reply(context: next, response: wire(Response(status:, value:, link:))?))
}

cli main(port_file: Path, log_file: Path) {
  let listener = fake.listen(port_file)?
  fake.serve(listener, Context(port: listener.port, log: "", log_file:), route)
}
