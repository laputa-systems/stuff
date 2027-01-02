##! Claim protocol behavior against a loopback GitHub stand-in.

use admission
use api
use cache
use claims
use github
use intent
use todo_issues
use views

const now = 1800000000
const hour = 3600
const day = 86400
const alice = "claude:aaaa:one"
const bob = "codex:bbbb:two"
const carol = "devin:cccc:three"
const marker = "<!-- stuff-fleet-claim v2 -->"
const todo_text = """
  Prefix: ABC
  Next: 2

  ## Tickets

  ### ABC-1 · P2 · Fix `it`!

  - **Area:** Tests
  - **Where:** xsh/
  - **Problem:** Missing proof.
  - **Recommendation:** Add proof.
  - **Fix with:** test-audit
  - **Effort:** S
  - **Design:** [Spec](https://example.com/spec)
  - **Blocked by:** owner: approve proof

  """
const empty_todo = "Prefix: ABC\nNext: 2\n\n## Tickets\n"
const issue_listing = "/repos/acme/tool/issues?state=all&labels=todo&per_page=100"

type Seen = {
  refs: Map[Str, Str],
  commits: Map[Str, intent.Object],
  marks: Map[Str, List[Str]],
  notes: List[intent.Object],
  log: List[Str],
}

type Ran = {code: Int, stdout: Str, stderr: Str}

pure issue(number: Int) -> claims.Target {
  claims.Target(repository: "acme/tool", number:)
}

pure no_lane() -> claims.Lane {
  claims.Lane(branch: null, summary: null)
}

proc await_port(port_file: Path) -> Result[Str] {
  for _ in range(500) {
    return Ok(port_file.read_text()?.trim()) when port_file.exists()
    time.sleep(20ms)
  }

  fail "the fake GitHub did not start"
}

proc client_for(port: Str) -> github.Client {
  github.Client(base: f"http://127.0.0.1:{port}", token: "test-token", write_gap: 20ms)
}

proc control(connection: github.Client, settings: intent.Object) {
  let reply = github.send(connection, "POST", "_fake/control", settings)?
  assert reply.problem == null
}

proc seen(connection: github.Client) -> Result[Seen] {
  let reply = github.send(connection, "GET", "_fake/state")?
  Ok(reply.value.require()?)
}

proc note_body(note: intent.Object) -> Str {
  intent.field(note, "body").require(Str) ?? ""
}

proc claim_notes(connection: github.Client) -> Result[List[intent.Object]] {
  let state = seen(connection)?
  Ok([note for note in state.notes if note_body(note).starts_with(marker)])
}

proc only_note(connection: github.Client) -> Result[Str] {
  let notes = seen(connection)?.notes
  assert notes.len() == 1, f"expected one comment, found {notes.len()}"
  Ok(note_body(notes[0]))
}

proc stored(connection: github.Client, number: Int, kind: claims.Kind = .Issue) -> Result[claims.Claim] {
  let state = seen(connection)?
  var found: claims.Claim? = null
  for note in state.notes {
    let body = note_body(note)
    let on_number = intent.field(note, "number").require(Str)? == f"{number}"
    if on_number and body.starts_with(marker) {
      let parsed = claims.read_claim(claims.Subject("acme/tool", kind, number), body)?
      if let claim = parsed {
        found = claim
      }
    }
  }

  guard let result = found else {
    fail f"no claim comment on acme/tool#{number}"
  }

  Ok(result)
}

proc note_ids(connection: github.Client, number: Int) -> Result[List[Int]] {
  let state = seen(connection)?
  var ids = []
  for note in state.notes {
    if intent.field(note, "number").require(Str)? == f"{number}" and note_body(note).starts_with(marker) {
      ids = [@ids, intent.field(note, "id").require(Int)?]
    }
  }

  Ok(ids)
}

proc legacy_row(
  repository: Str,
  kind: claims.Kind,
  number: Int,
  sha: Str,
  claimant: Str,
  state: claims.State,
  at: Int,
  hours: Int,
) -> Result[intent.Object] {
  let claim = claims.Claim(
    schema: claims.legacy_schema,
    target: claims.Subject(repository:, kind:, number:),
    state:,
    claimant:,
    branch: "feat/legacy",
    summary: "legacy claim",
    acquired_at: claims.stamp(at)?,
    renewed_at: claims.stamp(at)?,
    expires_at: claims.stamp(at + hours * hour)?,
  )
  let kind_word = if kind == .Pull { "pull" } else { "issue" }
  Ok(
    {
      repository,
      ref: f"refs/heads/claims/{kind_word}/{number}",
      sha,
      message: codec.encode("json", claim)?,
    },
  )
}

proc acquire(connection: github.Client, number: Int, claimant: Str, at: Int) -> Result[claims.Outcome] {
  claims.acquire(connection, issue(number), claimant, claims.default_lease, no_lane(), at)
}

proc cli_run(entry: Path, port: Str, root: Path, xsh_bin: Path, args: List[Str]) -> Result[Ran] {
  let overlay = {
    GITHUB_API_URL: f"http://127.0.0.1:{port}",
    GH_ENTERPRISE_TOKEN: "test-token",
    XDG_STATE_HOME: f"{root}/state",
    XDG_CACHE_HOME: f"{root}/cache",
    REPOMOD_CATALOG: f"{root}/catalog.toml",
    CLAUDE_CODE_SESSION_ID: "session-the-subagents-share",
  }
  env (overlay) {
    let ran = run.capture --text --timeout=60s ${xsh_bin} $entry @args
    {code: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr}
  }?
}

test claim_admission_uses_catalog_tier_before_network { |ctx|
  let root = test.temp_dir(ctx, name: "claim-tier")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let catalog = root / "catalog.toml"
  catalog.write_atomic(f"version = 4\n[workspace]\nroot = \"{root}\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\"]\nsupport = [\"tool\"]\nfrozen = [\"tool\"]\nunassigned = [\"tool\"]\n[policy.\"acme/tool\"]\nstanding = \"unclassified\"\ntier = 1\n[policy.\"acme/support\"]\nstanding = \"unclassified\"\ntier = 2\n[policy.\"acme/frozen\"]\nstanding = \"unclassified\"\ntier = 3\n")
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  env ({REPOMOD_CATALOG: catalog.display()}) {
    let inventory = views.inventory(api.load_catalog(catalog)?)?
    for repo in ["frozen", "unassigned", "missing"] {
      assert admission.claim(inventory, f"acme/{repo}", "consumer outcome") is Err(_), repo
    }
    assert admission.claim(inventory, "acme/support", null) is Err(_)
    assert admission.claim(inventory, "acme/tool", null) is Ok(_)
    assert admission.claim(inventory, "acme/support", "consumer outcome and stop condition") is Ok(_)
    # One real denial still proves the CLI reports the decision before any network request.
    let denied = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "acquire", "acme/frozen#7", "--as", alice, "--summary", "consumer outcome"])?
    assert denied.code == 1, denied.stderr
    assert seen(fake)?.log.is_empty()
    let accepted = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "acquire", "acme/tool#7", "--as", alice])?
    assert accepted.code == 0, accepted.stderr
    catalog.write_atomic(catalog.read_text()?.replace("tier = 1", with: "tier = 2"))
    let named = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "acquire", "acme/tool#7", "--as", alice, "--summary", "consumer outcome and stop condition"])?
    assert named.code == 0, named.stderr
    catalog.write_atomic(catalog.read_text()?.replace("tier = 2", with: "tier = 3"))
    let renewed = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "renew", "acme/tool#7", "--as", alice])?
    assert renewed.code == 0, renewed.stderr
    let released = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "release", "acme/tool#7", "--as", alice])?
    assert released.code == 0, released.stderr
  }?
}

test todo_sync_admission_requires_tier_and_targeted_summary { |ctx|
  let root = test.temp_dir(ctx, name: "sync-tier")?
  let port_file = root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let catalog = root / "catalog.toml"
  catalog.write_atomic(f"version = 4\n[workspace]\nroot = \"{root}\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\"]\nfrozen = [\"tool\"]\nunassigned = [\"tool\"]\n[policy.\"acme/tool\"]\nstanding = \"unclassified\"\ntier = 2\n[policy.\"acme/frozen\"]\nstanding = \"unclassified\"\ntier = 3\n")
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let args = ["todo", "sync", "--claim-label-only", "--apply", "--catalog", f"{catalog}"]
  let inventory = views.inventory(api.load_catalog(catalog)?)?
  for repo in ["frozen", "unassigned"] {
    assert admission.todo(inventory, [f"acme/{repo}"], false, true, true, "consumer outcome") is Err(_), repo
  }
  let unnamed = admission.todo(inventory, ["acme/tool"], false, true, true, "")
  if let Err(problem) = unnamed {
    assert "--summary" in problem.message
  } else {
    fail "expected a summary requirement"
  }
  assert admission.todo(inventory, ["acme/tool"], false, true, true, "consumer outcome and stop condition") is Ok(_)
  let denied = cli_run(entry, port, root, ctx.xsh_bin, [@args, "--repo", "acme/frozen", "--summary", "consumer outcome"])?
  assert denied.code == 1, denied.stderr
  assert seen(fake)?.log.is_empty()
  let all = cli_run(entry, port, root, ctx.xsh_bin, ["todo", "sync", "--all", "--apply", "--summary", "consumer outcome", "--catalog", f"{catalog}", "--json"])?
  assert all.code == 0, all.stdout + all.stderr
  let body = codec.decode("json", all.stdout)?.require(intent.Object)?
  assert intent.field(body, "repositories").require(List[todo_issues.Report])?.is_empty()
  assert seen(fake)?.log.is_empty()
  let inspect = cli_run(entry, port, root, ctx.xsh_bin, ["todo", "sync", "--claim-label-only", "--repo", "acme/frozen", "--catalog", f"{catalog}"])?
  assert inspect.code == 0, inspect.stderr
  assert mirror_writes(fake)?.is_empty()
  let admitted = cli_run(entry, port, root, ctx.xsh_bin, [@args, "--repo", "acme/tool", "--summary", "consumer outcome and stop condition"])?
  assert admitted.code == 0, admitted.stderr
  assert ! seen(fake)?.log.is_empty()
}

