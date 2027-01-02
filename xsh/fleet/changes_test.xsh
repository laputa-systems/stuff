##! Fleet changes feed and cursor behavior against the loopback GitHub stand-in.

use changes
use claims
use github
use intent
use pulls

const alice = "claude:aaaa:one"
const tool = "acme/tool"
const lib = "acme/lib"

type Seen = {
  refs: Map[Str, Str],
  log: List[Str],
  changes: intent.Object,
}

type Ran = {code: Int, stdout: Str, stderr: Str}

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
  let reply = github.send(connection, "GET", "_fake/state")?
  reply.value.require()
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

proc write_named_catalog(root: Path, names: List[Str]) -> Result[Path] {
  let file = fp"{root}/catalog.toml"
  let rows = [f"{name.split("/")[1]} = ['tool']" for name in names]
  file.write_atomic(
    "version = 4\n[workspace]\nroot = \"/tmp\"\npersonal_owner = \"acme\"\n[repos.acme]\n"
      + rows.join("\n")
      + "\n",
  )
  Ok(file)
}

proc run_changes(entry: Path, catalog: Path, port: Str, xsh_bin: Path, args: List[Str]) -> Result[Ran] {
  let overlay = {
    GITHUB_API_URL: f"http://127.0.0.1:{port}",
    GH_ENTERPRISE_TOKEN: "test-token",
    XDG_STATE_HOME: f"{catalog.parent()}/state",
  }
  env (overlay) {
    let ran = run.capture --text --timeout=60s ${xsh_bin} $entry changes --catalog $catalog @args
    {code: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr}
  }?
}

proc parse(ran: Ran) -> Result[intent.Object] {
  let value = codec.decode("json", ran.stdout)?
  Ok(value.require()?)
}

proc rows_of(ran: Ran) -> Result[List[intent.Object]] {
  let body = parse(ran)?
  let found = intent.field(body, "changes").require(List[intent.Object])
  Ok(found?)
}

proc state_file(root: Path, suffix: Str) -> Path {
  fp"{root}/state/stuff/fleet-changes/{alice}{suffix}"
}

pure repo_row(name: Str, head: Str) -> intent.Object {
  {full_name: name, head: head, releases: []}
}

pure base_changes(names: List[Str]) -> intent.Object {
  {repos: [repo_row(name, "oldhead") for name in names], issues: [], timelines: [], compares: []}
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

pure compare_row(repository: Str, base: Str, head: Str, response: intent.Object) -> intent.Object {
  {repository, base, head, response}
}

pure change_label(row: intent.Object) -> Str {
  let kind = intent.field(row, "kind").require(Str) ?? ""
  let ref = intent.field(row, "ref").require(Str) ?? ""
  f"{kind} {ref}"
}

test the_window_comes_from_cursor_then_since_then_24_hours [time, error] {
  let as_of = 1800000000
  let same = changes.scope([], [], [])
  let different = changes.scope([tool], [], [])
  let cursor = changes.Cursor(
    schema: changes.cursor_schema,
    claimant: alice,
    scope: same,
    as_of: "2027-01-15T00:00:00Z",
    heads: {"acme/tool": "head"},
    claims: {},
  )
  let recorded = changes.parse_stamp(cursor.as_of)?
  let from_cursor = changes.read_window(cursor, same, null, as_of)?
  assert from_cursor.since == recorded and from_cursor.heads.get(tool)? == "head"
  let defaulted = changes.read_window(null, same, null, as_of)?
  assert defaulted.since == as_of - changes.default_window
  let offset = changes.read_window(cursor, same, "2027-01-15T01:00:00+01:00", as_of)?
  assert offset.since == recorded
  let later = changes.read_window(cursor, same, "2027-01-15T02:00:00+01:00", as_of)?
  assert later.since == recorded + 3600
  let crossed = changes.read_window(cursor, different, null, as_of)?
  assert crossed.since == as_of - changes.default_window
  assert crossed.heads.is_empty()
  assert ! crossed.notes.is_empty()
}

test delayed_acknowledgement_preserves_newer_heads_and_claimant { |ctx|
  let path = state_file(ctx.temp_root, ".json")
  let scope = changes.scope([], [], [])
  let current = changes.Cursor(schema: changes.cursor_schema, claimant: alice, scope:, as_of: "2027-01-15T05:00:00Z", heads: {"acme/tool": "new"}, claims: {})
  changes.write_cursor(path, current)
  changes.write_cursor(path, current)
  for stale in [
    changes.Cursor(schema: changes.cursor_schema, claimant: alice, scope:, as_of: "2027-01-15T01:00:00Z", heads: {"acme/tool": "old"}, claims: {}),
    changes.Cursor(schema: changes.cursor_schema, claimant: "other", scope:, as_of: "2027-01-15T06:00:00Z", heads: {}, claims: {}),
  ] {
    assert changes.write_cursor(path, stale) is Err(_)
    assert changes.read_cursor(path, alice)? == current
  }

  assert changes.read_cursor(path, "other") is Err(_)
}

test resume_after_a_lost_merge_response_replays_until_acknowledged { |ctx|
  let root = test.temp_dir(ctx, name: "restart")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let baseline = claims.stamp(now - 108000)?
  let opened = claims.stamp(now - 110000)?
  let merged = claims.stamp(now - 100000)?
  let stored = changes.Cursor(schema: changes.cursor_schema, claimant: alice, scope: changes.scope([], [], []), as_of: baseline, heads: {}, claims: {})
  changes.write_cursor(state_file(root, ".json"), stored)
  let pr = pull_request(tool, 2, "Merged", opened, merged, merged, merged, false)
  control(fake, {changes: base_changes([tool, lib]).set("issues", [pr])})
  let args = ["--as", alice, "--json"]
  let read = run_changes(entry, catalog, port, ctx.xsh_bin, args)?
  assert [change_label(row) for row in rows_of(read)?] == ["pr_merged #2"]
  let replay = run_changes(entry, catalog, port, ctx.xsh_bin, args)?
  assert [change_label(row) for row in rows_of(replay)?] == ["pr_merged #2"]
  let stamp = intent.field(parse(replay)?, "as_of").require(Str)?
  let ack = run_changes(entry, catalog, port, ctx.xsh_bin, [@args, "--ack", stamp])?
  assert ack.code == 0, ack.stderr
  let resumed = run_changes(entry, catalog, port, ctx.xsh_bin, args)?
  assert resumed.code == 0 and rows_of(resumed)?.is_empty(), resumed.stderr
}

test baseline_on_first_read_records_head_without_a_compare { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})

  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  assert intent.field(body, "changes").require(List[intent.Object])?.is_empty()
  let as_of = intent.field(body, "as_of").require(Str)?
  let pending_file = state_file(root, ".pending.json")
  assert pending_file.exists()?
  let pending = codec.read("json", pending_file)?.require(changes.Pending)?
  assert pending.as_of == as_of and pending.complete
  assert pending.since == intent.field(body, "since").require(Str)?
  assert pending.heads.get(tool)? == "oldhead"
  assert ! state_file(root, ".json").exists()?
  assert [line for line in seen(fake)?.log if "/compare/" in line].is_empty()

  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?
  assert acked.code == 0, acked.stderr
  let cursor = codec.read("json", state_file(root, ".json"))?.require(changes.Cursor)?
  assert cursor.heads.get(tool)? == "oldhead" and cursor.as_of == as_of
}

