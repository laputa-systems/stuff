##! Classify read-only merge queue evidence for a specific pull request head.
## Request history must be retained by the caller across observations.
export enum Request: Str { Unattempted = "unattempted", Ambiguous = "ambiguous", Accepted = "accepted", Seen = "seen" }
## The pull request state is separate from a merge group's checks.
export enum Pull: Str { Open = "open", PullMerged = "merged", PullClosed = "closed" }
## The queue entry state reported by the provider.
export enum EntryState: Str { Waiting = "queued", Building = "building" }
## Aggregate required checks for the stated combined commit.
export enum Checks: Str { Pending = "pending", Passed = "passed", ChecksFailed = "failed" }
## An outcome never treats a successful group as proof of merge.
export enum Outcome: Str {
  Submit = "submit", Observe = "observe", Queued = "queued", Rebuilding = "rebuilding", Removed = "removed",
  Failed = "failed", Merged = "merged", Closed = "closed", Stale = "stale", Unavailable = "unavailable",
}
## An entry identifies the pull request head and, if built, its combined commit.
export type Entry = {head: Str, state: EntryState, combined: Str?}
## Check evidence is bound to the combined commit it describes.
export type Group = {sha: Str, checks: Checks}
## The caller must mark incomplete observations unavailable.
export type Snapshot = {available: Bool, pull: Pull, head: Str, entry: Entry?, group: Group?}

## Submit is only a request-history result; callers must separately qualify the current head and authority.
## Ambiguous requests must be observed and a group result never proves a merge.
export pure classify(head: Str, request: Request, snapshot: Snapshot) -> Result[Outcome, Error] {
  fail "empty expected head" when head.trim() == ""
  return Ok(.Unavailable) unless snapshot.available
  fail "empty observed head" when snapshot.head.trim() == ""
  return Ok(.Stale) when snapshot.head != head
  return Ok(.Merged) when snapshot.pull == .PullMerged
  return Ok(.Closed) when snapshot.pull == .PullClosed
  let entry = snapshot.entry
  if entry == null {
    return Ok(.Submit) when request == .Unattempted
    return Ok(.Removed) when request == .Seen
    return Ok(.Observe)
  }
  return Ok(.Stale) when entry.head != head
  return Ok(.Queued) when entry.state == .Waiting
  let combined = entry.combined
  return Ok(.Rebuilding) when combined == null or combined.trim() == ""
  let group = snapshot.group
  return Ok(.Rebuilding) when group == null or group.sha != combined or group.checks == .Pending
  return Ok(.Failed) when group.checks == .ChecksFailed
  Ok(.Queued)
}
