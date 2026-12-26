##! Connector operations against loopback GitHub, with native Fleet as a separate client.

use claims
use github
use intent

type Wire = {
  schema: Str, claimant: Str, state: claims.State, branch: Str?, summary: Str?,
  acquired_at: Str, renewed_at: Str, expires_at: Str,
}

type Point = {now: Str, renew: Bool, takeover: Bool}
type Skew = {updated_at: Str, expires_at: Str, effective_expiry: Str}
type User = {login: Str}
type Issue = {number: Int}
type Label = {name: Str}
type Vectors = {
  held: Wire, contender: Str, released_at: Str,
  grace: List[Point],
  skew: Skew,
}

type Row = {id: Int, body: Str, updated_at: Str, author_association: Str, user: User}
type Lease = {id: Int, record: Wire}

const comments = "repos/acme/tool/issues/7/comments"
const labels = "repos/acme/tool/issues/7/labels"
const marker = "<!-- stuff-fleet-claim v2 -->"

proc vectors(ctx: TestContext) -> Result[Vectors] {
  codec.read("json", fp"{ctx.file.parent()}/claim_vectors.json")?.require_exact()
}

proc client(port_file: Path) -> Result[github.Client] {
  for _ in range(500) {
    if port_file.exists() {
      return Ok(github.Client(base: f"http://127.0.0.1:{port_file.read_text()?.trim()}", token: "test-token"))
    }
    time.sleep(20ms)
  }
  fail "fake GitHub did not start"
}

proc configure(api: github.Client, settings: intent.Object) {
  assert github.send(api, "POST", "_fake/control", settings)?.problem == null
}

pure target() -> claims.Target {
  claims.Target("acme/tool", 7)
}

pure lane() -> claims.Lane {
  claims.Lane(branch: null, summary: null)
}

pure body(record: Wire) -> Result[Str] {
  let payload = codec.encode("json", record)?
  Ok(f"{marker}\n\n```json\n{payload}\n```\n")
}

pure released(record: Wire, at: Str) -> Wire {
  var next = record
  next.state = .Released
  next.renewed_at = at
  next.expires_at = at
  next
}

proc list_claims(api: github.Client) -> Result[List[Lease]] {
  let item = github.send(api, "GET", "repos/acme/tool/issues/7")?
  assert item.value.require(Issue)?.number == 7
  let viewer = github.send(api, "GET", "user")?.value.require(User)?.login
  let pages = github.fetch_pages(api, [f"{comments}?per_page=100"])?[0]
  fail pages.problem when pages.problem != null
  let leases: List[Lease] = collect {
    for row in pages.value.require(List[Row])? {
      continue unless row.author_association in ["OWNER", "MEMBER", "COLLABORATOR"] or row.user.login.lower() == viewer.lower()
      continue unless row.body.starts_with(marker)
      let payload = row.body.split("```json\n")[1].split("\n```")[0]
      var record = codec.decode("json", payload)?.require(Wire)?
      assert record.schema == "stuff.fleet.claim.v2"
      let limit = claims.epoch(row.updated_at)? + 86400
      if claims.epoch(record.expires_at)? > limit {
        record.expires_at = claims.stamp(limit)?
      }

      yield Lease(row.id, record)
    }
  }
  Ok(leases |> sort-by .id)
}

proc winner(api: github.Client, now: Int) -> Result[Lease?] {
  for lease in list_claims(api)? {
    return Ok(lease) when lease.record.state == .Held and now < claims.epoch(lease.record.expires_at)? + 300
  }
  Ok(null)
}

proc post(api: github.Client, record: Wire) -> Result[Int] {
  let payload: intent.Object = {body: body(record)?}
  let reply = github.send(api, "POST", comments, payload)?
  fail reply.problem when reply.problem != null
  Ok(reply.value.require(Row)?.id)
}