test head_sha_compare_reports_coordination_files_and_ignores_src_only { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let first = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert first.code == 0, first.stderr
  let started = parse(first)?
  let as_of = intent.field(started, "as_of").require(Str)?
  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?
  assert acked.code == 0, acked.stderr

  var world = base_changes([tool, lib])
  world = world.set("repos", [repo_row(tool, "newtool"), repo_row(lib, "newlib")])
  world = world.set(
    "compares",
    [
      compare_row(
        tool,
        "oldhead",
        "newtool",
        {
          status: "ahead",
          total_commits: 2,
          commits: [
            {
              sha: "c1",
              commit: {
                message: "one",
                committer: {
                  date: "2026-12-14T00:00:00Z",
                },
              },
            },
            {
              sha: "c2",
              commit: {
                message: "two",
                committer: {
                  date: "2026-12-14T01:00:00Z",
                },
              },
            },
          ],
          files: [
            {
              filename: "docs/roadmap.md",
            },
            {
              filename: "docs/notes.md",
              previous_filename: "AGENTS.md",
            },
            {
              filename: "src/a.rs",
            },
          ],
          html_url: "https://github.com/acme/tool/compare/oldhead...newtool",
        },
      ),
      compare_row(
        lib,
        "oldhead",
        "newlib",
        {
          status: "ahead",
          total_commits: 1,
          commits: [
            {
              sha: "c3",
              commit: {
                message: "src",
                committer: {
                  date: "2026-12-14T01:00:00Z",
                },
              },
            },
          ],
          files: [
            {
              filename: "src/b.rs",
            },
          ],
        },
      ),
    ],
  )
  control(fake, {changes: world})
  let second = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert second.code == 0, second.stderr
  let rows = rows_of(second)?
  assert rows.len() == 1, codec.encode("json", rows)?
  let row = rows[0]
  assert intent.field(row, "repository") == tool
  assert intent.field(row, "kind") == "commits"
  assert intent.field(row, "ref") == "oldhead..newtool"
  assert intent.field(row, "count") == 2
  assert intent.field(row, "coordination_files").require(List[Str])? == ["AGENTS.md", "docs/roadmap.md"]
  let compares = [line for line in seen(fake)?.log if "/compare/" in line]
  assert compares.len() == 2, codec.encode("json", compares)?
}

test compare_counts_from_total_commits_and_only_file_truncation_is_an_error { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let first = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  let as_of = intent.field(parse(first)?, "as_of").require(Str)?
  assert run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?.code == 0

  let many = [{filename: if index == 0 { "TODO.md" } else { f"src/{index}.rs" }} for index in range(300)]
  var world = base_changes([tool, lib])
  world = world.set("repos", [repo_row(tool, "newtool"), repo_row(lib, "newlib")])
  world = world.set(
    "compares",
    [
      compare_row(
        tool,
        "oldhead",
        "newtool",
        {
          status: "ahead",
          total_commits: 300,
          commits: [
            {
              sha: "c1",
              commit: {
                message: "one",
                committer: {
                  date: "2026-12-14T00:00:00Z",
                },
              },
            },
          ],
          files: [
            {
              filename: "TODO.md",
            },
          ],
        },
      ),
      compare_row(
        lib,
        "oldhead",
        "newlib",
        {
          status: "ahead",
          total_commits: 1,
          commits: [
            {
              sha: "c2",
              commit: {
                message: "two",
                committer: {
                  date: "2026-12-14T00:00:00Z",
                },
              },
            },
          ],
          files: many,
        },
      ),
    ],
  )
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let rows = rows_of(ran)?
  assert rows.len() == 1, codec.encode("json", rows)?
  assert intent.field(rows[0], "repository") == tool
  assert intent.field(rows[0], "count") == 300
  let errors = intent.object_at(body, "errors")?
  assert pulls.text(errors, tool) == null
  assert "compare truncated" in (pulls.text(errors, lib) ?? "")
  let pending = codec.read("json", state_file(root, ".pending.json"))?.require(changes.Pending)?
  assert ! pending.complete
}

