use fleet.intent
use test_support.fake_http as fake

proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
  let node: intent.Object = {isPrivate: false}
  let known = request.path == "/graphql"
  let body: intent.Object = if known { {data: {r0: node}} } else { {message: "not found"} }
  Ok(fake.Reply(context:, response: fake.json_response(if known { 200 } else { 404 }, body)?))
}

cli main(port_file: Path) {
  fake.serve(fake.listen(port_file)?, 0, route)
}
