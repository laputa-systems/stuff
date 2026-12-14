##! Fleet changes feed and cursor behavior against the loopback GitHub stand-in.

use changes
use claims
use github
use intent

const alice = "claude:aaaa:one"
const tool = "acme/tool"
const lib = "acme/lib"

type Seen = {
  refs: Map[Str, Str],
  log: List[Str],
  changes: intent.Object,
}

type Ran = {code: Int, stdout: Str, stderr: Str}

proc can_serve() -> Bool {
  let opened = linux.socket(2, 1)
  guard let fd = opened else {
    return false
  }
  let _ = unix.close_fd(fd)
  true
}

proc await_port(port_file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(port_file.read_text()?.trim()) when port_file.exists()
    time.sleep(20ms)
  }

  fail "the fake GitHub did not start"
}

proc client_for(port: Str) -> github.Client {
  github.Client(base: f"http://127.0.0.1:{port}", token: "test-token")
}

proc control(connection: github.Client, settings: intent.Object) {
  let reply = github.send(connection, "POST", "_fake/control", settings)?
  assert reply.problem == null
}

proc seen(connection: github.Client) -> Result[Seen] {
  github.send(connection, "GET", "_fake/state")?.value.require()
}

proc write_catalog(root: Path) -> Result[Path] {
  let file = fp"{root}/catalog.toml"
  file.write_atomic(
    """version = 4
[workspace]
root = "/tmp"
personal_owner = "acme"
[repos.acme]
tool = ["tool"]
lib = ["library"]
old = ["tool"]
skip = ["IGNORE"]
[archived]
"acme/old" = true
""",
  )
  Ok(file)
}

proc run_changes(entry: Path, catalog: Path, port: Str, xsh_bin: Path, args: List[Str]) -> Result[Ran] {
  let overlay = {
    GITHUB_API_URL: f"http://127.0.0.1:{port}",
    GH_TOKEN: "test-token",
    XDG_STATE_HOME: f"{catalog.parent()}/state",
  }
  env (overlay) {
    let ran = run.capture --text --timeout=60s ${xsh_bin} $entry changes --catalog $catalog @args
    {code: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr}
  }?
}

proc parse(ran: Ran) -> Result[intent.Object] {
  codec.decode("json", ran.stdout)?.require(intent.Object)?
}

proc old_repo(name: Str) -> intent.Object {
  {full_name: name, default_branch: "main", pushed_at: "2020-01-01T00:00:00Z"}
}

proc base_changes(names: List[Str]) -> intent.Object {
  {repos: [old_repo(name) for name in names], issues: [], commits: [], releases: [], timelines: []}
}

pure change_label(row: intent.Object) -> Str {
  let kind = intent.field(row, "kind").require(Str) ?? ""
  let ref = intent.field(row, "ref").require(Str) ?? ""
  f"{kind} {ref}"
}

pure issue(repository: Str, number: Int, title: Str, created: Str, updated: Str) -> intent.Object {
  {repository, number, title, created_at: created, updated_at: updated, pull: false}
}

pure pull_request(
  repository: Str,
  number: Int,
  title: Str,
  created: Str,
  updated: Str,
  closed: Str?,
  merged: Str?,
  draft: Bool,
) -> intent.Object {
  {
    repository,
    number,
    title,
    created_at: created,
    updated_at: updated,
    closed_at: closed,
    merged_at: merged,
    pull: true,
    draft,
  }
}

test the_window_comes_from_since_then_cursor_then_24_hours [time, error] {
  let now = 1800000000
  let scope = changes.scope([], [], [])
  let cursor = changes.Cursor(schema: changes.cursor_schema, claimant: alice, as_of: "2027-01-15T00:00:00Z", scope:)
  let recorded = claims.epoch(cursor.as_of)?
  assert changes.window_start(cursor, "2027-01-15T01:00:00Z", now)? == recorded + 3600
  assert changes.window_start(cursor, null, now)? == recorded
  assert changes.window_start(cursor, "", now)? == recorded
  assert changes.window_start(null, null, now)? == now - changes.default_window
  assert changes.window_start(null, "2027-01-15T01:00:00Z", now)? == recorded + 3600
}