test capped_compare_uses_the_read_time_not_the_last_returned_commit { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let first = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  let as_of = intent.field(parse(first)?, "as_of").require(Str)?
  assert run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?.code == 0

  var world = base_changes([tool, lib])
  world = world.set("repos", [repo_row(tool, "newtool"), repo_row(lib, "oldhead")])
  world = world.set(
    "compares",
    [
      compare_row(
        tool,
        "oldhead",
        "newtool",
        {
          status: "ahead",
          total_commits: 300,
          commits: [
            {
              sha: "c1",
              commit: {
                message: "oldest returned",
                committer: {
                  date: "2020-01-01T00:00:00Z",
                },
              },
            },
          ],
          files: [
            {
              filename: "TODO.md",
            },
          ],
        },
      ),
    ],
  )
  control(fake, {changes: world})
  let second = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert second.code == 0, second.stderr
  let body = parse(second)?
  let rows = rows_of(second)?
  assert rows.len() == 1, codec.encode("json", rows)?
  assert intent.field(rows[0], "repository") == tool
  assert intent.field(rows[0], "count") == 300
  assert intent.field(rows[0], "time") == intent.field(body, "as_of")
}

test force_push_is_reported_as_default_branch_rewritten { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let first = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  let as_of = intent.field(parse(first)?, "as_of").require(Str)?
  assert run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?.code == 0

  var world = base_changes([tool, lib])
  world = world.set("repos", [repo_row(tool, "newtool"), repo_row(lib, "oldhead")])
  world = world.set(
    "compares",
    [compare_row(tool, "oldhead", "newtool", {status: "diverged", total_commits: 0, commits: [], files: []})],
  )
  control(fake, {changes: world})
  let second = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert second.code == 0, second.stderr
  let body = parse(second)?
  assert intent.object_at(body, "errors")?.is_empty()
  let rows = rows_of(second)?
  assert rows.len() == 1, codec.encode("json", rows)?
  assert intent.field(rows[0], "kind") == "default_branch_rewritten"
  assert intent.field(rows[0], "ref") == "oldhead..newtool"
}

test search_total_count_larger_than_items_is_an_error { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let stamp_value = claims.stamp(now - 300)?
  var world = base_changes([tool, lib])
  world = world.set("issues", [issue(tool, 1, "New issue", stamp_value, stamp_value)])
  world = world.set("search_total", 5)
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let errors = intent.object_at(body, "errors")?
  assert "search returned 1 of 5 results" in (intent.field(errors, tool).require(Str) ?? "")
  let pending = codec.read("json", state_file(root, ".pending.json"))?.require(changes.Pending)?
  assert ! pending.complete
}

test search_incomplete_results_on_a_later_page_is_an_error { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let stamp_value = claims.stamp(now - 300)?
  var world = base_changes([tool, lib])
  world = world.set(
    "issues",
    [issue(tool, 1, "one", stamp_value, stamp_value), issue(tool, 2, "two", stamp_value, stamp_value)],
  )
  world = world.set("search_incomplete_pages", [2])
  control(fake, {changes: world})
  control(fake, {page: 1})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let errors = intent.object_at(body, "errors")?
  assert "incomplete" in (intent.field(errors, tool).require(Str) ?? "")
}

test half_open_window_boundary { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let since_epoch = now - 200
  let since = claims.stamp(since_epoch)?
  let inside = claims.stamp(since_epoch + 1)?
  let future = claims.stamp(now + 60)?
  var world = base_changes([tool])
  world = world.set(
    "issues",
    [
      issue(tool, 1, "at since", since, inside),
      issue(tool, 2, "after since", inside, inside),
      issue(tool, 3, "future", future, future),
    ],
  )
  let tool_releases = [
    {tag_name: "v1", name: "at since", url: "https://example.test/v1", published_at: since},
    {tag_name: "v2", name: "after since", url: "https://example.test/v2", published_at: inside},
  ]
  world = world.set("repos", [repo_row(tool, "oldhead").set("releases", tool_releases), repo_row(lib, "oldhead")])
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  let rows = rows_of(ran)?
  let labels = [change_label(row) for row in rows] |> sort |> collect()
  assert labels == ["issue_opened #2", "release v2"], codec.encode("json", labels)?
}

test ack_refuses_wrong_as_of_and_incomplete_pending { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let read = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  let as_of = intent.field(parse(read)?, "as_of").require(Str)?
  let pending_read = state_file(root, ".pending.json")
  let pending = codec.read("json", pending_read)?.require(changes.Pending)?
  assert pending.as_of == as_of
  let wrong = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", "2000-01-01T00:00:00Z", "--json"])?
  assert wrong.code == 4, wrong.stderr
  assert "pending read is" in wrong.stderr
  assert ! state_file(root, ".json").exists()?

  control(fake, {broken: "search/issues"})
  let partial = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert partial.code == 0, partial.stderr
  let partial_as_of = intent.field(parse(partial)?, "as_of").require(Str)?
  assert ! state_file(root, ".json").exists()?
  let refused = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", partial_as_of, "--json"])?
  assert refused.code == 4, refused.stderr
  assert "incomplete" in refused.stderr
  assert ! state_file(root, ".json").exists()?
}

