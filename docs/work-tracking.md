# Git-native work tracking

The work reader projects ticket constraints. The owner inbox also prepares unsigned proposals.

## Verify typed work

From the Stuff root run `fleet/fleet work` to query committed local
tickets and decisions. To include dependencies, use `--sources FILE`
with a trusted JSON array of checkouts such as
`[{"repo":"laputa-systems/stuff","directory":"."}]`. Keep private
inputs and results local. The reader defaults to the pinned Git object
in `~/usr`. Set `FLEET_WORK_READER_CHECKOUT` for another checkout.

Save stdout and rerun with the same inputs and `--verify REPORT`
before using the result. A local query blocks tickets whose external
prerequisites are unavailable. It rejects missing local tickets. Explicit
`--sources` queries require the complete dependency set. Both modes reject
dirty work records, moved heads and altered output. They check local HEADs,
so refresh each checkout separately to assess upstream freshness.
Only independent rows get query packets. Claims remain separate and
this view grants no dispatch authority.

## Owner inbox

Run these public commands from Stuff. The first command lists answerable decisions and
owner actions, ordered by distinct blocked references and then stable ID. Each line
shows the question, recommended option when present and direct blockers. Use
`decision show` for the rationale, alternatives, evidence and fulfillment history.
The default inbox hides decisions belonging only to Tier 3 or 4 projects; a decision
shared with a Tier 1 or 2 project stays visible. `--all`, `--repo`, status filters
and individual detail views retain those records. JSON coverage reports the number
hidden as `suppressed`; source coverage still includes every enrolled source.

```sh
fleet/fleet decisions
fleet/fleet decisions --all --json
fleet/fleet decisions --repo laputa-systems/laputa
fleet/fleet decisions --waiting-on-evidence
fleet/fleet decisions --holds
fleet/fleet decision show STUF-235/limits
fleet/fleet decision answer STUF-235/limits 26g
```

For the restricted view, run `fleet/fleet decisions --owner` in a trusted
checkout with authenticated GitHub access. Add `--all --json` for the inventory
or use `fleet/fleet decision show ID --owner`. Keep the result private. The
owner view refuses `--brief` and reads default-branch decision trees at the
observed commit IDs for the union of catalog entries and accessible repositories
in both namespaces. The public view only reads reviewed local sources.

Each coverage observation identifies the catalog status, remote pin when
queried, local tracking revision and checkout dirtiness when available.
A null local revision or dirty flag means unknown. The machine projection separates
unreadable trees from repositories with no records and lists local changes,
unknown checkouts and divergent revisions. A different local revision
means the local snapshot differs from the remote input. A missing record tree
does not establish the absence of owner gates. Neither projection certifies
branches, issue discussions, private access outside the caller's credentials,
or semantic review. Reconcile those sources separately before claiming coverage.

For a restricted audit, set `umask 077` and save the owner JSON in a
private directory. Run `fleet/xsh xsh/fleet/decision_surfaces.xsh -- FILE`
against that inventory for local refs, worktree status and execution
paths at the observed remote revisions. Null inputs mean unavailable,
and a null dirty flag means unknown. The output contains private names.
Use `decision_history_cli.xsh` in the same directory for first-page
GitHub locations and body digests, then pass its JSON lines to
`decision_history_more.xsh`. The quota checks allow up to 24 list reads
per batch or one follow-up page while budgeting a 1,000-request reserve.
Concurrent API clients can consume the reserve. Neither command evaluates
the meaning of the cited text.

Run `fleet/xsh xsh/fleet/decision_census.xsh -- fleet/catalog.toml --inventory FILE`
against the same private inventory to scan exact Git commits locally.
Missing remote revisions and unavailable checkouts remain explicit gaps.
Without the inventory option the scan covers only catalog entries and uses
local tracking refs. The output includes locations for work obligations
and possible owner gates. No match is a disposition.

### Engineering delegation