test targets_leases_and_claimants_are_checked_at_the_edge [time, error] {
  let short = claims.parse_target("acme/tool#12")?
  assert short.repository == "acme/tool" and short.number == 12
  let url = claims.parse_target("https://github.com/acme/tool.rs/pull/7")?
  assert url.repository == "acme/tool.rs" and url.number == 7
  assert claims.parse_target("https://github.com/acme/tool/issues/7#issuecomment-1")?.number == 7
  for bad in ["acme/tool", "acme/tool#0", "../x#1", "acme/..#1", "https://example.com/a/b/issues/1", "a/b/c#1"] {
    assert claims.parse_target(bad) is Err(_), bad
  }

  assert claims.parse_lease("90m")? == 5400
  assert claims.parse_lease("24h")? == claims.max_lease
  for bad in ["25h", "86401s", "0h", "1d", "6", "-1h"] {
    assert claims.parse_lease(bad) is Err(_), bad
  }

  assert claims.claimant_name(alice)? == alice
  for bad in ["alice", "a:b", "a:b:c:d", "a b:c:d", "me@example.com:host:1"] {
    assert claims.claimant_name(bad) is Err(_), bad
  }

  assert claims.lane_text("two\nlines", "--summary") is Err(_)
  assert claims.epoch(claims.stamp(now)?)? == now
  assert claims.epoch("2027-01-15T08:00:00.500+00:00")? == now
  assert claims.epoch("2027-01-15T08:00:00+01:00") is Err(_)
}

test a_new_claimant_is_unique_and_keeps_only_a_random_host_id { |ctx|
  let state = test.temp_dir(ctx, name: "state")?
  let harnesses = {
    XDG_STATE_HOME: f"{state}",
    CLAUDE_CODE_SESSION_ID: "session-the-subagents-share",
    CODEX_THREAD_ID: "",
    DEVIN_SESSION_ID: "",
    OPENCODE_SESSION_ID: "",
    PI_SESSION_ID: "",
  }
  env (harnesses) {
    let first = claims.new_claimant()?.split(":")
    let second = claims.new_claimant()?.split(":")
    assert first[0] == "claude" and second[0] == "claude"
    assert first[1] == second[1] and fp"{state}/stuff/claim-host-id".read_text()?.trim() == first[1]
    assert first[1] != hash.sha256(bytes.from_text(system.hostname()?)).hex()[..16]
    assert first[2] != second[2] and "session" not in first[2]
    assert claims.claimant_name(first.join(":"))? == first.join(":")
    env ({CODEX_THREAD_ID: "thread-1"}) {
      assert claims.new_claimant()?.split(":")[0] == "agent"
    }
  }?
}

test acquiring_a_free_target_records_its_comment_and_label { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let lane = claims.Lane(branch: "feat/x", summary: "fix `it`, thanks @someone")
  let outcome = claims.acquire(fake, issue(7), alice, claims.default_lease, lane, now)?
  assert outcome.status == 0 and outcome.result == .Acquired
  assert outcome.mirror_error == null

  let claim = stored(fake, 7)?
  assert claim.claimant == alice and claim.state == .Held
  assert claim.target.kind == .Issue and claim.target.number == 7
  assert claim.acquired_at == claims.stamp(now)?
  assert claim.expires_at == claims.stamp(now + claims.default_lease)?
  assert claim.branch == "feat/x" and claim.summary == "fix `it`, thanks @someone"

  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
  let body = only_note(fake)?
  assert body.starts_with("<!-- stuff-fleet-claim v2 -->\n")
  let command = "<details><summary>Claim protocol</summary>"
  for part in [alice, claim.expires_at, "`feat/x`", "`fix 'it', thanks @someone`", command, "```json"] {
    assert part in body, part
  }

  assert "\"schema\":\"stuff.fleet.claim.v2\"" in body
  assert "\"target\"" not in body
  assert note_ids(fake, 7)? == [1]

  let other = claims.show(fake, issue(7), bob, now)?
  assert other.status == 3 and other.result == .Busy
  assert claims.show(fake, issue(7), alice, now)?.result == .Yours
  assert claims.show(fake, issue(8), bob, now)?.result == .Free

  let _ = acquire(fake, 501, bob, now)?
  assert stored(fake, 501, .Pull)?.target.kind == .Pull
  assert note_ids(fake, 501)? == [2]
  assert acquire(fake, 901, bob, now) is Err(_)
}

test only_the_holder_can_change_a_live_claim_and_renew_is_silent { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let key = "acme/tool#7"

  let lane = claims.Lane(branch: "feat/x", summary: null)
  let _ = claims.acquire(fake, issue(7), alice, claims.default_lease, lane, now)?
  let first = note_ids(fake, 7)?

  let contended = acquire(fake, 7, bob, now + 60)?
  assert contended.status == 3 and contended.result == .Busy
  let held = contended.claim.require(claims.Claim)?
  assert held.claimant == alice
  assert claims.renew(fake, issue(7), bob, hour, no_lane(), now + 60)?.status == 5
  assert claims.release(fake, issue(7), bob, now + 60)?.status == 5
  assert note_ids(fake, 7)? == first

  let before = seen(fake)?.log
  let renewed = claims.renew(fake, issue(7), alice, hour, no_lane(), now + 60)?
  assert renewed.status == 0 and renewed.result == .Renewed
  let claim = stored(fake, 7)?
  assert claim.acquired_at == claims.stamp(now)?
  assert claim.expires_at == claims.stamp(now + 60 + hour)?
  assert claim.branch == "feat/x"
  assert claim.expires_at in only_note(fake)?
  assert note_ids(fake, 7)? == first
  let after = seen(fake)?.log
  let recent = after[before.len()..]
  assert [line for line in recent if line.starts_with("POST ") and line.ends_with("/comments")].is_empty()
  assert [line for line in recent if "/labels" in line and ! line.starts_with("GET ")].is_empty()
  assert ! [line for line in recent if line.starts_with("PATCH /repos/acme/tool/issues/comments/")].is_empty()

  let removed = github.send(fake, "DELETE", "repos/acme/tool/issues/7/labels/claimed")?
  assert removed.problem == null
  let resummarized = claims.renew(
    fake,
    issue(7),
    alice,
    hour,
    claims.Lane(branch: "feat/y", summary: "updated"),
    now + 120,
  )?
  assert resummarized.result == .Renewed
  let edited = stored(fake, 7)?
  assert edited.branch == "feat/y" and edited.summary == "updated"
  assert seen(fake)?.marks.get(key)? == ["claimed"]

  let again = claims.acquire(fake, issue(7), alice, 2 * hour, no_lane(), now + 180)?
  assert again.result == .Renewed
  let own = stored(fake, 7)?
  assert own.acquired_at == claims.stamp(now)?
  assert own.branch == "feat/y"
  assert note_ids(fake, 7)? == first
}

test release_preserves_the_comment_and_clears_the_label { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let _ = acquire(fake, 7, alice, now)?
  let released = claims.release(fake, issue(7), alice, now + 60)?
  assert released.status == 0 and released.result == .GaveUp
  assert released.claim.require(claims.Claim)?.state == .Released
  assert note_ids(fake, 7)? == [1]
  assert stored(fake, 7)? == released.claim
  assert "**Released**" in only_note(fake)?
  assert seen(fake)?.marks.get("acme/tool#7")?.is_empty()
  assert claims.show(fake, issue(7), alice, now + 60)?.result == .GaveUp

  assert claims.release(fake, issue(7), alice, now + 70)?.status == 5
  let after = claims.renew(fake, issue(7), alice, hour, no_lane(), now + 80)?
  assert after.status == 5 and after.result == .NotHolder
  assert claims.release(fake, issue(7), bob, now + 80)?.status == 5
  assert claims.release(fake, issue(8), bob, now + 80)?.status == 5

  let next = acquire(fake, 7, bob, now + 90)?
  assert next.status == 0 and next.result == .Acquired
  assert note_ids(fake, 7)? == [1, 2]
  assert stored(fake, 7)?.claimant == bob
  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
}

test an_expired_claim_can_be_taken_over_only_after_the_grace { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let expiry = now + claims.default_lease
  let dead = expiry + claims.takeover_grace

  let _ = acquire(fake, 7, alice, now)?
  assert acquire(fake, 7, bob, dead - 1)?.status == 3
  assert claims.show(fake, issue(7), bob, dead - 1)?.result == .Busy
  assert claims.show(fake, issue(7), bob, dead)?.result == .Expired
  let taken = acquire(fake, 7, bob, dead)?
  assert taken.status == 0 and taken.result == .TakenOver
  assert stored(fake, 7)?.claimant == bob
  assert note_ids(fake, 7)? == [1, 2]
  assert claims.renew(fake, issue(7), alice, hour, no_lane(), dead + 1)?.status == 5

  let _ = acquire(fake, 9, alice, now)?
  assert claims.renew(fake, issue(9), alice, hour, no_lane(), expiry + claims.renew_grace - 1)?.status == 0
  let _ = acquire(fake, 10, alice, now)?
  let late = claims.renew(fake, issue(10), alice, hour, no_lane(), expiry + claims.renew_grace)?
  assert late.status == 5 and late.result == .NotHolder
  assert acquire(fake, 10, bob, expiry + claims.renew_grace)?.status == 3
  assert claims.release(fake, issue(7), alice, dead + 1)?.status == 5

  let _ = acquire(fake, 8, alice, now)?
  let before = seen(fake)?.log.len()
  control(fake, {barrier: 2})
  let raced = [alice, bob] |> par-map(jobs: 2) { |claimant|
    if claimant == alice {
      claims.renew(fake, issue(8), alice, hour, no_lane(), dead + 1)?
    } else {
      acquire(fake, 8, bob, dead + 1)?
    }
  }
  assert raced[0].status == 5 and raced[0].result == .NotHolder
  assert raced[1].status == 0 and raced[1].result == .TakenOver
  assert stored(fake, 8)?.claimant == bob
  assert note_ids(fake, 8)?.len() == 2
  let recent = seen(fake)?.log[before..]
  assert [line for line in recent if line.starts_with("PATCH ")].is_empty()
}