test ack_advances_only_on_a_complete_read_and_refuses_a_partial_one { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool])})

  let complete = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "acme/tool", "--ack", "--json"])?
  assert complete.code == 0, complete.stderr
  let body = parse(complete)?
  assert intent.field(body, "schema") == changes.schema
  let cursor_file = fp"{root}/state/stuff/fleet-changes/{alice}.json"
  assert cursor_file.exists()?
  let saved = cursor_file.read_text()?
  let first = parse(complete)?
  let cursors = intent.object_at(first, "cursor")?
  let after = intent.field(cursors, "after").require(Str)?
  assert intent.field(cursors, "before") == null
  assert after == intent.field(first, "as_of").require(Str)?

  control(fake, {broken: "releases"})
  let partial = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "acme/tool", "--ack", "--json"])?
  assert partial.code == 11, partial.stdout + partial.stderr
  let partial_body = parse(partial)?
  assert ! intent.object_at(partial_body, "errors")?.is_empty()
  let partial_cursor = intent.object_at(partial_body, "cursor")?
  assert intent.field(partial_cursor, "before") == after
  assert intent.field(partial_cursor, "after") == after
  assert cursor_file.read_text()? == saved
}

test a_scope_mismatch_on_ack_is_refused { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})

  let narrow = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "acme/tool", "--ack", "--json"])?
  assert narrow.code == 0, narrow.stderr
  let cursor_file = fp"{root}/state/stuff/fleet-changes/{alice}.json"
  let saved = cursor_file.read_text()?

  let wider = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", "--json"])?
  assert wider.code == 12, wider.stdout + wider.stderr
  assert "filter differs" in wider.stderr
  assert cursor_file.read_text()? == saved

  let same = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "acme/tool", "--ack", "--json"])?
  assert same.code == 0, same.stderr
}

test check_exits_10_with_unacknowledged_changes_and_0_without { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let opened = claims.stamp(now - 600)?
  let updated = claims.stamp(now - 300)?
  control(fake, {changes: base_changes([tool])})
  let empty = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--check", "--json"])?
  assert empty.code == 0, empty.stdout + empty.stderr

  var world = base_changes([tool])
  world = world.set("issues", [issue(tool, 1, "New issue", opened, updated)])
  control(fake, {changes: world})
  let found = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--check", "--json"])?
  assert found.code == 10, found.stdout + found.stderr
  let body = parse(found)?
  assert intent.field(body, "changes").require(List[intent.Object])?.len() == 1
}

test search_classifies_transitions_and_excludes_only_updated { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let since = claims.stamp(now - 7200)?
  let before = claims.stamp(now - 9000)?
  let opened = claims.stamp(now - 600)?
  let closed = claims.stamp(now - 300)?
  let updated = claims.stamp(now - 120)?
  let touched = claims.stamp(now - 60)?

  var world = base_changes([tool])
  world = world.set(
    "issues",
    [
      # PR opened in the window.
      pull_request(tool, 1, "Opened PR", opened, updated, null, null, false),
      # PR created before, merged in the window.
      pull_request(tool, 2, "Merged PR", before, updated, closed, closed, false),
      # PR created before, closed without merging in the window.
      pull_request(tool, 3, "Closed PR", before, updated, closed, null, false),
      # Issue opened in the window.
      issue(tool, 4, "Opened issue", opened, updated),
      # Issue created before, closed in the window.
      issue(tool, 5, "Closed issue", before, updated).set("closed_at", closed),
      # Only updated: no transition in the window, so excluded.
      issue(tool, 6, "Only updated issue", before, updated),
      # Open non-draft PR only updated: timeline has no ready event, so excluded.
      pull_request(tool, 7, "Only updated PR", before, updated, null, null, false),
      # Previously draft PR marked ready in the window.
      pull_request(tool, 8, "Ready PR", before, updated, null, null, false),
    ],
  )
  world = world.set("timelines", [{repository: tool, number: 8, ready_at: touched}])
  control(fake, {changes: world})

  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let rows = intent.field(body, "changes").require(List[intent.Object])?
  let found = [change_label(row) for row in rows]
  let expected = [
    "pr_merged #2",
    "pr_closed #3",
    "issue_closed #5",
    "pr_opened #1",
    "issue_opened #4",
    "pr_ready #8",
  ]
  assert [name for name in expected if ! (name in found)].is_empty(), codec.encode("json", rows)?
  assert found.len() == expected.len(), codec.encode("json", rows)?
  for excluded in ["#6", "#7"] {
    assert ! [label for label in found if excluded in label].is_empty(), excluded
  }
}