proc edit(api: github.Client, id: Int, record: Wire) {
  let payload: intent.Object = {body: body(record)?}
  let reply = github.send(api, "PATCH", f"repos/acme/tool/issues/comments/{id}", payload)?
  assert reply.value.require(Row)?.body == body(record)?
}

proc confirmed(api: github.Client, expected: Lease, now: Int) -> Result[Bool] {
  guard let first = winner(api, now)? else { return Ok(false) }
  return Ok(false) unless first == expected
  Ok(winner(api, now)? == expected)
}

test two_free_reads_then_two_posts_leave_only_the_lower_id_live { |ctx|
  let v = vectors(ctx)?
  let now = claims.epoch(v.held.acquired_at)?
  var rival = v.held
  rival.claimant = v.contender
  for native in [false, true] {
    let root = test.temp_dir(ctx, name: f"race-{native}")?
    let port_file = fp"{root}/port"
    let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    let api = client(port_file)?
    assert winner(api, now)? == null
    if native {
      assert claims.acquire(api, target(), v.held.claimant, 3600, lane(), now)?.result == .Acquired
    } else {
      assert winner(api, now)? == null
      assert post(api, v.held)? == 1
    }

    let id = post(api, rival)?
    assert id == 2
    let both = list_claims(api)?
    assert [lease.id for lease in both] == [1, 2]
    guard let first = winner(api, now)? else { fail "no winner" }
    assert first.id == 1 and first.record.claimant == v.held.claimant
    assert confirmed(api, both[0], now)?
    assert ! confirmed(api, both[1], now)?
    assert claims.show(api, target(), rival.claimant, now)?.result == .Busy
    edit(api, id, released(rival, v.released_at))
    assert winner(api, now)? == first
    assert list_claims(api)?[1].record.state == .Released
    if ! native {
      let payload: intent.Object = {labels: ["claimed"]}
      assert github.send(api, "POST", labels, payload)?.problem == null
      assert github.send(api, "GET", labels)?.value.require(List[Label])? == [Label("claimed")]
      edit(api, first.id, released(first.record, v.released_at))
      assert winner(api, now)? == null
      assert github.send(api, "DELETE", f"{labels}/claimed")?.problem == null
      assert claims.show(api, target(), null, now)?.result == .GaveUp
      assert claims.renew(api, target(), v.held.claimant, 3600, lane(), now)?.result == .NotHolder
    }
  }
}

test a_lost_post_is_recovered_by_identity_and_an_overwritten_renewal_fails_confirmation { |ctx|
  let v = vectors(ctx)?
  let now = claims.epoch(v.held.acquired_at)?
  let root = test.temp_dir(ctx, name: "recovery")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let api = client(port_file)?
  configure(api, {drop_post_reply: true})
  assert post(api, v.held) is Err(_)
  guard let recovered = winner(api, now)? else { fail "missing accepted post" }
  assert recovered.record == v.held and recovered.id == 1
  assert confirmed(api, recovered, now)?
  assert claims.acquire(api, target(), v.contender, 3600, lane(), now)?.result == .Busy
  assert claims.acquire(api, target(), v.held.claimant, 3600, lane(), now + 1)?.result == .Renewed
  let rows = list_claims(api)?
  assert rows.len() == 1 and rows[0].id == recovered.id
  assert rows[0].record.acquired_at == v.held.acquired_at and rows[0].record.branch == v.held.branch
  var desired = rows[0].record
  desired.renewed_at = claims.stamp(now + 60)?
  desired.expires_at = claims.stamp(now + 3660)?
  configure(api, {replace_on_patch: body(rows[0].record)?})
  edit(api, recovered.id, desired)
  assert ! confirmed(api, Lease(recovered.id, desired), now + 60)?
  guard let actual = winner(api, now + 60)? else { fail "missing original lease" }
  assert actual == rows[0] and actual.record != desired
  edit(api, recovered.id, released(rows[0].record, v.released_at))
  assert winner(api, now + 60)? == null
  assert claims.renew(api, target(), v.held.claimant, 3600, lane(), now + 60)?.status == 5
  edit(api, recovered.id, desired)
  assert confirmed(api, Lease(recovered.id, desired), now + 60)?
}