test two_acquirers_race_and_the_lowest_comment_id_wins { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  fp"{root}/catalog.toml".write_atomic(f"version = 4\n[workspace]\nroot = \"{root}\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\"]\n[policy.\"acme/tool\"]\nstanding = \"unclassified\"\ntier = 1\n")
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  control(fake, {barrier: 2})
  let racers = [alice, bob] |> par-map(jobs: 2) { |claimant|
    let ran = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "acquire", "acme/tool#7", "--as", claimant, "--json"])?
    {claimant, ran}
  }
  let codes = [racer.ran.code for racer in racers] |> sort |> collect()
  assert codes == [0, 3], codec.encode("json", racers)?
  let winner = [racer.claimant for racer in racers if racer.ran.code == 0][0]
  let loser = [racer.claimant for racer in racers if racer.ran.code == 3][0]
  for racer in racers {
    let body = codec.decode("json", racer.ran.stdout)?.require(intent.Object)?
    assert intent.field(intent.object_at(body, "claim")?, "claimant") == winner
  }

  assert note_ids(fake, 7)? == [1, 2]
  let notes = claim_notes(fake)?
  assert notes.len() == 2
  assert winner in note_body(notes[0])
  let discarded = stored(fake, 7)?
  assert discarded.claimant == loser and discarded.state == .Released
  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
  let log = seen(fake)?.log
  assert [line for line in log if line.starts_with("POST /repos/acme/tool/issues/7/comments")].len() == 2
  assert [line for line in log if line.starts_with("DELETE /repos/acme/tool/issues/comments/")].is_empty()

  let held = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "acquire", "acme/tool#7", "--as", loser])?
  assert held.code == 3
  assert winner in held.stdout
  let denied = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "release", "acme/tool#7", "--as", loser])?
  assert denied.code == 5
  for command in ["acquire", "renew", "release"] {
    let unnamed = cli_run(entry, port, root, ctx.xsh_bin, ["claim", command, "acme/tool#7"])?
    assert unnamed.code == 2 and "--as" in unnamed.stderr, command
  }

  let watched = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "show", "acme/tool#7"])?
  assert watched.code == 3
  let fresh = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "name"])?
  assert fresh.code == 0
  assert claims.claimant_name(fresh.stdout.trim())? == fresh.stdout.trim()
  let renewed = cli_run(
    entry,
    port,
    root,
    ctx.xsh_bin,
    ["claim", "renew", "acme/tool#7", "--as", winner, "--lease", "1h"],
  )?
  assert renewed.code == 0 and renewed.stdout.starts_with("renewed acme/tool#7: "), renewed.stderr
  let released = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "release", "acme/tool#7", "--as", winner])?
  assert released.code == 0 and released.stdout.trim() == "acme/tool#7 is released"
  let shown = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "show", "acme/tool#7"])?
  assert shown.code == 0 and shown.stdout.trim() == "acme/tool#7 is released"
  let gone = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "renew", "acme/tool#7", "--as", loser])?
  assert gone.code == 5
  let listed = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "list", "acme/tool"])?
  assert listed.code == 0 and listed.stdout.trim() == "no claims"
  let usage = cli_run(
    entry,
    port,
    root,
    ctx.xsh_bin,
    ["claim", "acquire", "acme/tool#7", "--as", winner, "--lease", "25h"],
  )?
  assert usage.code == 2
  let misnamed = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "list", "not-a-repository"])?
  assert misnamed.code == 2
}

test a_failed_label_write_keeps_the_claim_and_malformed_comments_are_ignored { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  control(fake, {broken: "/labels"})
  let outcome = acquire(fake, 7, alice, now)?
  assert outcome.status == 0 and outcome.mirror_error != null
  assert claims.show(fake, issue(7), bob, now)?.status == 3
  assert stored(fake, 7)?.claimant == alice

  control(fake, {broken: null})
  let body: intent.Object = {body: "<!-- stuff-fleet-claim v2 -->\n**Claimed** but no JSON\n"}
  let _ = github.send(fake, "POST", "repos/acme/tool/issues/9/comments", body)?
  assert claims.show(fake, issue(9), bob, now)?.result == .Free
  assert acquire(fake, 9, bob, now)?.status == 0
  assert note_ids(fake, 9)?.len() == 2
  assert claims.renew(fake, issue(9), bob, hour, no_lane(), now + 60)?.status == 0
  let repair: intent.Object = {labels: ["claimed"]}
  let _ = github.send(fake, "POST", "repos/acme/tool/issues/7/labels", repair)?
  let listing = claims.list(fake, ["acme/tool"])?
  assert [tip.claim.target.number for tip in listing.tips] == [7, 9]
  assert listing.errors.is_empty()
  assert claims.release(fake, issue(9), bob, now + 90)?.status == 0
  assert note_ids(fake, 9)?.len() == 2
  assert claims.show(fake, issue(9), bob, now + 90)?.result == .GaveUp
}

proc claim_body(number: Int, claimant: Str, start: Int, expires: Int) -> Result[Str] {
  let at = claims.stamp(start)?
  claims.comment_body(
    claims.Claim(
      schema: claims.schema,
      target: claims.Subject("acme/tool", .Issue, number),
      state: .Held,
      claimant:,
      branch: null,
      summary: null,
      acquired_at: at,
      renewed_at: at,
      expires_at: claims.stamp(expires)?,
    ),
  )
}

test a_claim_comment_carries_its_protocol_and_reads_back {
  let body = claim_body(7, alice, now, now + hour)?
  assert "https://" not in body
  assert "gh api -X POST repos/acme/tool/issues/7/comments -F body=@claim.md" in body
  assert "fleet/fleet claim acquire|renew|release|show acme/tool#7" in body
  guard let claim = claims.read_claim(claims.Subject("acme/tool", .Issue, 7), body)? else {
    fail "the rendered comment does not read back as a claim"
  }
  assert claim.claimant == alice and claim.state == .Held
}

test untrusted_claims_are_ignored_and_trusted_expiry_is_bounded { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let body = claim_body(7, alice, now, now + 100 * day)?
  let outsider: intent.Object = {body, author_association: "NONE", login: "stranger"}
  assert github.send(fake, "POST", "repos/acme/tool/issues/7/comments", outsider)?.status == 201
  assert acquire(fake, 7, bob, now)?.status == 0
  assert claims.show(fake, issue(7), bob, now)?.result == .Yours

  let mine: intent.Object = {body, author_association: "NONE", login: "Fleet-Bot"}
  assert github.send(fake, "POST", "repos/acme/tool/issues/8/comments", mine)?.status == 201
  let held = claims.show(fake, issue(8), alice, now)?
  assert held.result == .Yours
  assert held.claim.require(claims.Claim)?.expires_at == claims.stamp(now + day)?
  assert acquire(fake, 8, bob, now + day + claims.takeover_grace)?.result == .TakenOver
}

test a_claim_from_a_clock_running_ahead_expires_by_the_server_edit_time { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let ahead = now + 100 * day
  let body = claim_body(7, alice, ahead, ahead + day)?
  let posted: intent.Object = {body, updated_at: claims.stamp(now)?}
  assert github.send(fake, "POST", "repos/acme/tool/issues/7/comments", posted)?.status == 201
  let held = claims.show(fake, issue(7), bob, now)?
  assert held.claim.require(claims.Claim)?.expires_at == claims.stamp(now + day)?
  assert acquire(fake, 7, bob, now + day + claims.takeover_grace)?.result == .TakenOver
}

test posted_claims_survive_delayed_visibility_or_are_cleaned_up { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  control(fake, {hide_reads: 1})
  assert acquire(fake, 7, alice, now)?.status == 0
  assert note_ids(fake, 7)? == [1]
  let route = "GET /repos/acme/tool/issues/7/comments?per_page=100"
  assert [line for line in seen(fake)?.log if line == route].len() == 4

  control(fake, {hide_reads: 99})
  let missing = acquire(fake, 8, bob, now)
  if let Err(problem) = missing {
    assert "claim comment 2 was not readable" in problem.message
  } else {
    fail "expected an unreadable posted comment"
  }

  assert note_ids(fake, 8)? == [2]
  assert stored(fake, 8)?.state == .Released
}

test a_losing_acquire_retries_cleanup_and_reports_the_stuck_comment { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  control(fake, {barrier: 2, broken: "issues/comments/2"})
  let results = [alice, bob] |> par-map(jobs: 2) { |name|
    acquire(fake, 7, name, now)
  }
  assert [item for item in results if item is Ok(_)].len() == 1
  assert [item for item in results if item is Err(_)].len() == 1
  for item in results {
    if let Err(problem) = item {
      assert "could not release claim comment 2" in problem.message
    }
  }

  let log = seen(fake)?.log
  assert [line for line in log if line == "PATCH /repos/acme/tool/issues/comments/2"].len() == 3
  assert note_ids(fake, 7)? == [1, 2]
}

test claim_writes_verify_the_mirror_and_detect_overwritten_edits { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  control(fake, {ignore_label: true})
  let won = acquire(fake, 7, alice, now)?
  assert won.live and "provisioning" in (won.mirror_error ?? "")
  assert "POST /repos/acme/tool/labels" not in seen(fake)?.log
  control(fake, {ignore_label: false})
  assert claims.renew(fake, issue(7), alice, hour, no_lane(), now + 1)?.mirror_error == null
  control(fake, {post_on_unlabel: claim_body(7, bob, now, now + hour)?})
  assert claims.release(fake, issue(7), alice, now + 2)?.status == 0
  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
  assert claims.show(fake, issue(7), bob, now + 3)?.result == .Yours
  let stale = claim_body(7, bob, now, now + hour)?
  control(fake, {replace_on_patch: stale})
  assert claims.release(fake, issue(7), bob, now + 4) is Err(_)
  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
  control(fake, {replace_on_patch: stale.replace("\"held\"", with: "\"released\"")})
  assert claims.renew(fake, issue(7), bob, hour, no_lane(), now + 5)?.status == 5
}

test gc_preserves_the_label_when_a_takeover_posts_during_cleanup { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  assert acquire(fake, 7, alice, now - 3 * day)?.status == 0
  let listing = claims.list(fake, ["acme/tool"])?
  control(fake, {post_on_delete: claim_body(7, bob, now, now + hour)?})
  let swept = claims.gc(fake, listing, now)?
  assert swept.errors.is_empty()
  assert swept.outcomes.len() == 1 and swept.outcomes[0].result == .Collected
  assert stored(fake, 7)?.claimant == bob
  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
}

test list_batches_repositories_by_owner_and_retries_search_limits { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  assert acquire(fake, 7, alice, now)?.status == 0
  assert claims.acquire(fake, claims.Target("other/tool", 508), bob, hour, no_lane(), now)?.status == 0
  let repositories = ["acme/tool", "other/tool", @[f"acme/empty-{index}" for index in range(45)]]
  control(fake, {search_limits: [403, 429]})
  let first = claims.list(fake, repositories)?
  assert first.errors.is_empty()
  assert [tip.claim.target.repository for tip in first.tips] == ["acme/tool", "other/tool"]
  let searches = [line for line in seen(fake)?.log if line.starts_with("GET /search/issues?")]
  assert searches.len() == 6
  for owner in ["acme", "other"] {
    for kind in ["is:issue", "is:pull-request"] {
      assert ! [line for line in searches if f"user:{owner}+label:claimed+{kind}&" in line].is_empty()
    }
  }
}