At intake, check for an existing hold, decision or unmet prerequisite first.
Keep it in force. Reserve production changes, destructive operations, security
acceptance, secrets, spending, releases, breaking contracts and major changes
to scope or architecture for the owner. For new work inside an existing
contract, use the first applicable rule below. Record the proof in the owning
ticket. Do not open an owner decision for the engineering review.

| Class | Maintainer action | Required proof |
| --- | --- | --- |
| `reference-conformance` | Follow the named reference exactly and remove conflicting tolerances together | Pinned differential cases including a previous mismatch |
| `preserve-contract` | Keep supported behavior even when the current consumer omits it | Consumer audit and a compatibility test |
| `decline-optional-cost` | Leave an optional tool or job out until it adds measurable value | Independent control showing what the current suite misses before adoption |
| `independent-review` | Ask a qualified reviewer to adjudicate conflicting evidence | Record the affected interfaces, alternatives, decision and executable checks |

An unknown class or disputed contract gets review, never implicit permission.
If review establishes a change outside the contract, escalate that change.
For existing public questions, `fleet/policy/decision-review.toml` identifies
the reviewed repository, decision ID and fingerprint. A changed question loses
its label. Human inbox and detail views annotate only answerable questions
without prerequisite decisions. They never hide a record or change the
machine projection, proposal, reservation or work packet.

Under decision:STUF-285/authority the inbox stays read-only. The answer
command only prints a proposal with `authority: none`. It cannot record
an answer, release a hold or perform a production action. The current reader
rejects all persisted answers. A Git author name or an agent's ability to push
cannot authenticate the owner. A future answer verifier must authenticate the
owner independently of the worker, bind the revision and proposal fingerprint,
preserve prior answers and verify fulfillment separately.

