##! What the fleet commands report when GitHub refuses, truncates or half-answers a read. An
##! unread claim must never look like a free one, on stdout or in JSON.

use intent

type Ran = {code: Int, stdout: Str, stderr: Str}

# Each owner whose claim search the stand-in fails, and the cause a caller must be told.
const failures: Map[Str, Str] = {
  denied: "GitHub HTTP 401",
  forbidden: "GitHub HTTP 403",
  down: "GitHub HTTP 502",
  cut: "GitHub REST request failed",
  late: "GitHub search results were incomplete",
}

proc await_port(port_file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(port_file.read_text()?.trim()) when port_file.exists()
    time.sleep(20ms)
  }

  fail "the fake GitHub did not start"
}

proc fleet(ctx: TestContext, port: Str, args: List[Str]) -> Result[Ran] {
  let root = ctx.temp_root
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let overlay = {
    GITHUB_API_URL: f"http://127.0.0.1:{port}",
    GH_ENTERPRISE_TOKEN: "test-token",
    XDG_STATE_HOME: f"{root}/state",
    XDG_CACHE_HOME: f"{root}/cache",
    REPOMOD_ROOT: f"{root}",
  }
  env (overlay) {
    let ran = run.capture --text --timeout=60s ${ctx.xsh_bin} $entry @args
    {code: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr}
  }?
}

pure parsed(ran: Ran) -> Result[intent.Object] {
  codec.decode("json", ran.stdout)?.require()
}

test a_failed_claim_read_is_never_reported_as_no_claims { |ctx|
  let port_file = ctx.temp_root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_failing_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?

  for failure in failures {
    let repository = f"{failure.key}/tool"
    let listed = fleet(ctx, port, ["claim", "list", repository])?
    assert listed.code == 1, repository
    assert "no claims" not in listed.stdout, repository
    assert listed.stdout.starts_with("incomplete: claims unread in 1 of 1 repositories"), listed.stdout
    assert failure.value in listed.stdout and failure.value in listed.stderr, repository

    let machine = fleet(ctx, port, ["claim", "list", repository, "--json"])?
    let body = parsed(machine)?
    assert machine.code == 1 and intent.field(body, "complete") is false, machine.stdout
    assert failure.value in intent.field(intent.object_at(body, "errors")?, repository).require(Str)?

    let swept = fleet(ctx, port, ["claim", "gc", repository])?
    assert swept.code == 1 and "nothing to collect" not in swept.stdout, swept.stdout
    assert swept.stdout.starts_with("incomplete: ") and failure.value in swept.stdout, swept.stdout
    let swept_json = fleet(ctx, port, ["claim", "gc", repository, "--json"])?
    assert swept_json.code == 1 and intent.field(parsed(swept_json)?, "complete") is false, swept_json.stdout
  }

  let planned = fleet(ctx, port, ["claim", "migrate", "denied/tool", "--dry-run"])?
  assert planned.code == 1 and "nothing to migrate" not in planned.stdout, planned.stdout
  assert planned.stdout.starts_with("incomplete: migration unfinished in 1 of 1 repositories"), planned.stdout

  let empty = fleet(ctx, port, ["claim", "list", "empty/tool"])?
  assert empty.code == 0 and empty.stdout.trim() == "no claims" and empty.stderr == ""
  let empty_json = fleet(ctx, port, ["claim", "list", "empty/tool", "--json"])?
  assert empty_json.code == 0 and intent.field(parsed(empty_json)?, "complete") is true
  let clean = fleet(ctx, port, ["claim", "gc", "empty/tool"])?
  assert clean.code == 0 and clean.stdout.trim() == "nothing to collect"
}

