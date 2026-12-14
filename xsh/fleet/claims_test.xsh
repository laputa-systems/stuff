##! Claim protocol behavior against a loopback GitHub stand-in.

use claims
use github
use intent

const now = 1800000000
const hour = 3600
const day = 86400
const alice = "claude:aaaa:one"
const bob = "codex:bbbb:two"
const carol = "devin:cccc:three"

type Seen = {
  refs: Map[Str, Str],
  commits: Map[Str, intent.Object],
  marks: Map[Str, List[Str]],
  notes: List[intent.Object],
  log: List[Str],
}

pure issue(number: Int) -> claims.Target {
  claims.Target(repository: "acme/tool", number:)
}

pure no_lane() -> claims.Lane {
  claims.Lane(branch: null, summary: null)
}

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

proc recorded(connection: github.Client, key: Str) -> Result[intent.Object] {
  let state = seen(connection)?
  state.commits.get(state.refs.get(key)?)
}

proc stored(connection: github.Client, key: Str) -> Result[claims.Claim] {
  let message = intent.field(recorded(connection, key)?, "message").require(Str)?
  codec.decode("json", message)?.require()
}

proc only_note(connection: github.Client) -> Result[Str] {
  let notes = seen(connection)?.notes
  assert notes.len() == 1, f"expected one comment, found {notes.len()}"
  intent.field(notes[0], "body").require()
}

proc competing(claimant: Str, number: Int, at: Int) -> Result[Str] {
  let claim = claims.Claim(
    schema: claims.schema,
    target: claims.Subject(repository: "acme/tool", kind: .Issue, number:),
    state: .Held,
    claimant:,
    branch: null,
    summary: null,
    acquired_at: claims.stamp(at)?,
    renewed_at: claims.stamp(at)?,
    expires_at: claims.stamp(at + hour)?,
  )
  codec.encode("json", claim)
}

proc acquire(connection: github.Client, number: Int, claimant: Str, at: Int) -> Result[claims.Outcome] {
  claims.acquire(connection, issue(number), claimant, claims.default_lease, no_lane(), at)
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

test acquiring_a_free_target_records_and_mirrors_the_claim { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let lane = claims.Lane(branch: "feat/x", summary: "fix `it`, thanks @someone")
  let outcome = claims.acquire(fake, issue(7), alice, claims.default_lease, lane, now)?
  assert outcome.status == 0 and outcome.result == .Acquired
  assert outcome.mirror_error == null

  let commit = recorded(fake, "acme/tool heads/claims/issue/7")?
  assert intent.field(commit, "tree") == "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
  assert intent.field(commit, "parents").require(List[Str])?.is_empty()
  assert intent.field(intent.object_at(commit, "author")?, "email") == "claims@fleet.invalid"
  let claim = stored(fake, "acme/tool heads/claims/issue/7")?
  assert claim.claimant == alice and claim.state == .Held
  assert claim.acquired_at == claims.stamp(now)?
  assert claim.expires_at == claims.stamp(now + claims.default_lease)?

  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
  let body = only_note(fake)?
  assert body.starts_with("<!-- stuff-fleet-claim v1 -->\n")
  let command = "`fleet claim acquire acme/tool#7 --as NAME`"
  for part in [alice, claim.expires_at, "`feat/x`", "`fix 'it', thanks @someone`", command] {
    assert part in body, part
  }

  let other = claims.show(fake, issue(7), bob, now)?
  assert other.status == 3 and other.result == .Busy
  assert claims.show(fake, issue(7), alice, now)?.result == .Yours
  assert claims.show(fake, issue(8), bob, now)?.result == .Free

  let _ = acquire(fake, 501, bob, now)?
  assert stored(fake, "acme/tool heads/claims/pull/501")?.target.kind == .Pull
  assert acquire(fake, 901, bob, now) is Err(_)
}

test only_the_holder_can_change_a_live_claim { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let key = "acme/tool heads/claims/issue/7"

  let lane = claims.Lane(branch: "feat/x", summary: null)
  let _ = claims.acquire(fake, issue(7), alice, claims.default_lease, lane, now)?
  let first = seen(fake)?.refs.get(key)?

  let contended = acquire(fake, 7, bob, now + 60)?
  assert contended.status == 3 and contended.result == .Busy
  let held = contended.claim.require(claims.Claim)?
  assert held.claimant == alice
  assert claims.renew(fake, issue(7), bob, hour, no_lane(), now + 60)?.status == 3
  assert claims.release(fake, issue(7), bob, now + 60)?.status == 3
  assert seen(fake)?.refs.get(key)? == first

  let renewed = claims.renew(fake, issue(7), alice, hour, no_lane(), now + 60)?
  assert renewed.status == 0 and renewed.result == .Renewed
  let claim = stored(fake, key)?
  assert claim.acquired_at == claims.stamp(now)?
  assert claim.expires_at == claims.stamp(now + 60 + hour)?
  assert claim.branch == "feat/x"
  assert intent.field(recorded(fake, key)?, "parents").require(List[Str])? == [first]
  assert claim.expires_at in only_note(fake)?

  let again = claims.acquire(fake, issue(7), alice, 2 * hour, no_lane(), now + 120)?
  assert again.result == .Renewed
  assert stored(fake, key)?.acquired_at == claims.stamp(now)?
}

test release_frees_the_target_and_clears_the_label { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)
  let key = "acme/tool heads/claims/issue/7"

  let _ = acquire(fake, 7, alice, now)?
  let released = claims.release(fake, issue(7), alice, now + 60)?
  assert released.status == 0 and released.result == .GaveUp
  assert stored(fake, key)?.state == .Released
  assert seen(fake)?.marks.get("acme/tool#7")?.is_empty()
  assert "**Released**" in only_note(fake)?

  assert claims.release(fake, issue(7), alice, now + 70)?.status == 0
  let after = claims.renew(fake, issue(7), alice, hour, no_lane(), now + 80)?
  assert after.status == 5 and after.result == .NotHolder
  assert claims.release(fake, issue(7), bob, now + 80)?.status == 5
  assert claims.release(fake, issue(8), bob, now + 80)?.status == 5

  let next = acquire(fake, 7, bob, now + 90)?
  assert next.status == 0 and next.result == .Acquired
  assert bob in only_note(fake)?
  assert seen(fake)?.marks.get("acme/tool#7")? == ["claimed"]
}