test an_unread_page_cannot_authorize_work_and_edit_time_bounds_skew { |ctx|
  let v = vectors(ctx)?
  let now = claims.epoch(v.held.acquired_at)?
  let root = test.temp_dir(ctx, name: "pagination")?
  let port_file = fp"{root}/port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let api = client(port_file)?
  assert post(api, released(v.held, v.released_at))? == 1
  var ahead = v.held
  ahead.expires_at = v.skew.expires_at
  let seed: intent.Object = {body: body(ahead)?, updated_at: v.skew.updated_at}
  assert github.send(api, "POST", comments, seed)?.status == 201
  configure(api, {page: 1, broken: "page=2"})
  assert winner(api, now) is Err(_)
  assert claims.acquire(api, target(), v.contender, 3600, lane(), now) is Err(_)
  configure(api, {broken: null})
  assert list_claims(api)?.len() == 2
  guard let lease = winner(api, now)? else { fail "missed page two" }
  assert lease.id == 2 and lease.record.expires_at == v.skew.effective_expiry
  guard let held = claims.show(api, target(), v.contender, now)?.claim else { fail "native missed page two" }
  assert held.expires_at == v.skew.effective_expiry
}

test native_and_connector_agree_at_both_grace_boundaries { |ctx|
  let v = vectors(ctx)?
  for point in v.grace {
    let now = claims.epoch(point.now)?
    let root = test.temp_dir(ctx, name: f"grace-{now}")?
    let port_file = fp"{root}/port"
    let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
    defer { server.cancel(signal: "KILL", kill_after: 0ms) }
    let api = client(port_file)?
    assert post(api, v.held)? == 1
    let free = winner(api, now)? == null
    assert free == point.takeover
    assert (now < claims.epoch(v.held.expires_at)? + 150) == point.renew
    let observed = claims.show(api, target(), v.contender, now)?
    assert observed.live != point.takeover
    let renewal = claims.renew(api, target(), v.held.claimant, 3600, lane(), now)?
    let renewed = renewal.result == .Renewed
    assert renewed == point.renew
    let acquired = claims.acquire(api, target(), v.contender, 3600, lane(), now)?
    let taken = acquired.result == .TakenOver
    assert taken == point.takeover
  }
}

test skill_example_round_trips_through_native_release_and_reacquisition { |ctx|
  let checkout = ctx.file.parent().parent().parent()
  let skill = fp"{checkout}/.agents/skills/fleet-claim/SKILL.md".read_text()?
  let example = skill.split("````markdown\n")[1].split("\n````")[0]
  let port_file = ctx.temp_root / "port"
  let server = spawn run ${ctx.xsh_bin} ${fp"{ctx.file.parent()}/claims_fake_github.xsh"} $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  let api = client(port_file)?
  let payload: intent.Object = {body: example}
  assert github.send(api, "POST", comments, payload)?.status == 201
  let now = claims.epoch("2026-12-14T09:00:00Z")?
  guard let first = winner(api, now)? else { fail "connector example did not claim" }
  let name = first.record.claimant
  assert claims.show(api, target(), name, now)?.result == .Yours
  assert post(api, first.record)? == 2
  assert claims.release(api, target(), name, now + 1)?.result == .GaveUp
  let expected = released(first.record, claims.stamp(now + 1)?)
  assert list_claims(api)? == [Lease(1, expected), Lease(2, expected)]
  assert claims.renew(api, target(), name, 3600, lane(), now + 2)?.result == .NotHolder
  assert claims.acquire(api, target(), name, 3600, lane(), now + 3)?.result == .Acquired
  guard let next = winner(api, now + 3)? else { fail "missing new lease" }
  assert next.id == 3 and next.record.acquired_at == claims.stamp(now + 3)?
}