test list_merges_both_kinds_and_reports_the_kind_it_could_not_read { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  assert acquire(fake, 7, alice, now)?.status == 0
  assert acquire(fake, 507, bob, now)?.status == 0
  let both = claims.list(fake, ["acme/tool"])?
  assert both.errors.is_empty()
  assert [f"{tip.claim.target.kind} {tip.claim.target.number}" for tip in both.tips] == ["issue 7", "pull 507"]

  for row in [
    {kind: "is:issue", left: 507},
    {kind: "is:pull-request", left: 7},
  ] {
    let route = f"GET /search/issues?q=user:acme+label:claimed+{row.kind}&per_page=100"
    let refusals: Map[Str, List[Int]] = {}
    control(fake, {statuses: refusals.set(route, [422])})
    let partial = claims.list(fake, ["acme/tool"])?
    assert partial.errors.keys() == ["acme/tool"]
    assert [tip.claim.target.number for tip in partial.tips] == [row.left]
  }

  let unqualified = github.fetch_search(fake, "search/issues?q=user:acme+label:claimed&per_page=100")?
  assert unqualified.status == 422
}

test gc_deletes_long_expired_comments_and_clears_labels { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let _ = acquire(fake, 1, alice, now)?
  let _ = acquire(fake, 2, alice, now - 7 * hour)?
  let _ = acquire(fake, 3, alice, now - 3 * day)?

  let orphan: intent.Object = {labels: ["claimed"]}
  assert github.send(fake, "POST", "repos/acme/tool/issues/4/labels", orphan)?.problem == null
  let listing = claims.list(fake, ["acme/tool", "acme/empty"])?
  assert listing.errors.is_empty()
  assert listing.tips.len() == 3
  let sweep = claims.gc(fake, listing, now)?
  assert sweep.errors.is_empty()
  let summary = [f"{outcome.subject.number} {outcome.result}" for outcome in sweep.outcomes] |> sort |> collect()
  assert summary == ["2 expired", "3 collected"], codec.encode("json", summary)?

  let state = seen(fake)?
  assert note_ids(fake, 1)? == [1]
  assert note_ids(fake, 2)? == [2]
  assert note_ids(fake, 3)?.is_empty()
  assert state.marks.get("acme/tool#1")? == ["claimed"]
  assert state.marks.get("acme/tool#4")?.is_empty()
  assert state.marks.get("acme/tool#2")?.is_empty()
  assert state.marks.get("acme/tool#3")?.is_empty()
  assert "**Claimed**" in note_body(state.notes[0])

  let next = acquire(fake, 3, bob, now)?
  assert next.result == .Acquired
  assert stored(fake, 3)?.claimant == bob
}

test gc_reports_failures_and_finishes_the_others { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let _ = acquire(fake, 1, alice, now - 3 * day)?
  let _ = acquire(fake, 2, alice, now - 3 * day)?

  control(fake, {broken: "issues/comments/1"})
  let sweep = claims.gc(fake, claims.list(fake, ["acme/tool"])?, now)?
  assert [outcome.subject.number for outcome in sweep.outcomes] == [2]
  assert sweep.errors.keys() == ["acme/tool#1"]
  assert note_ids(fake, 1)?.len() == 1
  assert note_ids(fake, 2)?.is_empty()
  assert seen(fake)?.marks.get("acme/tool#1")? == ["claimed"]
  assert seen(fake)?.marks.get("acme/tool#2")?.is_empty()

  control(fake, {broken: null})
  let _ = acquire(fake, 3, alice, now - 3 * day)?
  control(fake, {broken: "issues/3/labels"})
  let second = claims.gc(fake, claims.list(fake, ["acme/tool"])?, now)?
  assert second.errors.keys() == ["acme/tool#3"]
  assert note_ids(fake, 3)?.is_empty()
  assert seen(fake)?.marks.get("acme/tool#3")? == ["claimed"]
}

test list_and_gc_read_every_page_of_claims_and_comments { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  for number in [1, 2, 3, 4, 5] {
    let _ = acquire(fake, number, alice, now - 3 * day)?
  }

  control(fake, {page: 2})
  let first = claims.list(fake, ["acme/tool", "acme/empty"])?
  assert first.errors.is_empty()
  assert [tip.claim.target.number for tip in first.tips] == [1, 2, 3, 4, 5]
  let log = seen(fake)?.log
  assert ! [line for line in log if "/search/issues" in line and "page=3" in line].is_empty()

  for _ in range(2) {
    let extra = claims.Claim(
      schema: claims.schema,
      target: claims.Subject("acme/tool", .Issue, 1),
      state: .Held,
      claimant: carol,
      branch: null,
      summary: null,
      acquired_at: claims.stamp(now - 3 * day)?,
      renewed_at: claims.stamp(now - 3 * day)?,
      expires_at: claims.stamp(now - 3 * day + hour)?,
    )
    let extra_body: intent.Object = {body: claims.comment_body(extra)?}
    let _ = github.send(fake, "POST", "repos/acme/tool/issues/1/comments", extra_body)?
  }

  let second = claims.list(fake, ["acme/tool"])?
  assert second.tips.len() == 7
  assert [tip.claim.target.number for tip in second.tips] == [1, 1, 1, 2, 3, 4, 5]
  let later = seen(fake)?.log
  assert ! [line for line in later if "/issues/1/comments" in line and "page=2" in line].is_empty()
  let swept = claims.gc(fake, second, now)?
  assert swept.errors.is_empty()
  assert swept.outcomes.len() == 7
  assert claim_notes(fake)?.is_empty()
  assert seen(fake)?.refs.is_empty()
  for number in [1, 2, 3, 4, 5] {
    assert seen(fake)?.marks.get(f"acme/tool#{number}")?.is_empty()
  }
}

test migrate_dry_run_prints_only_the_plan { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let clock_now = time.now() / 1000
  let legacy = [
    legacy_row("acme/tool", .Issue, 7, "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1", alice, .Held, clock_now - 600, 6)?,
    legacy_row("acme/tool", .Pull, 501, "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2", bob, .Held, clock_now - 3 * day, 6)?,
    legacy_row("acme/tool", .Issue, 8, "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3", carol, .Released, clock_now - 600, 6)?,
  ]
  control(fake, {legacy})
  let ran = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "migrate", "acme/tool", "--dry-run"])?
  assert ran.code == 0, ran.stderr
  assert "would migrate acme/tool#7 issue" in ran.stdout
  assert alice in ran.stdout
  assert "would delete the claim ref for acme/tool#501 pull" in ran.stdout
  assert "would delete the claim ref for acme/tool#8 issue" in ran.stdout
  let state = seen(fake)?
  assert state.refs.len() == 3
  assert state.notes.is_empty()
  assert state.marks.is_empty()
}

test migrate_writes_v2_comments_and_deletes_refs_with_cas { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let clock_now = time.now() / 1000
  let legacy = [
    legacy_row("acme/tool", .Issue, 7, "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1", alice, .Held, clock_now - 600, 6)?,
    legacy_row("acme/tool", .Pull, 501, "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2", bob, .Held, clock_now - 600, 6)?,
    legacy_row("acme/tool", .Issue, 8, "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3", carol, .Held, clock_now - 3 * day, 6)?,
    legacy_row("acme/tool", .Issue, 9, "d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4d4", carol, .Released, clock_now - 600, 6)?,
  ]
  control(fake, {legacy})
  let old = "<!-- stuff-fleet-claim v1 -->\n**Claimed** by old mirror\n"
  let old_body: intent.Object = {body: old}
  let injected: github.Reply = github.send(fake, "POST", "repos/acme/tool/issues/7/comments", old_body)?
  let injected_doc = injected.value.require(intent.Object)?
  let old_id: Int = intent.field(injected_doc, "id").require()?
  control(fake, {hide_reads: 1})

  let ran = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "migrate", "acme/tool"])?
  assert ran.code == 0, ran.stderr
  assert "migrated acme/tool#7 issue and deleted its claim ref" in ran.stdout
  assert "migrated acme/tool#501 pull and deleted its claim ref" in ran.stdout
  assert "deleted the claim ref for acme/tool#8 issue" in ran.stdout
  assert "deleted the claim ref for acme/tool#9 issue" in ran.stdout

  let state = seen(fake)?
  assert state.refs.is_empty()
  assert state.marks.get("acme/tool#7")? == ["claimed"]
  assert state.marks.get("acme/tool#501")? == ["claimed"]
  assert "acme/tool#8" not in state.marks
  assert "acme/tool#9" not in state.marks
  assert note_ids(fake, 7)? == [old_id]
  assert stored(fake, 7)?.claimant == alice
  assert stored(fake, 501, .Pull)?.claimant == bob
  assert note_ids(fake, 8)?.is_empty()
  assert note_ids(fake, 9)?.is_empty()
  let log = state.log
  assert [line for line in log if line.starts_with("PATCH /repos/acme/tool/issues/comments/")].len() == 1
  assert [line for line in log if line.starts_with("POST /repos/acme/tool/issues/501/comments")].len() == 1
  assert [line for line in log if line.starts_with("GET /repos/acme/tool/issues/501/comments?")].len() == 4
}

test migrate_leaves_a_legacy_ref_when_a_different_v2_claim_is_live { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let sha = "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5"
  let legacy = [legacy_row("acme/tool", .Issue, 7, sha, alice, .Held, now - 600, 6)?]
  control(fake, {legacy})
  assert acquire(fake, 7, bob, now)?.status == 0
  let plan = claims.plan_migration(fake, ["acme/tool"])?
  let migrated = claims.run_migration(fake, plan, now, false)?
  assert "claim conflict" in migrated.errors.get("acme/tool#7")?
  assert seen(fake)?.refs.get("acme/tool heads/claims/issue/7")? == sha
  assert stored(fake, 7)?.claimant == bob
  assert note_ids(fake, 7)? == [1]
}

