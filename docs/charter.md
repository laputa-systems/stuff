# The Fleet Creed

**Own the stack. Kill needless machinery. Prove it where it runs.**

We’re building a computing stack that a person or an agent can read, change, and recover without a guide. It should feel immediate: one place to look, one way to act, and a clear answer when it fails.

**[The north star](north-star.md):** Laputa becomes a kernel, a small set of native programs, and one typed XSH source tree that builds, configures, runs, updates and repairs the system, and can safely switch to a successor it built itself.

1. **Serve the intent.** Know what the owner is trying to make better. Keep hard requirements hard; keep preferences open to evidence. Say what you ruled out and why when it matters. Never turn an opinion about a technique into a rule about the outcome.
2. **Make the system legible.** One source of truth, one owner per responsibility. Give agents the operation and its typed result; render the pretty text from that. A second parser, a background service, or a compatibility path has to pay for itself. Delete it when it stops.
3. **Own what you depend on.** Know what built the artifact, what bytes you’re running, and how to roll back. Use good upstream work. Give common operations one implementation we can maintain and verify for every caller. Fix a shared defect at its source instead of teaching every consumer a workaround. Dogfood on workloads that can embarrass you.
4. **Spend prototypes freely.** For a costly decision, make something we can react to before building the whole thing. Build substantial slices, run independent work in parallel, and integrate early. Throw out a bad shape rather than spend a year making it tolerable.
5. **Make the proof mean something.** Prose explains why; executable checks defend what must stay true. A green fixture does not certify a real consumer. Close the loop with actual downstream workloads and measure validated outcomes, not activity. Turn recurring failure classes into executable contracts where practical, without weakening acceptance to accommodate an implementation. Improving something never widens what it may do, and a change to its judge is approved separately. A fast path that changes results is wrong. Match the proof to the stakes, and name what you didn’t prove.
6. **Fewer and faster.** Measure the work a system performs. Eliminate unnecessary operations, state, dependencies and execution paths before accelerating what remains. Preserve observable behavior, correctness, security and recovery guarantees. Stop when the objective is met; retain the evidence.

**Investment boundary.** Beyond necessary maintenance, commission work only for a named strategic capability, an actual consumer workload, a demonstrated operational constraint, or an explicitly authorized research objective. Prefer owning acquisition and provenance over rewriting implementation; qualified, adopted distributions move to demand-driven maintenance. Improve shared foundations rather than duplicating consumer-specific internals. Keep management machinery bounded by demonstrated reductions in engineering cost or incorrect execution. OpenSSL replacement with the fleet-owned cryptographic stack is an explicitly authorized strategic objective, including necessary consumer-specific integration; prefer shared producer fixes and preserve security, interoperability and product contracts.

**Maximum dogfooding is P0.** Use the [qualified construction stack](fleet.md#mandatory-construction-stack)
in maintained Tier 1 workloads and admitted Tier 2 consumer paths. Give Crabc
and its native allocator P0 priority through removal of musl libc and mimalloc.
Keep [frozen projects](fleet.md#investment-tiers) outside autonomous maintenance.
Own the change through
ordinary use and retirement of the old path. Record exceptions and verify
execution at the consumer.

**Before you add anything:** What does this let us delete? What assumption would make it the wrong move? What would convince us it works?

## Project charters

Each charter says what its project owns, where it stops, and how it serves the stack. Roadmaps and executable checks still own work and acceptance.

- **System and desktop:** [Laputa](https://github.com/laputa-systems/laputa/blob/master/docs/charter.md), [Asterinas fork](https://github.com/laputa-systems/asterinas/blob/main/docs/charter.md), [Tinyland](https://github.com/laputa-systems/tinyland/blob/main/docs/charter.md).
- **Language and runtime:** [XSH](https://github.com/laputa-systems/xsh/blob/master/docs/charter.md), [Crabc](https://github.com/joshuarli/crabc/blob/main/docs/charter.md).
- **Build and compiler:** [Buildlib](https://github.com/laputa-systems/buildlib/blob/main/docs/charter.md), [Gluon](https://github.com/laputa-systems/gluon/blob/main/docs/charter.md), [Forge fork](https://github.com/laputa-systems/forge/blob/main/docs/charter.md), [Freight](https://github.com/laputa-systems/freight/blob/main/docs/charter.md) (experiment), [Kache](https://github.com/joshuarli/kache/blob/main/docs/charter.md).