test an_expired_claim_can_be_taken_over_only_after_the_grace { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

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
  assert stored(fake, "acme/tool heads/claims/issue/7")?.claimant == bob
  assert claims.renew(fake, issue(7), alice, hour, no_lane(), dead + 1)?.status == 3
  assert claims.release(fake, issue(7), alice, dead + 1)?.status == 3

  let _ = acquire(fake, 8, alice, now)?
  let late = claims.renew(fake, issue(8), alice, hour, no_lane(), dead + 1)?
  assert late.status == 0 and late.result == .Renewed
}

test a_renamed_repository_keeps_its_claims { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  # A claim written while the repository still had its old name.
  let claim = claims.Claim(
    schema: claims.schema,
    target: claims.Subject("acme/old-name", .Issue, 7),
    state: .Held,
    claimant: alice,
    branch: null,
    summary: null,
    acquired_at: claims.stamp(now)?,
    renewed_at: claims.stamp(now)?,
    expires_at: claims.stamp(now + hour)?,
  )
  let body: intent.Object = {message: codec.encode("json", claim)?, tree: "t", parents: [], author: {name: "x"}}
  let written = github.send(fake, "POST", "repos/acme/tool/git/commits", body)?
  let sha: Str = intent.field(written.value.require()?, "sha").require()?
  let reference: intent.Object = {ref: "refs/heads/claims/issue/7", sha}
  assert github.send(fake, "POST", "repos/acme/tool/git/refs", reference)?.problem == null

  assert acquire(fake, 7, bob, now + 60)?.status == 3
  let renewed = claims.renew(fake, issue(7), alice, hour, no_lane(), now + 60)?
  assert renewed.status == 0 and renewed.mirror_error == null
  assert stored(fake, "acme/tool heads/claims/issue/7")?.target.repository == "acme/tool"
}

test a_writer_that_lost_the_race_changes_nothing { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  control(fake, {competitor: competing(carol, 1, now)?})
  let created = acquire(fake, 1, alice, now)?
  assert created.status == 4 and created.result == .LostRace
  assert created.claim.require(claims.Claim)?.claimant == carol
  assert stored(fake, "acme/tool heads/claims/issue/1")?.claimant == carol
  assert seen(fake)?.notes.is_empty()

  let _ = acquire(fake, 2, alice, now)?
  let notes = only_note(fake)?
  control(fake, {competitor: competing(carol, 2, now + 100)?})
  let renewal = claims.renew(fake, issue(2), alice, hour, no_lane(), now + 100)?
  assert renewal.status == 4
  assert stored(fake, "acme/tool heads/claims/issue/2")?.claimant == carol
  assert only_note(fake)? == notes

  control(fake, {competitor: competing(carol, 2, now + 2 * day)?})
  let takeover = acquire(fake, 2, bob, now + 2 * day)?
  assert takeover.status == 4 and takeover.claim.require(claims.Claim)?.claimant == carol

  let _ = acquire(fake, 3, alice, now)?
  control(fake, {competitor: competing(carol, 3, now + 100)?})
  assert claims.release(fake, issue(3), alice, now + 100)?.status == 4
  assert stored(fake, "acme/tool heads/claims/issue/3")?.state == .Held
}