test migrate_keeps_a_ref_that_moved_before_its_delete { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let clock_now = time.now() / 1000
  let legacy = [
    legacy_row("acme/tool", .Issue, 6, "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5", alice, .Held, clock_now - 600, 6)?,
  ]
  control(fake, {legacy})
  let moved = "f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6f6"
  control(fake, {move_refs: {"acme/tool heads/claims/issue/6": moved}})
  let ran = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "migrate", "acme/tool", "--json"])?
  assert ran.code == 1, ran.stderr
  let body = codec.decode("json", ran.stdout)?.require(intent.Object)?
  let errors = intent.object_at(body, "errors")?
  assert "acme/tool#6" in errors
  let state = seen(fake)?
  assert state.refs.get("acme/tool heads/claims/issue/6")? == moved
  assert stored(fake, 6)?.claimant == alice
  assert state.marks.get("acme/tool#6")? == ["claimed"]
}

proc fixture_git(directory: Path, argv: List[Str]) -> Result[Str] {
  let result = run.capture --text --timeout=10s git -C $directory -c core.hooksPath=/dev/null \
    -c user.name=Fixture -c "user.email=fixture@example.com" -c commit.gpgsign=false @argv
  assert result.status.ok, result.stderr
  Ok(result.stdout.trim())
}

proc publish_head(fake: github.Client, directory: Path) -> Result[Str] {
  let revision = fixture_git(directory, ["rev-parse", "HEAD"])?
  let _ = fixture_git(directory, ["update-ref", "refs/remotes/origin/main", revision])?
  control(fake, {legacy: [{repository: "acme/tool", ref: "refs/heads/main", sha: revision, message: ""}]})
  Ok(revision)
}

proc publish_todo(fake: github.Client, root: Path, source: Str) -> Result[Str] {
  let directory = fp"{root}/tool"
  control(fake, {changes: {todo_source: source}})
  fp"{directory}/TODO.md".write_atomic(source)
  let _ = fixture_git(directory, ["add", "TODO.md"])?
  let _ = fixture_git(directory, ["commit", "--allow-empty", "-m", "TODO fixture"])?
  publish_head(fake, directory)
}

proc todo_checkout(root: Path) -> Result[intent.Object] {
  let directory = fp"{root}/tool"
  directory.mkdir()
  let _ = fixture_git(directory, ["init", "-b", "main"])?
  let _ = fixture_git(directory, ["remote", "add", "origin", "https://github.com/acme/tool.git"])?
  Ok({workspace: {root: f"{root}", personal_owner: "acme"}})
}

proc mirror_seen(fake: github.Client) -> Result[intent.Object] {
  let answer = github.send(fake, "GET", "_fake/state")?
  Ok(answer.value.require()?)
}

proc mirror_writes(fake: github.Client) -> Result[List[Str]] {
  let state = mirror_seen(fake)?
  let log = intent.field(state, "log").require(List[Str])?
  Ok([line for line in log if ! line.starts_with("GET ")])
}

proc issue_document(fake: github.Client, number: Int) -> Result[intent.Object] {
  let answer = github.send(fake, "GET", f"repos/acme/tool/issues/{number}")?
  Ok(answer.value.require()?)
}

proc cached_file(root: Path, fake: github.Client, name: Str) -> Result[Path, Error] {
  env ({XDG_CACHE_HOME: f"{root}/cache"}) { cache.forge_file(fake.base, name) }
}

proc mirror_run(
  fake: github.Client,
  catalog: intent.Object,
  repositories: List[Str],
  apply: Bool,
) -> Result[todo_issues.RunReport] {
  let root = intent.field(intent.object_at(catalog, "workspace")?, "root").require(Str)?
  env ({XDG_CACHE_HOME: f"{root}/cache"}) {
    todo_issues.sync(fake, catalog, repositories, [], apply, [], false)?
  }
}

proc mirror(fake: github.Client, catalog: intent.Object, apply: Bool) -> Result[todo_issues.Report] {
  Ok(mirror_run(fake, catalog, ["acme/tool"], apply)?.repositories[0])
}

test typed_migration_preserves_mirror_and_claim { |ctx|
  guard let _ = process.which("todo") else { return test.skip("needs the owned todo CLI") }
  let usr = e"FLEET_WORK_READER_CHECKOUT" ?? f"{e"HOME"?}/usr"
  guard fp"{usr}/.git".exists() else { return test.skip("needs the pinned usr reader checkout") }
  let root = test.temp_dir(ctx, name: "typed-mirror")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let catalog = todo_checkout(root)?
  let directory = fp"{root}/tool"
  let injected = todo_text.replace("Missing proof.", with: "Missing proof. <!-- fleet-work: ABC-1 -->")
  let _ = publish_todo(fake, root, injected)?
  let created = mirror(fake, catalog, true)?
  assert created.create == ["ABC-1"] and created.failed.is_empty()
  let target = todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1")?
  let initial = intent.field(issue_document(fake, target.number)?, "body").require(Str)?
  assert "&lt;!-- fleet-work: ABC-1 -->" in initial and "<!-- fleet-work: ABC-1 -->" not in initial
  let _ = claims.acquire(fake, target, alice, claims.default_lease, no_lane(), now)?
  let work = directory / "work/tickets"
  work.mkdir()
  let ticket = work / "ABC-1.json"
  ticket.write("""{"kind":"ticket","version":2,"ref":{"repo":"acme/tool","id":"ABC-1"},"state":"open","title":"Fix it","priority":"P2","problem":"It breaks <!-- fleet-todo: ABC-9 --> for @someone at tool@v1","recommendation":"Mend it.","done_when":["It works."],"scope":["src"]}""")
  (directory / "TODO.md").write(empty_todo)
  let _ = fixture_git(directory, ["add", "TODO.md", "work/tickets"])?
  let _ = fixture_git(directory, ["commit", "-m", "Move ticket"])?
  let _ = publish_head(fake, directory)?
  control(fake, {changes: {todo_source: empty_todo, typed_source: true}})
  env ({FLEET_WORK_READER_CHECKOUT: usr}) {
    let migrated = mirror(fake, catalog, true)?
    assert migrated.failed.is_empty() and migrated.close.is_empty() and migrated.create.is_empty(), migrated.failed.join(";")
    assert migrated.update == ["ABC-1"]
    assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1")? == target
    assert stored(fake, target.number)?.claimant == alice
    let issue_row = issue_document(fake, target.number)?
    let text = intent.field(issue_row, "body").require(Str)?
    assert "Canonical ticket: ABC-1" in text and "/work/tickets/ABC-1.json" in text
    assert "- **Problem:** It breaks &lt;!-- fleet-todo: ABC-9 --> for @\u{200b}someone at tool@v1" in text and "- **Where:** src" in text
    assert "- **Recommendation:** Mend it." in text and "- **Done when:** It works." in text
    let before = mirror_writes(fake)?
    (directory / "TODO.md").write(todo_text)
    assert ! mirror(fake, catalog, true)?.failed.is_empty()
    assert mirror_writes(fake)? == before
    let _ = fixture_git(directory, ["add", "TODO.md"])?
    let _ = fixture_git(directory, ["commit", "-m", "Duplicate ID"])?
    let _ = publish_head(fake, directory)?
    assert ! mirror(fake, catalog, true)?.failed.is_empty()
    assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1") is Err(_)
    assert mirror_writes(fake)? == before
    let _ = fixture_git(directory, ["rm", "TODO.md"])?
    let _ = fixture_git(directory, ["commit", "-m", "Retire TODO"])?
    let _ = publish_head(fake, directory)?
    control(fake, {issues: {"acme/tool#99": mirror_seed(99, "ABC-2", "OWNER")}})
    let retired = mirror(fake, catalog, true)?
    assert retired.failed.is_empty() and retired.close.is_empty(), retired.failed.join(";")
    assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1")? == target
    assert intent.field(issue_document(fake, 99)?, "state") is "open"
    let settled = mirror_writes(fake)?
    control(fake, {legacy: [{repository: "acme/tool", ref: "refs/heads/main", sha: "0000000000000000000000000000000000000000", message: ""}]})
    assert ! mirror(fake, catalog, true)?.failed.is_empty()
    assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1") is Err(_)
    assert mirror_writes(fake)? == settled
    let _ = publish_head(fake, directory)?
    env ({FLEET_WORK_READER_CHECKOUT: f"{root}/missing-usr"}) {
      assert ! mirror(fake, catalog, true)?.failed.is_empty()
      assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1") is Err(_)
      assert mirror_writes(fake)? == settled
    }
    let original = ticket.read_text()?
    ticket.write("{\"kind\":\"ticket\",\"unexpected\":true}")
    let _ = fixture_git(directory, ["add", "work/tickets"])?
    let _ = fixture_git(directory, ["commit", "-m", "Invalid typed record"])?
    let _ = publish_head(fake, directory)?
    assert ! mirror(fake, catalog, true)?.failed.is_empty()
    assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1") is Err(_)
    assert mirror_writes(fake)? == settled
    ticket.write(original)
    let _ = fixture_git(directory, ["add", "work/tickets"])?
    let _ = fixture_git(directory, ["commit", "-m", "Restore typed record"])?
    let _ = publish_head(fake, directory)?
    let extra = work / "duplicate.json"
    extra.write(ticket.read_text()?)
    let _ = fixture_git(directory, ["add", "work/tickets"])?
    let _ = fixture_git(directory, ["commit", "-m", "Duplicate typed ID"])?
    let _ = publish_head(fake, directory)?
    assert ! mirror(fake, catalog, true)?.failed.is_empty()
    assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1") is Err(_)
    assert mirror_writes(fake)? == settled
    let _ = fixture_git(directory, ["rm", "work/tickets/duplicate.json"])?
    let _ = fixture_git(directory, ["commit", "-m", "Remove duplicate"])?
    let _ = publish_head(fake, directory)?
    ticket.write("""{"kind":"ticket","version":2,"ref":{"repo":"acme/tool","id":"ABC-1"},"state":"open","title":"Fix it"}""")
    let _ = fixture_git(directory, ["add", "work/tickets"])?
    let _ = fixture_git(directory, ["commit", "-m", "Remove priority"])?
    let _ = publish_head(fake, directory)?
    let unprioritized = mirror(fake, catalog, true)?
    assert unprioritized.failed.is_empty() and unprioritized.relabel == ["ABC-1"]
    assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1")? == target
    assert "claimed" in seen(fake)?.marks.get(f"acme/tool#{target.number}")?
    let _ = fixture_git(directory, ["rm", "work/tickets/ABC-1.json"])?
    (directory / "TODO.md").write(empty_todo)
    let _ = fixture_git(directory, ["add", "TODO.md"])?
    let _ = fixture_git(directory, ["commit", "-m", "Lose typed record"])?
    let _ = publish_head(fake, directory)?
    control(fake, {changes: {todo_source: empty_todo}})
    let missing = mirror(fake, catalog, true)?
    assert missing.close == ["ABC-2"]
    assert "ABC-1: work record is missing, issue left open" in missing.failed
    assert intent.field(issue_document(fake, target.number)?, "state") is "open"
    work.mkdir()
    ticket.write("""{"kind":"ticket","version":2,"ref":{"repo":"acme/tool","id":"ABC-1"},"state":"closed","resolution":"cancelled","title":"Fix it","priority":"P2"}""")
    let _ = fixture_git(directory, ["add", "work/tickets/ABC-1.json"])?
    let _ = fixture_git(directory, ["commit", "-m", "Close typed ticket"])?
    let _ = publish_head(fake, directory)?
    control(fake, {changes: {todo_source: empty_todo, typed_source: true}})
    let _ = claims.release(fake, target, alice, now + 1)?
    let closed = mirror(fake, catalog, true)?
    assert closed.close == ["ABC-1"] and closed.failed.is_empty(), closed.failed.join(";")
    let dropped = issue_document(fake, target.number)?
    assert intent.field(dropped, "state") is "closed" and intent.field(dropped, "state_reason") is "not_planned"

    ticket.write("""{"kind":"ticket","version":2,"ref":{"repo":"acme/tool","id":"ABC-1"},"state":"open","title":"Fix it","priority":"P2","scope":["src"]}""")
    (directory / "src").mkdir()
    (directory / "src/fix").write("fixed")
    let _ = fixture_git(directory, ["add", "src", "work/tickets"])?
    let _ = fixture_git(directory, ["commit", "-m", "Resume and fix"])?
    let _ = publish_head(fake, directory)?
    assert mirror(fake, catalog, true)?.reopen == ["ABC-1"]
    let fix = fixture_git(directory, ["rev-parse", "HEAD"])?.trim()
    # ABC-5 names a commit outside its scope, which must not hold up ABC-1.
    let other = work / "ABC-5.json"
    other.write("""{"kind":"ticket","version":2,"ref":{"repo":"acme/tool","id":"ABC-5"},"state":"open","title":"Later","scope":["other"]}""")
    let _ = fixture_git(directory, ["add", "work/tickets"])?
    let _ = fixture_git(directory, ["commit", "-m", "Add ticket"])?
    let _ = publish_head(fake, directory)?
    assert mirror(fake, catalog, true)?.create == ["ABC-5"]
    other.write(json.encode({
      kind: "ticket", version: 2, ref: {repo: "acme/tool", id: "ABC-5"}, state: "closed", resolution: "done", title: "Later",
      scope: ["other"], completion: {revision: fix, verified: "Nothing."},
    })?)
    for {commit, accepted} in [{commit: "0000000000000000000000000000000000000000", accepted: false}, {commit: fix, accepted: true}] {
      ticket.write(json.encode({
        kind: "ticket", version: 2, ref: {repo: "acme/tool", id: "ABC-1"}, state: "closed", resolution: "done", title: "Fix it",
        priority: "P2", scope: ["src"], completion: {revision: commit, verified: "Ran the tests."},
      })?)
      let _ = fixture_git(directory, ["add", "work/tickets"])?
      let _ = fixture_git(directory, ["commit", "-m", "Finish ticket"])?
      let _ = publish_head(fake, directory)?
      let finished = mirror(fake, catalog, true)?
      let missing_commit = "ABC-1: closure not verified, issue left open: ABC-1 completion is not in this history"
      assert finished.close == (if accepted { ["ABC-1"] } else { [] }) and missing_commit in finished.failed != accepted, finished.failed.join(";")
      assert "ABC-5: closure not verified, issue left open: ABC-5 completion does not change its scope" in finished.failed
      let state = intent.field(issue_document(fake, target.number)?, "state")
      assert state == (if accepted { "closed" } else { "open" })
    }
    assert intent.field(issue_document(fake, target.number)?, "state_reason") is "completed"
  }
}

