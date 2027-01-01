# The North Star

**Laputa is a kernel, a small set of native programs, and one typed XSH source tree that builds, configures, runs, updates and repairs the system. XSH decides and implements. A small native substrate supplies mechanisms that XSH cannot yet express or execute competitively. A running system can build its own successor and safely switch to it.**

**And then further: a self-evolving operating system, written in its own formally specified language, that compiles itself, runs on its own kernel, and builds specialized operating systems for its own workloads.**

The first statement is where the fleet is heading now (owner, 2026-12-22; expanded 2026-12-29). The second is the full ambition, [Eras 5 and 6](#eras-5-and-6-what-we-want) (owner, 2026-12-25). The [Fleet Creed](charter.md) says how we work, and the [roadmap](roadmap.md) says what is approved now. This page approves no work by itself.

## Why

Most distributions are held together by shell, Make, configuration formats and helper programs that nobody designed to fit together. We own the language, the build tools, the package manager and the init system, so one typed language can do that job. A person or an agent can then read the exact code that configures a network interface, change it, test it, and activate or undo the change on the same machine.

Build a broad set of standard XSH packages around a small runtime. A person or agent who knows how to read JSON should recognize the same conventions for opening files, reporting errors and releasing resources in the TOML and YAML packages. Maintaining the packages together lets us test them all with each new compiler. Programs should import them separately so a JSON reader carries no YAML parser.

Progress is the machinery we delete, not the lines we rewrite in XSH.

## Six eras of the fleet

Eras 1 to 4 make Laputa a system that builds and repairs itself. Eras 5 and 6 make it an operating system of its own, written in its own language from the applications down to the hardware.

These eras describe the increasing depth of integration, not four sequential campaigns or release gates. Work can span eras; an earlier capability still needs maintenance and qualification as later research proceeds.

| Era | Objective | What progress looks like |
| --- | --- | --- |
| 1. Component sovereignty | Own the dependencies and their delivery. | Pinned, qualified, reproducible producers; known provenance, controlled releases and rollback; upstream code retained where it serves the contract. |
| 2. Vertical integration | Make the owned components work as one stack. | Real downstream adoption; shared foundations replace duplicated machinery; the compiler, runtime, kernel, build engine and distribution are co-designed where that pays. |
| 3. Semantic integration | Unify how the system expresses construction, composition and operation. | XSH provides typed, discoverable operations; artifact identities, dependencies, effects and lifecycle contracts compose across layers without conflating their semantics. The system can explain what a change affects. |
| 4. Self-evolving system | Make the system capable of developing and safely evolving itself. | A running Laputa can inspect its own source and state, check changes, rebuild what is needed, activate a successor or restart affected services, and recover independently when a change fails. People and agents use the same interfaces. |
| 5. Language sovereignty | Make XSH the language the system is written in, not only the one that directs it. | The XSH toolchain is written in XSH and compiles itself to native code. Compilers, services and system engines written in XSH match or beat the programs they replace, and those programs are deleted. Lean defines what the language means, and every backend is checked against it. |
| 6. Kernel sovereignty | Make XSH the language of the whole operating system, down to the hardware. | Laputa runs on a kernel written in XSH, above a small trusted hardware layer. Applications, services and the kernel share typed interfaces, one error model and capabilities that the kernel enforces. The same source builds a workstation, a server, or an image with one application and only the kernel parts it uses. |

Our current strategic center of gravity is the transition from vertical to semantic integration. Component sovereignty remains a prerequisite; self-hosting is an early concrete step toward the fourth era, not proof that the entire destination has been reached.

In Eras 1 to 4, the opportunity is not merely to rewrite the stack in one language. It is to eliminate incidental machinery by giving the system a coherent account of its own construction, composition and operation. Reuse existing foundations rather than inventing a universal graph engine: build actions, package generations and live state have different correctness and caching contracts. Preserve meaningful isolation and independent recovery; declared effects are not a substitute for enforced confinement.

Judge each investment by the capability it unlocks and the machinery it removes. Keep exploratory prototypes cheap, and strengthen qualification when a real consumer is about to depend on the result. The [roadmap](roadmap.md#strategic-era-framing) maps approved work to this framing; the eras themselves authorize no additional work.

## Eras 5 and 6: what we want

This section is meant to be ambitious. It records the destination, so that work done for other reasons can lean toward it. No campaign is approved here.

**A language that carries itself.** XSH is written in XSH. Its compiler builds itself, and two builds in a row are identical. One language covers a one-line command, a build, a service, a database engine and a page-table update. There is no second "kernel dialect": a target such as `xsh-freestanding-amd64` permits fewer operations, and the checker enforces that. A program that must not allocate, block or panic says so, and the compiler proves it.

**One typed interface at every boundary.** A program's parameters, results, errors, effects and required authority are types that another program or an agent can read before calling it. The same interface becomes a direct call between trusted parts, a message to a service, or a system call, and the caller can always see which one it is. Text and `argv` stay for compatibility with other systems.

**Authority you can see and hand over.** A program holds a directory, a network endpoint or a device because something gave it that capability. The kernel enforces it, the checker verifies its use, and a child never holds more than its parent. An agent, a build, a service and a desktop application are confined by the same mechanism.

**A system that can explain itself.** The scheduler, memory, I/O and capabilities are typed objects to query, not text to scrape from `/proc`. An agent looking into a fault asks which task waited, for what, and who held it, and gets the answer from the same records the kernel uses.

**An operating system per workload.** Buildlib composes a bootable image from an application and exactly the kernel parts it needs. Boxes runs a Stats collector, an XMCP server, a simulation or a disposable agent environment as its own small system on Firecracker, beside full Laputa guests.

**Proof where it pays.** The language has a formal meaning already. Carry it down: a checked compiler first, then the allocator, the capability rules and the page tables.

### The way there

Each step must leave something useful, run as evidence, and stand on its own if we stop there.

| Step | Done when |
| --- | --- |
| L1. Native compilation | Fleet programs run as compiled XSH in production, with the interpreter's results and tracebacks. Under way in the [XSH roadmap](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#campaign-native-compilation) |
| L2. XSH in XSH | A frontend written in XSH replaces its Rust counterpart part by part, after the [conditions already recorded](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#xsh-in-xsh) hold |
| L3. Fixed point | The compiler builds itself, and the second and third builds are identical |
| L4. A systems language | Unboxed layouts, explicit ownership of resources, atomics, and code that provably does not allocate. The Rust left in the runtime is listed and shrinks |
| L5. Native engines | A storage, network or database engine in XSH beats the native one on a real fleet workload, and the old one is deleted |
| K0. Freestanding | An XSH program without a host or libc boots in QEMU and writes to the serial port |
| K1. First kernel part | One XSH component runs inside Asterinas on OSTD, its small trusted layer |
| K2. Kernel core | Timers, memory allocation, tasks and synchronization are XSH |
| K3. A service on its own | An XSH network service runs over virtio without an operating system under it |
| K4. First real use | Boxes runs one useful workload this way, and it beats the smallest Linux guest that does the same job |
| K5. Isolation | The XSH kernel runs applications separated by hardware |
| K6. Home | Laputa builds, boots, repairs and rolls back itself on its own kernel |
| K7. Its own foundation | We keep OSTD, or replace it, on evidence |

Asterinas is the bridge. It is already Laputa's second kernel, and it separates its services from OSTD, so XSH can replace it from the inside instead of starting from an empty directory. Linux and Asterinas stay the references: the tests that qualify Laputa on both become the tests an XSH kernel must pass.

**Cheap tests to run first.** Our native compiler already turns XSH into Rust without unsafe code, and OSTD is made for kernel services in safe Rust, so K1 may not need a freestanding backend at all. Nobody has tried it. Before K3 and K4, measure the start time and memory of our smallest Linux guest on Firecracker, because that is what a single-application image has to beat.

**What opens each era.** Era 5 opens as L1 finishes. A kernel campaign needs L1 done, one K1 component that works, and the owner's approval. Until then, prefer the option that keeps these doors open when two designs are otherwise equal, and don't delay today's work for them.

**Worth studying:** [MirageOS](https://mirage.io/), which builds single-application kernels in OCaml; [OSTD and Asterinas](https://asterinas.github.io/book/); Theseus, RedLeaf and Singularity, which rely on a safe language for isolation; and seL4, for capabilities and proof.

## Where the line is

Owner direction, 2026-12-29: the [Rust displacement and standard-library consolidation campaign](roadmap.md#campaign-rust-displacement-and-xsh-standard-library-consolidation) moves the former glue-only boundary for core server, desktop and fleet tooling now. This is scoped work that can precede full Era 5 self-hosting; the remaining compiler and kernel gates still stand.

- **XSH is the ordinary implementation language, not only the glue.** Prefer typed standard-library routines for general reusable capabilities, existing shared libraries for domain contracts, and XSH applications for core product policy and algorithms. Retain a narrow justified native substrate for boot, ABI, resources, security, device operations and measured hot mechanisms. Port admitted engines progressively only with independent correctness, performance and real consumer qualification. Keep optimized Rust implementations as separate oracles when useful; do not rebuild or ship them by default. A native kernel, compiler bootstrap, codec or browser engine is not an unconditional target for rewriting.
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
- We are not starting an XSH kernel or a unikernel yet. [Eras 5 and 6](#eras-5-and-6-what-we-want) say what comes first.
- We are not treating self-hosting as building a compiler from nothing. A pinned compiler is a fine starting point.