test coordination_commits_are_reported_and_src_only_commits_are_not { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let since = claims.stamp(now - 7200)?
  let pushed = claims.stamp(now - 600)?
  let committed = claims.stamp(now - 300)?
  let sha_todo = "1111111111111111111111111111111111111111"
  let sha_src = "2222222222222222222222222222222222222222"

  var world = base_changes([tool])
  world = world.set("repos", [{full_name: tool, default_branch: "main", pushed_at: pushed}])
  world = world.set(
    "commits",
    [
      {repository: tool, sha: sha_todo, message: "update roadmap", date: committed, files: ["TODO.md", "src/a.rs"]},
      {repository: tool, sha: sha_src, message: "touch source", date: committed, files: ["src/b.rs"]},
    ],
  )
  control(fake, {changes: world})

  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let rows = intent.field(body, "changes").require(List[intent.Object])?
  assert rows.len() == 1, codec.encode("json", rows)?
  let row = rows[0]
  assert intent.field(row, "kind") == "commit"
  assert intent.field(row, "ref") == sha_todo
  assert intent.field(row, "files").require(List[Str])? == ["TODO.md"]
  assert [candidate for candidate in rows if intent.field(candidate, "ref") == sha_src].is_empty()
}

test an_unpushed_repository_makes_no_commit_call { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"

  var world = base_changes([tool, lib])
  world = world.set("commits", [])
  control(fake, {changes: world})

  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let log = seen(fake)?.log
  let tool_calls = [line for line in log if f"GET /repos/{tool}/commits?" in line]
  let lib_calls = [line for line in log if f"/repos/{lib}/commits" in line]
  assert tool_calls.is_empty() and lib_calls.is_empty()
  let owners = [line for line in log if line.starts_with("GET /orgs/acme/repos?")]
  assert owners.len() == 1
}

test a_pushed_repository_is_committed_once_and_an_unpushed_one_is_not { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let pushed = claims.stamp(now - 600)?

  var world = base_changes([tool, lib])
  world = world.set(
    "repos",
    [
      {full_name: tool, default_branch: "main", pushed_at: pushed},
      {full_name: lib, default_branch: "main", pushed_at: "2020-01-01T00:00:00Z"},
    ],
  )
  world = world.set("commits", [])
  control(fake, {changes: world})

  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let log = seen(fake)?.log
  assert [line for line in log if f"GET /repos/{tool}/commits?" in line].len() == 1
  assert [line for line in log if f"/repos/{lib}/commits" in line].is_empty()
}

test a_claim_acquired_in_the_window_is_reported { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let acquired_at = now - 600
  let since = claims.stamp(now - 3600)?
  control(fake, {changes: base_changes([tool])})

  let lane = claims.Lane(branch: "feat/x", summary: "work on issue 7")
  let target = claims.Target(repository: tool, number: 7)
  let acquired = claims.acquire(fake, target, alice, claims.default_lease, lane, acquired_at)?
  assert acquired.result == .Acquired

  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let rows = intent.field(body, "changes").require(List[intent.Object])?
  assert rows.len() == 1, codec.encode("json", rows)?
  let row = rows[0]
  assert intent.field(row, "repository") == tool
  assert intent.field(row, "kind") == "claim_acquired"
  assert intent.field(row, "ref") == "#7"
  let counts = intent.object_at(body, "counts")?
  assert intent.field(counts, "claim_acquired") == 1
}

test json_schema_fields_are_present { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let opened = claims.stamp(now - 600)?
  var world = base_changes([tool])
  world = world.set("issues", [issue(tool, 1, "New issue", opened, opened)])
  control(fake, {changes: world})

  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  for key in ["schema", "as_of", "since", "cursor", "repositories", "counts", "errors", "changes"] {
    assert key in body, key
  }

  assert intent.field(body, "schema") == "stuff.fleet.changes.v1"
  let cursor = intent.object_at(body, "cursor")?
  assert "before" in cursor and "after" in cursor
  let rows = intent.field(body, "changes").require(List[intent.Object])?
  assert ! rows.is_empty()
  for key in ["repository", "kind", "time", "ref", "title", "url"] {
    assert key in rows[0], key
  }
}