test one_failed_owner_makes_the_listing_partial { |ctx|
  let port_file = ctx.temp_root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_failing_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?

  let listed = fleet(ctx, port, ["claim", "list", "good/tool", "denied/tool", "empty/tool"])?
  let lines = listed.stdout.trim().split("\n")
  assert listed.code == 1 and lines.len() == 2, listed.stdout
  assert lines[0].starts_with("good/tool#7  issue  live  "), lines[0]
  assert lines[1] == "incomplete: claims unread in 1 of 3 repositories (GitHub HTTP 401)", lines[1]

  let machine = fleet(ctx, port, ["claim", "list", "good/tool", "denied/tool", "empty/tool", "--json"])?
  let body = parsed(machine)?
  assert machine.code == 1 and intent.field(body, "complete") is false, machine.stdout
  assert intent.field(body, "claims").require(List[intent.Object])?.len() == 1
  assert intent.object_at(body, "errors")?.keys() == ["denied/tool"]

  # Items the search left out, and comments that could not be read, are as partial as a refusal.
  let lines_shown: Map[Str, Int] = {["short/tool"]: 2, ["mute/tool"]: 1}
  for expected in lines_shown {
    let partial = fleet(ctx, port, ["claim", "list", expected.key])?
    assert partial.code == 1 and partial.stdout.trim().split("\n").len() == expected.value, partial.stdout
    assert "incomplete: claims unread in 1 of 1 repositories" in partial.stdout, partial.stdout
    assert "no claims" not in partial.stdout, partial.stdout
  }

  let shown = fleet(ctx, port, ["claim", "show", "https://github.com/mute/tool/issues/7"])?
  assert shown.code == 1 and "not claimed" not in shown.stdout and shown.stderr != "", shown.stdout
}

test pull_requests_with_unread_claims_are_not_shown_as_unclaimed { |ctx|
  let port_file = ctx.temp_root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_failing_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let catalog = ctx.temp_root / "catalog.toml"
  let owners = ["empty", "denied", "hidden"]
  let rows = [f"[repos.{owner}]\ntool = [\"tool\"]" for owner in owners]
  catalog.write(f"version = 4\n[workspace]\nroot = \"{ctx.temp_root}\"\npersonal_owner = \"empty\"\n{rows.join("\n")}\n")

  let listed = fleet(ctx, port, ["prs", "--catalog", f"{catalog}"])?
  assert listed.code == 0, listed.stderr
  let read = [line for line in listed.stdout.split("\n") if "empty/tool#12" in line]
  let unread = [line for line in listed.stdout.split("\n") if "denied/tool#12" in line]
  assert read.len() == 1 and "  unclaimed  " in read[0], listed.stdout
  assert unread.len() == 1 and "  claim unread  " in unread[0], listed.stdout
  assert listed.stdout.trim().ends_with("incomplete: 2 of 3 repositories not fully read; causes on stderr"), listed.stdout

  let machine = fleet(ctx, port, ["prs", "--catalog", f"{catalog}", "--freshness", "refresh", "--json"])?
  let pulls = intent.field(parsed(machine)?, "pulls").require(List[intent.Object])?
  assert pulls.len() == 2, machine.stdout
  for row in pulls {
    let denied = intent.field(row, "repository") is "denied/tool"
    assert intent.field(row, "queued") is false and intent.field(row, "ci") is "green", machine.stdout
    assert intent.field(row, "claim") is null and intent.field(row, "claim_unread") == denied, machine.stdout
  }
}

test ready_names_the_sources_it_could_not_read { |ctx|
  let port_file = ctx.temp_root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_failing_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let catalog = ctx.temp_root / "catalog.toml"
  catalog.write(
    f"""version = 4
[workspace]
root = "{ctx.temp_root}"
personal_owner = "hidden"
[repos.hidden]
tool = ["tool"]
[policy."hidden/tool"]
tier = 1
standing = "campaign-led"
[campaigns.change]
repositories = ["hidden/tool"]
scope = "ABC-1"
objective = "Make one change"
disposition = "active"
plan = "https://github.com/hidden/tool/blob/main/plan.md"
next = "Make it"
""",
  )

  let ran = fleet(ctx, port, ["ready", "--catalog", f"{catalog}"])?
  assert ran.code == 0 and ran.stdout.starts_with("ready (1):"), ran.stdout + ran.stderr
  let last = ran.stdout.trim().split("\n")[-1]
  assert last.starts_with("incomplete: ") and "open_prs" in last, ran.stdout
}
