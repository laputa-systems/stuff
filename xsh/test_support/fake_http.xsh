##! Loopback HTTP fake support for native tests, built on net.listen.

## One parsed HTTP request.
export type Request = {
  method: Str,
  path: Str,
  head: Str,
  token: Str,
  body: Map[Str, Any],
  raw_body: Str,
}

## One HTTP response before framing headers are added.
export type Response = {status: Int, body: Bytes, headers: List[Str]}

## A response and the routing state for the next request.
export type Reply = {context: Any, response: Response}

## Routing state and the next HTTP response.
export type Handler = proc(context: Any, request: Request) [fs, error] -> Result[Reply, Error]

## Build a JSON response.
export pure json_response(status: Int, value: Any) -> Result[Response, Error] {
  let text = if status == 204 { "" } else { codec.encode("json", value)? }
  Ok(Response(status:, body: bytes.from_text(text), headers: ["Content-Type: application/json"]))
}

## Listen on loopback port 0, publish the port, and return the listener.
export proc listen(port_file: Path) [fs, net, error] -> Result[TcpListener, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  port_file.write_atomic(f"{listener.port}")
  Ok(listener)
}

## Read one whole HTTP request, including a Content-Length body.
export proc receive(connection: TcpConnection) [net, error] -> Result[Request, Error] {
  var chunks = []
  loop {
    let chunk = connection.recv(max_bytes: 65536)?
    fail "the client closed the connection early" when chunk.is_empty()
    chunks = [@chunks, chunk]
    guard let text = bytes.concat(chunks).utf8() else {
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

    let raw_body = sections[1..].join("\r\n\r\n")
    continue when bytes.from_text(raw_body).len() < length
    let empty: Map[Str, Any] = {}
    let body: Map[Str, Any] = if raw_body == "" {
      empty
    } else {
      codec.decode("json", raw_body)?.require()?
    }
    let words = lines[0].split(" ")
    return Ok(Request(method: words[0], path: words[1], head: sections[0], token:, body:, raw_body:))
  }
}

## Write one response and close the connection.
export proc reply(connection: TcpConnection, response: Response) [net, error] -> Result[Unit, Error] {
  var lines: List[Str] = [f"HTTP/1.1 {response.status} Fake"]
  for header in response.headers {
    lines += [header]
  }

  lines += [f"Content-Length: {response.body.len()}", "Connection: close", "", ""]
  let head = bytes.from_text(lines.join("\r\n"))
  connection.send(bytes.concat([head, response.body]))
  connection.close()
  Ok()
}

## Accept connections and route each request until the process stops.
export proc serve(listener: TcpListener, initial: Any, handler: Handler) [fs, net, error] -> Result[Unit, Error] {
  var context = initial
  loop {
    let connection = listener.accept()?
    let request = receive(connection)?
    let answered = handler(context, request)?
    context = answered.context
    reply(connection, answered.response)
  }
}