test ack_refuses_scope_mismatch_and_a_cross_scope_read_uses_24h { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let read = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, tool, "--json"])?
  assert read.code == 0, read.stderr
  let as_of = intent.field(parse(read)?, "as_of").require(Str)?
  let wrong = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?
  assert wrong.code == 4, wrong.stderr
  assert "scope" in wrong.stderr or "filter" in wrong.stderr
  assert ! state_file(root, ".json").exists()?

  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, tool, "--ack", as_of, "--json"])?
  assert acked.code == 0, acked.stderr
  let cursor = codec.read("json", state_file(root, ".json"))?.require(changes.Cursor)?
  assert cursor.scope.repos == [tool]

  var world = base_changes([tool, lib])
  world = world.set("repos", [repo_row(tool, "newtool"), repo_row(lib, "newlib")])
  control(fake, {changes: world})
  let crossed = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert crossed.code == 0, crossed.stderr
  let body = parse(crossed)?
  let notes = intent.field(body, "notes").require(List[Str])?
  assert ! notes.is_empty() and "scope differs" in notes[0]
  let since = changes.parse_stamp(pulls.text(body, "since") ?? "")?
  let read_as_of = changes.parse_stamp(pulls.text(body, "as_of") ?? "")?
  assert read_as_of - since == changes.default_window
  assert rows_of(crossed)?.is_empty()
}

test check_exits_10_for_changes_0_for_none_and_1_for_a_failed_read { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let opened = claims.stamp(now - 300)?
  control(fake, {changes: base_changes([tool, lib])})
  let empty = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--check", "--json"])?
  assert empty.code == 0, empty.stderr

  var world = base_changes([tool, lib])
  world = world.set("issues", [issue(tool, 1, "New issue", opened, opened)])
  control(fake, {changes: world})
  let found = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--check", "--json"])?
  assert found.code == 10, found.stdout + found.stderr
  assert rows_of(found)?.len() == 1

  control(fake, {broken: "search/issues"})
  let failed = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--check", "--json"])?
  assert failed.code == 1, failed.stdout + failed.stderr
  let body = parse(failed)?
  assert ! intent.object_at(body, "errors")?.is_empty()
}

test search_classifies_transitions_and_ready_even_after_merge_or_close { |ctx|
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
  let updated = claims.stamp(now - 300)?
  let touched = claims.stamp(now - 180)?
  let after_as_of = claims.stamp(now + 60)?

  var world = base_changes([tool, lib])
  world = world.set(
    "issues",
    [
      pull_request(tool, 1, "Opened PR", opened, opened, null, null, false),
      pull_request(tool, 2, "Merged PR", before, updated, closed, closed, false),
      pull_request(tool, 3, "Closed PR", before, updated, closed, null, false),
      issue(tool, 4, "Opened issue", opened, opened),
      issue(tool, 5, "Closed issue", before, updated).set("closed_at", closed),
      issue(tool, 6, "Only updated issue", before, updated),
      pull_request(tool, 7, "Only updated PR", before, updated, null, null, false),
      pull_request(tool, 8, "Ready and merged", before, updated, closed, closed, false),
      issue(tool, 9, "After as_of", after_as_of, after_as_of),
    ],
  )
  world = world.set("timelines", [{repository: tool, number: 8, ready_at: touched}])
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  let rows = rows_of(ran)?
  let found = [change_label(row) for row in rows]
  let expected = [
    "pr_opened #1",
    "pr_merged #2",
    "pr_closed #3",
    "issue_opened #4",
    "issue_closed #5",
    "pr_merged #8",
    "pr_ready #8",
  ]
  assert found.len() == expected.len(), codec.encode("json", found)?
  for wanted in expected {
    assert wanted in found, wanted
  }

  for excluded in ["#6", "#7", "#9"] {
    assert [label for label in found if excluded in label].is_empty(), excluded
  }
}

