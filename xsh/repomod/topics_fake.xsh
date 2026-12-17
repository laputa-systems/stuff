use fleet.intent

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

cli main(port_file: Path) {
  let listener = linux.socket(2, 1)?
  linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
  linux.listen(listener)
  port_file.write_atomic(f"{linux.getsockname(listener)?.port}")
  var names = ["old"]
  var writes = 0
  while true {
    let fd = linux.accept(listener)?.fd
    let request = receive(fd)?
    var status = 200
    var value: Any = null
    if request.path == "/graphql" {
      value = {data: {r0: {repositoryTopics: {nodes: [{topic: {name: "old"}}]}}}}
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