test a_failed_mirror_or_an_unreadable_claim_never_frees_a_target { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  control(fake, {broken: "/labels"})
  let outcome = acquire(fake, 7, alice, now)?
  assert outcome.status == 0 and outcome.mirror_error != null
  assert claims.show(fake, issue(7), bob, now)?.status == 3

  let foreign: intent.Object = {message: "not a claim", tree: "t", parents: [], author: {name: "x"}}
  let commit = github.send(fake, "POST", "repos/acme/tool/git/commits", foreign)?
  let sha: Str = intent.field(commit.value.require()?, "sha").require()?
  let reference: intent.Object = {ref: "refs/heads/claims/issue/9", sha}
  assert github.send(fake, "POST", "repos/acme/tool/git/refs", reference)?.problem == null
  assert acquire(fake, 9, bob, now + 2 * day) is Err(_)
  assert seen(fake)?.refs.get("acme/tool heads/claims/issue/9")? == sha

  let listing = claims.list(fake, ["acme/tool"])?
  assert [tip.claim.target.number for tip in listing.tips] == [7]
  assert listing.errors.keys() == ["acme/tool#9"]
}

test gc_deletes_dead_claims_and_marks_expired_ones { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let _ = acquire(fake, 1, alice, now)?
  let _ = claims.release(fake, issue(1), alice, now)?
  let _ = acquire(fake, 2, alice, now)?
  let _ = acquire(fake, 3, alice, now - 7 * hour)?
  let _ = acquire(fake, 4, alice, now - 3 * day)?

  let listing = claims.list(fake, ["acme/tool", "acme/empty"])?
  assert listing.errors.is_empty()
  assert listing.tips.len() == 4
  let outcomes = claims.gc(fake, listing.tips, now)?.outcomes
  let summary = [f"{outcome.subject.number} {outcome.result}" for outcome in outcomes] |> sort |> collect()
  assert summary == ["1 collected", "3 expired", "4 collected"]

  let state = seen(fake)?
  assert state.refs.keys() == ["acme/tool heads/claims/issue/2", "acme/tool heads/claims/issue/3"]
  assert state.marks.get("acme/tool#2")? == ["claimed"]
  for number in [1, 3, 4] {
    assert state.marks.get(f"acme/tool#{number}")?.is_empty(), f"label left on {number}"
  }

  let bodies = {
    [intent.field(note, "number").require(Str)?]: intent.field(note, "body").require(Str)?
    for note in state.notes
  }
  assert "**Released**" in bodies.get("1")?
  assert "**Claimed**" in bodies.get("2")?
  assert "**Claim expired.**" in bodies.get("3")?
  assert "**Claim expired.**" in bodies.get("4")?

  let edits = [line for line in state.log if line.starts_with("PATCH /repos/acme/tool/issues/comments/")]
  let _ = claims.gc(fake, claims.list(fake, ["acme/tool"])?.tips, now)?
  let later = seen(fake)?.log
  assert [line for line in later if line.starts_with("PATCH /repos/acme/tool/issues/comments/")] == edits

  assert acquire(fake, 1, bob, now)?.result == .Acquired
}

test gc_keeps_a_ref_whose_mirror_or_delete_failed_and_finishes_the_others { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  for number in [1, 2] {
    let _ = acquire(fake, number, alice, now)?
    let _ = claims.release(fake, issue(number), alice, now)?
  }

  let listing = claims.list(fake, ["acme/tool"])?
  control(fake, {broken: "issues/1/labels"})
  let sweep = claims.gc(fake, listing.tips, now)?
  assert [outcome.subject.number for outcome in sweep.outcomes] == [2]
  assert sweep.errors.keys() == ["acme/tool#1"]
  assert seen(fake)?.refs.keys() == ["acme/tool heads/claims/issue/1"]

  # Without GraphQL there is no conditional delete, so the ref stays.
  control(fake, {broken: "graphql"})
  let refused = claims.gc(fake, claims.list(fake, ["acme/tool"])?.tips, now)?
  assert refused.outcomes.is_empty() and refused.errors.keys() == ["acme/tool#1"]
  assert seen(fake)?.refs.keys() == ["acme/tool heads/claims/issue/1"]
}

test list_and_gc_read_every_page_of_claims { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  for number in [1, 2, 3, 4, 5] {
    let _ = acquire(fake, number, alice, now)?
    let _ = claims.release(fake, issue(number), alice, now)?
  }

  control(fake, {page: 2})
  let listing = claims.list(fake, ["acme/tool", "acme/empty"])?
  assert listing.errors.is_empty()
  assert [tip.claim.target.number for tip in listing.tips] == [1, 2, 3, 4, 5]
  assert [line for line in seen(fake)?.log if "matching-refs" in line and "page=3" in line].len() == 1
  assert claims.gc(fake, listing.tips, now)?.outcomes.len() == 5
  assert seen(fake)?.refs.is_empty()
}

