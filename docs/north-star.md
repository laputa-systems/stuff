# The North Star

**Laputa is a kernel, a small set of native programs, and one typed XSH source tree that builds, configures, runs, updates and repairs the system. XSH decides. Native programs do the heavy work. A running system can build its own successor and safely switch to it.**

This is where the whole fleet is heading (owner, 2026-12-22). The [Fleet Creed](charter.md) says how we work, and the [roadmap](roadmap.md) says what is approved now. This page approves no work by itself.

## Why

Most distributions are held together by shell, Make, configuration formats and helper programs that nobody designed to fit together. We own the language, the build tools, the package manager and the init system, so one typed language can do that job. A person or an agent can then read the exact code that configures a network interface, change it, test it, and activate or undo the change on the same machine.

Progress is the machinery we delete, not the lines we rewrite in XSH.

## Four eras of the fleet

These eras describe the increasing depth of integration, not four sequential campaigns or release gates. Work can span eras; an earlier capability still needs maintenance and qualification as later research proceeds.

| Era | Objective | What progress looks like |
| --- | --- | --- |
| 1. Component sovereignty | Own the dependencies and their delivery. | Pinned, qualified, reproducible producers; known provenance, controlled releases and rollback; upstream code retained where it serves the contract. |
| 2. Vertical integration | Make the owned components work as one stack. | Real downstream adoption; shared foundations replace duplicated machinery; the compiler, runtime, kernel, build engine and distribution are co-designed where that pays. |
| 3. Semantic integration | Unify how the system expresses construction, composition and operation. | XSH provides typed, discoverable operations; artifact identities, dependencies, effects and lifecycle contracts compose across layers without conflating their semantics. The system can explain what a change affects. |
| 4. Self-evolving system | Make the system capable of developing and safely evolving itself. | A running Laputa can inspect its own source and state, check changes, rebuild what is needed, activate a successor or restart affected services, and recover independently when a change fails. People and agents use the same interfaces. |

Our current strategic center of gravity is the transition from vertical to semantic integration. Component sovereignty remains a prerequisite; self-hosting is an early concrete step toward the fourth era, not proof that the entire destination has been reached.

The opportunity is not merely to rewrite the stack in one language. It is to eliminate incidental machinery by giving the system a coherent account of its own construction, composition and operation. Reuse existing foundations rather than inventing a universal graph engine: build actions, package generations and live state have different correctness and caching contracts. Preserve meaningful isolation and independent recovery; declared effects are not a substitute for enforced confinement.

Judge each investment by the capability it unlocks and the machinery it removes. Keep exploratory prototypes cheap, and strengthen qualification when a real consumer is about to depend on the result. The [roadmap](roadmap.md#strategic-era-framing) maps approved work to this framing; the eras themselves authorize no additional work.

## Where the line is

- **XSH replaces glue, not products.** Build steps, configuration, services, updates and recovery are XSH. Browsers, compilers, codecs, filesystems and databases stay native.
- **The system runs no incidental commands.** It never starts a program only to read or change its own state. Starting a real program, such as a browser or a compiler, is fine.
- **Large upstreams keep their own build systems for now.** We pin and confine the builds of projects such as Chromium, LLVM and Node. This is today's policy, not a permanent limit: Buildlib may take over more of an upstream's build graph when that shows a clear benefit (owner, 2026-12-22). No such work is planned. Gluon stays our Meson and Ninja.
- **Foundations stay separate projects.** Laputa's repository holds the whole distribution. XSH, Buildlib, Gluon, Crabc and Kache keep their own repositories because other projects use them.

## Who owns what

| Question | Owner | Can the result be cached? |
| --- | --- | --- |
| How is this artifact built from verified inputs? | Buildlib | Yes |
| Which artifacts make up this system? | Laputa's package manager (PM) | Yes, as an immutable generation |
| What is running, and how does it change safely? | Laputa and xinit | No. A restart that worked yesterday must still run today |

Buildlib owns verified downloads and general build graphs. PM owns package rules, runtime dependencies, trust and generations, and uses Buildlib to build. Buildlib never depends on Laputa. Installing a package never needs Buildlib, which keeps the Base profile small.

## What hot reload means

An edit never changes the running system directly. It produces a new checked generation, and the kind of change decides how that generation takes effect:

| Change | Takes effect by |
| --- | --- |
| Service configuration | Reload, or restart if the service cannot reload |
| Service code or a dependency | Restart of the affected services |
| Network or firewall policy | Checked replacement that restores the old policy on failure |
| Kernel, libc, XSH runtime or xinit | Reboot into the new generation |

If the new generation is unhealthy, the system returns to the previous one. This extends Laputa's existing [generation activation](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#r5-activate-installed-generations-and-roll-back-safely). It is not a second update mechanism.

## Phases

Each phase leaves something useful on its own.

| Phase | Done when | Work |
| --- | --- | --- |
| 1. Self-hosting | An installed Laputa builds, boots and rolls back its successor | Approved: [SH1–SH3](roadmap.md#campaign-laputa-self-hosting-fleet-os-approved-2026-12-21-tier-1) |
| 2. One C build engine | Laputa and git-build both build through Buildlib, and the replaced code is deleted | Approved, after Buildlib's Python removal and SH1: [Buildlib campaign](https://github.com/laputa-systems/buildlib/blob/main/docs/roadmap.md#campaign-one-c-build-engine) |
| 3. Content-based reuse | A changed header, flag or compiler rebuilds exactly what it should, and a corrupt cache entry is refused | Only a [test of confined build actions](roadmap.md#confined-build-actions-test) is approved (2026-12-23) |
| 4. No incidental commands | A traced boot, update and recovery runs only listed programs | Measurement approved 2026-12-23: Laputa's `census-workstation`. Each removal follows from what it shows |
| 5. Self-editing | Editing one service on a running system checks, activates and rolls back only that service | Not approved |

Phase 3 needs real enforcement first. XSH effects describe what a script does but do not confine the native programs it starts. PM can confine a build, but only on request and only on a kernel with Landlock, which the pinned Asterinas kernel lacks.

## What we are not doing

- We are not building general GNU Make, CMake or Autotools compatibility. Support grows only when a package we need requires it.
- We are not moving Laputa's XSH Kbuild into Buildlib while Linux is its only user.
- We are not adopting Bazel or Nix, or adding another scheduler or a remote execution service.
- We are not treating self-hosting as building a compiler from nothing. A pinned compiler is a fine starting point.
