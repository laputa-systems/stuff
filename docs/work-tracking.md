# Git-native work tracking

Status: active design and read-only implementation pilot (2026-12-11).

## Decision

Represent execution state with strict, versioned repository-local records. Git remains
authoritative. Stuff projects those records across the fleet and owns fleet standing,
exclusions and scheduling constraints; it does not duplicate a repository's ticket or
campaign state. Reuse the existing `todo` JSON interface and dependency checks and
[the fleet API](fleet.md#fleet-v1-json-interface). Do not add a hosted tracker, service,
or authoritative database. Any SQLite index is optional, disposable, and keyed by the
input revisions and schema version.

Roadmaps become on-demand views. Markdown remains the right place for a design, RFC,
operating instructions or a rationale, but not a second mutable queue or status ledger.
Do not commit generated roadmaps by default. Keep today's readers and records until each
migration is verified.

## Records and ownership

The pilot uses canonical, tool-formatted JSON, one file per record under a small
repository-local project directory. Identifier stability and small, reviewable diffs
matter more than hand-authoring JSON. The first reader must reject unknown record
versions and invalid field combinations; never guess from free-form prose.

| Record | Authoritative facts |
| --- | --- |
| Project | Repository identity, record format and local execution policy; fleet inclusion stays with Stuff. |
| Campaign | Stable ID, objective, scope, disposition and required ticket/gate IDs. A sequence is dependency edges, not a second queue. |
| Ticket | Stable ID, campaign, priority, explicit lifecycle, technical scope, prerequisites, required capabilities and acceptance gate IDs. A todo is an unscheduled/open ticket. |
| Gate | Stable ID, a named check handled by the owning repo, required environments and scope. Definitions are data, not arbitrary shell commands. |
| Evidence | Gate ID, source revision and input digest, declared scope/environment/tool identity, result and an immutable artifact/CI reference when applicable. |
| Decision | Stable ID, disposition change, actually authorized source and scope. Rationale may link to prose without making that prose executable state. |

Keep old ticket IDs and references through migration. New independently created records
must not race a global `Next` file: use collision-resistant repository-scoped IDs and
validate uniqueness and resolution when integrating. If sequential display aliases
are retained, allocate them only at a serialized integration boundary and never change
an existing record's identity. Closed records retain explicit resolution and references.

## Enforced semantics

- Compute ready or blocked from prerequisites, dispositions, environment and required
  gates. Missing, ambiguous, cyclic or inaccessible references are blockers, not evidence
  of closure. A paused or retired campaign supplies no new eligible work.
- Separate lifecycle, reachability and evidence. Presence of a patch or passing check on
  another revision is not acceptance; skipped, incomplete and failed are not pass.
  Require all mandatory gates for acceptance. Keep implementation, integration,
  qualification, publication and adoption visibly distinct.
- A qualifying receipt must match its declared source, scope, target and locked inputs.
  Changing prose alone does not invalidate it; changing relevant inputs does. Derive
  completion from accepted required work, not a manually entered percentage.
- Durable state and temporary work leases are different. A Git record is not a
  cross-machine lock. Do not offer `claim` until an authorized existing coordinator
  proves atomic compare-and-set/renew/release, expiration and fencing across machines.
  A conflict or unreachable authority remains unverified, not free work.
- `verify` may resolve only a reviewed, registered gate on the intended trusted
  checkout after permission checks. Reading a PR, ticket or remote record must not run
  its suggested code, grant privileges, or change external state.

## Pilot contract: local reader and fleet consumer

The usr lane owns resolution. Stuff consumes a versioned readiness snapshot; it must
not reimplement ticket readiness or scrape the Markdown roadmap. The first pilot is
read-only and uses inert fixtures, not live campaign transitions.

The legacy `todo` test accepts a missing local ID below `Next` as closed. The typed
reader deliberately does not: during import, require a verified historical resolution
or mark that dependency unresolved for review. Do not synthesize acceptances from
counter gaps. Compare outputs across the migration with this named, tested difference
rather than requiring the new system to reproduce the old false-ready result.

- The repository key is `OWNER/REPO`; a ticket reference is an object
  `{"repo":"OWNER/REPO","id":"PREFIX-n"}` (IDs are fixture or existing IDs in this
  pilot). Each record's version and record kind are explicit. Use named gate IDs and
  an explicit list of scope paths, never a command copied from a proposal.
- A project snapshot contains `repo` and `revision`. Each ticket row contains
  `ref`, `campaign`, `title`, `priority`, `state`, `scope`, `gate_ids`,
  `depends_on` and a computed `readiness`. Readiness has a `status` of `ready`,
  `blocked` or `not-eligible`, with stable machine-readable reason codes and
  the affected reference where available. The envelope is
  `{"schema":"work-snapshot/1","repo":...,"revision":...,"tickets":[...]}`.
  Sort tickets by repository and ticket ID, not filesystem read order.
- Open work can be ready *before* its own checks have run. Required gate definitions
  must exist, and dependencies and campaign eligibility must resolve. Only an accepted
  resolution may claim its own gates passed; receipts at a different source, target or
  scope do not establish current acceptance. Missing or inaccessible repositories or
  incomplete inputs must be visible in a blocked or invalid result, never represented
  by a successful empty snapshot. Cycles and duplicate or malformed records invalidate
  the affected project snapshot rather than manufacturing runnable work.
- Exercise a ready item, an unaccepted and a missing dependency, a paused campaign,
  stale evidence claiming acceptance, malformed/unknown fields and a cycle. A second
  consumer fixture must prove Stuff preserves unavailable input and individual reason
  codes. Any further fields beyond this minimum should start with a compatibility
  discussion, not two incompatible implementations.

### Cross-repository freshness

In `work-snapshot/1`, the resolver may load multiple catalogs but the snapshot attests
only to the primary catalog's declared revision. Matching the primary revision, or
putting separately current snapshots next to each other, does not prove which
dependency revisions the primary resolution used. V1 remains suitable for inspection.
For the first single-repository cutover, reject dispatch when the ticket's prerequisite
closure reaches outside the selected repository or cannot be fully checked. Make
that condition visible without changing the reader's readiness result. Do not
reimplement readiness in Stuff.

Before cross-repository dispatch, bind each export to the complete verified input
revision set and exact snapshot bytes (or use an equivalent versioned provenance
contract). One required regression keeps A1 fixed: A1 resolved with B1's accepted
prerequisite is ready; its old output paired with B2 emits no runnable A packet;
fresh A1/B2 resolution reports a blocker after B2 invalidates that prerequisite.
This is a source-reviewed gap, not an observed live dispatch.

## Interaction: borrow the useful parts of Linear

- **Cheap intake and fast triage.** Capture a small issue before the full scope is known,
  then resolve it, mark it as a duplicate with a canonical reference, or defer it.
  Untriaged work is visible but not runnable. Reuse the existing fast `todo` ergonomics;
  don't require a complete project plan to report a bug.
- **Presets, not new tables.** Take inspiration from Linear's
  [filtered views](https://linear.app/docs/custom-views) and
  [project milestones](https://linear.app/docs/project-milestones). Start with Triage,
  Ready, Blocked, In review, and Recently accepted. A campaign view shows mandatory
  tickets, the next gate and exceptions. A milestone is a named required gate or group
  of tickets; add no parallel status field or hand-maintained progress bar.
- **One packet for humans and agents.** The CLI prints a compact issue and expands
  supporting references on demand. The JSON form contains the same facts, so a worker
  can start from one bounded handoff and a human can review the same work without opening
  a road map. Test the number of files and context bytes needed to pick up a ticket,
  in addition to parser and graph correctness.

Improve on the tracker where autonomous work needs it: `ready --explain` can show the
first unmet prerequisite, the root cause, and exactly which revision, platform or missing
receipt blocks action. Milestones have proof, not a manually flipped green status.
Independent task claims require the separately proven lease authority. This is an
interaction model, not an integration with Linear, a GUI requirement, or new work for
the first read-only schema pilot. No cycles, sprint rituals or customizable statuses.

## First handoff proof

The [usr reader](https://github.com/joshuarli/usr/tree/0d97ca9eef521208d5e2a9eba1a75391faea5042/tools/work)
and [Stuff replay](https://github.com/laputa-systems/stuff/blob/a1b3305aa748209166deaa5c91cf73d1d5a34d21/xsh/work-pilot/README.md#replay-the-usr-readers-snapshot)
passed together on the locked usr XSH release `5cafd2c0` on Linux x86-64. Two independent
offline runs were byte-identical. Stuff consumed the unmodified usr snapshot, emitted
the two ready fixtures, and retained all six other rows' reasons and prerequisite refs.
Stale or missing snapshots produced no runnable packets. The projected ticket ref was
enough to get its scope, named gate and predecessor evidence through `work show`, without
reading Markdown. Traces recorded no network calls, gate execution or file mutations.

Both implementations are review branches. The exercise used inert records; it did not
migrate a live campaign, qualify Stuff's exact CI runtime, or prove multi-machine claims.
The [first real shadow replay](https://github.com/joshuarli/usr/blob/95ba3aa759e938e94094323fffed64d1e97bd09b/tools/work/shadow/README.md)
used the prepared-program slice of XSH. Legacy `todo` listed five open tickets as ready;
five proposed predecessor edges caused the typed view to suppress every runnable packet.
Review of the frozen sources found related work, method-specific sequence and an ownership
overlap, but no hard prerequisite for any of those five tickets. Do not import the
proposals as blocking edges or infer acceptance from absent IDs. Keep related references
and the Lane 89 ownership reservation separate. The [corrected shadow](https://github.com/joshuarli/usr/blob/250509a03c952c6541e16e5031810f09ae3b7ec8/tools/work/shadow/README.md#before-a-real-cutover)
matched legacy readiness for all five open tickets in two byte-identical runs. It
keeps the original false-blocking and counter-gap controls. The five packets are
query results, not dispatch authority, shipping qualification or a live migration.
Before converting a real campaign, review a manifest tied to a fresh owner revision
with the durable ownership, explicit acceptance/evidence, and single-writer and
rollback decisions.

## Read-only portfolio proof

The [saved-views pilot](https://github.com/laputa-systems/stuff/blob/7d540f34c284171f174f0ac24227be3440e1731c/xsh/work-pilot/PORTFOLIO.md)
reuses the v1 snapshot for ready, blocked, and campaign inspection. The corrected
XSH shadow displays five ready tickets; the rejected proposed-edge control displays
five blockers and no query packet. Independent offline replays matched byte for byte.
The optional packet is explicitly not dispatchable, including when a dependency's
snapshot has advanced. Missing or stale snapshot inputs suppress views and packets.
V1 campaign rows report observed counts only; disposition and accepted completion
remain unknown, not guessed or inferred from closed tickets. This is a review branch
qualified on the pinned usr Linux runtime, not Stuff's exact CI runtime.

## Rollout

1. **Read-only proof in usr.** Validate fixture records and emit compact `work ready`
   and `work show` JSON with exact ticket, prerequisites, safe scope, gate and necessary
   references. Test determinism, missing/cyclic dependencies, paused campaigns and stale
   evidence. Use XSH and actual pinned usr tools. Do not convert live tickets or claim
   operational scheduling from this proof.
2. **Shadow one substantial XSH campaign.** Import existing IDs and constraints, compare
   every open/closed status and edge against the current `todo`/fleet oracle, and replay
   ready/blocked/acceptance decisions on a trusted Linux fixture. Freeze one writer per
   record during cutover; don't maintain two writable truths. Prove that a worker can
   receive one packet, choose eligible work and verify it without reading a roadmap.
3. **Integrate Stuff.** Aggregate reviewed default-branch records and read-only observations
   with explicit freshness. Preserve portfolio intent, scoped holds and decision provenance.
   Retire whole-file prose reconciliation only when typed semantic revisions cover the same
   decisions and failure cases. Add progress views from accepted transitions, not a second
   event log. Migrate write/verify and any supported claim workflows after the read-only proof.
4. **Roll out, then delete.** Update usr campaign/orchestration skills to use the typed view,
   migrate repositories in checked batches, and enforce schemas through the existing tools.
   Retire legacy mutable Markdown state, duplicate catalog fields and old readers only when
   consumers, history, and rollback have been verified. Keep the owner Mac and heavier
   work subject to their existing gates.

Do not add sprint bureaucracy, custom workflow engines, dashboard requirements or a new
provider to prove the format. Optimize for a small packet a weak worker can actually use.
