use fleet.intent
use fleet.github
use topics

type Request = {method: Str, path: Str, token: Str, body: intent.Object}
type Response = {status: Int, value: Any, link: Str?, date: Str?}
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
  var date = ""
  if let value = response.date {
    date = f"Date: {value}\r\n"
  }

  let wire = bytes.from_text(
    f"HTTP/1.1 {response.status} Fake\r\nContent-Type: application/json\r\n{link}{date}Content-Length: {size}\r\nConnection: close\r\n\r\n{body}",
  )
  var sent = 0
  while sent < wire.len() {
    sent += unix.write_fd(fd, wire[sent..])?
  }
  unix.close_fd(fd)
}

cli main(port_file: Path, mode: Str = "server") {
  if mode != "server" {
    let connection = github.Client(base: f"http://127.0.0.1:{port_file.read_text()?.trim()}", token: "test-token")
    let selected: Map[Str, List[Str]] = if mode == "alias" {
      {"acme/bad": ["tool"], "acme/repo": ["tool"]}
    } else if mode == "global" {
      {"acme/global": ["tool"], "acme/repo": ["tool"]}
    } else if mode == "refusal" {
      {"acme/denied": ["tool"], "acme/repo": ["tool"]}
    } else {
      {"acme/repo": ["tool"]}
    }
    let status = topics.run_topics(connection, selected, mode in ["apply", "refusal"], 2)?
    exit status when status != 0
    return
  }
  let listener = linux.socket(2, 1)?
  linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
  linux.listen(listener)
  port_file.write_atomic(f"{linux.getsockname(listener)?.port}")
  var names = ["file-browser", "file-server", "http-server"]
  var writes = 0
  while true {
    let fd = linux.accept(listener)?.fd
    let request = receive(fd)?
    var status = 200
    var value: Any = null
    if request.path == "/graphql" {
      let query = intent.field(request.body, "query").require(Str)?
      let node: intent.Object = {repositoryTopics: {nodes: [{topic: {name: "old"}}]}}
      value = if "global" in query {
        {data: {r0: null, r1: null}, errors: [{message: "global failure"}]}
      } else if "bad" in query {
        {data: {r0: null, r1: node}, errors: [{message: "alias failure", path: ["r0"]}]}
      } else {
        {data: {r0: node}}
      }
    } else if request.path == "/repos/acme/repo/topics" {
      if request.method == "PUT" {
        names = intent.field(request.body, "names").require(List[Str])?
        writes += 1
      }
      value = {names}
    } else if request.path == "/state" {
      value = {writes}
    } else if request.path == "/repos/acme/denied/topics" {
      status = 403
      value = {message: "permission denied"}
    } else {
      status = 404
      value = {message: "not found"}
    }
    reply(fd, Response(status: status, value: value, link: null, date: null))
  }
}