test claim_comments_drive_the_feed { |ctx|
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
  control(fake, {changes: base_changes([tool, lib])})

  let cursor_path = state_file(root, ".json")
  cursor_path.parent().mkdir()
  let old_cursor = {
    schema: "stuff.fleet.changes-cursor.v2",
    claimant: alice,
    scope: changes.scope([], [], []),
    as_of: since,
    heads: {"acme/tool": "oldhead", "acme/lib": "oldhead"},
  }
  cursor_path.write_atomic(codec.encode("json", old_cursor)?)
  let loaded = changes.read_cursor(cursor_path, alice)?.require(changes.Cursor)?
  assert loaded.as_of == since and loaded.heads.get(tool)? == "oldhead" and loaded.claims.is_empty()

  let malformed: intent.Object = {body: "<!-- stuff-fleet-claim v2 -->\nnot JSON"}
  assert github.send(fake, "POST", "repos/acme/tool/issues/7/comments", malformed)?.status == 201
  let ordinary: intent.Object = {body: "ordinary discussion"}
  for _ in range(100) {
    assert github.send(fake, "POST", "repos/acme/tool/issues/501/comments", ordinary)?.status == 201
  }

  let lane = claims.Lane(branch: "feat/x", summary: "work on issue 7")
  let issue_acquired = claims.acquire(fake, claims.Target(tool, 7), alice, claims.default_lease, lane, acquired_at)?
  assert issue_acquired.result == .Acquired
  let pull_acquired = claims.acquire(fake, claims.Target(tool, 501), alice, claims.default_lease, lane, acquired_at)?
  assert pull_acquired.result == .Acquired

  let untrusted: intent.Object = {
    body: claims.comment_body(issue_acquired.claim.require()?)?,
    author_association: "NONE",
    login: "stranger",
  }
  let marked: intent.Object = {labels: ["claimed"]}
  assert github.send(fake, "POST", "repos/acme/tool/issues/8/comments", untrusted)?.status == 201
  assert github.send(fake, "POST", "repos/acme/tool/issues/8/labels", marked)?.problem == null
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  assert intent.object_at(body, "errors")?.is_empty()
  assert intent.field(body, "since") == since
  let state = github.send(fake, "GET", "_fake/state")?.value.require(intent.Object)?
  let log = intent.field(state, "log").require(List[Str])?
  assert "GET /repos/acme/tool/issues/501/comments?per_page=100&page=2" in log
  assert [line for line in log if line == "GET /repos/acme/tool/issues/7/comments?per_page=100"].len() == 4
  assert "GET /repos/acme/tool/issues/8/comments?per_page=100" not in log
  let rows = rows_of(ran)?
  assert rows.len() == 2, codec.encode("json", rows)?
  let labels = [change_label(row) for row in rows] |> sort |> collect()
  assert labels == ["claim_acquired #501", "claim_acquired #7"], codec.encode("json", labels)?
  assert intent.field(rows[0], "repository") == tool
  let counts = intent.object_at(body, "counts")?
  assert intent.field(counts, "claim_acquired") == 2
}

test claim_events_infer_release_takeover_and_expiry_from_the_baseline { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let t0 = "Tue, 01 Jan 2030 00:00:00 GMT"
  let t1 = "Tue, 01 Jan 2030 01:00:00 GMT"
  let epoch0 = time.from_calendar(2030, 1, 1, hour: 0, minute: 0, second: 0, utc: true)? / 1000000000
  var world = base_changes([tool, lib])
  world = world.set("date", t0)
  control(fake, {changes: world})

  let lane = claims.Lane(branch: "feat/x", summary: "work")
  let _ = claims.acquire(fake, claims.Target(tool, 7), alice, claims.default_lease, lane, epoch0 - 1000)?
  let bob = "codex:bbbb:two"
  let _ = claims.acquire(fake, claims.Target(tool, 8), bob, 60, lane, epoch0 - 1000)?
  let dave = "devin:cccc:three"
  let _ = claims.acquire(fake, claims.Target(tool, 9), dave, claims.default_lease, lane, epoch0 - 1000)?

  let first = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert first.code == 0, first.stderr
  let first_as_of = intent.field(parse(first)?, "as_of").require(Str)?
  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", first_as_of, "--json"])?
  assert acked.code == 0, acked.stderr
  let cursor = codec.read("json", state_file(root, ".json"))?.require(changes.Cursor)?
  assert cursor.claims.len() == 3

  let _ = claims.release(fake, claims.Target(tool, 7), alice, epoch0 + 300)?
  let mark: intent.Object = {labels: ["claimed"]}
  assert github.send(fake, "POST", "repos/acme/tool/issues/7/labels", mark)?.problem == null
  let charlie = "claude:dddd:four"
  let takeover_lane = claims.Lane(branch: "feat/take", summary: "take over")
  let taken = claims.acquire(fake, claims.Target(tool, 8), charlie, claims.default_lease, takeover_lane, epoch0 + 600)?
  assert taken.result == .TakenOver
  let removed = github.send(fake, "DELETE", "repos/acme/tool/issues/9/labels/claimed")?
  assert removed.problem == null
  let short_lane = claims.Lane(branch: null, summary: "short lease")
  let _ = claims.acquire(fake, claims.Target(tool, 10), alice, 60, short_lane, epoch0)?

  world = world.set("date", t1)
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let rows = rows_of(ran)?
  let labels = [change_label(row) for row in rows] |> sort |> collect()
  assert labels == [
    "claim_acquired #10",
    "claim_expired #10",
    "claim_released #7",
    "claim_released #9",
    "claim_taken_over #8",
  ], codec.encode("json", rows)?
  let as_of = intent.field(body, "as_of").require(Str)?
  for row in rows {
    let kind = intent.field(row, "kind").require(Str)?
    if kind == "claim_released" {
      assert intent.field(row, "time") == as_of
    }
  }

  let takeover = [row for row in rows if intent.field(row, "kind") == "claim_taken_over"][0]
  assert intent.field(takeover, "title") == "take over"
  let counts = intent.object_at(body, "counts")?
  assert intent.field(counts, "claim_released") == 2
  assert intent.field(counts, "claim_taken_over") == 1
  assert intent.field(counts, "claim_expired") == 1
  assert intent.field(counts, "claim_acquired") == 1
}

