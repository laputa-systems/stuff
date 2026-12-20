# arm64 userspace emulation shootout (S0 and S1)

Measured 2026-12-20 on the Threadripper host. This records the empirical half of the
[roadmap entry](roadmap.md) "arm64 userspace emulation on amd64". It compares the installed
`qemu-aarch64` against HexRaysSA/rax and sylirre/arm64emu-user on a corpus of static aarch64
musl binaries. Results are development evidence only. Native arm64 stays authoritative, and
emulators are always named on the command line, never registered with binfmt_misc
([policy](fleet.md#emulation-on-linux-hosts)).

## Verdict

- **No candidate passes the 2x gate.** A candidate had to match qemu's results and run the
  fleet tests at least 2x faster. Neither did, so qemu-user stays the functional-test
  baseline.
- **rax-user** is 5x to 44x slower than qemu on every real workload (CPU time), fails every
  test in an XSH native-test trial, and differs from qemu on 105 of qemu's 827 Crabc tests. Its AArch64 JIT
  does engage, but 97% to 99.6% of its cycles run in the interpreter and memory helpers.
- **arm64chroot (arm64emu-user, `-j`)** matches qemu byte for byte on zstd, SQLite and BusyBox,
  at 0.69x to 1.32x of qemu's CPU time, and starts short XSH processes 2.2x (JIT) to 3.8x
  (interpreter) faster than qemu. It crashes on `xsht test`, and 155 of 253 Crabc test
  binaries exit non-zero under it (335 of qemu's tests never report), so it cannot run the XSH or
  Crabc suites today.
- **Short-lived processes are all translation overhead.** `xsh --startup` executes 1.6 M guest
  instructions. Natively it takes 1.4 ms; under qemu 75 ms, with 100% of sampled cycles in
  qemu's own code and none in generated code.
- Native arm64 pass/fail references are **pending**: no hosted `ubuntu-26.04-arm` job ran
  these suites for the pinned inputs (see [Gaps](#gaps)).

## Method

- **Host.** Threadripper (Zen 5), 32 CPUs, 62 GB, Alpine, Linux 7.3.9, rustc
  1.102.0-nightly (2026-11-08), clang 23.1.7, gcc 15.2.0. The host also runs production
  services and other sessions, so it was never idle.
- **Metric.** CPU time (user plus system, from `wait4` rusage of the whole process tree) is the
  primary number, because the host load makes wall time noisy. Wall time and peak RSS are
  recorded with it. Each sample records the 1-minute load at its start.
- **Gate.** Each repetition waited up to 100 to 200 s for a load below 8. Of 100 corpus samples,
  91 started below 8 (range 3.6 to 27.0). All 598 cold-start samples started between 6.1 and
  6.8. Samples above 8 are in the evidence file; the Crabc and XSH rows carry them, so read
  those rows as "busy host: paired ratio".
- **Repetitions.** Five interleaved repetitions of the whole corpus, with the emulator order
  rotated each time. Tables give the median and the min-max spread. "x qemu" is the median of
  per-repetition CPU ratios against qemu from the same repetition.
- **Cold and warm.** None of the three emulators keeps a translation cache between runs, so
  "cold" can only mean a cold host page cache. The first-run wall column is repetition 0; the
  other columns are all five repetitions. Repetition 0 shows a cold-cache penalty on file-heavy rows (Crabc under qemu: 12.4 s wall against a 3.6 s median).
- **Pass.** Output files of every step must hash equal to the native amd64 run of the same
  source (zstd, BusyBox), or the speedtest1 result labels and SQL script output must match
  (SQLite). Test suites pass when every test reports `ok`, and the full-suite runs are diffed
  per test name against qemu.
- **Child processes.** Without binfmt, qemu-user cannot `execve` an aarch64 child (`ENOEXEC`).
  Where a suite spawns `xsh`, a two-line `#!/bin/sh` wrapper that runs
  `qemu-aarch64 REAL "$@"` stands in for the child; this is still explicit invocation. rax-user
  and arm64chroot run children in process. arm64chroot sees only its rootfs (Alpine
  minirootfs 3.25.1 aarch64, with the work directory bind-mounted at the same path), and rax
  uses the same rootfs through `--sysroot`.
- **Not measured.** Memory-ordering behaviour, anything that needs a kernel, and macOS.

## Pinned inputs

| Input | Pin | License |
|---|---|---|
| qemu-aarch64 | 11.1.4, `/usr/bin/qemu-aarch64` (Alpine package) | GPL-2.0, used as an installed tool |
| rax | HexRaysSA/rax `9a2a7762e20bd44efca4dc9c475f19b2a0f0d11a`, `rax-user` with default features (`kvm`, `smir-jit`) | MIT AND BSD-3-Clause in `Cargo.toml`. The repository also holds GPL-2.0-or-later and LGPL-2.1-or-later material: the Hexagon opcode table is generated from QEMU v9.0.0 sources, and reference fixtures are excluded from the crate |
| arm64emu-user | sylirre/arm64emu-user `90fe88ca71794d29eecddc4b8925d68b79a2c342`, binary `arm64chroot` | Apache-2.0; its NOTICE says no third-party source is included |
| XSH | release `release-2c2d92ae5abc81c2e9e00796193e5fa0a4efe237`, `xsh` and `xsht`, aarch64 and x86_64 musl assets; tests from `git archive` of the same commit | Apache-2.0 |
| Crabc | joshuarli/crabc `4162c56dd6e9c39d2d141c69a0ea902a70cfbdd3` (`origin/main`), `crabc-rs` tests, cross-built by rustc nightly-2026-11-09 | MIT OR Apache-2.0 |
| BusyBox | 1.38.0, `defconfig` plus `CONFIG_STATIC=y`, `CONFIG_TC=n` | GPL-2.0 |
| SQLite | 3.55.0 (`sqlite-src-3550000.zip`); amalgamation and `speedtest1.c` | public domain |
| zstd | 1.6.0, `HAVE_THREAD=0` | BSD-3-Clause or GPL-2.0 |
| Guest libc | musl 1.2.6-r7 (`musl-dev`, Alpine 3.25) with compiler-rt builtins 23.1.6 | MIT |
| Guest rootfs | alpine-minirootfs-3.25.1-aarch64, sha256 `ec3045bc27d4fdb0a6f4405f7f8a71058477832225c03f853f062e949d442964` | various |

Builds used no emulation. XSH is the release artifact built natively by its own workflow.
BusyBox, SQLite and zstd are cross-compiled with host clang and lld against the Alpine musl
sysroot. Crabc tests are cross-compiled with `cargo test --no-run` and
`-C linker=rust-lld -C target-feature=+crt-static`. The x86_64 references use host gcc and the
same sources. Crabc's own rule that AArch64 is never emulated applies to its qualification;
this study uses its Rust tests as a workload only.

Build costs:

| Candidate | Build | Result |
|---|---|---|
| rax-user | `nice -n 19 cargo build --release --locked --bin rax-user -j 8`: 12 min 37 s wall, 723 s user, 8.3 GB peak RSS, 109 crates, one fat-LTO codegen unit | 23.6 MB stripped |
| arm64chroot | `nice -n 19 make -j8`: 6.7 s wall, 17 s user, C11 and libc only | 1.07 MB |

## Corpus and results

Sizes were chosen so rax finishes in seconds. CPU time, five repetitions:

| Item | Emulator | CPU ms median [min-max] | Wall ms median | First-run wall ms | CPU x native | CPU x qemu (paired median) | Pass | Load at start |
|---|---|---|---|---|---|---|---|---|
| zstd 1.6.0: -3 compress + decompress of 4 MiB | native amd64 | 20.2 [18.0-22.3] | 21.5 | 34.6 | 1.0 | - | 5/5 | 4.25-7.73 |
|  | qemu-aarch64 11.1.4 | 101 [89.9-103] | 103 | 107 | 5.0 | 1.00 | 5/5 | 4.31-7.73 |
|  | rax-user (smir-jit) | 4160 [3949-4229] | 4180 | 4180 | 205.9 | 41.06 [39.19-44.47] | 5/5 | 4.36-7.73 |
|  | arm64chroot -j | 127 [124-134] | 132 | 136 | 6.3 | 1.32 [1.23-1.38] | 5/5 | 4.25-7.67 |
|  | arm64chroot (interp) | 759 [723-774] | 774 | 762 | 37.6 | 7.50 [7.34-8.14] | 5/5 | 4.25-7.99 |
| SQLite 3.55.0: speedtest1 --size 1 + 12k-row SQL script | native amd64 | 22.8 [22.7-26.7] | 38.7 | 38.7 | 1.0 | - | 5/5 | 4.13-7.67 |
|  | qemu-aarch64 11.1.4 | 387 [376-407] | 407 | 407 | 17.0 | 1.00 | 5/5 | 4.13-7.62 |
|  | rax-user (smir-jit) | 8300 [8077-8484] | 8322 | 8545 | 364.0 | 21.29 [20.41-22.18] | 5/5 | 4.31-7.62 |
|  | arm64chroot -j | 274 [261-291] | 277 | 296 | 12.0 | 0.69 [0.67-0.76] | 5/5 | 4.13-7.65 |
| BusyBox 1.38.0: awk, sort, sha256sum, gzip, gunzip, sed (6 processes) | native amd64 | 72.5 [68.4-77.9] | 79.2 | 116 | 1.0 | - | 5/5 | 3.65-7.44 |
|  | qemu-aarch64 11.1.4 | 590 [554-617] | 592 | 620 | 8.1 | 1.00 | 5/5 | 4.04-7.44 |
|  | rax-user (smir-jit) | 25945 [24214-26711] | 26010 | 25854 | 357.9 | 43.68 [41.85-44.72] | 5/5 | 4.04-7.44 |
|  | arm64chroot -j | 591 [560-632] | 594 | 593 | 8.2 | 1.02 [0.96-1.03] | 5/5 | 3.7-6.3 |
|  | arm64chroot (interp) | 3875 [3750-4053] | 3930 | 3877 | 53.4 | 6.57 [6.28-6.76] | 5/5 | 3.7-7.65 |
| Crabc crabc-rs tests: 50 binaries, 159 tests | native amd64 | 46.8 [39.2-54.9] | 831 | 2125 | 1.0 | - | 5/5 | 3.95-27.04 |
|  | qemu-aarch64 11.1.4 | 1766 [1647-1876] | 3592 | 12374 | 37.7 | 1.00 | 5/5 | 3.65-25.44 |
|  | rax-user (smir-jit) | 9185 [8260-9843] | 12401 | 12401 | 196.3 | 4.98 [4.40-5.97] | 5/5 | 3.59-18.06 |
|  | arm64chroot -j | 920 [865-1354] | 1929 | 1871 | 19.6 | 0.52 [0.46-0.78] | 0/5 | 4.04-9.04 |
| XSH native tests: `xsht test` cut, comm, uniq (49 tests) | native amd64 | 1137 [1048-1190] | 990 | 1500 | 1.0 | - | 5/5 | 3.78-10.59 |
|  | qemu-aarch64 11.1.4 | 54458 [53204-55257] | 29312 | 30016 | 47.9 | 1.00 | 5/5 | 3.95-14.78 |

Cold-start and short-process rows are in [Overhead split](#overhead-split).

**Pass/fail beyond the timed subset.** The full Crabc `crabc-rs` set is 253 test binaries,
run once per emulator with `--test-threads=1` and compared per test name with qemu's 827
tests (759 ok, 63 failed, 5 ignored):

| Emulator | Tests seen | ok | failed | Differs from qemu | Binaries with non-zero exit |
|---|---|---|---|---|---|
| native amd64 (x86_64 build) | 810 | 790 | 16 | 45 (all qemu failures) | 15 |
| qemu-aarch64 | 827 | 759 | 63 | - | 54 |
| rax-user | 823 | 725 | 94 | 105 (69 pass on qemu, 36 fail on qemu) | 65 |
| arm64chroot -j | 492 | 460 | 28 | 24 of the 492 seen; 335 qemu tests never ran | 155 |

qemu fails 45 tests that pass on native amd64, among them tests with x86_64-specific names and
tests that spawn children; the causes were not triaged. XSH native tests (`xsht test`, cut, comm, uniq):

- native amd64: 49 of 49 pass.
- qemu with wrapper children: 49 of 49 pass.
- rax-user: 0 of 35 pass in a trial run. Each test fails in `xsht`'s temp-directory setup with
  `fchmodat(AT_FDCWD, dir, 0755, AT_SYMLINK_NOFOLLOW) = EPERM`. A standalone C program issuing
  the same call under rax succeeds, so the cause is not isolated.
- arm64chroot, with or without `-j` or `--no-predecode`: the emulator process itself dies with
  SIGSEGV on `xsht test` before the first test; `xsh` scripts and `xsht --version` run fine.

## JIT engagement

**Finding: rax's AArch64 user JIT engages, but it carries a small share of real programs.**

Evidence, all on the symbolized build of the pinned commit:

| Probe | Result |
|---|---|
| Pure ALU loop, 20 M iterations (CPU) | native 27 ms, qemu 33, rax 43; with `RAX_NO_JIT=1` 6,267 ms (145x slower) |
| Same loop, 200 M iterations | native 228 ms, qemu 276, rax 399 (1.45x qemu) |
| `RAX_A64_JIT_HOT_THRESHOLD` 1 and 100000 on the 20 M loop | 56 and 61 ms, so promotion tracks the knob |
| zstd -3 of 1 MiB | rax 496 ms; `RAX_NO_JIT` 2,473; threshold 100000: 1,741; `RAX_JIT_NO_MEM`: 1,733; qemu 27 |
| BusyBox awk, 20,000 iterations | rax 11.3 s; `RAX_NO_JIT` 21.1 s; qemu 0.21 s |
| `perf record` share of cycles in the `memfd:rax-jit-slab` JIT code | C loop 50.8%; zstd 2.6%; SQLite 2.7%; BusyBox awk 1.0%; `xsh` 3 M-iteration loop 0.4%; `xsh --startup` 0% |
| Top host symbols for zstd, SQLite and awk | `AArch64Cpu::translate_address_span` 21% to 29%, `FrameArena::write` under `with_coherent_host_write` 7% to 16%, SipHash `RandomState::hash_one` and `Hasher::write` about 10% together, `PauthControls::layout` 3% to 6%, `jit_note_write` 3% |

The source read agrees: regions are promoted after 64 hits (`A64_JIT_HOT_THRESHOLD`), and loads,
stores, atomics and fallback instructions in JIT'd regions call back through function pointers
(`load_fn`, `store_fn`, `insn_fallback_fn`). rax exposes no counter for native-retired
instructions. `perf` on the `memfd:rax-jit-slab` mapping is the available proxy, and it
counts cycles, not instructions.

**arm64chroot** has a counter: `A64_JIT_STATS=1` reports instructions executed through the
interpreter helper. zstd of 1 MiB executed 28.96 M instructions with 1,478 in the helper
(0.01%); `xsh --startup` executed 1.64 M with 1,391 in the helper (0.09%). So over 99.9% of its
guest instructions retire natively.

## Overhead split

CPU time of short XSH processes, milliseconds, medians with min-max. The first four rows have
22 samples per cell and the loop rows seven; every sample started at load 6.1 to 6.8.

| CPU ms, median [min-max] | native amd64 | qemu-aarch64 | rax-user | rax-user RAX_NO_JIT | arm64chroot -j | arm64chroot interp |
|---|---|---|---|---|---|---|
| static C hello (floor) | 0.4 [0.3-0.8] | 3.4 [3.1-4.1] | 1.8 [1.6-2.2] | 1.5 [1.2-1.9] | 8.7 [8-9.3] | 8.3 [7.6-9.1] |
| `xsh --startup` | 1.4 [1.1-3.9] | 75.2 [70.7-83.8] | 102 [97.1-111] | 88.8 [85.3-95.3] | 33.7 [31.9-37.6] | 19.9 [18.9-22] |
| `xsh empty.xsh` (prints one line) | 1.4 [1.2-23.7] | 76 [72.1-126] | 115 [110-23411] | 94.3 [88.9-100] | 42 [39.4-46.2] | 22.6 [20-24.2] |
| `xsh small.xsh` (2,000 loop iterations) | 1.8 [1.5-4.6] | 91.5 [83.6-234] | 702 [688-738] | 595 [575-603] | 81.7 [75.8-85.4] | 61.1 [56.2-64.9] |
| `xsh` 20,000 iterations | 2.8 [2.5-4.3] | 102 [99.3-257] | 5506 [5431-5614] | - | 97.9 [93-103] | 182 [181-186] |
| `xsh` 40,000 iterations | 4 [3.5-5.1] | 124 [117-263] | 10889 [10643-11393] | - | 110 [106-124] | 325 [317-341] |

One `xsh empty.xsh` rax sample took 23.4 s; the median ignores it.

Linear fit of the two loop rows, CPU ms (intercept is startup plus translation; slope is per
1,000 loop iterations):

| | native | qemu | rax-user | arm64chroot -j | arm64chroot interp |
|---|---|---|---|---|---|
| intercept | 1.6 | 80.9 | 122.9 | 85.5 | 38.9 |
| slope per 1k iterations | 0.06 | 1.07 | 269 | 0.62 | 7.15 |
| slope x native | 1 | 18 | 4,500 | 10 | 120 |

What it says:

- **Startup is translation.** `xsh --startup` runs 1.64 M guest instructions in 1.4 ms natively.
  qemu takes 75 ms. `perf` puts 100% of its 79 samples in the qemu binary and none in
  generated code. Even `small.xsh` shows 1.1% in generated code. At qemu's steady-state
  slowdown of 18x, translation stops dominating only for programs that run longer than about
  4 ms natively (75 ms / 18). Nearly every XSH child process is shorter.
- **rax adds cost on cold start.** `xsh --startup` takes 102 ms with the JIT and 89 ms with
  `RAX_NO_JIT=1`: about 13 ms of JIT compilation that buys nothing in a 100 ms process. Its
  steady state on XSH's interpreter loop is 4,500x native, so it never amortizes.
- **arm64chroot's interpreter wins short runs.** Its interpreter starts `xsh` in 20 ms against 34 ms
  with `-j`; the JIT breaks even near 2,100 loop iterations (about 14 ms of work). Its steady
  state with `-j` (10x native) beats qemu (18x).
- A process-heavy suite such as `xsht test` is spawn-dominated: under qemu, 49 tests cost
  54 s of CPU against 1.1 s natively. The cold-start rows suggest arm64chroot would run it
  about 2x faster than qemu if it could. That is a projection, not a measurement.

Engagement probes and `perf` runs are single-session spot checks, not part of the five-repetition
corpus.

## Specialization assessment

Question: could a musl-only, Rust-first rax serve fleet functional tests?

- **What is cuttable without touching the AArch64 Linux path.** Other guest ISAs (x86-64, i386,
  ARM32, RISC-V, Hexagon, eBPF), the Windows and macOS user personalities, system mode (VM
  runtime, devices, KVM) and the machine CLI. In the symbolized `rax-user` the pieces that
  are not needed measure about 8.7 MiB of 18.9 MiB of symbol bytes: x86-64 guest 4.2,
  Windows 2.3 and Darwin 1.5, about 8 MiB before the smaller RISC-V, Hexagon and eBPF pieces. The
  Hexagon opcode table is generated from GPL-2.0-or-later QEMU inputs, so dropping Hexagon
  also drops that license dependency from the crate.
- **What is not separable.** The SMIR lift and lower pipeline (3.7 MiB; `src/smir` is over a
  million lines including tests) is shared by every ISA and is the JIT. A cut
  keeps it whole, so a specialization removes breadth, not complexity.
- **Size.** About 2.2 M lines of Rust in the repository (src 2.1 M including 600 k in `user/`
  and 1.0 M in `smir/`), 109 crates in the build graph, 12.6 min and 8.3 GB for one release
  build at the pinned flags. A cut tree is estimated to be about half the symbol bytes. Its
  build time was not measured; the cost is one fat-LTO codegen unit, so expect minutes, not
  seconds.
- **Assessment.** Size and build time are tolerable for an owned fork, but cutting breadth does
  not touch the measured problem. The cost of rax on real code is in its memory-access
  path and in the interpreter that runs 97% to 99.6% of cycles, not in unused ISAs. A
  musl-only fork is feasible and lands nothing unless the load/store path is reworked at
  the same time.
- **arm64chroot, for comparison.** 64.8 k lines of C11 (13.3 k of them JIT), no dependencies,
  6.7 s build, a 1 MB binary, differential tests against qemu (`make test-jit`). Its JIT has
  four host backends, a linear IR and an `A64_JIT_STATS` fallback counter. Specialization
  to musl is not the question there: the open question is correctness under real suites
  (the `xsht` SIGSEGV, 155 Crabc binaries with a non-zero exit).

## 2x gate verdict

| Item | rax-user vs qemu | arm64chroot -j vs qemu |
|---|---|---|
| zstd | 41x slower | 1.32x slower |
| SQLite | 21x slower | 1.45x faster |
| BusyBox | 44x slower | 1.02x (parity) |
| Crabc 50-binary subset | 5.0x slower | 1.9x faster, but 16 of 159 tests did not run |
| XSH native tests | 0 of 35 pass | crashes |
| short XSH process start | 1.4x slower | 2.2x faster (3.8x interpreter) |

**The gate fails.** rax-user matches neither qemu's results nor its speed. arm64chroot matches
qemu on the three single-process workloads and is faster on SQLite and cold start, but not 2x
on any workload that completes in both, and it cannot run the XSH or Crabc suites.

## Investment criteria

These are the roadmap's criteria. The 2x gate decides replacement only; they weigh a fork.

| Criterion | rax | arm64emu-user |
|---|---|---|
| Headroom | Large in principle: 97% to 99.6% of cycles are outside JIT'd code on real workloads, and qemu does the same work in 1/5 to 1/44 of rax's CPU time. Pure-ALU code is already within 1.45x of qemu | Small against qemu on throughput (0.7x to 1.3x), real on cold start (2x to 3.8x), where its interpreter beats its own JIT |
| Coverage gaps | `fchmodat` EPERM stops every XSH test; 94 Crabc tests fail (69 that qemu passes); an `xsh` run is 250x qemu's per-iteration cost; no native-retired counter | `xsht test` SIGSEGV in the emulator; 155 of 253 Crabc binaries exit non-zero; `fchmodat2` is not implemented (ENOSYS); in one calibration run the SQL script took 88 s wall but 1.9 s CPU in interpreter mode (not explained) |
| JIT architecture | Interpreter first, SMIR lift/optimize/lower to host code after 64 hits, region chaining up to 128 hops; every memory and atomic operation calls a helper through a pointer; host `translate_address_span`, SipHash maps and PAuth layout sit on the store path | Predecoded interpreter, linear IR, one liveness pass, single-pass emission with greedy register allocation per host; inline atomics and FP; `--jit` is opt-in; a fallback counter; softmmu-style access with a data TLB |
| Code quality | Very large (2.2 M lines Rust; `unsafe` appears on 693 lines in `smir` and 1,735 in `user`; about 12 k tests in those directories); hostile build (12.6 min, 8.3 GB); license mixture of MIT, BSD-3 and GPL-derived tables; diagnostics are good (`--strace`, syscall tables) | Small (65 k lines C, with design docs for JIT, memory, signals and syscalls); no dependencies; Apache-2.0; the emulator crash on a real test runner shows thin coverage of that workload |

No recommendation to fork either is made here. The two weak points are different in kind: rax
has an architecture problem on the memory path, arm64emu-user has robustness bugs on real
suites. Neither is a reason by itself to start a translator or a Forge backend; the roadmap's
"not started before S1 shows a gap" list stays closed.

## SMIR to Forge feasibility

A separate time-boxed source read (rax `9a2a7762`, Forge main; nothing built) found no codegen gap that rules out lowering SMIR into Forge:

- **What SMIR is:** a region IR of about 393 ops with per-op guest PCs, lazy flags, and memory through helpers that return `(value, ok)`.
- **The mapping:** it maps onto Forge's `TargetIsa::compile_function`, which returns in-memory code and supports integers up to i128, vectors, atomics, overflow ops and `call_indirect`.
- **What a lowering needs:** guest registers as SSA variables loaded from and stored to the state struct, explicit NZCV arithmetic, helper calls with a branch to a fault exit, and absolute helper addresses in place of relocations.
- **Gaps:** Forge has no pinned or global register, so it would lose rax's identity mapping of guest onto host registers. It has no patching. Its compile latency per block has never been measured, and it was built for ahead-of-time compilation.
- **Licenses:** compatible. rax is MIT with BSD-3 interpreter coefficients and Forge is MIT OR Apache-2.0. Exclude rax's GPL-derived Hexagon tables from anything vendored.
- **Smallest kill test:** lower one hot loop from rax's SMIR JIT tests and compare compile time, instruction count, runtime and final state against `Aarch64Lowerer`. Stop if Forge compiles more than about 10x slower or emits no better code. The estimate is 3–5 days.

The shootout changes this read's priority. rax's measured cost sits in the interpreter and the memory-access helpers (`translate_address_span` takes 21% to 29% of cycles), not in code quality. A Forge backend would therefore not fix rax's measured slowness. The experiment stays useful as Forge research, independent of rax adoption.

## Next steps (owner decisions)

- **arm64emu-user robustness:** this is the cheapest step that could change the verdict. The arm64emu-user code base is small (65k lines of C, Apache-2.0), more than 99.9% of guest instructions retire natively, and it starts short XSH processes 2.2x to 3.8x faster than qemu, where translation dominates. Root-causing the `xsht` SIGSEGV, the missing `fchmodat2` and the Crabc failures would show whether it can run the fleet suites. Reporting them upstream needs owner consent, and so would a fork.
- **rax:** no further work unless its memory path changes upstream.
- **SMIR to Forge kill test:** an optional research lane of 3–5 days, independent of this verdict.
- **Native arm64 references:** still pending, and they need an arm64 Linux host.

## Gaps

- Native arm64 references are pending. XSH's `Test` run for the pinned commit has only x86-64
  Ubuntu jobs; none of the BusyBox, SQLite, zstd or Crabc builds here has a hosted arm64 run.
  The pass/fail comparisons above are against native amd64 and against qemu, not against real
  arm64 hardware.
- The XSH test selection is 49 tests (cut, comm, uniq) in the timed run; the whole suite
  (17,941 tests) was not run under any emulator.
- BusyBox's own `testsuite/runtest` was not run: it execs applets, which qemu cannot do without
  binfmt. The BusyBox row uses six single-process applet runs instead.
- SQLite's Tcl test suite was not run (no aarch64 tclsh); `speedtest1` and a SQL script were.
- The rax `fchmodat` EPERM and the arm64chroot `xsht` SIGSEGV are recorded, not root-caused.
- Crabc's Rust tests run here are not its qualification suite; its AArch64 qualification is
  native only.
- The rax release build used `nice -n 19` on a loaded host, so its wall time is an upper bound.
- Load during the Crabc and XSH rows rose above 8 in a few samples (max 27). Those rows are
  paired ratios, not absolute timings.

## Reproduction

Everything lives under one scratch directory. Raw samples are in
[evidence/arm64-emulation-s0-samples.tsv](evidence/arm64-emulation-s0-samples.tsv).

```sh
T=.work/tmp/arm64emu; mkdir -p $T/src $T/dl && cd $T

# sources at the pins
git clone https://github.com/HexRaysSA/rax rax && git -C rax checkout 9a2a7762e20bd44efca4dc9c475f19b2a0f0d11a
git clone https://github.com/sylirre/arm64emu-user arm64emu-user && git -C arm64emu-user checkout 90fe88ca71794d29eecddc4b8925d68b79a2c342

# emulators
(cd rax && nice -n 19 cargo build --release --locked --bin rax-user -j 8)
(cd arm64emu-user && nice -n 19 make -j8)

# aarch64 musl sysroot (Alpine 3.25: musl-dev, musl, linux-headers, compiler-rt) and the cross driver
for p in musl-dev-1.2.6-r7 musl-1.2.6-r7 linux-headers-7.2.1-r0 compiler-rt-23.1.6-r0; do
  curl -sSfLO https://dl-cdn.alpinelinux.org/alpine/v3.25/main/aarch64/$p.apk
  mkdir -p sysroot && tar -xzf $p.apk -C sysroot 2>/dev/null
done
# cc-aarch64.sh: clang --target=aarch64-alpine-linux-musl --sysroot=$PWD/sysroot -mno-outline-atomics
#   at compile time; at link time add -fuse-ld=lld -static -nostartfiles -nodefaultlibs, then
#   crt1.o crti.o "$@" -lc <sysroot>/usr/lib/llvm23/lib/clang/23/lib/aarch64-alpine-linux-musl/libclang_rt.builtins-aarch64.a crtn.o

# guest rootfs
curl -sSfLO https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/aarch64/alpine-minirootfs-3.25.1-aarch64.tar.gz
mkdir rootfs && tar -xzf alpine-minirootfs-3.25.1-aarch64.tar.gz -C rootfs

# corpus: zstd, BusyBox, SQLite built twice (cc-aarch64.sh and host cc -static), e.g.
make -C programs zstd CC=$PWD/cc-aarch64.sh AR=llvm-ar HAVE_THREAD=0 HAVE_ZLIB=0 HAVE_LZMA=0 HAVE_LZ4=0
make defconfig && make CC=$PWD/cc-aarch64.sh LD=ld.lld AR=llvm-ar STRIP=llvm-strip busybox   # STATIC=y TC=n
./cc-aarch64.sh -O2 shell.c sqlite3.c -o sqlite3 -lm; ./cc-aarch64.sh -O2 speedtest1.c sqlite3.c -o speedtest1 -lm

# XSH release assets and tests
gh release download release-2c2d92ae5abc81c2e9e00796193e5fa0a4efe237 -R laputa-systems/xsh \
  -p 'xsh*-aarch64-linux-musl' -p 'xsh*-x86_64-linux-musl'
git -C /path/to/xsh archive 2c2d92ae5abc81c2e9e00796193e5fa0a4efe237 | tar -x -C xsh-src

# Crabc tests (needs a rust-lld wrapper that drops the host -B mold link arg)
CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS='-C linker=./lld-filter.sh -C linker-flavor=ld.lld -C link-self-contained=yes -C target-feature=+crt-static -C relocation-model=static' \
  cargo test --locked -p crabc-rs --no-run --target aarch64-unknown-linux-musl -j4
```

`rtime` is a 40-line C helper: it forks and execs the command, waits with `wait4`, and appends
`wall_ms user_ms sys_ms maxrss_kb exit load1` to a file, so children of the emulator are counted.
Invocations (cleared environment, explicit emulator, no binfmt):

```sh
qemu-aarch64 PROG ARGS
rax-user [--sysroot ROOTFS] PROG ARGS                  # RAX_NO_JIT=1 and RAX_A64_JIT_HOT_THRESHOLD=N are env
arm64chroot -j -b $T:$T [-w DIR] ROOTFS $T/PROG ARGS   # drop -j for the interpreter; A64_JIT_STATS=1 counts fallbacks
perf record -F 499 -- rax-user PROG ARGS && perf report --sort dso   # JIT share: memfd:rax-jit-slab
CARGO_BIN_EXE_xsh=BIN/xsh CARGO_BIN_EXE_xsht=BIN/xsht xsht test --jobs 2 core/tests/test-bb-cut core/tests/test-bb-comm core/tests/test-bb-uniq
```

Workloads: zstd `-3 -T1` compress then `-d` of the first 4 MiB of the concatenated BusyBox `*.c`
and `*.h` files (sorted, `LC_ALL=C`); `speedtest1 --size 1 --testset main --memdb --nosync`
and `sqlite3 :memory: ".read q.sql"` (12,000-row table, index, group-by, JSON, integrity check);
`busybox awk` (20,000-iteration loop), `sort` (256 KiB), `sha256sum` (4 MiB), `gzip -n -6` and `gunzip`
(1 MiB), `sed -n 's/[aeiou]/<&>/gp'` (256 KiB); the first 50 `crabc-rs` test binaries that pass
under qemu, rax and arm64chroot, run with `--test-threads=1`.
