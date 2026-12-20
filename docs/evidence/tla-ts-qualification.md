# tla-ts qualification (F0)

Date: 2026-12-19. Pin: `tla@0.0.22` (npm), source tag `tla@0.0.22`
commit `4f7bf7d755fc1520266a63256926c0c5bd792083`, tarball SHA-256
`b29c90ecc7fd6e30dbe23521186faec0d6dcf6973e59a5b267df9af5a8425c84`.
MIT licensed. Single runtime dependency: `@typescript/typescript6@6.0.2`.
Canonical TLC baseline: `tla2tools.jar` v1.8.0 (SHA-256
`b6cd3c359d6b9f5ee8af6699fb8e0e87606cbbff644954fbe79fd8f4b68da6f7`)
on Temurin 21.0.13.1.

## Controls (all on this host, Node 26.15.0)

| Control | tla-ts | Canonical TLC | Verdict |
|---|---|---|---|
| `counter.ts` (unbounded increment, `count < 3`) | exit 12, "Invariant small is violated", trace to `count = 3`, 0.5s | — | finds deliberate violation |
| `bounded.ts` (guarded increment, `count <= 3`) | exit 0, no error, 4/4 states | — | passes |
| `nondet.ts` (two actions, `x` in {1,2}) | exit 0, 7 generated / 3 distinct, depth 2 | — | explores both branches |
| `queue.tla` (bounded queue, `Len(buf) = enq - deq`) | exit 0, 31 generated / 22 distinct, depth 13, 0.12s | exit 0, 31 generated / 22 distinct, depth 13, 0.30s | **exact parity** |
| `badqueue.tla` (deq fails to increment) | exit 12, 4 generated / 4 distinct | exit 12, 4 generated / 4 distinct | **exact parity on violation** |

## Findings

- Exit codes: violation = 12, pass = 0 (same as TLC).
- Unbounded actions explode the state space (unbounded queue ran past 180s at
  millions of states/min). Bounds are mandatory; small bounded models run in
  well under a second, meeting the <5s PR-gate target.
- Nondeterminism: multiple exported actions are explored as separate
  transitions (outdegree 2 observed).
- TypeScript subset observed: module-level `let`, exported functions,
  exported invariant predicates. Class/async/closure-heavy code (the bulk of
  pilot targets) is not directly checkable; those need hand-written models
  traceable to implementation code.
- Fleet mirror (`npm.17166969.xyz`) did **not** serve `tla@0.0.22` (404);
  the pin was fetched from upstream `registry.npmjs.org` only. Offline
  reproduction requires vendoring the tarball or mirroring the package.
- Java was not preinstalled; Temurin 21 was installed via Homebrew
  (`temurin@21`) solely for the TLC parity check.

## Scope limits

A passing bounded model proves only the modeled abstraction. It does not
establish implementation correctness. All pilot models must document
abstractions, bounds, atomicity, and environmental assumptions, and any
counterexample must be reproduced against real code before fixing.
