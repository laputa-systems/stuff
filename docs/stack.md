# The stack

This map describes a vertically integrated computing system, from kernel and libc to applications,
with XSH as its common programmable layer. [The north star](north-star.md) says where the system
is heading; [the roadmap](roadmap.md) distinguishes approved work from experiments. The
[XSH stack and vision](https://github.com/laputa-systems/xsh/blob/master/docs/stack.md) explains the
language-side architecture. This map describes relationships rather than pinning transient versions.

## What it is

`stuff` is one layer of a vertically integrated, self-hosting personal computing stack. The unit of
design is the dependency graph: source inputs, toolchains, runtimes, libraries, artifacts,
registries, hosts, and applications, with a policy layer that knows which producer feeds which
consumer and in what order. Each layer is either written, forked, mirrored, or pinned by the fleet,
and the layer above consumes it through a locked, digest-verified artifact. For any managed binary
or package, the system can answer where it came from, what built it, what it was built against,
which release contains it, and what happens if it is rolled back.

"Owned" means source, build, release, and pin are controlled in the fleet. It does not mean every
line was written from scratch. Upstream code is welcome when it can meet the contract. When it
cannot, it becomes a maintained fork with a tracked patch stack. The result is reproducibility
without isolationism, and a stack that can be maintained by a small agent fleet rather than by hand.

The [fleet catalog](../fleet/catalog.toml) records managed repositories and their roles. The
[roadmap](roadmap.md) records the platform-floor baseline and active work.

## XSH is the common programmable layer

The strategic direction is to consolidate first-party system glue, currently spread across shell,
Python, TypeScript, Make and special-purpose configuration tools, into XSH, and to make XSH the
ordinary implementation language for core server, desktop and fleet applications. The
[Rust displacement campaign](roadmap.md#campaign-rust-displacement-and-xsh-standard-library-consolidation)
absorbs generic utilities into typed library routines, preserving specialized native mechanisms
and independent optimized Rust oracles. XSH owns policy, data flow, algorithms, build graphs,
service lifecycle and application logic where qualified; native mechanisms remain where justified. Human and agent tooling share typed values, checked
programs, API discovery and structured observations.

Three responsibility boundaries matter: Buildlib builds artifacts; Laputa's package manager
composes immutable system generations; Laputa and xinit manage live state and recovery. XSH
supplies the common language, not another competing build engine or service manager. The proof
point is an installed Laputa that [builds, boots and rolls back its successor](https://github.com/laputa-systems/laputa/blob/master/docs/SELF-HOSTING.md).
That is a qualified generation loop using pinned inputs, not yet a full source bootstrap.

## Shape

| Layer | Contents | The slot it fills |
| --- | --- | --- |
| Host and install | `~/usr`: dotfiles, macOS/Alpine provisioning, `sh sync`, pinned installers, harness switches, skills, worktree lifecycle, `vault`, `sbx` | Homebrew + mise/asdf + machine bootstrap + agent control plane |
| Programmable system | XSH, XSH core and standard library, XMCP, big-pile-of-xsh | typed automation, process and host APIs, developer tooling, protocol libraries |
| OS and userland | Laputa, Crabc, Tinyland, Asterinas, Millipede | distro, libc, init, package manager, desktop, language research |
| Virtualization and browsers | `ctrs`, `bctl`, `shadowdriver` | Docker Desktop/OrbStack/Colima + browser VM runners + CDP automation |
| Toolchain and build | Forge, `llvm-prebuilt-musl`, `mold`, `kache`, `ccache`, Gluon, `cmake-build`, `git-build`, `ssh-build`, Buildlib, Freight (experiment) | compiler backends, linker/cache, native build graphs, upstream build compatibility |
| Language runtimes | `python-build`, `node-build`, `ffmpeg-build`, `pi-build`, `zig-build` | CPython, Node, FFmpeg, Pi, Zig |
| Libraries | `smolith`, `rustls`, `webpki`, `graviola`, compression, fonts, storage, verification, testing | Tokio/hyper, OpenSSL/BoringSSL, C libraries, test and bench tooling |
| Distribution | `stuff` registries | crates.io/npm/PyPI/Docker Hub + artifact hosting |
| Fleet automation | XSH Repomod, `fleet/` policy, IaC/Boxes, Niceforge, `github-actions-report` | dependency and release engineering, CI, compute and repository policy |
| Applications | Hosted products, browser/desktop/media tools, personal products | the workloads that prove the stack |

The canonical chains are the dogfooding:

- XSH runs Buildlib; Buildlib acquires verified toolchains, plans native builds and runs tasks;
  native compilers, mold and Kache do the heavy work. Those products build XSH itself.
- XSH runs Laputa's package and lifecycle tooling; Laputa Developer can build and boot its
  successor, including a rebuilt XSH, and roll back.
- XSH drives Stuff's fleet automation and usr's host tooling; these distribute and consume pinned
  XSH releases. Shared typed Git operations have replaced wrappers in both projects.
- XMCP and big-pile-of-xsh exercise structured I/O, protocols, codecs and data processing; failures
  and performance evidence flow back into the runtime.
- Rustls, Graviola, webpki, Smolith and the HTTP foundations serve native consumers, including XSH
  where applicable. Python remains an owned product for workloads that still need it, not the
  intended fleet orchestration substrate.
- Stuff distributes crates, npm packages, wheels, OCI images and verified artifacts; usr and
  Buildlib consume pinned products. Upgrades feed new generations.

## Host and install

`~/usr` is the front door to the system and the layer that makes the rest usable on real machines.
It installs home configuration, personal commands, and machine setup; it owns the OS-specific
layers; and it reconciles a declarative set of symlinks into `$HOME` with one owner per destination.
`sh sync plan` previews link repairs, tool installs, host prerequisites, and MCP registrations.
`sh sync doctor` checks postconditions without changing managed files or host settings.
`sh sync hosts` runs the same operation across every machine in the tailnet policy, in parallel,
with per-host revision and health reporting.

The installer fills the `mise`/`asdf` role, but fleet-wide:

- `tools.lock.json` pins each tool's producer repository, release tag, product, version, and one
  size- and SHA-256-pinned asset per target triple.
- `buildlib.tools` installs into a content-addressed cache and refuses unsafe archive members.
- Bootstrap locks pin the runtime and tools needed by each consumer; native XSH is the Buildlib direction. Python locks remain where Python is still required.
- `sources.lock.json` pins build inputs.
- `fleet/policy/tools-lock.toml` approves owned tool releases.
- Ownership records under `~/.local/state/sync` make uninstall safe and prevent overwriting
  unmanaged files.

On top of the installer sits the agent control plane: `harnesses.json` switches harnesses and
providers; the checked-in instructions, routing summaries, and visualization are generated from it;
`decide` routes work; `pi-subagent-bridge` connects delegation; `agent-mail` is the mailbox
transport; `agentctl`, the inbox application, is archived and decommissioned; `sbx` constrains commands with Seatbelt on macOS;
`agent-disk-pressure` emits event-driven low-disk notices; `worktree-create` and `worktree-retire`
own lane lifecycles; `cpu-guard` and `perf-gate-ready` decide when heavy work may run. It also holds
the personal command set (`ish`, `e`, `lz`, `fz`, `tm`, `img`, `loc`, `srv`, `vault`, `view`,
`mactop`, `play`, `slsk`, `toolbox`, and the rest).

The details are in [sync](https://github.com/joshuarli/usr/blob/main/docs/sync.md) and
[agent setup](https://github.com/joshuarli/usr/blob/main/docs/agent-setup.md).

## Operating system

Laputa is a small Linux distribution for aarch64 and x86_64, built on musl. XSH supplies its package
manager, recipes, init system, installer, and system tools. The installer builds local packages,
boots in QEMU, and installs to a selected disk. `setup-laputa` handles disk selection, user creation,
serial and tty1 autologin, and passwordless wheel `doas`.

`pm` is a typed package manager. It turns recipes into a deterministic `BuildPlan`, executes only
that plan through immutable artifacts, publishes verified snapshots, and composes runtime-only root
generations. It has no default remote repository: set `XSH_PM_REPO` to a mirror to plan against its
index, or leave it empty for offline planning; publishing to an authenticated mirror needs
`LAPUTA_TOKEN`. Recipes live at `packages/<package>/PKGBUILD.xsh`. `xinit` manages services, `capsh`
runs XSH scripts, and the repository carries a mirror guide, a certificate-trust guide, and QEMU
profiles for the Tinyland/Ghostty kiosk and a headless Asterinas/Firecracker guest.

XSH is a statically checked systems programming language and toolchain designed to unify the
programmable layer of the system. It combines typed values, paths, host operations, process
composition, results and tracked effects with a checked execution pipeline. The native substrate
exposes mechanisms; growing XSH userspace implements policy and algorithms. Lean definitions and implementation
evidence progressively formalize the language; the runtime is not fully formally verified.

`xsh` runs programs, `xsht` provides checking, tests, API discovery, linting, tracing and
formatting, and `xshi` is the interactive shell. The same language drives Laputa, Buildlib,
Repomod and an increasing share of usr. XMCP is a native XSH MCP client/server library;
big-pile-of-xsh tests the language against ambitious protocol and data-format implementations.
See [XSH's stack](https://github.com/laputa-systems/xsh/blob/master/docs/stack.md) for the design,
consumer evidence, and distinction between implemented capability and future direction.

`crabc` is a small Rust `no_std` Unix runtime: a libc, a dynamic linker, owned application CRT and
compiler helpers, and `crabc-rs`, an idiomatic Rust facade over the same mechanisms. The goal is a fast, small, auditable Unix runtime for XSH and Asterinas, scoped by the
native ABI and actual consumer closure rather than blanket musl parity. The pinned musl snapshot
remains a historical and comparative reference; glibc is not a fallback. Linux/AArch64 is supported and converging onto the native
runtime; Linux/x86-64 is in development. The hardened profile is a completion requirement, not a
shipped feature.

Tinyland is a Rust Wayland compositor with DRM scanout, software composition, keyboard and pointer
input, stacked maximized toplevels, and positioned popups. `seatd` runs as a separate privileged
process and brokers device file descriptors to the unprivileged compositor. Downstream projects
consume pinned commits, and the compositor is used by Laputa's desktop and the browser appliance.

The Asterinas fork is a memory-safe Linux alternative kernel; Laputa has a headless
Asterinas/Firecracker guest profile. Millipede is a language experiment for the LLM era, implemented
as a deep embedded DSL in Lean 4, with linear types, borrows, no panic or UB, finite time and space
bounds, no heap, contracts, typestates, session types, unit checking, and information-flow control.
It is an experiment, not a shipped product, but it explores what the next layer should look like.
Small system tools include `zzz` (suspend and hibernate hooks) and `doas-rs` (a hardened `doas`
replacement). Laputa's own XSH service `laputa-devices` handles hotplug.

The details are in the [Laputa documentation](https://github.com/laputa-systems/laputa/tree/main/docs),
the [XSH design and formal foundations](https://github.com/laputa-systems/xsh/blob/master/docs/DESIGN.md), and the
[Tinyland documentation](https://github.com/laputa-systems/tinyland).

## Virtualization and browsers

`ctrs` is an experimental, fast container engine for macOS and Linux with no UI and no system
service required. The daemon serves the Docker Engine API 1.54 (minimum 1.40) on a local Unix
socket, so the stock Docker CLI, Compose, and buildx work against it. On macOS a small Linux guest
runs under Apple's Virtualization.framework; on Linux the agent runs directly on the host kernel. It
has a native Docker-compatible client qualified against Docker as an external oracle.

The engine and native client have separate compatibility matrices. The test suites cover
semantics, buildx, Compose, and ecosystem behavior. The engine handles image resolution,
content-addressed blobs, layers, networks, volumes, DNS relay, published ports, BuildKit
provisioning, restart policies, resource accounting, and log rotation. OrbStack remains the fallback
until the replacement milestone fully passes, but `ctrs` is the default Docker engine and client on
macOS and Linux.

`bctl` runs browser appliances in small VMs and manages sessions, profiles, jobs, and browser
automation. Hydrogen is its appliance browser: ungoogled Chromium with Chromium branding. It
supports headed and headless sessions, profile login, page navigation and snapshots, CDP URLs,
private-network access, uploads and downloads, jobs from `bctl.toml`, WebMCP tools, and a doctor
command. Under the hood it runs a protected multiprocess browser appliance, one per VM, with
Chromium's sandbox enabled. The guest kernel is Reactor, which is being ported to Rust.

`shadowdriver` is headless Chromium automation for Rust, Python, and Node.js TypeScript callers. It
drives Chromium directly through CDP; Selenium and a WebDriver server are not required.

## Toolchain and build repositories

`llvm-prebuilt-musl` provides prebuilt LLVM/Clang 23.1.5 toolchains for `x86_64-linux-musl` and
`aarch64-linux-musl`. Each package carries musl 1.2.6's static libc and startup objects, built by
the packaged clang with compiler-rt, so a program can be linked against a GCC-free musl without
building one first. The packages contain the X86 and AArch64 backends, compiler-rt for both, the
BPF backend, `clang`, `clang++`, `clang-cl`, `lld`, `ld.lld`, `ld64.lld`, `wasm-ld`, LLVM binary
utilities, `libclang`, `libLTO`, libc++, libc++abi, libunwind, and a clang-built zlib, all
dynamically linked against musl and nothing else. The executables link mimalloc 2.5.2 so large
ThinLTO links stay below the kernel's default `vm.max_map_count`. A purity script fails the build if
any ELF file or archive names GCC, links a GNU runtime, or needs anything but musl. A separate
development package supplies `llvm-config`, static LLVM component libraries, CMake exports, Clang
internal headers, and LLD headers and libraries for Zig's CMake discovery, C++ bridge, and linker
integration.

`mold` is the optimized linker, installed as `mold` and `ld.mold` by `usr`. The owned LLVM also
ships `lld`, but mold is the fast path for C/C++ and Rust link steps. [Linkers](#linkers) says where
each platform uses it.

`kache` is the compiler cache for Rust and C/C++ on Linux and macOS. It restores matching compiler
outputs across worktrees and CI runs, caches eligible Rust libraries, executables, and build scripts,
and caches GCC, Clang, and clang-cl. It keeps identical output bytes once in a disk-budgeted cache,
uses copy-on-write cloning where the filesystem supports it so restored outputs share blocks,
coalesces in-flight builds with the same key, paces compiler processes, works fully offline, and can
explain misses. `kache init` configures Cargo's wrapper and C/C++ shims; `usr` installs it through
`setup-kache`, and the Cargo config routes `rustc` through it. The cargo-GC campaign is about
reclaiming cache space without losing reuse. The `ccache` fork is the C/C++ counterpart available to
macOS Chromium builds.

`gluon` is a Meson-compatible build system and a Ninja-compatible executor. `cmake-build` is
relocatable CMake 4.4.5 for native x86-64 and aarch64 Linux using musl. `git-build` is minimal Git
for macOS arm64 and static Linux musl; its HTTPS transport uses curl on rustls-ffi with the
Graviola provider, without OpenSSL, and trusts the platform certificate store. `ssh-build` provides OpenSSH
built without OpenSSL.

[Buildlib](https://github.com/laputa-systems/buildlib) is the native XSH library and build
infrastructure for the fleet. Its shipped implementation has no Python library or runtime
dependency. It owns verified source acquisition, safe extraction, deterministic release assets,
ELF/Mach-O inspection, pinned tool installation, readiness and task graphs, C/C++ build graphs,
VM supervision and exact-green release selection. Consumers acquire pinned XSH and Buildlib
artifacts; older bootstrap paths are migration debt, not the architecture.

[Forge](https://github.com/laputa-systems/forge) is the owned Rust code-generation backend being
qualified against real native builds. LLVM remains the reference and fallback where required;
promotion depends on consumer evidence. [Freight](https://github.com/laputa-systems/freight)
experiments with planning Rust builds in XSH while keeping Cargo manifests and locks, using
Buildlib for execution. Cargo remains authoritative; the phase-zero Cargo-derived plan has met
its measured gates according to the [fleet roadmap](roadmap.md#status), while native planning is
a separate decision.

`zig-build` builds a custom Zig 0.17.1 toolchain against the owned LLVM/Clang/LLD implementation. It
has locked sources, a qualification lock, bootstrap and provenance docs, native matrix checks, and a
release procedure. `big-pile-of-zig` is the offline Zig monorepo that the roadmap records as an
adoption gap: it does not yet consume `zig-build`.

`chromium-build` builds ungoogled Chromium through an amd64-only Linux musl backend and a native
macOS arm64 backend. It pins Chromium, ungoogled-chromium, and Helium inputs, carries first-party
patches, builds in Docker on Linux and natively on macOS, and supports profiles and gates A–F. The
Rust components are HarfRust as a potential HarfBuzz replacement and Helium's native `adblock-rust`
experiment, built by a patched `gnrt` and Chromium's Rust crate machinery. It uses `ccache`/`kache` for compiler caching. Linux
builds are local and not released from CI; the macOS release contract is a tar.xz plus a manifest.
The current release blocker is runner capacity: Chromium needs an Apple Silicon runner with at least
80 GiB free after fetching inputs.

`ffmpeg-build` owns the custom FFmpeg sources, pins, profiles, codec recipes, packaging, audits, and
releases. The `runtime` archive is the shared FFmpeg (`ffmpeg`, `ffprobe`, libav shared libraries,
headers, pkg-config) that Player, `usr`, and Laputa packages are moving to; until they do, Player
consumes the `play-sdk` archive and `usr` installs the `tools` archive. It builds n9.0.2 with pinned
codecs and produces ad-hoc signed macOS runtimes and stripped musl Linux runtimes.

`pi-build` produces deterministic, locked Pi runtime archives from preserved source snapshots. It
owns upstream identities, snapshots, local patches, build locks, tool pins, packaging, licenses,
provenance, and archives; `usr` owns the bridge, harness configuration, consumer pins, installation,
and registration.

The details are in [build repositories](build-repos.md), the
[owned-tools policy](fleet.md#owned-tools-first), and each repository's own docs.

### Linkers

On Linux, mold is the default linker: the owned-tools and musl toolchain images carry it, and the
Cargo configuration that `usr` links into place selects it. On macOS, Apple's `ld` stays the default
and a repository chooses mold for one target at a time. XSH does so for its debug and verification
builds. Releases link with Apple's `ld`.

Mold 3.1.0 (`mold-musl-3.1.0-5464524`) was compared with Apple's `ld` 27106.1 on an M5 Max with
macOS 27.3 and Xcode 27.2, on 2026-12-24 and 25:

| Workload | Result with mold on macOS |
| --- | --- |
| XSH `375bafb27` | Qualified. 18,856 native cases gave the same results, and so did 212 runs of the release tools. |
| Niceforge `24127d6e` | Qualified. All 296 smolrunners results matched. A 1.2 s VM lease probe fails under load with either linker; both pass with a 10 s lease. |
| Node 26.14.0 | Qualified. 302 of 302 C++ tests pass, and 5,501 JavaScript tests have the same 4 failures. |
| Ghostty `a355956f4` | Not qualified. The link stops on Objective-C class stubs that mold does not create ([MOLD-1](https://github.com/joshuarli/mold/blob/main/TODO.md)). |

The Ghostty failure reaches any Objective-C code compiled by clang 23, which Zig 0.17.1 contains, if
it calls class methods. Apple's clang 21 does not produce it. Signatures, unwind information, dSYMs,
deployment targets and linked libraries matched in the qualified outputs.

Median time and peak memory of 11 links in rotation, at a load average near 11:

| Link | Apple `ld` | mold | Peak memory, Apple `ld` and mold |
| --- | --- | --- | --- |
| Node | 0.21 s | 0.18 s | 787 MB, 714 MB |
| XSH release, fat LTO | 0.11 s | 0.11 s | 228 MB, 163 MB |
| XSH debug `xsht`, mold with 4 threads | 0.68 s | 0.35 s | not measured |
| Ghostty app, with the stubs supplied by hand | 0.33 s | 0.12 s | 479 MB, 193 MB |
| smolrunners release | 0.08 s | 0.10 s | 87 MB, 52 MB |

Mold helps large debug links and does nothing for small release ones. By default it starts a thread
for each processor, which can be slower than Apple's `ld` on a busy host: at a load average near 35
the XSH release link took 1.09 s against 0.54 s. Give it four threads, which was fastest for the
debug `xsht` link at load averages near 14 and near 46 ([times](https://github.com/laputa-systems/xsh/blob/master/docs/DEVELOPMENT.md#macos-linker)).
For one build, with `ld64.mold` from `usr` on `PATH`:

```sh
clang -fuse-ld=mold -Wl,--threads=4 ...
CARGO_TARGET_AARCH64_APPLE_DARWIN_RUSTFLAGS="-Clink-arg=-fuse-ld=mold -Clink-arg=-Wl,--threads=4" cargo build
```

## Language runtimes

`python-build` builds a relocatable, fully OpenSSL-free CPython 3.15.x distribution from locked
sources for Apple Silicon macOS, x86_64 musl Linux, and aarch64 musl Linux. It keeps the GIL, shared
libpython, private native dependencies, ThinLTO, and useful extension-development metadata. PGO is
deferred. No glibc enters any artifact: Linux binaries use the musl loader, with musl statically
linked into the Rust extensions.

The distribution includes CPython, its standard library, SQLite with FTS3/4/5, geopoly, rtree,
dbstat and loadable extensions, and multithreaded `compression.zstd`. It excludes pip, ensurepip,
venv, Tcl/Tk, `_gdbm`, regression tests, bytecode caches, and static web assets. TLS and hashing run
on the RTLS/rustls-graviola backend with a TLS 1.2/1.3-only policy; OpenSSL source, linkage, and
symbols are absent. The default TLS context tries platform trust sources first, then a packaged
Mozilla CA bundle; there is no online revocation checking.

Releases are python-build-standalone-compatible archives plus build-repository assets and manifests.
`uv` consumes them through `--python-downloads-json-url`; the release workflow installs the exact
published bytes through a local uv mirror before publishing. This is the owned Python for consumers that still require it. Buildlib's shipped implementation
is now XSH, Repomod is XSH, and remaining Python automation is subject to the consolidation roadmap.

`node-build` produces lean, relocatable Node.js 26.13.1 distributions for Apple Silicon macOS and
Alpine musl x86_64/arm64. It keeps V8 JIT, snapshots, CJS/ESM, workers, inspector, N-API addons, and
TLS, but ships small ICU and no npm, npx, or Corepack. Linux builds are Alpine-only; glibc hosts with
napi-rs addons that pick their binding from the host libc are out of scope (NODE-6). `pnpm` is
installed separately from a standalone musl release.

The details are in the [python-build README](https://github.com/laputa-systems/python-build) and the
[node-build README](https://github.com/laputa-systems/node-build).

## Libraries

The library layer is where the Tokio-free HTTP ecosystem and the Rust TLS/crypto stack live.

`smolith` is the smol async runtime and the crates it is built from. The facade package is
`laputa-smol`; the library name is `smol`, so application code writes `smol::`. It provides
`block_on`, `spawn`, TCP/UDP/Unix sockets, filesystem, channels, and the `futures-io` and
`futures-core` traits. `h12tiny` is the HTTP facade; its component crates can be used directly.
Protocol forks are `laputa-h2-futures-lite`, `laputa-hyper-futures-lite`, and
`laputa-fastwebsockets-futures-lite`. The point is a Tokio-free HTTP stack that implements the shared
futures traits and leaves `futures-core`, `futures-io`, `futures-sink`, `futures-channel`,
`futures-util`, and `futures-rustls` upstream.

`rustls` is the modern TLS library, forked where the fleet needs it. `webpki` validates Web PKI
certificates. `graviola` is the high-quality, fast, easy-to-build cryptography compendium aimed at
rustls; it incorporates assembler routines from s2n-bignum that have been formally proven. `rage` is
the Laputa fork of the age encryption tool. `oxish` is an SSH server in Rust with modern and hybrid
post-quantum key exchange and optional FIPS-validated cryptography. `vpn` is a standalone Rust
point-to-point VPN tunnel using HiAE.

`rust-brotli`, `zlib-rs`, `zstd-rs` (ruzstd), and `rawzip` supply Rust compression and archive
implementations. Ruzstd is distinct from the C-backed `zstd` crate still used by some consumers;
owning a codec does not establish fleet adoption. `rawzip` is a low-level, composable Zip reader
and writer with Zip64, zero dependencies, zero unsafe, zero-allocation streaming reads, and
fan-out compression.

The owner-approved [shared foundation campaign](roadmap.md#campaign-shared-in-process-foundations)
converges Rust archive/compression consumers on XSH's existing library machinery, beginning with
ctrs's external decoder paths. Shared mechanisms retain consumer-specific extraction and format
policy. This is planned adoption; existing in-process C codec bindings can support migration
where permitted, while Manganese retains its Rust-only graph.

The same campaign promotes Unicode/Intl around ICU4X into a shared producer for owned Node/V8
and Manganese. Native Rust and C/C++ adapters share qualified implementations and reproducible
data-generation machinery, with separately pinned profiles where consumer versions differ.
Node/V8 integration and Manganese's required ICU4C compatibility remain work to qualify.

The campaign also selects an owned Hickory DNS fork as the shared DNS producer. Fleet compliance
includes the supported targets, owned toolchains and Actions, Smolith runtime integration and
Graviola for enabled crypto. XSH and ctrs provide the first protocol consumers, followed by an
explicit Smolith resolver integration. Host, container and application resolution policy stays
with each consumer. This is queued fork/adoption work, not an existing shipped substitution.

Rust Expat is the planned XML replacement beneath owned Python and then CMake, through the
required Expat C API and qualified static musl linkage. One donor will become the owned producer;
consumer qualification precedes promotion, and upstream test reports alone do not establish fleet compatibility.
Manganese keeps its existing XML scope and implementation choices.

`harfrust` is a Rust port of HarfBuzz shaping. `rust-fontconfig` is a pure-Rust rewrite of Linux
fontconfig with no system dependencies. `kbvm` is a Rust implementation of the XKB specification and
associated protocols. These are the text stack for Manganese, Play, Laputa's desktop, and the
font-discovery work.

`leveldb-rs` is a fully compatible LevelDB implementation in Rust. `turso` is an in-process SQL
database with SQLite compatibility and a Postgres frontend. The owner keeps Turso contained
within Manganese; fleet SQLite replacement and Node/Python Turso adoption are out of scope for
now. `bbtree` is a high-performance B-tree with Verus verification. `crabtables` is a pure-Rust nftables/NFLOG/NFQUEUE interface replacing
libnftnl and libmnl. `deser`, `miniserde`, and `lexopt` are serialization and argument-parsing
libraries.

`aeneas` is a verification toolchain for Rust programs, translating MIR to a pure lambda calculus,
used with Charon. `ptytest` tests compiled interactive programs through a real kernel PTY with an
independent semantic screen model. `rustybench` is the benchmark runner for Rust on macOS and Linux,
with time and allocation statistics and JSON baselines. `pytest-parallel` runs pytest suites across
fixed worker processes using static whole-file sharding and is paired with a network guard. `hi-lite`
is a line-oriented syntax-highlighting library with no runtime dependencies. `cargo-mutants` is the
mutation-testing fork. `rustix` provides memory-safe POSIX wrappers, `laputa-ui-dashboard` is the
dashboard design system, and `defuddle-rs` extracts readable article content and metadata from
static HTML.

`fd`, `rg`, `jaq`, `ast-grep`, `gh`, `syncthing`, `ghostty`, `mold`, and `ccache` are maintained
forks. The reasons vary: remove telemetry, remove Windows/extension/attestation surfaces, add musl
builds, tighten behavior, or make the tool usable as a library in the fleet.

Prefer Rust `regex-lite` for application matching where its semantics fit. The owner leaves
ripgrep's regex engines and release features to `rg`; there is no PCRE2 replacement campaign.

## Distribution

`stuff` hosts four package registries and a static mirror, all with one publisher. The registry roots
are in the [README](../README.md#registries).

`stuff publish cargo|npm|pypi|oci|mirror` is the only publication entry point. Each registry
activates its own generation through a `current` pointer; publishing one does not republish another.
Generations are immutable, and you can roll back to a retained generation. Each package registry
includes a catalog, landing page, and `llms.txt`. The static mirror publishes a catalog, checksums,
deterministic `.tar.xz` archives, verbatim pinned APKs, and a signed Alpine package repository
that keeps every `apk add name=version` pin in the fleet installable after Alpine retires it.

The implementation crates under `crates/` are `mycrates` (Cargo sparse registry and legacy oracle),
`mynpm` (npm lockfile import, fetch, verify, publish), `mypypi` (wheel resolution, build, validation,
publish), `myoci` (OCI Distribution 1.1 CLI and native server), and `mymirror` (deterministic
artifact mirror). The serving stack is `stuff-store`, `stuff-http`, `stuff-server`, `stuff-catalog`,
`stuff-url`, `stuff-cargo-shard`, and `stuff-oci`. The Cloudflare Worker serves the registry
layouts and static mirror through R2-compatible bindings; URL routing and response planning are Rust
compiled to wasm, with no Worker SDK and no async runtime.

The origin owns publishing and uploads.

Production Stuff runs on the native host: the existing Worker entry, its wasm planner, and the
publication coordinator under plain Node, with `node:http` serving requests and `node:sqlite`
holding coordinator state. Three OpenRC instances run on the Threadripper guest: `reader-a`,
`reader-b`, and `publisher`. Readers are stateless and read-only against the store; the publisher
holds the coordinator and authority record. Caddy on Threadripper sends every Stuff hostname to a primary
route with two health-checked upstreams. The guest's Versity store is the S3 backend.

The details are in [publishing](PUBLISHING.md),
[OCI design](oci-design.md), and [native host](native-host.md).

## Fleet automation

`repomod` manages the repository fleet in `fleet/catalog.toml`. It syncs checkouts, checks policy,
opens pull requests for fixes, releases binaries, keeps the dependency inventory and dashboard,
plans upgrades, and ranks CI.

The catalog is a tagged inventory. Entries carry tags such as `rust`, `tool`, `library`, `build`,
`app`, `system`, `fork`, `fork-diverged`, `python`, `typescript`, `zig`, `go`, `swift`, `c`, `cpp`,
`extension`, `linux`, `macos`, `exempt-ci`, and `IGNORE`. It has per-repository overrides with reasons
for ignored rules, and `IGNORE` entries are outside the managed set.

`repomod sync` updates checkouts from their remotes. Canonical checkouts are user data and must stay
clean; `fix` publishes only from an unchanged checkout. `status` reports fleet state; `clean`
removes build artifacts; `gc` removes checkouts that left the catalog.

`fleet/policy/` is the rulebook: owned tools and substitutes, buildlib adoption, approved tool
releases, the owned-tools image, the platform floor, upgrades, retention, actions, Python and
TypeScript tools, the musl toolchain, release policy, shell portability, the command baseline, and
the frontend toolchain. The lint rules cover the build release standard, build make targets, build
locks, GitHub test workflows, strict typing, platform support, shell portability, owned-tool
substitution, buildlib usage, Rust project and lockfile shape, registry sources, dependency
audit/upgrades, banned transitive dependencies, Markdown, and more. `owned-tool-substitution` scans
workflows, Dockerfiles, Makefiles, scripts, manifests, and Cargo configuration for upstream installs
and compiler settings that should be owned. An unexempted upstream install is a blocking finding
naming the producer to use instead.

`fix` produces validated file plans and can open a pull request with auto-merge off. `merge`
integrates. `release` handles build repositories and binaries, verifies assets, checksums, manifests,
target coverage, and visibility, and publishes. The `fleet-release` skill orchestrates a release
across the fleet and installs through `~/usr`. `pins refresh` updates action, Python, TypeScript, and
musl pins; toolchain version bumps are manual, checksum-verified edits.

`repomod deps` keeps a deterministic, Git-tracked inventory of every catalogued repository's
dependency inputs in `fleet/dependencies/v1`. It records projects, package instances, edges, and
typed coverage issues for Cargo, uv, pnpm/npm, Go, Swift, Zig, GitHub Actions, containers,
toolchains, submodules, CMake, Wrangler, and vendored trees. `snapshot` and `check` read each
checkout's `refs/remotes/origin/HEAD` tree through Git plumbing, never the working tree, never
fetching, and never executing managed code. Static uncertainty becomes a coverage issue instead of a
guessed edge. `deps why` traces every path; `deps report` summarizes; `deps diff` shows changes;
`make deps` serves the dashboard.

Run `repomod deps report` for the current inventory totals. Run
`repomod upgrades graph` for dependency edges and canaries, and `repomod upgrades plan` for action
counts and blockers. Buildlib's Python dependency has been removed; the upgrade manifest owns
current bootstrap cycles and migration state.

The evidence schema has nine milestones: target researched, source prepared, candidate built,
producer validated, canaries passed, landed and default-branch green, published artifacts verified,
pins promoted, consumers verified. Evidence is rejected when heads, upstream refs, policy, pins,
digests, or graph inputs change, or when published bytes differ from the qualified candidate.

The [CI timing commands](fleet.md#ci-timings) rank repositories by time-to-green, inspect the
critical job, and record public aggregates.

The quality standard applies to every managed repository: a Change test command (`make test`), CI
that runs it, the adopted strict typing profile, shell-portability and platform-floor rules, and
mutation tests on a small critical scope. A change may raise warm `make test` time by no more than
the larger of 20% or 30 seconds. Performance-sensitive repositories gate refactors on the declared
workload with at least five interleaved baseline and candidate pairs. Removing live behavior is the
owner's decision and is filed as a `Needs owner` ticket. Library changes run their known consumers.

The details are in [fleet operations](fleet.md), [fleet design](fleet-design.md),
[dependency inventory](dependency-inventory.md), [upgrade planning](upgrades.md), and
[policy development](policy-development.md).

## Applications

The applications are not afterthoughts; each exercises a different slice of the stack.

Hosted products:

- **Stats** is a small Linux and macOS host monitor. One binary (static musl on Linux) samples CPU,
  load, memory, pressure, disks, network, and filesystems every 15 seconds and posts binary batches
  over outbound HTTPS. The server and durable SQLite state run on the native Node host; the
  dashboard is reachable only on the tailnet.
- **Discover** is an artist-first archive and research tool. Makers' practices are the subject,
  works are evidence. It has a published archive, a searchable catalog of makers, materials,
  techniques, and places, an owner console, and a remote MCP service for research contributors.
- **Nanoshop** is an AI-powered commerce environment where the shop is the creative workspace. The
  current implementation is a multi-tenant, server-rendered commerce core in strict TypeScript, with
  a Node/SQLite target and a Cloudflare Workers/Durable Objects target, a checked HTML-shaped theme
  language, revisioned site documents, previews, publication, undo, and rollback.
- **Agentctl** is archived and decommissioned; usr owns the current harness and agent control plane.
- **Tansu** stores notes as ordinary Markdown files in configured vaults, with a catalog, revision
  history, search index, and local server.

Browser, desktop, and media:

- **Manganese**, **bctl**, **shadowdriver**, **extensions**, **Ghostty Custom**, **View**, **Play**,
  **Slsk**, **Voxl**, **TF**, and **Obscura**.

Personal and utility:

- **Aincrad2**, **Bleep**, **Mactop**, **Iphone**, **Ish**, **E**, **Lz**, **Fz**, **Tm**, **Srv**,
  **Img**, **Loc**, **Diff-pretty**, **Fastermod**, **Shck**, **Vault**, **Toolbox**,
  **Github-actions-report**, **Pytest-parallel**, and **Swift-bylaws**.

These projects are canaries. Play exercises FFmpeg, fonts, and the media stack. Bctl exercises
Chromium, Tinyland, the Rust kernel, and VMs. Manganese exercises the Rust browser stack. Stats
exercises the native host and observability. Discover and Nanoshop exercise the hosted stack, SQLite,
MCP, and the TypeScript toolchain. Aincrad2 exercises browser clients and authoritative simulation. TF
exercises Zig/Metal. Obscura exercises the Rust renderer.

## How the loops close

The fleet tests each loop where a consumer can prove which producer it used. The upgrade manifest
declares qualification canaries. Workflow selection on preinstalled runner tools remains an open
policy gap. [Upgrade manifest](../fleet/upgrades.toml) [Owned stack integration](roadmap.md#campaign-owned-stack-integration)

1. **Build.** The `linux-musl` job in Kache's `ci` workflow builds and tests inside the owned-tools
   image by digest. The LLVM-to-Bctl edge is declared. Bt's `Tests` job installs mold and kache through
   buildlib, fails unless both resolve under the buildlib tool cache, and links with the owned mold.
   Chromium-build's workflows install no Kache and Bctl has no hosted CI, so Kache selection in
   Chromium and Bctl is a gap that the manifest declares until each gains a hosted workflow.
2. **Runtime.** The `test` job in python-build's `ci` workflow exercises the owned CPython build.
   The manifest declares the rustls, webpki and Graviola edges. Python-build's production RTLS backend
   pins the Graviola fork by git revision in its hashing crate and RTLS patch; only the research
   overlay's `_ssl_rs` still takes Graviola from crates.io. The pinned fork still needs hosted runtime
   evidence. Repomod's native XSH test and release qualification belongs to the fleet automation path.
3. **Distribution.** Stuff's `ecosystem-smoke` job exercises package acquisition. The owned-tools
   image build runs its packaged tools, then builds and tests a Rust crate with a C dependency
   through the image's kache, clang, mold and git before the tree can be published. Kache's
   `linux-musl` job exercises the published image.
   A hosted canary for installing the published artifacts through `usr` is still open.
4. **Toolchain.** Zig-build's `build` job uses the LLVM release selected by its producer revision.
   Play's `linux` job downloads the pinned FFmpeg runtime, checks linkage, and runs playback tests.
   TensorFold's `ci` and `lint` jobs install the pinned Zig release through buildlib, fail unless
   `zig` resolves there at the locked version, and then run host tests and Metal compile checks. Big-pile-of-zig's offline adoption is tracked in
   the fleet roadmap.
5. **Fleet.** Repomod and usr use the released XSH typed Git library; native XSH tests exercise
   fleet policy and repair behavior. Buildlib and XSH release qualification feed the next pinned
   consumer revision. The roadmap tracks remaining producer-to-consumer checks.
6. **System.** Laputa's installed Developer and Workstation profiles have qualified successor
   build, activation and rollback on Linux x86-64/KVM. The [self-hosting report](https://github.com/laputa-systems/laputa/blob/master/docs/SELF-HOSTING.md)
   records the exact scope. The upstream outage drill and broader source closure remain distinct work.
7. **Browser.** Chromium-build produces the Chromium release for Bctl. Bctl runs Hydrogen in a
   VM, shadowdriver automates it, and extensions extends it. A hosted canary that exercises the
   built browser end to end through those consumers is still open.

The [owned-tools-first policy](fleet.md#owned-tools-first) defines which release each consumer
selects. When a producer lacks a capability, its repository owns the fix.

## Quality and automation

The quality regime is:

- **In-process foundations.** Reuse owned library implementations for ordinary library operations
  and retain external processes only for justified boundaries. Rust archive/compression converges
  on XSH's libraries. [Fleet principle and scope](fleet.md#shared-in-process-foundations)
- **Provenance everywhere.** `sources.lock.json`, `tools.lock.json`, `bootstrap/python.lock`,
  per-repository `setup-dev` locks, release manifests, `SHA256SUMS`, installer pins,
  content-addressed caches, and policy approvals. `latest` is not an input.
- **Build repository contract.** Every build repository exposes `make build`, `make verify`,
  `make lint`, `make test`, and `make clean`; pins its inputs; produces per-target manifests and
  reproducible archives; and verifies the published bytes.
- **Change tests and CI.** Every managed repository has a root `make test`; CI runs it; forks own
  their CI; required check names are preserved; actions are pinned; permissions are read-only;
  `persist-credentials: false`.
- **Typing.** Strict profiles are adopted only after they reject a real defect or remove an escape
  hatch, with at most one suppression per 5k lines.
- **Mutation.** Blocking mutation is scoped to important contracts, not broad sweeps.
- **Performance.** Declared workloads, interleaved baseline and candidate pairs, median regression
  threshold, quiet-host gates. The Full tier is manual and owner-run.
- **Platform floor.** Linux means musl; macOS means macOS 27 on Apple Silicon; no glibc fallback; no
  unrestricted resolution; no excluded OCI platform; no committed symlinks, case collisions,
  exFAT-invalid names, or executable-bit-only scripts.
- **Deslop.** The campaign closed on 2026-11-21, but its rules remain: no formatters, shell
  portability, comment discipline, dead-code removal, and test, benchmark, and typing audits.
- **CI speed.** The current campaign ranks repositories by time-to-green, measures critical-path jobs
  and queue time, and requires a before/after report for every optimization. The Python standard is
  `pytest-parallel` with a network guard; tests that need the network carry an explicit marker.
- **Upgrade order.** Foundations first, consumers later, with canaries and qualification evidence. A
  failed foundation blocks its descendants; independent actions stay eligible. Bootstrap cycles are
  staged, never broken by dropping an edge.

The answer to routine maintenance grinding to a halt is to move the maintenance into the same graph as
the software, make it deterministic and evidence-driven, and let the fleet manager do the
bookkeeping.

The [roadmap](roadmap.md) records campaign status and the resume point.

## Boundaries and risks

- **Foundation scope.** Rust Git engines, including Cargo/gitoxide migration, are explicitly out
  of scope. Turso stays within Manganese. Crabc remains separate from the shared-foundation
  campaign. PCRE2 replacement is excluded and ripgrep's regex choices stay intact. These
  decisions require owner direction to change.
- **Maintenance surface.** Maintained forks and build repositories require upstream tracking,
  patch-stack rebases, CVE response, and platform updates. The upgrade planner helps, but it is only as good as the
  inventory and the CI baseline.
- **Single-owner concentration.** Much of the stack encodes the owner's taste and authority. The
  policy files capture some of it, but not all. Bus factor is the biggest non-technical risk.
- **Experimental edges.** `ctrs` is partial by design; `manganese` is a campaign, not a shipped
  browser; `bctl`'s Rust kernel is mid-port; Laputa's desktop is a pilot; Millipede is an
  experiment; several apps are foundations rather than finished products.
- **CI capacity and feedback time.** Chromium needs a large Apple Silicon runner; private
  repositories have billing constraints; macOS jobs are expensive; some evidence is local-only.
- **Platform floor trade-offs.** No glibc is a strength for coherence and a constraint for
  third-party binaries, napi-rs addons, and tools that assume a GNU userland.
- **Registry and host concentration.** Publishing authority is on one native host. It is a
  single-writer system with a recovery procedure, not a multi-master service.
- **The evidence burden.** The upgrade planner requires nine kinds of evidence and invalidates it
  when inputs change. That rigor makes upgrades slower and more expensive; the CI campaign is partly
  about buying back that time.