test todo_sync_reconciles_a_published_snapshot_and_ticket_claims_round_trip { |ctx|
  guard let _ = process.which("todo") else { return test.skip("needs the owned todo CLI") }
  let root = test.temp_dir(ctx, name: "todo-sync")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let catalog = todo_checkout(root)?
  let catalog_path = fp"{root}/catalog.toml"
  catalog_path.write_atomic(
    f"version = 4\n[workspace]\nroot = \"{root}\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\"]\n[policy.\"acme/tool\"]\nstanding = \"unclassified\"\ntier = 1\n",
  )
  let rewind_to = publish_todo(fake, root, empty_todo)?
  let revision = publish_todo(fake, root, todo_text)?
  fp"{root}/tool/TODO.md".write_atomic("uncommitted invalid backlog")

  let dry = cli_run(
    entry,
    port,
    root,
    ctx.xsh_bin,
    [
      "todo",
      "sync",
      "--repo",
      "acme/tool",
      "--repo",
      "ACME/TOOL",
      "--catalog",
      f"{catalog_path}",
      "--json",
    ],
  )?
  assert dry.code == 0, dry.stderr
  let plan = codec.decode("json", dry.stdout)?.require(intent.Object)?
  let rows = intent.field(plan, "repositories").require(List[todo_issues.Report])?
  assert rows.len() == 1 and rows[0].create == ["ABC-1"]
  assert rows[0].create_labels == ["claimed", "todo", "p2"]
  let state = mirror_seen(fake)?
  let log = intent.field(state, "log").require(List[Str])?
  assert [line for line in log if "labels=todo" in line] == ["GET " + issue_listing]
  let list_labels = "GET /repos/acme/tool/labels?per_page=100"
  assert [line for line in log if line == list_labels].len() == 1
  assert mirror_writes(fake)?.is_empty()

  let missing = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "show", "acme/tool#ABC-1"])?
  assert missing.code == 1 and "fleet todo sync --repo acme/tool" in missing.stderr
  let made = mirror(fake, catalog, true)?
  assert made.create == ["ABC-1"] and made.failed.is_empty()
  let created = [
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/issues",
  ]
  assert mirror_writes(fake)? == created
  assert seen(fake)?.marks.get("acme/tool#1")? == ["todo", "p2"]
  assert [line for line in seen(fake)?.log[log.len()..] if line == list_labels].len() == 1
  let wire = issue_document(fake, 1)?
  assert intent.field(wire, "title") is "ABC-1 · P2 · Fix `it`!"
  let body = intent.field(wire, "body").require(Str)?
  for line in [
    "- **Fix with:** test-audit",
    "- **Design:** [Spec](https://example.com/spec)",
    "- **Blocked by:** owner: approve proof",
    "https://github.com/acme/tool/blob/main/TODO.md#abc-1--p2--fix-it",
    "Edit TODO.md, not this issue; fleet todo sync overwrites it.",
    "<!-- fleet-todo: ABC-1 -->",
  ] {
    assert line in body, body
  }

  let directory = fp"{root}/tool"
  let _ = fixture_git(directory, ["update-ref", "refs/remotes/origin/main", rewind_to])?
  let rewound = mirror(fake, catalog, true)?
  assert rewound.failed == [f"origin/main at {rewind_to} does not match GitHub branch head {revision}"]
  assert rewound.close.is_empty() and rewound.applied.is_empty()
  assert intent.field(issue_document(fake, 1)?, "state") is "open"
  assert mirror_writes(fake)? == created

  let _ = fixture_git(directory, ["commit", "--allow-empty", "-m", "Unrelated commit"])?
  let advanced = publish_head(fake, directory)?
  let already = mirror(fake, catalog, true)?
  assert already.revision == advanced and advanced != revision
  assert already.update.is_empty()
  assert already.unchanged == ["ABC-1"] and already.applied.is_empty()
  assert mirror_writes(fake)? == created

  let removed_label = github.send(fake, "DELETE", "repos/acme/tool/issues/1/labels/p2")?
  assert removed_label.problem == null
  let before_backfill = mirror_writes(fake)?
  let sync_args = ["todo", "sync", "--repo", "acme/tool", "--catalog", f"{catalog_path}"]
  let dry_backfill = cli_run(entry, port, root, ctx.xsh_bin, sync_args)?
  assert dry_backfill.code == 0 and "relabel 1  ABC-1" in dry_backfill.stdout, dry_backfill.stderr
  let dry_json = cli_run(entry, port, root, ctx.xsh_bin, [@sync_args, "--json"])?
  assert dry_json.code == 0, dry_json.stderr
  let backfill_plan = codec.decode("json", dry_json.stdout)?.require(intent.Object)?
  let backfill_rows = intent.field(backfill_plan, "repositories").require(List[todo_issues.Report])?
  assert backfill_rows[0].relabel == ["ABC-1"] and backfill_rows[0].unchanged.is_empty()
  assert mirror_writes(fake)? == before_backfill

  let backfill = mirror(fake, catalog, true)?
  assert backfill.failed.is_empty() and backfill.relabel == ["ABC-1"] and backfill.unchanged.is_empty()
  assert backfill.applied == [todo_issues.Applied(action: "relabel", id: "ABC-1", issue: 1)]
  assert seen(fake)?.marks.get("acme/tool#1")? == ["todo", "p2"]
  let backfilled = [@before_backfill, "POST /repos/acme/tool/issues/1/labels"]
  assert mirror_writes(fake)? == backfilled
  let repeated = mirror(fake, catalog, true)?
  assert repeated.unchanged == ["ABC-1"] and repeated.relabel.is_empty() and repeated.applied.is_empty()
  assert mirror_writes(fake)? == backfilled

  let claimant = ["--as", alice, "--json"]
  let acquired = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "acquire", "acme/tool#ABC-1", @claimant])?
  assert acquired.code == 0, acquired.stderr
  let shown = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "show", "acme/tool#1", @claimant])?
  assert shown.code == 0 and "\"number\":1" in shown.stdout
  assert stored(fake, 1)?.claimant == alice
  let renewed = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "renew", "acme/tool#ABC-1", @claimant])?
  assert renewed.code == 0, renewed.stderr
  let claim_before = stored(fake, 1)?
  let _ = publish_todo(fake, root, todo_text.replace("Fix `it`!", with: "Fix the proof"))?
  let updated = mirror(fake, catalog, true)?
  assert updated.update == ["ABC-1"] and updated.applied.len() == 1
  assert intent.field(issue_document(fake, 1)?, "title") is "ABC-1 · P2 · Fix the proof"
  assert seen(fake)?.marks.get("acme/tool#1")? == ["todo", "p2", "claimed"]
  assert stored(fake, 1)? == claim_before

  let other_label: intent.Object = {labels: ["help wanted"]}
  assert github.send(fake, "POST", "repos/acme/tool/issues/1/labels", other_label)?.problem == null
  let before_priority_change = mirror_writes(fake)?
  let _ = publish_todo(fake, root, todo_text.replace("P2", with: "P1"))?
  let changed_priority = mirror(fake, catalog, true)?
  assert changed_priority.failed.is_empty()
  assert changed_priority.update == ["ABC-1"] and changed_priority.relabel == ["ABC-1"]
  assert changed_priority.unchanged.is_empty()
  assert intent.field(issue_document(fake, 1)?, "title") is "ABC-1 · P1 · Fix `it`!"
  assert seen(fake)?.marks.get("acme/tool#1")? == ["todo", "claimed", "help wanted", "p1"]
  assert stored(fake, 1)? == claim_before
  assert mirror_writes(fake)? == [
    @before_priority_change,
    "POST /repos/acme/tool/labels",
    "PATCH /repos/acme/tool/issues/1",
    "POST /repos/acme/tool/issues/1/labels",
    "DELETE /repos/acme/tool/issues/1/labels/p2",
  ]

  let absent = publish_todo(fake, root, empty_todo)?
  control(fake, {statuses: {"PATCH /repos/acme/tool/issues/1": [403]}})
  let stopped = mirror_run(fake, catalog, ["acme/tool", "acme/other"], true)?
  assert stopped.stopped and stopped.repositories[1].skipped != null
  assert stopped.repositories[0].applied == [todo_issues.Applied(action: "record removal", id: "ABC-1", issue: 1)]
  assert intent.field(issue_document(fake, 1)?, "state") is "open"
  let removed = mirror(fake, catalog, true)?
  assert removed.close == ["ABC-1"] and removed.applied.len() == 1
  let closed = issue_document(fake, 1)?
  assert intent.field(closed, "state") is "closed"
  assert intent.field(closed, "state_reason") is "completed"
  let notes = [note_body(note) for note in seen(fake)?.notes if absent in note_body(note)]
  assert notes.len() == 1 and "Ticket removed from TODO.md" in notes[0]
  assert mirror(fake, catalog, true)?.applied.is_empty()
  let writes = mirror_writes(fake)?
  let refused = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "acquire", "acme/tool#ABC-1", @claimant])?
  assert refused.code == 1 and "acme/tool#ABC-1 is mirrored by closed issue #1" in refused.stderr
  assert mirror_writes(fake)? == writes

  let _ = publish_todo(fake, root, todo_text.replace("P2", with: "P1"))?
  let came_back = mirror(fake, catalog, true)?
  assert came_back.reopen == ["ABC-1"] and intent.field(issue_document(fake, 1)?, "state") is "open"
  let release = cli_run(entry, port, root, ctx.xsh_bin, ["claim", "release", "acme/tool#ABC-1", @claimant])?
  assert release.code == 0 and seen(fake)?.marks.get("acme/tool#1")? == ["todo", "help wanted", "p1"], release.stderr
}

