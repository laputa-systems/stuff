##! Loopback GitHub fake for merge tests.

use fleet.intent

type Request = {method: Str, path: Str, token: Str, body: intent.Object}

type Response = {status: Int, value: Any, link: Str?}

proc receive(fd: Int) -> Result[Request] {
  var chunks = []
  while true {
    let chunk = unix.read_fd(fd, 65536)?
    fail "the client closed the connection early" when chunk.is_empty()
    chunks = [@chunks, chunk]
    let decoded = bytes.concat(chunks).utf8()
    guard let text = decoded else {
      continue
    }

    let end = text.find("\r\n\r\n")
    continue when end == null

    let sections = text.split("\r\n\r\n")
    let lines = sections[0].split("\r\n")
    var length = 0
    var token = ""
    for line in lines[1..] {
      let lower = line.lower()
      if lower.starts_with("content-length:") {
        length = lower.split(":")[1].trim() as Int
      } else if lower.starts_with("authorization:") {
        token = line.split(": ")[1..].join(": ")
      }
    }

    let body = sections[1..].join("\r\n\r\n")
    continue when bytes.from_text(body).len() < length

    let empty: intent.Object = {}
    let start = lines[0].split(" ")
    let document: intent.Object = if body == "" { empty } else { codec.decode("json", body)?.require()? }
    return Ok(Request(method: start[0], path: start[1], token:, body: document))
  }

  fail "unreachable"
}

proc reply(fd: Int, response: Response) {
  let body = if response.status == 204 { "" } else { codec.encode("json", response.value)? }
  let size = bytes.from_text(body).len()
  let link = if response.link == null { "" } else { f"Link: {response.link}\r\n" }
  let date = ""

  let error_row = response.value.require(intent.Object) ?? {}
  let limited = response.status == 429 or intent.field(error_row, "message") is "rate limited"
  let limit = if limited { "Retry-After: 0\r\n" } else { "" }
  let wire = bytes.from_text(
    f"HTTP/1.1 {response.status} Fake\r\nContent-Type: application/json\r\n{link}{date}{limit}Content-Length: {size}\r\nConnection: close\r\n\r\n{body}",
  )
  var sent = 0
  while sent < wire.len() {
    sent += unix.write_fd(fd, wire[sent..])?
  }

  unix.close_fd(fd)
}

cli main(port_file: Path, log_file: Path) {
  let listener = linux.socket(2, 1)?
  linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
  linux.listen(listener)
  let port = linux.getsockname(listener)?.port
  port_file.write_atomic(f"{port}")
  var log = ""
  let branch = "repomod/fix/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let sha = "cccccccccccccccccccccccccccccccccccccccc"
  while true {
    let accepted = linux.accept(listener)?
    let request = receive(accepted.fd)?
    log = log + request.method + " " + request.path + " " + codec.encode("json", request.body)? + "\n"
    log_file.write_atomic(log)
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

    reply(accepted.fd, {status, value, link})
  }
}
