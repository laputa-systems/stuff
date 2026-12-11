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