Use one `work/decisions/*.json` record in the owning project. Follow the
[usr reader contract](https://github.com/joshuarli/usr/tree/647f2c1ed235b66b97755a5968898e3854a55f6c/tools/work).
Reference its ID in the ticket's `decision_ids` or in a legacy TODO field
such as `- **Blocked by:** owner: decision:STUF-235/limits`. Quote an exact
source revision. Split independently authorized steps. Keep a product choice
separate from the engineering prerequisite and from any owner-only action.
The source policy validates changed decision trees with the digest-checked
usr reader, checks typed ticket references in `work/tickets`, and blocks
new violations in explicit `- **Blocked by:** owner:` fields in `TODO.md`.
Keep record filenames and identities stable. Each typed ticket named by
a local decision must list that ID. Removing a blocked edge requires a
verified retirement. Once a repository has typed tickets, the policy refuses a
new `TODO.md` and new unchecked boxes in its roadmap or handoff, except when a
rollback returns tickets to `TODO.md`. The policy rejects new self-asserted evidence and
acceptance until a registered verifier authenticates that transition.
Managed consumer workflows provision the reader at the shared usr pin.

STUF-292 verifies one historical Linux ARM64 inbox replay. Its gate fixes
the GitHub main push, workflow, job, step, exact source and scoped tree.
With `FLEET_WORK_READER_CHECKOUT` set, reproduce the transition from the
open record at `20e53c7c` with
`fleet/xsh xsh/work-pilot/local_packet.xsh -- --closure`. The command
authenticates the run, exercises missing and stale evidence, verifies
rollback and emits the two candidate file contents without modifying Git.
The preceding policy checks those bytes together with the registered
campaign and gate. This receipt covers only the specified historical
revision. It cannot qualify later inbox changes or fleet adoption.
The broader repomod `owner-gate` findings remain advisory. Review legacy
prose, historical dispositions and indirect dependencies separately.
No finding supplies a decision.

The public projection reads tracked blobs from this checkout's HEAD and each reviewed
public consumer's local origin/HEAD. It validates origins and loads the exact
digest-checked usr reader from its catalog checkout. Fetch the producer commit
and refresh local remote-tracking refs before relying on a report.
The public reader disables lazy fetching. For a blobless clone, prefetch
the reviewed records from that clone before running the offline reader.

```sh
git ls-tree -r origin/HEAD -- work/decisions work/tickets |
  awk '{print $3}' | git cat-file --batch-check
```

`FLEET_WORK_READER_CHECKOUT` can select a separate verified usr checkout.
Keep private sources out of `fleet/policy/decision-sources.toml`. Unenrolled
projects, absent checkouts, stale local refs and unaudited surfaces make this a
partial view. Its counts cannot certify the absence of other blockers.

Boss can read the public projection through its existing fixed command interface.
Configure the absolute checkout path in a trusted local configuration.

```toml
[[facts]]
name = "Public owner inbox"
command = ["/path/to/stuff/fleet/fleet", "decisions", "--brief"]
```

Boss passes facts to the model provider. Use public data only. Treat the output
as untrusted observations. A missing end marker means the fact may have been
clipped. Inspect individual records with `decision show`. Never translate a
Boss merge approval into an answer to a work question.

Replay the coordinator check with `fleet/xsh xsh/work-pilot/verify_decisions.xsh`.
For discovery, run `fleet/xsh xsh/fleet/decision_audit_cli.xsh -- REPO REVISION`
inside a private audit workspace. The output lists candidate locations, excludes
sensitive paths and remains incomplete. Adjudicate the context at the printed
revision and check newer directions before creating a decision. Keep these
location reports out of public repositories. Use a private temporary directory
with space for the path list and matching lines. The scanner uses scoped scratch
files because a single file or tree can exceed the runtime capture limit.
For large results redirect stdout to a private file and use a streaming reader.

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

## Small records, flat visibility

All tracked work appears in one fleet queue. Repository and campaign are filters, not
visibility boundaries. Do not build tracker ACLs, roles, private queues, issue-level
sharing, nested workspaces, or approval workflows. Keep normal GitHub repository access
and branch protections as they are; flat tracker visibility does not publish private repos
or grant anyone more execution access.

A title is enough to file a ticket. The tool supplies its stable ID and repository from
the checkout. Leave scope, campaign, owner, priority overrides, dependencies and gate
overrides absent until they carry real information. An untriaged ticket is visible, not
runnable. Assignment is optional; carry an actual owner or reservation once it exists.
Do not require a separate task plan or campaign for a standalone ticket.

| Durable data | Minimum |
| --- | --- |
| Ticket | One versioned, tool-formatted file. Keep an explicit resolution on closure; add prerequisites only for real blockers. |
| Campaign | Optional. Record the objective and any explicit hold or disposition once. Derive membership and progress from tickets. No hierarchy or second queue. |
| Repository configuration | Reuse repository identity, existing policy and named checks. Add project-level configuration only for real defaults or overrides. |

Gates, evidence and decisions are useful concepts, not three more mandatory files.
Reference the owning repository's registered checks rather than restating them per ticket.
On acceptance, have the tool capture the immutable CI or artifact reference and its verified
inputs. Reuse receipts that already exist; store separate evidence only if there is no
durable reference or it is useful to multiple tickets. Keep binding decisions on the
record they change, with Git history and an optional rationale link. Never ask someone to
recopy a revision, digest, owner or state already available from an authoritative source.

Earlier inert fixtures use separate project, gate and evidence objects to test resolver
behavior. That shape is not a requirement for filing, triaging or closing a live ticket.
Use the fewest stored fields that preserve correct transitions.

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
For the first conversion, generate one migration check from a fresh owner revision.
Compare ticket IDs, real ownership/reservations, explicitly evidenced closures and
readiness with the old queue. Record the single authoritative source and the rollback
point once in the cutover PR. Do not keep a second live manifest or require teams to
maintain parallel trackers.

The [single-repository dry run](https://github.com/joshuarli/usr/tree/1a87dd340cc017d6744d9d61cd09f8082a862a52/tools/work/cutover)
now checks input bytes, record mappings and explicit acceptance. With A1 unchanged,
the reader returned ready against B1 and blocked against B2; the dry run refused both
direct and transitive external closures. It emitted no dispatch packets and made no
writes. The [XSH inventory](https://github.com/joshuarli/usr/blob/1a87dd340cc017d6744d9d61cd09f8082a862a52/tools/work/cutover/xsh-inventory.json)
leaves unverified history unclaimed and records the known reservation for review.
Missing assignment on an open ticket is not a migration blocker. An absent historical
ID needs proof only if claimed accepted or required by a migrating dependency.
Cut over through one reviewed Git change, with a tested return to the legacy source.

The December 11 rehearsal verified legacy blob `6cfdf2848c7cf59215a3343476df2b93b2b55145`
on [XSH `master` at `541d879a`](https://github.com/laputa-systems/xsh/blob/541d879ae71886788589539a78bfc61db65a39a3/TODO.md).
Legacy `todo` found 77 open and 77 ready tickets at `Next: 347`. The five
prepared-program tickets (XSH-233, XSH-305, XSH-310, XSH-311 and XSH-319) kept
their exact IDs, titles, priorities, readiness and empty dependency sets.
The dry run preserved Lane 89's reservation on XSH-305 and XSH-319.
XSH-229, XSH-246 and XSH-308 stayed absent and unverified.
Two runs returned byte-identical `dry-run-checked` receipts with
`authority: none`. The disposable checkout discarded the candidate and
restored byte-identical TODO content and legacy query output.

## Read-only portfolio proof

The [saved-views pilot](https://github.com/laputa-systems/stuff/blob/7d540f34c284171f174f0ac24227be3440e1731c/xsh/work-pilot/PORTFOLIO.md)
reuses the v1 snapshot for ready, blocked, and campaign inspection. The corrected
XSH shadow displays five ready tickets; the rejected proposed-edge control displays
five blockers and no query packet. Independent offline replays matched byte for byte.
The optional packet is explicitly not dispatchable, including when a dependency's
snapshot has advanced. Missing or stale snapshot inputs suppress views and packets.
V1 campaign rows report observed counts only; disposition and accepted completion
remain unknown, not guessed or inferred from closed tickets. This v1 witness used
pinned usr Linux XSH; the integrated v2 replay also passed Stuff's native ARM64 pin below.

## Everyday workflow proof

The [disposable write pilot](https://github.com/joshuarli/usr/blob/1905ff984c4acc224ec5d2f325e5c89412632da7/tools/work/everyday/README.md)
created one ticket file from a title, showed it in flat triage, and closed a scoped
fixture ticket by changing that file alone. Close ran a registered inert check and
recorded proof without asking the author for hashes or a separate evidence file.
Concurrent capture produced distinct IDs. Stale writes, duplicate identity,
changed check inputs and pasted proof were rejected. These are local test worktrees,
not a production writer or a cross-machine claim mechanism.

### Compact snapshot contract for the next read-only pilot

Keep existing `work-snapshot/1` bytes stable during the shadow. Compact records omit
unknown fields; no artificial campaign or priority is stored. A `work-snapshot/2`
query keeps the v1 shape and readiness vocabulary and changes only these row rules:
`campaign` and `priority` are always present as strings or explicit `null`.
An untriaged ticket uses `not-eligible` with reason code `untriaged` and its own ref.
Empty `scope` and `gate_ids` mean none declared, not verification. V2 changes
neither dependency freshness nor dispatch authorization. The writer and cutover
stay off; retain only one long-term fleet contract once the shadow is over.
A null campaign is visible under Ready or Triage as applicable, never assigned to
a fake campaign or hidden. A campaign view counts only named campaigns.

### Integrated compact replay

[Stuff read both actual usr snapshots](https://github.com/laputa-systems/stuff/blob/08b48213e3f39ff5a0ee39e6e6df6510c59edbe5/xsh/work-pilot/PORTFOLIO.md#cross-repository-v2-evidence)
unchanged in two byte-identical Linux replays. The title-only ticket appeared in Triage,
the scoped standalone ticket in Ready without a campaign or priority, and the five
named XSH tickets kept their existing readiness. One query packet supplied scope in
313–410 bytes, with no follow-up file reads. Stale or missing inputs produced no packet.
The same query-only proof passed all 14 tests and both raw replays on Stuff's existing
[ARM64 lint build](https://github.com/laputa-systems/stuff/actions/runs/48869541760)
of exact XSH `30a551d1`. [PR #322](https://github.com/laputa-systems/stuff/pull/322)
merged the read-only pilot after full CI. It adds no writer, dispatch or production
cutover. The legacy tracker remains authoritative.

The [accepted compact fixture](https://github.com/joshuarli/usr/blob/19efbb429db75d5b0eac5fa33550fc1346305427/tools/work/proof/README.md)
uses one ticket file and regenerates proof from a separately approved immutable Git
input. Pasted or mismatched proof is refused. This proves the shape for the registered
inert check only. Before a real cutover, use an existing trusted CI source to bind
the exact workflow, input revision, target, result and artifact bytes; do not
make a second writable evidence log.

One disposable replay bound a real Stuff push to the gate
`work-pilot-linux-arm64-query`. The authenticated [lint job, attempt 1, step 11](https://github.com/laputa-systems/stuff/actions/runs/48871640215/job/150289415432#step:11:1)
checked out `f10066d635c4b90bf4fc66e77383280524b0b005` and passed 14 tests and
both raw snapshot replays on native ARM64. The declared scope covered
`.github/workflows/lint.yml`, `xsh/work-pilot` and `xsht-config.ini`. Missing
authenticated evidence, wrong workflow, job, attempt, checkout, scope or input,
a skipped step, and a newer revision with identical scoped trees were refused.
The v1 reader also accepted a structurally matching pasted reference, so the
caller must authenticate the source before handing evidence to it. Compact v2
still refuses the embedded receipt without independent verification. This run
uploaded no artifact. The proof relied on authenticated retained logs and a
locally derived input digest, so production acceptance remains gated.

The [main lint run at `91760e4b`](https://github.com/laputa-systems/stuff/actions/runs/52319670810/job/161810886878)
did retain an artifact. GitHub reports a successful push run, lint job and both the
pilot and upload steps, attempt 1. Artifact `18058404795` has archive SHA-256
`6bfbeaf1d6b22338fbd64a3c087a3e3ff343a108e37067dd2c47915a1c2d53d7`;
the downloaded archive matched. The receipt matched that run and the input values
from `verify_linux.sh` at `91760e4b`; hashing the two fixture blobs from usr
`861ae6b7` independently matched their declared digests. The SHA-256 of
`git ls-tree -r 91760e4b -- .github/workflows/lint.yml xsh/work-pilot xsht-config.ini`
is `e78690128b50215f3c6741401f07f45bd3773592dd6c294b94e1147ae69a9ec3`.
That locally derived tree-list digest is not a receipt field. Revision and clean
scope are established through the reviewed workflow and trusted run, not by
claiming the receipt contains this digest.

`xsh/work-pilot/check_acceptance.xsh` checks the downloaded receipt against a
separate JSON object with `run` and `inputs`; obtain those from the authenticated
run and the locked source, not from the receipt. `acceptance_test.xsh` rejects a
different source, run, attempt or input, including each input changed in a
self-consistent rehashed payload. The checker does not authenticate GitHub metadata
or artifact bytes itself. This is a disposable offline replay, not a production
acceptance transition; expired artifacts and unauthenticated inputs remain unverified.

## Rollout

Owner direction, 2026-12-29: convert outstanding execution plans across the fleet
to the existing structured machinery. The read-only pilot's scope hold is
superseded for this gated migration, not for owner-answer recording or
unqualified dispatch. Existing catalog/TODO records remain authoritative until
each checked cutover. This repository has none left: every ticket is in
[work/tickets](../work/tickets/), and records link to the last `TODO.md` where
they leave out history. No new tracker, provider, schema solely for migration or
production deployment authority.

The [fleet catalog](../fleet/catalog.toml) owns portfolio sequencing.
[STUF-287 through STUF-291](../work/tickets/typed-work-tracking.json)
have one writable record each in `work/tickets/`. The
[source before migration](https://github.com/laputa-systems/stuff/blob/cb1fbe765cdc752431bc6ddb38ac365ca6854d7b/TODO.md#stuf-287--p0--qualify-the-first-live-structured-ticket-cutover)
preserves the original acceptance terms. File new tickets using
[usr intake](https://github.com/joshuarli/usr/blob/647f2c1ed235b66b97755a5968898e3854a55f6c/tools/work/README.md).
The Git writer needs a clean work catalog, an exact HEAD and, for edits, the
ticket fingerprint. Keep the existing ID when migrating a ticket.

From a clean checkout at current main, set `CLAIMANT` to the existing holder of
[issue 725](https://github.com/laputa-systems/stuff/issues/725). Use an ignored
local file for the query. Recompute it when any source advances.

```sh
mkdir -p .work/tmp
fleet/fleet work > .work/tmp/query.json
fleet/fleet work --verify .work/tmp/query.json --packet STUF-287 --as "$CLAIMANT"
```

Packet selection fails on changed bytes, missing evidence, an expired or foreign
reservation, an unregistered check or an external source. A packet carries the
ticket, scope, gate identities, prerequisite receipts and expiry. Treat these
values as data. Never run a command taken from a ticket. Numeric GitHub claims
survive the migration. `fleet todo sync` copies a ticket's text into its issue
and closes the issue once the ticket is cancelled or its closure passes the
policy check. An unverified closure or a missing record leaves the issue open.

Any ready ticket gets a packet. A ticket in the tracking campaign uses the
reservation on issue 725. Every other ticket uses its own mirrored issue. An
ordinary ticket has no gates, so its packet lists `done_when` instead of checks.

### Resume a supervised rollout

On every coordinator wake, read [fleet changes](fleet.md#fleet-changes) for
the same selection, reconcile open PRs and reverify the current work packet
and claim. A new worker uses its own identity and checks the full open set.
Only acknowledge the reviewed window. The feed can repeat an event before
acknowledgement. A check finishing need not generate any feed event, so always
refresh the checks on open heads, including when the feed is empty.

Reconcile an interrupted merge against the PR's recorded head, merge commit
and default branch ancestry before considering another attempt. Count an
integrated head only once. A changed head discards prior approval and test
evidence. Missing, skipped, cancelled or failed required checks, conflicting
claims and expired reservations block the operation. Preserve the run links.
Use the existing coordinator timer only on a qualified host. A Boss approval
is scoped to one merge and cannot authorize a work answer.

Close ordinary work with `git close` from usr intake. Name the commit that did
the work and say what you checked. The policy check then requires that commit to
be in this repository's history and to change a path in the ticket's scope,
other than ticket records. It refuses the closure if the ticket has, or had in
the preceding tree, a gate or an owner decision. A done ticket satisfies its
dependents, and their packets carry its completion as proof. STUF-287 and
STUF-288 close only through their registered gates.

For a registered gate, run
`fleet/xsh xsh/fleet/work_gate_cli.xsh -- ID RUN ATTEMPT JOB` at the exact tested
main revision. Review the resulting ticket and evidence together and commit
them to `ID.json` and `ID-receipt.json` in `work/tickets/`. The preceding checker
reconstructs the receipt from the public main push and scoped Git objects.
Changes to gate inputs leave historical facts intact and disqualify stale
prerequisites for new packets. To resume a legacy writer, restore `TODO.md`,
`AGENTS.md`, `fleet/catalog.toml` and this document from before the migration and
delete its records in one commit. Keep the current checkers. They accept the
removal of campaign and gate records, and of open tickets whose IDs all have a
heading in `TODO.md` again. They don't compare the ticket text, so review it.
Then compare IDs, readiness and reservations again.

Preserve stable IDs, scopes, owners, holds and independently authenticated
acceptance. Compare exact old/new ready and blocked packets, refuse missing,
stale, cyclic and inaccessible inputs, and bind cross-repository snapshots to
all dependency revisions. A batch has one writer and a proven rollback point;
keep private sources local. Remove superseded mutable roadmaps and readers
only after qualification and actual adoption. Markdown retains design,
rationale and instructions; generated status is not committed by default.
STUF-285's owner-inbox answer-authority hold remains unchanged.