test gc_keeps_a_claim_taken_over_while_it_ran { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let fake = client_for(await_port(port_file)?)

  let _ = acquire(fake, 1, alice, now)?
  let _ = claims.release(fake, issue(1), alice, now)?
  let listing = claims.list(fake, ["acme/tool"])?
  control(fake, {competitor: competing(carol, 1, now)?})
  let outcomes = claims.gc(fake, listing.tips, now)?.outcomes
  let lost: List[claims.Verdict] = [.LostRace]
  assert [outcome.result for outcome in outcomes] == lost
  assert stored(fake, "acme/tool heads/claims/issue/1")?.claimant == carol
  # gc asked to delete, and the compare-and-swap refused.
  assert "POST /graphql" in seen(fake)?.log
}

test two_concurrent_cli_acquires_have_exactly_one_winner { |ctx|
  guard can_serve() else {
    return test.skip("needs Linux sockets for the fake GitHub")
  }

  let root = test.temp_dir(ctx, name: "claims")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let port = await_port(port_file)?
  let fake = client_for(port)
  let entry = fp"{ctx.file.parent()}/cli.xsh"
  let overlay = {
    GITHUB_API_URL: f"http://127.0.0.1:{port}",
    GH_TOKEN: "test-token",
    XDG_STATE_HOME: f"{root}/state",
    CLAUDE_CODE_SESSION_ID: "session-the-subagents-share",
    FLEET_CLAIMANT: alice,
  }
  env (overlay) {
    control(fake, {barrier: 2})
    let racers = [alice, bob] |> par-map(jobs: 2) { |claimant|
      let ran = run.capture --text --timeout=60s ${ctx.xsh_bin} $entry claim acquire "acme/tool#7" --as $claimant --json
      {claimant, code: ran.status.exit_code()?, stdout: ran.stdout, stderr: ran.stderr}
    }
    let codes = [racer.code for racer in racers] |> sort |> collect()
    assert codes == [0, 4], codec.encode("json", racers)?
    let winner = [racer.claimant for racer in racers if racer.code == 0][0]
    let loser = [racer.claimant for racer in racers if racer.code == 4][0]
    for racer in racers {
      let body = codec.decode("json", racer.stdout)?.require(intent.Object)?
      assert intent.field(intent.object_at(body, "claim")?, "claimant") == winner
    }

    assert stored(fake, "acme/tool heads/claims/issue/7")?.claimant == winner
    assert seen(fake)?.notes.len() == 1

    let held = run.capture --text ${ctx.xsh_bin} $entry claim acquire "acme/tool#7" --as $loser
    assert held.status.exit_code()? == 3
    assert winner in held.stdout
    let denied = run.capture --text ${ctx.xsh_bin} $entry claim release "acme/tool#7" --as $loser
    assert denied.status.exit_code()? == 3
    # No name is taken from the environment, which subagents inherit.
    for command in ["acquire", "renew", "release"] {
      let unnamed = run.capture --text ${ctx.xsh_bin} $entry claim $command "acme/tool#7"
      assert unnamed.status.exit_code()? == 2 and "--as" in unnamed.stderr, command
    }

    let watched = run.capture --text ${ctx.xsh_bin} $entry claim show "acme/tool#7"
    assert watched.status.exit_code()? == 3
    let fresh = run.text ${ctx.xsh_bin} $entry claim name
    assert claims.claimant_name(fresh.trim())? == fresh.trim()
    let renewed = run.text ${ctx.xsh_bin} $entry claim renew "acme/tool#7" --as $winner --lease 1h
    assert renewed.starts_with("renewed acme/tool#7: ")
    let released = run.text ${ctx.xsh_bin} $entry claim release "acme/tool#7" --as $winner
    assert released.trim() == "acme/tool#7 is released"
    let shown = run.text ${ctx.xsh_bin} $entry claim show "acme/tool#7"
    assert shown.trim() == "acme/tool#7 is released"
    let gone = run.capture --text ${ctx.xsh_bin} $entry claim renew "acme/tool#7" --as $loser
    assert gone.status.exit_code()? == 5
    let collected = run.text ${ctx.xsh_bin} $entry claim gc acme/tool
    assert collected.trim() == "collected the claim on acme/tool#7"
    let listed = run.text ${ctx.xsh_bin} $entry claim list acme/tool
    assert listed.trim() == "no claims"
    let usage = run.capture --text ${ctx.xsh_bin} $entry claim acquire "acme/tool#7" --as $winner --lease 25h
    assert usage.status.exit_code()? == 2
    let misnamed = run.capture --text ${ctx.xsh_bin} $entry claim list not-a-repository
    assert misnamed.status.exit_code()? == 2
  }?
}