pure mirror_seed(number: Int, id: Str, association: Str) -> intent.Object {
  {
    number,
    title: "seed",
    body: f"<!-- fleet-todo: {id} -->",
    author_association: association,
    user: {login: "somebody"},
    labels: ["todo"],
    state: "open",
  }
}

test todo_sync_refuses_duplicate_markers_across_pages_and_ignores_untrusted_issues { |ctx|
  guard let _ = process.which("todo") else { return test.skip("needs the owned todo CLI") }
  let root = test.temp_dir(ctx, name: "todo-identity")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let catalog = todo_checkout(root)?
  let _ = publish_todo(fake, root, todo_text)?
  control(
    fake,
    {
      page: 1,
      issues: {
        "acme/tool#20": mirror_seed(20, "ABC-1", "OWNER"),
        "acme/tool#21": mirror_seed(21, "ABC-1", "COLLABORATOR"),
        "acme/tool#30": mirror_seed(30, "ABC-1", "CONTRIBUTOR"),
      },
    },
  )
  let rejected = mirror(fake, catalog, true)?
  assert rejected.failed.len() == 1 and "duplicate fleet-todo" in rejected.failed[0]
  assert "#20" in rejected.failed[0] and "#21" in rejected.failed[0] and ! ("#30" in rejected.failed[0])
  assert mirror_writes(fake)?.is_empty()
  assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1") is Err(_)
  control(
    fake,
    {
      issues: {
        "acme/tool#20": mirror_seed(20, "ABC-1", "NONE"),
        "acme/tool#21": mirror_seed(21, "ABC-1", "NONE"),
      },
    },
  )
  let planned = mirror(fake, catalog, false)?
  assert planned.create == ["ABC-1"] and planned.close.is_empty() and planned.failed.is_empty()
  assert mirror_writes(fake)?.is_empty()

  control(
    fake,
    {
      changes: {
        repos: [
          {
            full_name: "acme/hidden",
            has_issues: false,
            archived: false,
          },
          {
            full_name: "acme/old",
            has_issues: true,
            archived: true,
          },
        ],
      },
    },
  )
  let skipped = todo_issues.sync(
    fake,
    catalog,
    ["acme/hidden", "acme/old", "acme/catalog-old"],
    ["acme/catalog-old"],
    false,
    [],
    false,
  )?
  assert [report.skipped ?? "" for report in skipped.repositories] == ["issues disabled", "archived", "archived"]
  assert mirror_writes(fake)?.is_empty()
}

test todo_sync_fails_closed_on_invalid_backlog_and_retries_rate_limited_writes { |ctx|
  guard let _ = process.which("todo") else { return test.skip("needs the owned todo CLI") }
  let root = test.temp_dir(ctx, name: "todo-failures")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let catalog = todo_checkout(root)?
  let _ = publish_todo(fake, root, todo_text.replace("- **Fix with:** test-audit\n", with: ""))?
  control(fake, {issues: {"acme/tool#9": mirror_seed(9, "ABC-2", "MEMBER")}})
  let invalid = mirror(fake, catalog, true)?
  assert invalid.failed.len() == 1 and "missing fields or invalid effort" in invalid.failed[0]
  assert invalid.close.is_empty() and mirror_writes(fake)?.is_empty()
  assert intent.field(issue_document(fake, 9)?, "state") is "open"

  let bad_priority = todo_text.replace("Next: 2", with: "Next: 3").replace("ABC-1 · P2", with: "ABC-2 · P9")
  let _ = publish_todo(fake, root, bad_priority)?
  let rejected = mirror(fake, catalog, true)?
  assert rejected.failed.len() == 1
  assert rejected.create.is_empty() and rejected.update.is_empty() and rejected.relabel.is_empty()
  assert rejected.close.is_empty() and mirror_writes(fake)?.is_empty()
  assert intent.field(issue_document(fake, 9)?, "state") is "open"

  let _ = fixture_git(fp"{root}/tool", ["rm", "TODO.md"])?
  let _ = fixture_git(fp"{root}/tool", ["commit", "-m", "remove backlog"])?
  let _ = publish_head(fake, fp"{root}/tool")?
  let missing = mirror(fake, catalog, true)?
  assert missing.failed.is_empty() and missing.skipped == "no TODO.md"
  assert missing.close.is_empty() and mirror_writes(fake)?.is_empty()

  let _ = publish_todo(fake, root, todo_text)?
  control(fake, {statuses: {"POST /repos/acme/tool/issues": [429]}})
  let before = time.now()
  let applied = mirror({...fake, write_gap: 300ms}, catalog, true)?
  assert applied.failed.is_empty() and applied.create == ["ABC-1"] and applied.close == ["ABC-2"]
  let writes = mirror_writes(fake)?
  assert writes == [
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/issues",
    "POST /repos/acme/tool/issues",
    "POST /repos/acme/tool/issues/9/comments",
    "PATCH /repos/acme/tool/issues/9",
  ]
  # The refused write waits the gap again before its retry, although GitHub asked for no wait.
  assert time.now() - before >= 6 * 300
}

test todo_sync_reuses_mixed_case_labels_and_preserves_foreign_prefix_issues { |ctx|
  guard let _ = process.which("todo") else { return test.skip("needs the owned todo CLI") }
  let root = test.temp_dir(ctx, name: "todo-label-prefix")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let catalog = todo_checkout(root)?
  let _ = publish_todo(fake, root, todo_text.replace("P2", with: "P1"))?
  let label: intent.Object = {name: "ToDo", color: "ededed"}
  assert github.send(fake, "POST", "repos/acme/tool/labels", label)?.problem == null
  let priority: intent.Object = {name: "P1", color: "d93f0b"}
  assert github.send(fake, "POST", "repos/acme/tool/labels", priority)?.problem == null
  control(fake, {issues: {"acme/tool#20": mirror_seed(20, "ABCD-1", "OWNER")}})
  let applied = mirror(fake, catalog, true)?
  assert applied.failed == ["ABCD-1: fleet-todo marker is outside backlog Prefix ABC"]
  assert applied.create == ["ABC-1"] and applied.close.is_empty()
  assert intent.field(issue_document(fake, 20)?, "state") is "open"
  assert seen(fake)?.marks.get("acme/tool#21")? == ["ToDo", "P1"]
  let writes = [
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/issues",
  ]
  assert mirror_writes(fake)? == writes
  let foreign = todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABCD-1")
  assert foreign is Err(_)
  if let Err(problem) = foreign {
    assert "outside backlog Prefix ABC" in problem.message
  }

  assert todo_issues.resolve(fake, Ok(catalog), "acme/tool", "ABC-1")? == issue(21)
  assert todo_issues.resolve(fake, api.load_catalog(fp"{root}/missing.toml"), "acme/tool", "ABC-1")? == issue(21)
  let repeated = mirror(fake, catalog, true)?
  assert repeated.unchanged == ["ABC-1"] and repeated.relabel.is_empty() and repeated.applied.is_empty()
  assert mirror_writes(fake)? == writes
}

