##! A work packet accepts only the reader's own unexpired reservation.

use claims
use work_packet

const now = 1800000000

const me = "agent/coordinator"

proc outcome(
  claimant: Str,
  lasts: Int,
  number = 725,
  state: claims.State = .Held,
  verdict: claims.Verdict = .Yours,
  live = true,
) -> Result[claims.Outcome, Error] {
  let subject = claims.Subject(repository: "laputa-systems/stuff", kind: .Issue, number:)
  let claim = claims.Claim(
    schema: "test",
    target: subject,
    state:,
    claimant:,
    branch: "work",
    summary: null,
    acquired_at: claims.stamp(now - 7300)?,
    renewed_at: claims.stamp(now - 60)?,
    expires_at: claims.stamp(now + lasts)?,
  )
  Ok(claims.Outcome(status: 0, result: verdict, subject:, claim:, live:, mirror_error: null))
}

test a_reservation_must_be_held_unexpired_and_owned {
  let held = work_packet.reservation(outcome(me, 600)?, me, now)?
  assert held["branch"] is "work"
  assert "claimant" not in held
  for refused in [
    outcome(me, 0)?,
    outcome("agent/other", 600)?,
    outcome(me, 600, number: 7)?,
    outcome(me, 600, state: .Released)?,
    outcome(me, 600, live: false)?,
    outcome(me, 600, verdict: .Busy)?,
  ] {
    assert work_packet.reservation(refused, me, now) is Err(_)
  }
}
