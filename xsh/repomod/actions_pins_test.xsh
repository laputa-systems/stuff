##! Action pin refresh validation and offline tag fixtures.

use actions_pins

type Object = Map[Str, Any]

const source = """
  [actions."actions/checkout"]
  channel = "v4"
  version = "v4.3.0"
  sha = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

  [actions."actions/setup-python"]
  channel = "v5"
  version = "v5.6.0"
  sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  """

const fake_source = r"""
  use fleet.intent
  use test_support.fake_http as fake

  type Context = {log_file: Path}

  proc route(context: Any, request: fake.Request) [fs, error] -> Result[fake.Reply, Error] {
    let current = context.require(Context)?
    let query = intent.field(request.body, "query").require(Str)?
    let prior = if current.log_file.exists()? { current.log_file.read_text()? } else { "" }
    current.log_file.write_atomic(prior + query + "\n")?
    let page: intent.Object = if "after: null" in query {
      {nodes: [{name: "v4.5.0"}], pageInfo: {hasNextPage: true, endCursor: "cursor"}}
    } else {
      {nodes: [{name: "v5.0.0"}], pageInfo: {hasNextPage: false, endCursor: null}}
    }
    let target = {__typename: "Tag", oid: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", target: {__typename: "Commit", oid: "cccccccccccccccccccccccccccccccccccccccc"}}
    let final = {nodes: [{name: "v6.1.1"}, {name: "unstable"}], pageInfo: {hasNextPage: false, endCursor: null}}
    let answer: intent.Object = if "partial-error" in query {
      {errors: [{message: "incomplete listing"}], data: {a0: {refs: page}}}
    } else if "refs(first:" in query {
      {data: {a0: {refs: page}, a1: {refs: final}}}
    } else {
      {data: {a0: {ref: {target}}, a1: {ref: {target}}}}
    }
    Ok(fake.Reply(context:, response: fake.json_response(200, answer)?))
  }

  cli main(port_file: Path, log_file: Path) {
    let listener = fake.listen(port_file)?
    fake.serve(listener, Context(log_file:), route)?
  }
  """

test select_latest_and_render {
  let tags: Map[Str, List[Str]] = {
    "actions/checkout": ["v4.3.0", "v4.5.0", "v5.0.0", "v99.0.0-rc.1"],
    "actions/setup-python": ["v5.6.0", "v6.0.0"],
  }
  let commits: Map[Str, Str] = {
    "actions/checkout": "cccccccccccccccccccccccccccccccccccccccc",
    "actions/setup-python": "dddddddddddddddddddddddddddddddddddddddd",
  }
  let output = actions_pins.render(source, tags, commits)?
  assert output == "[actions.\"actions/checkout\"]\nchannel = \"v5\"\nversion = \"v5.0.0\"\nsha = \"cccccccccccccccccccccccccccccccccccccccc\"\n\n[actions.\"actions/setup-python\"]\nchannel = \"v6\"\nversion = \"v6.0.0\"\nsha = \"dddddddddddddddddddddddddddddddddddddddd\"\n"
  assert actions_pins.render(output, tags, commits)? == output
}