test todo_sync_finds_its_own_new_mirror_while_the_issue_list_lags { |ctx|
  guard let _ = process.which("todo") else { return test.skip("needs the owned todo CLI") }
  let root = test.temp_dir(ctx, name: "todo-lag")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let catalog = todo_checkout(root)?
  let _ = publish_todo(fake, root, todo_text)?
  control(fake, {list_lag: true})
  let applied = mirror(fake, catalog, true)?
  assert applied.create == ["ABC-1"] and applied.failed.is_empty()
  let rerun = mirror(fake, catalog, true)?
  assert rerun.create.is_empty() and rerun.unchanged == ["ABC-1"]
  assert [line for line in mirror_writes(fake)? if line == "POST /repos/acme/tool/issues"].len() == 1

  cached_file(root, fake, "fleet-todo-created.json")?.remove()
  assert mirror(fake, catalog, false)?.create == ["ABC-1"]
}

test todo_sync_all_skips_absent_backlogs_repositories_and_checkouts { |ctx|
  let root = test.temp_dir(ctx, name: "todo-all")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let _ = todo_checkout(root)?
  let _ = fixture_git(fp"{root}/tool", ["commit", "--allow-empty", "-m", "No backlog"])?
  let _ = publish_head(fake, fp"{root}/tool")?
  control(
    fake,
    {
      statuses: {"GET /repos/acme/gone": [404, 404]},
      changes: {repos: [{full_name: "acme/old", archived: true}]},
    },
  )
  let catalog = fp"{root}/catalog.toml"
  let contents = f"version = 4\n[workspace]\nroot = \"{root}\"\npersonal_owner = \"acme\"\n[repos.acme]\n"
    + "tool = [\"tool\"]\nold = [\"tool\"]\ngone = [\"tool\"]\nfrozen = [\"tool\"]\nunassigned = [\"tool\"]\n"
  let policies = "[policy.\"acme/tool\"]\nstanding = \"unclassified\"\ntier = 1\n[policy.\"acme/old\"]\nstanding = \"unclassified\"\ntier = 1\n[policy.\"acme/gone\"]\nstanding = \"unclassified\"\ntier = 1\n[policy.\"acme/frozen\"]\nstanding = \"unclassified\"\ntier = 3\n"
  catalog.write_atomic(contents + policies)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let args = ["todo", "sync", "--all", "--catalog", f"{catalog}", "--json"]
  let skipped = cli_run(entry, port, root, ctx.xsh_bin, args)?
  assert skipped.code == 0, skipped.stdout + skipped.stderr
  let report = codec.decode("json", skipped.stdout)?.require(intent.Object)?
  let rows = intent.field(report, "repositories").require(List[todo_issues.Report])?
  let expected: Map[Str, Str?] = {
    "acme/tool": "no TODO.md",
    "acme/old": "archived",
    "acme/gone": github.inaccessible,
  }
  assert {row.repository: row.skipped for row in rows} == expected
  assert [line for line in seen(fake)?.log if "/repos/acme/frozen" in line or "/repos/acme/unassigned" in line].is_empty()
  assert [row.repository for row in rows if row.create_labels == ["claimed"]] == ["acme/tool"]

  catalog.write_atomic(contents + "missing = [\"tool\"]\n" + policies + "[policy.\"acme/missing\"]\nstanding = \"unclassified\"\ntier = 1\n")
  let absent = cli_run(entry, port, root, ctx.xsh_bin, args)?
  assert absent.code == 0, absent.stdout + absent.stderr
  let listed = codec.decode("json", absent.stdout)?.require(intent.Object)?
  let missing = [
    row.skipped
    for row in intent.field(listed, "repositories").require(List[todo_issues.Report])?
    if row.repository == "acme/missing"
  ]
  let reason: Str? = f"no local checkout at {root}/missing"
  assert missing == [reason]
  assert mirror_writes(fake)?.is_empty()
}

test todo_sync_claim_label_only_provisions_managed_repositories_without_mirroring { |ctx|
  let root = test.temp_dir(ctx, name: "claim-label")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let catalog = fp"{root}/catalog.toml"
  catalog.write_atomic(
    f"version = 4\n[workspace]\nroot = \"{root}\"\npersonal_owner = \"acme\"\n[repos.acme]\n"
      + "tool = [\"tool\"]\nold = [\"tool\"]\nignored = [\"IGNORE\"]\npending = []\n"
      + "[policy.\"acme/tool\"]\nstanding = \"unclassified\"\ntier = 1\n[policy.\"acme/old\"]\nstanding = \"unclassified\"\ntier = 1\n",
  )
  control(fake, {changes: {repos: [
    {full_name: "acme/old", archived: true, has_issues: true},
    {full_name: "acme/tool", archived: false, has_issues: false},
  ]}})
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let args = ["todo", "sync", "--claim-label-only", "--catalog", f"{catalog}"]
  let refused = cli_run(entry, port, root, ctx.xsh_bin, [@args, "--repo", "acme/ignored", "--apply"])?
  assert refused.code == 1 and "not a managed" in refused.stderr, refused.stderr
  assert seen(fake)?.log.is_empty()
  let dry = cli_run(entry, port, root, ctx.xsh_bin, [@args, "--all", "--json"])?
  assert dry.code == 0, dry.stdout + dry.stderr
  let report = codec.decode("json", dry.stdout)?.require(intent.Object)?
  let rows = intent.field(report, "repositories").require(List[todo_issues.Report])?
  assert [row.repository for row in rows] == ["acme/old", "acme/tool"]
  assert rows[0].skipped == "archived" and rows[1].create_labels == ["claimed"]
  assert mirror_writes(fake)?.is_empty()
  let apply = [@args, "--all", "--apply"]
  control(fake, {statuses: {"GET /repos/acme/tool/labels/claimed": [404]}})
  let unconfirmed = cli_run(entry, port, root, ctx.xsh_bin, apply)?
  assert unconfirmed.code == 1 and ! ("applied create claimed" in unconfirmed.stdout), unconfirmed.stdout
  let repeated = cli_run(entry, port, root, ctx.xsh_bin, apply)?
  assert repeated.code == 0 and ! ("create labels" in repeated.stdout), repeated.stdout + repeated.stderr
  assert mirror_writes(fake)? == ["POST /repos/acme/tool/labels"]
  assert [line for line in seen(fake)?.log if "/issues" in line or "/git/" in line].is_empty()
  let expanded = catalog.read_text()?.replace("pending = []\n", with: "pending = []\nother = [\"tool\"]\n")
  catalog.write_atomic(expanded + "[policy.\"acme/other\"]\nstanding = \"unclassified\"\ntier = 1\n")
  let mixed: intent.Object = {name: "Claimed", color: "ededed"}
  assert github.send(fake, "POST", "repos/acme/other/labels", mixed)?.problem == null
  let before = mirror_writes(fake)?
  let reused = cli_run(entry, port, root, ctx.xsh_bin, apply)?
  assert reused.code == 0 and mirror_writes(fake)? == before, reused.stdout + reused.stderr
}

test todo_sync_apply_rejects_concurrent_runs_and_releases_the_lock { |ctx|
  guard let _ = process.which("todo") else { return test.skip("needs the owned todo CLI") }
  let root = test.temp_dir(ctx, name: "todo-lock")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let _ = todo_checkout(root)?
  let _ = publish_todo(fake, root, todo_text)?
  let catalog = fp"{root}/catalog.toml"
  catalog.write_atomic(
    f"version = 4\n[workspace]\nroot = \"{root}\"\npersonal_owner = \"acme\"\n[repos.acme]\ntool = [\"tool\"]\n[policy.\"acme/tool\"]\nstanding = \"unclassified\"\ntier = 1\n",
  )
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let args = ["todo", "sync", "--repo", "acme/tool", "--catalog", f"{catalog}"]
  let location = cached_file(root, fake, "fleet-todo-sync.lock")?
  location.parent().mkdir()
  let lock = fs.lock(location)?
  let refused = cli_run(entry, port, root, ctx.xsh_bin, [@args, "--apply"])?
  assert refused.code == 1 and "cannot take fleet todo sync apply lock" in refused.stderr
  assert seen(fake)?.log.is_empty()
  let dry = cli_run(entry, port, root, ctx.xsh_bin, args)?
  assert dry.code == 0 and "create 1  ABC-1" in dry.stdout
  assert mirror_writes(fake)?.is_empty()
  fs.unlock(lock)

  let before = time.now()
  let first = cli_run(entry, port, root, ctx.xsh_bin, [@args, "--apply"])?
  assert first.code == 0 and "applied create ABC-1 #1" in first.stdout
  # The command itself leaves a second before each of its four writes.
  assert time.now() - before >= 4000
  let second = cli_run(entry, port, root, ctx.xsh_bin, [@args, "--apply"])?
  assert second.code == 0 and "unchanged 1  ABC-1" in second.stdout
  assert mirror_writes(fake)? == [
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/labels",
    "POST /repos/acme/tool/issues",
  ]
}

test migrate_gives_up_a_rewritten_v1_claim_when_a_v2_claim_landed_first { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let sha = "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5"
  control(fake, {legacy: [legacy_row("acme/tool", .Issue, 7, sha, alice, .Held, now - 600, 6)?]})
  let old_body: intent.Object = {body: "<!-- stuff-fleet-claim v1 -->\n**Claimed** by old mirror\n"}
  let _ = github.send(fake, "POST", "repos/acme/tool/issues/7/comments", old_body)?
  control(fake, {post_on_patch: claim_body(7, bob, now, now + hour)?})
  let plan = claims.plan_migration(fake, ["acme/tool"])?
  let migrated = claims.run_migration(fake, plan, now, false)?
  assert "claim conflict with" in migrated.errors.get("acme/tool#7")?
  assert seen(fake)?.refs.get("acme/tool heads/claims/issue/7")? == sha
  assert note_ids(fake, 7)? == [1, 2]
  assert stored(fake, 7)?.claimant == bob
}

test migrate_rerun_carries_a_renewed_ref_expiry_into_the_v2_comment { |ctx|
  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  control(
    fake,
    {legacy: [legacy_row("acme/tool", .Issue, 7, "e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5e5", alice, .Held, now - 600, 6)?]},
  )
  let earlier: intent.Object = {body: claim_body(7, alice, now - 600, now + hour)?}
  let _ = github.send(fake, "POST", "repos/acme/tool/issues/7/comments", earlier)?
  let plan = claims.plan_migration(fake, ["acme/tool"])?
  let migrated = claims.run_migration(fake, plan, now, false)?
  assert migrated.errors.is_empty()
  assert seen(fake)?.refs.is_empty()
  assert note_ids(fake, 7)? == [1]
  let kept = stored(fake, 7)?
  assert kept.claimant == alice
  assert kept.expires_at == claims.stamp(now - 600 + 6 * hour)?
}