test ack_refuses_a_read_started_after_the_cursor { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let first = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert first.code == 0, first.stderr
  let as_of = intent.field(parse(first)?, "as_of").require(Str)?
  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?
  assert acked.code == 0, acked.stderr

  let later = claims.stamp(changes.parse_stamp(as_of)? + 1)?
  let read = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", later, "--json"])?
  assert read.code == 0, read.stderr
  let body = parse(read)?
  assert intent.field(body, "since") == later
  let read_as_of = intent.field(body, "as_of").require(Str)?
  let pending = codec.read("json", state_file(root, ".pending.json"))?.require(changes.Pending)?
  assert pending.since == later
  let refused = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", read_as_of, "--json"])?
  assert refused.code == 4, refused.stderr
  assert "after the cursor" in refused.stderr
  let cursor = codec.read("json", state_file(root, ".json"))?.require(changes.Cursor)?
  assert cursor.as_of == as_of
}

test json_schema_fields_are_present { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let opened = claims.stamp(now - 300)?
  var world = base_changes([tool, lib])
  world = world.set("issues", [issue(tool, 1, "New issue", opened, opened)])
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  for key in ["schema", "as_of", "since", "cursor", "repositories", "counts", "errors", "changes", "notes"] {
    assert key in body, key
  }

  assert intent.field(body, "schema") == "stuff.fleet.changes.v1"
  let cursor = intent.object_at(body, "cursor")?
  assert "before" in cursor and "after" in cursor
  let rows = rows_of(ran)?
  assert ! rows.is_empty()
  for key in ["repository", "kind", "time", "ref", "title", "url"] {
    assert key in rows[0], key
  }
}

test since_with_ack_and_missing_as_are_usage_errors { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let both = run_changes(
    entry,
    catalog,
    port,
    ctx.xsh_bin,
    ["--as", alice, "--since", "2026-12-14T00:00:00Z", "--ack", "2026-12-14T00:00:00Z", "--json"],
  )?
  assert both.code == 2, both.stderr
  assert "--ack cannot be combined" in both.stderr
  assert "call path" not in both.stderr and "err: validation" not in both.stderr
  let missing = run_changes(entry, catalog, port, ctx.xsh_bin, ["--json"])?
  assert missing.code == 2, missing.stderr
  assert "--as" in missing.stderr
  assert "call path" not in missing.stderr and "err: validation" not in missing.stderr
}

test settling_margin_holds_back_recent_activity { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let since = claims.stamp(now - 3600)?
  let settled = claims.stamp(now - 300)?
  let recent = claims.stamp(now - 30)?
  var world = base_changes([tool, lib])
  world = world.set(
    "issues",
    [issue(tool, 1, "Settled issue", settled, settled), issue(tool, 2, "Recent issue", recent, recent)],
  )
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  let labels = [change_label(row) for row in rows_of(ran)?] |> sort |> collect()
  assert labels == ["issue_opened #1"], codec.encode("json", labels)?
}

test as_of_uses_the_server_date_header { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  var world = base_changes([tool, lib])
  world = world.set("date", "Wed, 02 Jan 2030 03:04:05 GMT")
  control(fake, {changes: world})
  let epoch = time.from_calendar(2030, 1, 2, hour: 3, minute: 4, second: 5, utc: true)? / 1000000000
  let expected = claims.stamp(epoch - changes.settling_margin)?
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  assert intent.field(body, "as_of") == expected
}

test as_of_uses_the_earliest_date_across_state_batches { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let names = [f"acme/r{100 + index}" for index in range(21)]
  let catalog = write_named_catalog(root, names)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let late = "Wed, 02 Jan 2030 03:04:05 GMT"
  let early = "Tue, 01 Jan 2030 03:04:05 GMT"
  var world = base_changes(names)
  world = world.set("repository_dates", {"acme/r100": late, "acme/r120": early})
  control(fake, {changes: world})
  let epoch = time.from_calendar(2030, 1, 1, hour: 3, minute: 4, second: 5, utc: true)? / 1000000000
  let expected = claims.stamp(epoch - changes.settling_margin)?
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  assert intent.object_at(body, "errors")?.is_empty()
  assert intent.field(body, "as_of") == expected
}

test fake_search_honors_its_query { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  var world = base_changes([tool])
  world = world.set(
    "issues",
    [
      issue(tool, 1, "Acme issue", "2026-12-14T00:00:00Z", "2026-12-14T02:00:00Z"),
      issue("other/tool", 2, "Other issue", "2026-12-14T00:00:00Z", "2026-12-14T02:00:00Z"),
    ],
  )
  control(fake, {changes: world})
  let current = "search/issues?q=user:acme+updated:%3E%3D2026-12-14T01:00:00Z+is:issue&per_page=100"
  let reply = github.fetch_search(fake, current)?
  assert reply.problem == null, reply.problem ?? ""
  let document = reply.value.require(intent.Object)?
  let items = intent.field(document, "items").require(List[intent.Object])?
  assert items.len() == 1
  assert (pulls.text(items[0], "repository_url") ?? "").ends_with("/repos/acme/tool")
  let later = "search/issues?q=user:acme+updated:%3E%3D2026-12-15T00:00:00Z+is:issue&per_page=100"
  let empty = github.fetch_search(fake, later)?
  assert empty.problem == null, empty.problem ?? ""
  let empty_document = empty.value.require(intent.Object)?
  assert intent.field(empty_document, "items").require(List[intent.Object])?.is_empty()
}

