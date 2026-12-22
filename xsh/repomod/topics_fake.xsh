use fleet.intent
use test_support.fake_http as fake

type Context = {names: List[Str], writes: Int}

proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
  let current = context.require(Context)?
  var names = current.names
  var writes = current.writes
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

  let next = Context(names:, writes:)
  Ok(fake.Reply(context: next, response: fake.json_response(status, value)?))
}

cli main(port_file: Path) {
  let listener = fake.listen(port_file)?
  fake.serve(listener, Context(["file-browser", "file-server", "http-server"], 0), route)
}
