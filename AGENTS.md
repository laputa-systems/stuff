# AGENTS.md

**Own the stack. Kill needless machinery. Prove it where it runs.**

**The [north star](docs/north-star.md):** Laputa becomes a kernel, a small set of native programs, and one
typed XSH source tree that builds, runs and repairs the system. XSH replaces glue, not products.

Read the north star and the [Fleet Creed](docs/charter.md) before making design or steering decisions
for managed projects. The creed guides judgment; repository contracts and owner
authorization still govern changes.

stuff holds the infrastructure for every repository its owner maintains:

- **Registries** (`crates/`, `deploy/`): four static registries share one Rust serving platform
  and the `stuff` publisher. The Python 3.11 standard-library `mycrates` package remains an
  archive/maintenance tool and publication parity oracle.
- **Fleet** (`xsh/repomod/`, `xsh/fleet/`, `fleet/`, `docker/musl/`): repomod manages the repositories in
  `fleet/catalog.toml` through the pinned XSH launchers. It syncs checkouts, checks policy and opens pull requests
  for fixes, releases binaries, and keeps the dependency inventory in `fleet/dependencies/` with its
  dashboard. `fleet/policy/` holds its policy data and `docker/musl/` the fleet's musl toolchain
  image.

## Commands and verification

Build, test, lint, fleet, publishing, OCI and Worker commands are in
[development](docs/development.md#command-reference); CI and verification coverage are in
[development](docs/development.md#verification-and-ci). Fleet operating commands are in
[fleet](docs/fleet.md). Run everything from the repository root.

## Topic map

| Topic | Owner |
| --- | --- |
| The stack map, its layers, and how they dogfood | [docs/stack.md](docs/stack.md) |
| Registry maintenance skill | [.agents/skills/stuff-registries/SKILL.md](.agents/skills/stuff-registries/SKILL.md) |
| Publishing, credentials, state, deployment, recovery | [docs/PUBLISHING.md](docs/PUBLISHING.md); native implementation in `crates/stuff/src/publish/` |
| Cargo archive and Python oracle | [crates/mycrates/AGENTS.md](crates/mycrates/AGENTS.md) |
| Cargo formats and shared catalog schema | [docs/mycrates-contracts.md](docs/mycrates-contracts.md) |
| Legacy Cargo state migration | [docs/mycrates-migration.md](docs/mycrates-migration.md) |
| npm inventory and publication | [crates/mynpm/README.md](crates/mynpm/README.md) |
| Wheel acquisition, validation, and the Python execution boundary | [crates/mypypi/README.md](crates/mypypi/README.md) |
| OCI protocol and storage | [docs/oci-design.md](docs/oci-design.md); [protocol API](crates/stuff-oci/README.md) |
| OCI CLI, server, writer, benchmarks | [crates/myoci/README.md](crates/myoci/README.md) |
| OCI benchmark results and the direct blob origin (A11) | [docs/oci-benchmarks.md](docs/oci-benchmarks.md), [docs/oci-a11.md](docs/oci-a11.md) |
| Worker host, WASM build, runtime tests | [crates/stuff-worker/README.md](crates/stuff-worker/README.md) |
| Alert on failed public reads | [docs/native-host.md](docs/native-host.md#alert-on-failed-reads) |
| Native registry host: processes, rollout, writer handoff, recovery | [docs/native-host.md](docs/native-host.md) |
| Shared storage and generation activation | `crates/stuff-store/src/`; `Site` is used by myoci, while mynpm/mypypi activate their own sites |
| Shared HTTP policy and native adapter | `crates/stuff-http/src/`, `crates/stuff-server/src/` |
| Catalog rendering and search | `crates/stuff-catalog/src/`, `crates/stuff-catalog/web/` |
| Platforms the registries acquire for (the fleet platform floor) | `crates/stuff-catalog/src/platform.rs`, held equal to `fleet/policy/platforms.toml` by its tests |
| URL and Cargo shard parsing | `crates/stuff-url/src/lib.rs`, `crates/stuff-cargo-shard/src/lib.rs` |
| Maintenance helpers and offline fakes | `deploy/`; commands in [development](docs/development.md#command-reference) |
| Using repomod: catalog, sync, lint, fix, release | [docs/fleet.md](docs/fleet.md) |
| Read-only merge queue and required check observations | [docs/repoctl.md](docs/repoctl.md#early-merge-queue-qualification) |
| Shared libraries, subprocess boundaries and foundation scope | [docs/fleet.md#shared-in-process-foundations](docs/fleet.md#shared-in-process-foundations); [foundation campaign](docs/roadmap.md#campaign-shared-in-process-foundations) |
| repomod architecture, sync, repair, and state ownership | [docs/fleet-design.md](docs/fleet-design.md) |
| Catalog tags and visibility | [docs/tagging.md](docs/tagging.md) |
| Fleet platform floor | [docs/platform-floor.md](docs/platform-floor.md) |
| Shared VM supervision: contract, extraction boundary, first slice | [docs/vm-foundation.md](docs/vm-foundation.md) |
| Rules, fixers, and musl publication | [docs/policy-development.md](docs/policy-development.md) |
| Repomod mutation testing | [docs/repomod-mutation.md](docs/repomod-mutation.md) |
| Owned-tool ownership lookup and help contract | [docs/fleet.md#owned-tools](docs/fleet.md#owned-tools); `fleet/policy/owned-tools.toml` |
| Build repositories: make targets, pinned inputs, releases | [docs/build-repos.md](docs/build-repos.md) |
| Shared build tooling, buildlib dispositions and Linux capsule adoption | [docs/build-repos.md#shared-build-tooling-across-the-fleet](docs/build-repos.md#shared-build-tooling-across-the-fleet); `fleet/policy/buildlib.toml` |
| Linker choice by platform, macOS mold qualification and link times | [docs/stack.md#linkers](docs/stack.md#linkers) |
| Shared standard for Zig repositories | [docs/zig-standard.md](docs/zig-standard.md) |
| Pinned Alpine packages: consumer pattern, repository fill, unserved-pin rule | [docs/fleet.md#pinned-alpine-packages](docs/fleet.md#pinned-alpine-packages); publication in [docs/PUBLISHING.md](docs/PUBLISHING.md#publish-the-alpine-repository) |
| Licence inventory, released-artifact check, and the notices and SBOM a release must carry | [docs/licensing.md](docs/licensing.md); `fleet/policy/release-components.toml` |
| Dependency policy checks and the registry policy the fleet follows | [docs/audit.md](docs/audit.md); `fleet/registries.toml` |
| Dependency-ordered upgrades: manifest, plan, baseline, qualification evidence | [docs/upgrades.md](docs/upgrades.md); `fleet/upgrades.toml`, `xsh/upgrades/` |
| Tracked dependency model and extraction | [docs/dependency-inventory.md](docs/dependency-inventory.md) |
| Fleet dashboard: pages and their sources, privacy, tier filter, browser checks, benchmarks | [docs/dependency-dashboard.md](docs/dependency-dashboard.md) |
| Repository layout used by repomod | `xsh/fleet/checkout.xsh` |
| Checkout removal contract | [docs/fleet-design.md#checkout-removal](docs/fleet-design.md#checkout-removal) |
| Past fleet audits and verification | [docs/evidence/](docs/evidence/) |
| Execution and decision records | [Typed tickets](work/tickets/), [owner dependencies](work/decisions/) |
| Owner blockers, proposal limits and source coverage | [Owner inbox](docs/work-tracking.md#owner-inbox) |
| Active work and resumption | [Roadmap status](docs/roadmap.md#status) |

## Invariants

- `stuff publish cargo|npm|pypi|oci|mirror` is the only publication entry point; the Python Cargo writer is a parity oracle. One registry's publication never rebuilds another.
- Keep package semantics per ecosystem; share serving/storage/generation code without a universal `Package` abstraction. Preserve published generation readability.
- First-party Rust forbids unsafe code; Python mycrates uses only the standard library. Keep npm lifecycle scripts disabled during acquisition and retain native-target execution checks for wheels.
- The registries must build when their own package registries are unavailable: Cargo, npm and PyPI deps of registry crates resolve upstream, except `@laputa-systems/ui-dashboard`, which is installed from stuff at a pinned version with its stylesheets committed.
- repomod reads the catalogs the registries publish (`<origin>/current/catalog.json`); change the catalog schema and its reader together. Run fleet commands from the canonical checkout's main worktree and keep it clean; `fix` publishes only from an unchanged checkout.
- Stuff files use Apache-2.0; imported crates retain their license fields.
- The fleet uses its own tools. Where an owned producer in `fleet/policy/owned-tools.toml` supplies a tool, consumers take that producer's release instead of the upstream package, and a gap in it is fixed in its repository rather than worked around with the upstream build. See [owned tools first](docs/fleet.md#owned-tools-first).
- Preserve the library and execution boundaries in [shared in-process foundations](docs/fleet.md#shared-in-process-foundations).

## Owned automation: XSH first

Write new or substantially reworked first-party fleet automation in XSH, rather than Python
or shell. Keep POSIX sh for the smallest entry point needed to acquire XSH or meet a
required shell interface. Python is deprecated for owned automation; a fleet-wide ban is
the end state, not a reason to break existing consumers, externally required tooling, or
the fleet's Python distribution work.

Migrate one callable slice at a time: inventory callers and supported targets, prove
behavior and cold/warm bootstrap on the pinned XSH runtime, then promote it. After acceptance,
remove the old Python entry points, dispatch flags, dependencies, and tests that exist only
to support the retired path. Keep a temporary differential oracle or explicit rollback
only while it proves a required gate; keep recovery in a known-good revision once the
old runtime path is retired. Do not claim that a native backend eliminates Python if the
launcher still imports it. A required native-platform proof stays pending until that platform
is available. Stage any fleet-wide enforcement behind the remaining inventory and exceptions.

## Fleet coordination

Apply [investment tiers](docs/fleet.md#investment-tiers) before scheduling.
Routine maintenance covers Tier 1. Tier 2 needs a named consumer or bounded
experiment with a stopping condition. Tier 3 and 4 receive no autonomous
work. There is no cap on concurrently staffed strategic outcomes.

File new work in `work/tickets/` using [usr intake](docs/work-tracking.md#rollout).
Resume with `fleet/fleet work`, check the reservation, and verify a fresh packet
before executing. Never copy a ticket into Markdown or schedule it from prose.

Before parking work or reporting “needs you”, cite its canonical decision ID
in the affected ticket and handoff. Create a missing record in the owning
repository first. Check `fleet/fleet decisions --all` and the source revision.
Use `--owner` only in an authorized private session. Never send that output to
a provider or public artifact. An incomplete view grants no permission.
For migrated scopes use the typed work packet and current claim. Do not
reconstruct execution order or acceptance from a roadmap.

Apply [engineering delegation](docs/work-tracking.md#engineering-delegation)
before opening a decision. Maintainers handle reference conformance, preserving
supported contracts and declining optional costs. Get independent review for
disputed compatibility. Keep existing holds and recorded decisions. A review
label carries no authority to act.

Include the [Fleet Creed](docs/charter.md) in campaign briefs and delegated
work packets, including sessions that do not open Stuff. Managed repositories
link to the creed rather than copy it. Core projects keep their own
`docs/charter.md`, linked near the top of `AGENTS.md`. A project charter names
what the project owns, what it won't become, and how it serves the stack.
Include the relevant project charter in design handoffs. Keep current scope
and acceptance gates in the roadmap and executable checks.

If the owner says **resume work**, start at [Resume work](docs/roadmap.md#resume-work).
An owner hold there overrides automatic lane continuation and older in-flight notes.

The coordinator owns prioritization, sequencing, model choice, and integration. Use
[Fleet authority](docs/fleet.md#fleet-authority-start-here) for portfolio intent and the owning
repo's roadmap and instructions for execution. Start with one batched snapshot, then use
`fleet ready` to check prerequisites, blockers, and overlap. Reconcile that view with open PRs,
assigned lanes, and any workers you can actually observe. Unknown liveness is not idle capacity.
Preserve pauses and exclusions. Run `fleet/fleet changes --as NAME` before dispatching, review
it, then `--ack <as_of>`.

- **Assign outcomes, not errands.** Give each session a coherent slice it can implement and
  qualify end to end. Specify the ticket or milestone, exact base and branch/workspace,
  writable scope, intended behavior, non-goals, proof commands and target platforms, when to
  stop, and what the worker may publish. Carry forward failed approaches. Batch trivial work or
  do it yourself. Publish small changes as one PR with a commit for each: a PR per small change
  queues a full CI run and delays the others. Reserve separate investigation for uncertainty that
  could change the plan.
- **Sequence for integration.** Settle shared contracts and unblock prerequisites first.
  Run independent lanes in parallel with disjoint write scope; stage overlapping work serially.
  Budget for CI, native hosts, and independent review, not just available workers. Replan
  after meaningful gate results, merges, or blockers. Inspect the complete diff and verify
  the required gates at the integration revision before declaring a lane done.
- **Keep campaigns moving between sessions.** A stopped session is not a completed
  campaign. On each terminal result, verify and integrate the slice, then start the
  next disjoint ready slice. If it cannot run, record the actual blocker and what
  would clear it; move capacity to other ready work. Reuse idle lanes rather than
  open duplicates. Do not keep sessions busy with retries or paperwork alone.
- **Keep main green.** Before starting or pushing work on a repository, check its default branch's
  latest required CI. On a red main, restoring green comes first: push nothing unrelated to it,
  docs and metrics included, and a lane that finds main red fixes or reports the failure rather
  than building on it. Classify each failure as infrastructure or product before acting on it,
  and reuse a passing run of the exact tree instead of repeating it.
- **Publish each lane before handoff, pause, or retirement.** Record the owned worktree
  and destination in the brief. Review and commit only the lane scope, then use
  [usr campaign closeout](https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/skills/orchestrate/references/campaigns.md)
  to push the exact clean branch and verify its SHA on origin. Blocked work goes
  to its own branch, not integration. Push and verify the integration and roadmap
  commits too. A local commit, a stale tracking ref, or an inaccessible host is
  not a published handoff. Keep the worktree and record the blocker if publishing
  fails; never force-push, sweep unrelated refs, or commit scratch or secrets.
- **Use usr's tiers.** Read the current [usr orchestrate skill](https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/skills/orchestrate/SKILL.md)
  for native model and effort pins. Use scout for bounded read-only work, mechanic for scoped
  repairs, worker for substantial well-specified work, and expert for difficult design or
  independent review. Keep `god` Codex-native and exceptional. Choose by uncertainty and
  consequences, not task length; honor explicit owner overrides. In Codex CLI, use usr's
  native tier pins and worktree rules. Codex Cloud uses the same role criteria and tier
  policy, with a temporary ceiling of GPT-6.2 Sol at High effort. No Astra in Cloud at any
  tier; use Sol High for work that needs the highest Cloud allocation. Request model and
  effort explicitly and verify what actually ran. If the allocation is unavailable or
  unverified, keep the work with the coordinator or mark that lane unavailable. Never
  silently substitute a model or assume local usr hooks ran.
- **Claude Cloud: verify the session, keep usr's Claude pins.** The coordinator sets the
  model and effort when it starts a session; the lane cannot change them. Verify what ran
  from the session's own metadata (`session_context.model` and `effort_level`), not the
  request. Fable is prohibited by usr policy. usr's Claude Code pins are Haiku for scout,
  Sonnet for mechanic and worker, and Opus at xhigh for expert. Cloud subagents offer only
  Opus and Fable, so keep scout, mechanic and worker work with the parent, request expert
  work as Opus at xhigh, and report a child's model as requested unless it is observed.
  Cloud does not sync usr's home, so no usr hooks run: read the pinned usr skills and
  report them apart from commands run. Attach repos under their current names (Stuff is
  `laputa-systems/stuff`); the old name serves Git but not the GitHub API, so no PR or CI.
  Keep Cloud lanes independent of the host libc; installing host musl or picking another
  image is not the fix for a gate. The 2026-12-12 image was glibc Ubuntu 24.04 running as
  root. usr's pinned `xsh` is static and runs through `xsh-run`. `buildlib-run`'s musl
  CPython needs a host musl loader at 1.2.5 or newer, and Ubuntu ships 1.2.4. That dynamic
  dependency is what [static musl](docs/policy-development.md#static-musl-for-owned-linux-builds)
  and the Python-free bootstrap in the [roadmap](docs/roadmap.md#fleet-execution-workstreams-2026-12-11)
  remove, so buildlib gates wait on them; repomod lint and tests run there. Tests that
  rely on file modes to deny access fail as root; count those as host failures, not
  regressions or proof.
- **Devin Cloud: Fusion only.** Select Fusion explicitly and let Devin's native harness
  orchestrate; do not use the pi-subagent bridge, fall back to SWE-2.1/free mode, or change
  usr's separate CLI settings. If Fusion cannot be selected, hold the lane. If Fusion was
  explicitly selected but the effective mode is not visible, mark it unverified. The first
  Devin Cloud session should check its effective mode in the session UI, API, or runtime
  metadata, where available, and report the observed mode and evidence to the coordinator.
  A requested setting alone does not verify the mode; stop if a non-Fusion mode is observed.
- **Private repos merge without hosted CI**: they stay private and merge on recorded local
  verification ([private repositories](docs/fleet.md#private-repositories-merge-without-hosted-ci)).
  Public graviola does too: GitHub has run no workflow there since 2026-12-22.
- **Choose the environment for the gate.** Use Cloud for self-contained work that can be
  proved there. Pin the repo and required usr inputs, preflight the actual toolchain, and try
  narrow checkout-local setup fixes when they can unblock the lane. Use a suitable native
  host for host-only tests and fleet operations. Partial Cloud proof is not native qualification.
- **Converge owned Linux deliverables on Crabc and its native allocator (P0).** Check the packaged executable
  and native helpers for no ELF interpreter or dynamic library dependency, and verify
  their pinned runtime and allocator link provenance. Keep existing musl checks on unmigrated paths until Crabc passes equivalent gates. Container packaging or a bundled loader does not
  count. Use the [existing release gate](docs/policy-development.md#static-musl-for-owned-linux-builds);
  record noncompliant existing artifacts as producer migration work.
- **Defer macOS-only work.** GitHub-hosted macOS runners are slow and hard to schedule;
  do not use them as the fleet's fallback or put independent work on hold for them. Keep
  Linux and portable lanes moving. Park macOS-only implementation and qualification until
  the owner connects their macOS laptop. Record any required macOS gate as pending; this
  does not waive existing checks or turn Linux proof into macOS qualification.

Read [fleet operations](docs/fleet.md) and [fleet design](docs/fleet-design.md). Prefer the fleet
CLI on the authorized canonical host for live observations. If it is unavailable, use an isolated
read-only snapshot or GitHub observations and label the missing coverage. For authorized checkout
maintenance, run `fleet/repomod sync` from the canonical checkout's main worktree, then
[check for existing work](docs/fleet.md#check-for-existing-work). A ledger entry grants no authority
to dispatch, mutate live state, deploy, or publish. Never run `fix` against the live catalog while
changing repomod. Keep rules read-only, fixers as validated file plans, and PR publication in the fix flow.