test partial_graphql_error_marks_repository_unreadable { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  var world = base_changes([tool, lib])
  world = world.set(
    "repos",
    [repo_row(tool, "oldhead").set("error", "release access denied"), repo_row(lib, "oldhead")],
  )
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let errors = intent.object_at(body, "errors")?
  assert pulls.text(errors, tool) == "release access denied"
  assert pulls.text(errors, lib) == null
  let pending = codec.read("json", state_file(root, ".pending.json"))?.require(changes.Pending)?
  assert ! pending.complete
  assert pending.heads.get(lib)? == "oldhead"
  assert ! (tool in pending.heads)
}

test unresolvable_repository_reports_the_graphql_error { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool])})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let errors = intent.object_at(body, "errors")?
  assert pulls.text(errors, tool) == null
  assert "Could not resolve to a Repository" in (pulls.text(errors, lib) ?? "")
  let pending = codec.read("json", state_file(root, ".pending.json"))?.require(changes.Pending)?
  assert ! pending.complete
  assert pending.heads.get(tool)? == "oldhead"
  assert ! (lib in pending.heads)
}

test release_truncation_is_an_error_only_when_the_window_may_continue { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let since = claims.stamp(now - 3600)?
  let recent = claims.stamp(now - 300)?
  let slightly_old = claims.stamp(now - 600)?
  let old = claims.stamp(now - 9000)?
  let tool_releases = [
    {tag_name: "v2", name: "Tool v2", url: "https://example.test/tool/v2", published_at: recent},
    {tag_name: "v1", name: "Tool v1", url: "https://example.test/tool/v1", published_at: slightly_old},
  ]
  let lib_releases = [
    {tag_name: "v2", name: "Lib v2", url: "https://example.test/lib/v2", published_at: recent},
    {tag_name: "v1", name: "Lib v1", url: "https://example.test/lib/v1", published_at: old},
  ]
  var world = base_changes([tool, lib])
  world = world.set(
    "repos",
    [
      repo_row(tool, "oldhead").set("releases", tool_releases).set("releases_more", true),
      repo_row(lib, "oldhead").set("releases", lib_releases).set("releases_more", true),
    ],
  )
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  let errors = intent.object_at(body, "errors")?
  assert "releases are partial" in (pulls.text(errors, tool) ?? "")
  assert pulls.text(errors, lib) == null
  let rows = rows_of(ran)?
  assert rows.len() == 1, codec.encode("json", rows)?
  assert intent.field(rows[0], "repository") == lib
  assert change_label(rows[0]) == "release v2"
}

test a_repository_with_many_releases_in_the_window_can_be_acknowledged { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  let since = claims.stamp(now - 3600)?
  var releases = []
  for index in range(130) {
    let number = 130 - index
    let published = claims.stamp(now - 300 - index * 10)?
    releases = [@releases, {tag_name: f"v{number}", name: f"Tool v{number}", published_at: published}]
  }

  let old = claims.stamp(now - 9000)?
  releases = [@releases, {tag_name: "v0", name: "Tool v0", published_at: old}]
  var world = base_changes([tool, lib])
  world = world.set("repos", [repo_row(tool, "oldhead").set("releases", releases), repo_row(lib, "oldhead")])
  control(fake, {changes: world})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  assert ran.code == 0, ran.stderr
  assert ran.stderr == ""
  let body = parse(ran)?
  assert intent.object_at(body, "errors")?.is_empty(), ran.stdout
  let refs = [intent.field(row, "ref").require(Str)? for row in rows_of(ran)?]
  assert refs == [f"v{130 - index}" for index in range(130)], refs.join(" ")
  let as_of = intent.field(body, "as_of").require(Str)?
  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of])?
  assert acked.code == 0, acked.stderr
}

test a_compare_of_300_files_reads_the_coordination_files_from_the_trees { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {changes: base_changes([tool, lib])})
  let first = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  let as_of = intent.field(parse(first)?, "as_of").require(Str)?
  assert run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of, "--json"])?.code == 0

  let commit = {sha: "c1", commit: {message: "one", committer: {date: "2026-12-14T00:00:00Z"}}}
  let response: intent.Object = {
    status: "ahead",
    total_commits: 40,
    commits: [commit],
    files: [{filename: f"a/{index}.rs"} for index in range(300)],
  }
  var world = base_changes([tool, lib])
  world = world.set("repos", [repo_row(tool, "newtool"), repo_row(lib, "oldhead")])
  world = world.set("compares", [compare_row(tool, "oldhead", "newtool", response)])
  let trees: intent.Object = {
    oldhead: [
      {path: "AGENTS.md", type: "blob", sha: "agents"},
      {path: "ROADMAP.md", type: "blob", sha: "gone"},
      {path: "TODO.md", type: "blob", sha: "todo1"},
      {path: "docs", type: "tree", sha: "docs1"},
      {path: "src", type: "tree", sha: "src1"},
    ],
    newtool: [
      {path: "AGENTS.md", type: "blob", sha: "agents"},
      {path: "TODO.md", type: "blob", sha: "todo2"},
      {path: "docs", type: "tree", sha: "docs2"},
      {path: "src", type: "tree", sha: "src2"},
      {path: "work", type: "tree", sha: "work2"},
    ],
    work2: [
      {path: "decisions/tool.json", type: "blob", sha: "decision"},
      {path: "notes.md", type: "blob", sha: "notes"},
      {path: "tickets", type: "tree", sha: "tickets"},
      {path: "tickets/TOOL-1.json", type: "blob", sha: "ticket"},
    ],
    docs1: [
      {path: "guide.md", type: "blob", sha: "guide1"},
      {path: "roadmap.md", type: "blob", sha: "roadmap"},
    ],
    docs2: [
      {path: "guide.md", type: "blob", sha: "guide2"},
      {path: "plans", type: "tree", sha: "plans"},
      {path: "plans/roadmap-2027.md", type: "blob", sha: "next"},
      {path: "roadmap.md", type: "blob", sha: "roadmap"},
    ],
  }
  control(fake, {changes: world.set("trees", trees)})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  assert intent.object_at(body, "errors")?.is_empty(), ran.stdout
  let rows = rows_of(ran)?
  assert rows.len() == 1, ran.stdout
  assert intent.field(rows[0], "count") == 40
  let touched = intent.field(rows[0], "coordination_files").require(List[Str])?
  assert touched == ["ROADMAP.md", "TODO.md", "docs/plans/roadmap-2027.md", "work/decisions/tool.json", "work/tickets/TOOL-1.json"], touched.join(" ")
  let next = intent.field(body, "as_of").require(Str)?
  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", next])?
  assert acked.code == 0, acked.stderr

  control(fake, {changes: world.set("trees", trees).set("truncated_trees", ["docs2"])})
  state_file(root, ".json").write_atomic(
    codec.encode(
      "json",
      {
        schema: "stuff.fleet.changes-cursor.v3",
        claimant: alice,
        scope: {repos: [], owners: [], tags: []},
        as_of,
        heads: {[tool]: "oldhead", [lib]: "oldhead"},
        claims: {},
      },
    )?,
  )
  let partial = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  let errors = intent.object_at(parse(partial)?, "errors")?
  assert "truncated tree" in (pulls.text(errors, tool) ?? ""), partial.stdout
  assert rows_of(partial)?.is_empty()
}