test versions_and_downgrade {
  let pin = actions_pins.Pin(channel: "v2", version: "v2.8", sha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
  assert actions_pins.select("a/b", pin, ["v2.8", "v2.10", "v2.9.1"])? == "v2.10"
  let major = actions_pins.Pin(channel: "v1", version: "v1", sha: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
  assert actions_pins.select("a/b", major, ["v1"])? == "v1"
  assert actions_pins.select(
    "a/b",
    major,
    ["v999999999999999999999999999999999999", "v1000000000000000000000000000000000000"],
  )? == "v1000000000000000000000000000000000000"
  assert actions_pins.select("a/b", pin, ["v2.8.0", "v2.8"])? == "v2.8.0"
  assert actions_pins.select("a/b", pin, ["v2.7.9"]) is Err(_)
  assert actions_pins.select("a/b", pin, ["v2.9-rc1"]) is Err(_)
}

test malformed_policy_is_rejected {
  assert actions_pins.parse("version = 1") is Err(_)
  assert actions_pins.parse("[actions.x]\nchannel='v1'\nversion='v2'\nsha='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n") is Err(_)
  assert actions_pins.parse("[actions.x]\nchannel='v1'\nversion='v1'\nsha='bad'\n") is Err(_)
  assert actions_pins.parse("[actions]\na=1\n") is Err(_)
  assert actions_pins.parse("invalid = [") is Err(_)
}

test annotated_tags_resolve_only_to_commits {
  let commit: Object = {__typename: "Commit", oid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
  let tagged: Object = {__typename: "Tag", oid: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", target: commit}
  assert actions_pins.commit_sha(tagged) == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let wrong: Object = {__typename: "Tree", oid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
  assert actions_pins.commit_sha(wrong) == null
  let uppercase: Object = {__typename: "Commit", oid: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}
  assert actions_pins.commit_sha(uppercase) == null
}

proc await_port(file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(file.read_text()?.trim()) when file.exists()
    time.sleep(20ms)
  }

  fail "fake GitHub did not start"
}

test refresh_reads_all_pages_and_resolves_annotated_tag { |ctx|
  let root = test.temp_dir(ctx, name: "action-pins")?
  let fake = root / "fake.xsh"
  let port_file = root / "port"
  let log = root / "log"
  fake.write(fake_source)
  let module_root = ctx.file.parent().parent()
  let server = spawn run XSH_MODULE_PATH=$module_root ${ctx.xsh_bin} $fake $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let input = source
  let output = env ({GITHUB_API_URL: f"http://127.0.0.1:{port}", GH_ENTERPRISE_TOKEN: "fake"}) {
    actions_pins.refresh(input)?
  }?
  assert "version = \"v5.0.0\"" in output
  assert "sha = \"cccccccccccccccccccccccccccccccccccccccc\"" in output
  let queries = log.read_text()?
  assert "after: null" in queries
  assert "after: \"cursor\"" in queries
  assert "refs/tags/v5.0.0" in queries
  assert "refs/tags/v6.1.1" in queries
  let lines = queries.trim().split("\n")
  assert lines.len() == 3
  assert "a1:" in lines[0] and ! ("a1:" in lines[1]) and "a1:" in lines[2]
  let partial = env ({GITHUB_API_URL: f"http://127.0.0.1:{port}", GH_ENTERPRISE_TOKEN: "fake"}) {
    actions_pins.refresh(source.replace("setup-python", with: "partial-error"))
  }?
  assert partial is Err(_)
}

test invalid_pagination_cursor_refuses_refresh { |ctx|
  let root = test.temp_dir(ctx, name: "bad-cursor")?
  let fake = root / "fake.xsh"
  let port_file = root / "port"
  let log = root / "log"
  fake.write(
    fake_source.replace("hasNextPage: false, endCursor: null", with: "hasNextPage: true, endCursor: \"cursor\""),
  )
  let module_root = ctx.file.parent().parent()
  let server = spawn run XSH_MODULE_PATH=$module_root ${ctx.xsh_bin} $fake $port_file $log ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let input = "[actions.\"actions/checkout\"]\nchannel='v4'\nversion='v4.3.0'\nsha='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n"
  let attempt = env ({GITHUB_API_URL: f"http://127.0.0.1:{port}", GH_ENTERPRISE_TOKEN: "fake"}) {
    actions_pins.refresh(input)
  }?
  assert attempt is Err(_)
}

test duplicate_case_policy_keys_follow_source_order {
  let text = "[actions.\"Test/Repo\"]\nchannel='v1'\nversion='v1.9'\nsha='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n[actions.\"test/repo\"]\nchannel='v2'\nversion='v2'\nsha='bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb'\n"
  let pins = actions_pins.parse(text)?
  assert pins.len() == 1
  assert pins.get("test/repo")?.version == "v2"
}

test non_commit_and_unresolved_tags_fail {
  let tags: Map[Str, List[Str]] = {"actions/checkout": ["v5.0.0"], "actions/setup-python": ["v6.0.0"]}
  let commits: Map[Str, Str] = {
    "actions/checkout": "bad",
    "actions/setup-python": "dddddddddddddddddddddddddddddddddddddddd",
  }
  assert actions_pins.render(source, tags, commits) is Err(_)
  let missing_oid: Object = {
    __typename: "Tag",
    target: {__typename: "Commit", oid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
  }
  assert actions_pins.commit_sha(missing_oid) == null
}

test refresh_preserves_reviewed_subaction_pin [error] {
  let pinned = "[actions.\"laputa-systems/buildlib/ci-filter\"]\nchannel = \"v0\"\nversion = \"v0\"\nsha = \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"\n"
  assert actions_pins.render(pinned, {}, {})? == pinned
}