test an_owner_with_more_results_than_one_search_returns_can_be_acknowledged { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  var issues: List[intent.Object] = []
  for number in range(1, 24) {
    # Pairs share a second, and so does the edge between two searches.
    let opened = claims.stamp(now - 300 - number / 2 * 10)?
    issues = [@issues, issue(tool, number, f"issue {number}", opened, opened)]
  }

  control(fake, {changes: base_changes([tool, lib]).set("issues", issues).set("search_limit", 7), page: 3})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  assert intent.object_at(body, "errors")?.is_empty(), ran.stdout
  let refs = [intent.field(row, "ref").require(Str)? for row in rows_of(ran)?] |> sort |> collect()
  assert refs == ([f"#{number}" for number in range(1, 24)] |> sort |> collect()), refs.join(" ")
  let as_of = intent.field(body, "as_of").require(Str)?
  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of])?
  assert acked.code == 0, acked.stderr

  # Eight updates in one second are more than a search of seven results can ever show.
  let same = claims.stamp(now - 300)?
  issues = [issue(tool, number, f"issue {number}", same, same) for number in range(1, 9)]
  control(fake, {changes: base_changes([tool, lib]).set("issues", issues).set("search_limit", 7)})
  let since = claims.stamp(now - 3600)?
  let partial = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--since", since, "--json"])?
  let errors = intent.object_at(parse(partial)?, "errors")?
  assert "search returned 7 of 8 results" in (pulls.text(errors, tool) ?? ""), partial.stdout
}

test an_issue_updated_while_its_search_is_read_is_not_missed { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  var issues: List[intent.Object] = []
  for number in range(1, 9) {
    let opened = claims.stamp(now - 300 - number * 10)?
    issues = [@issues, issue(tool, number, f"issue {number}", opened, opened)]
  }

  let bump = {number: 8, updated_at: claims.stamp(now)?}
  let world = base_changes([tool, lib]).set("issues", issues).set("bump_after_search", bump)
  control(fake, {changes: world, page: 3})
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  assert intent.object_at(parse(ran)?, "errors")?.is_empty(), ran.stdout
  let refs = [intent.field(row, "ref").require(Str)? for row in rows_of(ran)?] |> sort |> collect()
  assert refs == ["#1", "#2", "#3", "#4", "#5", "#6", "#7", "#8"], refs.join(" ")
}

test a_repository_with_many_claimed_issues_can_be_acknowledged { |ctx|
  let root = test.temp_dir(ctx, name: "changes")?
  let catalog = write_catalog(root)?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let now = time.now() / 1000
  # Closed issues often keep their label.
  let seeds: Map[Str, intent.Object] = {
    [f"{tool}#{number}"]: {title: f"Old lane {number}", body: "", state: "closed", labels: ["claimed"]}
    for number in range(1, 251)
  }
  control(fake, {changes: base_changes([tool, lib]), issues: seeds})
  let lane = claims.Lane(branch: "feat/x", summary: "work on issue 250")
  let target = claims.Target(tool, 250)
  assert claims.acquire(fake, target, alice, claims.default_lease, lane, now - 600)?.result == .Acquired
  let ran = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--json"])?
  assert ran.code == 0, ran.stderr
  let body = parse(ran)?
  assert intent.object_at(body, "errors")?.is_empty(), ran.stdout
  let labels = [change_label(row) for row in rows_of(ran)?]
  assert labels == ["claim_acquired #250"], ran.stdout
  let as_of = intent.field(body, "as_of").require(Str)?
  let acked = run_changes(entry, catalog, port, ctx.xsh_bin, ["--as", alice, "--ack", as_of])?
  assert acked.code == 0, acked.stderr
}
