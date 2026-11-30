# The stack

This is a map of the software stack the fleet distributes and manages. It is an overview, not an
operations manual: each section names the document that owns the details. The numbers below reflect
the linked roadmaps on 2026-11-30.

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

The catalog currently holds 141 entries: 43 tagged `IGNORE` and 98 active, including 35 fork entries
(11 diverged), 10 build repositories, and 11 applications. The platform-floor baseline covered 75
repositories, and the upgrade graph has 146 nodes and 215 edges.

## Shape

| Layer | Contents | The slot it fills |
| --- | --- | --- |
| Host and install | `~/usr`: dotfiles, macOS/Alpine provisioning, `sh sync`, pinned installers, harness switches, skills, worktree lifecycle, `vault`, `sbx` | Homebrew + mise/asdf + machine bootstrap + agent control plane |
| OS and userland | Laputa, XSH, `crabc`, Tinyland, Asterinas, Millipede | distro, libc, init, package manager, desktop, language |
| Virtualization and browsers | `ctrs`, `bctl`, `shadowdriver` | Docker Desktop/OrbStack/Colima + browser VM runners + CDP automation |
| Toolchain and build | `llvm-prebuilt-musl`, `kache`, `ccache`, `gluon`, `cmake-build`, `git-build`, `ssh-build`, `buildlib` | LLVM/Clang, linker, compiler cache, Meson/Ninja, CMake, Git, OpenSSH |
| Language runtimes | `python-build`, `node-build`, `ffmpeg-build`, `pi-build`, `zig-build` | CPython, Node, FFmpeg, Pi, Zig |
| Libraries | `smolith`, `rustls`, `webpki`, `graviola`, compression, fonts, storage, verification, testing | Tokio/hyper, OpenSSL/BoringSSL, C libraries, test and bench tooling |
| Distribution | `stuff` registries, OpenOrange host stack | crates.io/npm/PyPI/Docker Hub + artifact hosting + ingress and storage |
| Fleet automation | `repomod`, `fleet/` policy, `github-actions-report` | Renovate/Dependabot + release engineering + repository policy + CI analysis |
| Applications | Hosted products, browser/desktop/media tools, personal products | the workloads that prove the stack |

The canonical chains are the dogfooding:

- `llvm-prebuilt-musl` builds Rust and C/C++; `kache` makes it fast; Chromium is the stress test;
  `bctl` runs the result.
- `rustls`, `graviola`, and `webpki` feed `python-build`'s TLS and hashing; `python-build` feeds
  `buildlib`, `repomod`, CI, and every Python consumer.
- `smolith` and `h12tiny` feed Manganese's HTTP/2 and `ctrs`'s image client.
- `stuff` publishes the `buildlib` wheel, crates, npm packages, wheels, and OCI images; `usr`
  installs them through `buildlib.tools`; the fleet consumes them.
- `usr` feeds hosts and agents; `repomod` feeds dependency-ordered upgrades; upgrades feed new
  `stuff` generations.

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
- `bootstrap/python.lock` pins the Python that runs the build tooling.
- `sources.lock.json` pins build inputs.
- `fleet/policy/tools-lock.toml` approves owned tool releases.
- Ownership records under `~/.local/state/sync` make uninstall safe and prevent overwriting
  unmanaged files.

On top of the installer sits the agent control plane: `harnesses.json` switches harnesses and
providers; the checked-in instructions, routing summaries, and visualization are generated from it;
`decide` routes work; `pi-subagent-bridge` connects delegation; `agent-mail` is the mailbox
transport; `agentctl` is the inbox application; `sbx` constrains commands with Seatbelt on macOS;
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

XSH is a systems scripting language for installers, maintenance jobs, build recipes, and service
checks. It has typed values and paths, explicit error handling, process pipelines, structured host
data, and a checker that runs before execution. `xsh` runs scripts; `xsht` provides `check`, `test`,
`fmt`, `lint`, `trace`, and `api`. It is the language Laputa uses for `pm`, init, the installer, and
system tools.

`crabc` is a small Rust `no_std` Unix runtime: a libc, a dynamic linker, owned application CRT and
compiler helpers, and `crabc-rs`, an idiomatic Rust facade over the same mechanisms. The goal is
exact modern Unix behavior without an unlimited historical libc surface. The compatibility oracle is
the exact `[musl_native]` snapshot in
[crabc's compatibility oracle](https://github.com/joshuarli/crabc/blob/main/compat/upstreams.toml);
glibc is neither an oracle nor a fallback. Linux/AArch64 is supported and converging onto the native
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
Small system tools include `zzz` (suspend and hibernate hooks), `doas-rs` (a hardened `doas`
replacement), and `mdevd-rs` (the hotplug daemon replacement).

The details are in the [Laputa documentation](https://github.com/laputa-systems/laputa/tree/main/docs),
the [XSH specification](https://github.com/laputa-systems/xsh/blob/main/docs/SPEC.md), and the
[Tinyland documentation](https://github.com/laputa-systems/tinyland).

## Virtualization and browsers

`ctrs` is an experimental, fast container engine for macOS and Linux with no UI and no system
service required. The daemon serves the Docker Engine API 1.54 (minimum 1.40) on a local Unix
socket, so the stock Docker CLI, Compose, and buildx work against it. On macOS a small Linux guest
runs under Apple's Virtualization.framework; on Linux the agent runs directly on the host kernel. It
has a native Docker-compatible client qualified against Docker as an external oracle.

The compatibility work is deliberately narrow and measured. The engine matrix covers 140 rows — 131
verified, 0 unqualified, 0 wrong, and 9 refused — with Kubernetes excluded. The native client's 604-case cell reads
601/604, with two Docker oracle defects and one setup difference. Separate suites cover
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
Chromium's sandbox enabled. The guest kernel is Reactor, which is being ported to Rust; the current
campaign is Rust adoption, with 386 kernel tests passing and a remaining C-ownership inventory to
port.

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
for macOS arm64 and static Linux musl; it deliberately omits HTTPS by product decision, so
HTTPS-cloning stages keep the distribution Git under an exemption. `ssh-build` provides OpenSSH
built without OpenSSL.

`buildlib` is the standard-library-only Python 3.15 helper library for the build repositories. It
implements the build repository contract: source-input validation and verified downloads, per-target
manifests and reproducible `.tar.xz` archives, sorted `SHA256SUMS`, Mach-O and ELF metadata and
normalization, supported target mapping, and pinned installs of owned released tools in a verified
content-addressed cache. It is published to the stuff PyPI registry and pinned exactly by consumers.
Build repositories that need a newer Python vendor `bootstrap/buildlib-run` and
`bootstrap/python.lock`; the shim verifies the python-build archive and the wheel before extracting.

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
published bytes through a local uv mirror before publishing. This is the Python that `usr`,
`buildlib`, `repomod`, CI, and every Python consumer use.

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

`rust-brotli`, `zlib-rs`, `zstd-rs`, and `rawzip` replace C compression and archive libraries with
pure-Rust implementations. `rawzip` is a low-level, composable Zip reader and writer with Zip64,
zero dependencies, zero unsafe, zero-allocation streaming reads, and fan-out compression.

`harfrust` is a Rust port of HarfBuzz shaping. `rust-fontconfig` is a pure-Rust rewrite of Linux
fontconfig with no system dependencies. `kbvm` is a Rust implementation of the XKB specification and
associated protocols. These are the text stack for Manganese, Play, Laputa's desktop, and the
font-discovery work.

`leveldb-rs` is a fully compatible LevelDB implementation in Rust. `turso` is an in-process SQL
database compatible with SQLite, with a Postgres frontend. `bbtree` is a high-performance B-tree
with Verus verification. `crabtables` is a pure-Rust nftables/NFLOG/NFQUEUE interface replacing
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

`fd`, `rg`, `jaq`, `ast-grep`, `gh`, `syncthing`, `ghostty`, and `ccache` are maintained forks. The
reasons vary: remove telemetry, remove Windows/extension/attestation surfaces, add musl builds,
tighten behavior, or make the tool usable as a library in the fleet.

## Distribution

`stuff` hosts four package registries and a static mirror, all with one publisher. The registry roots
are in the [README](../README.md#registries).

`stuff publish cargo|npm|pypi|oci|mirror` is the only publication entry point. Each registry
activates its own generation through a `current` pointer; publishing one does not republish another.
Generations are immutable, the catalog is searchable, and rollback to a retained generation is
supported. Every generation includes `catalog.json`, an HTML landing page, and an LLM-readable
`llms.txt`. The static mirror re-hosts pinned upstream artifacts as deterministic `.tar.xz`.

The implementation crates under `crates/` are `mycrates` (Cargo sparse registry and legacy oracle),
`mynpm` (npm lockfile import, fetch, verify, publish), `mypypi` (wheel resolution, build, validation,
publish), `myoci` (OCI Distribution 1.1 CLI and native server), and `mymirror` (deterministic
artifact mirror). The serving stack is `stuff-store`, `stuff-http`, `stuff-server`, `stuff-catalog`,
`stuff-url`, `stuff-cargo-shard`, and `stuff-oci`. The Cloudflare Worker serves the registry
layouts and static mirror through R2-compatible bindings; URL routing and response planning are Rust
compiled to wasm, with no Worker SDK and no async runtime.

Public registry reads fail over to an R2 replica through a route-attached Cloudflare Worker. Only
`GET` and `HEAD` are eligible; any origin status below 500 is returned unchanged; an origin 5xx,
network error, or 8-second header timeout is served from the replica. A replica 404 becomes a 503
with `Retry-After` because the replica lags the origin. Publishing, OCI pushes, and every mutation
stay on the origin and are unavailable during failover.

Production Stuff runs on the native host: the existing Worker entry, its wasm planner, and the
publication coordinator under plain Node, with `node:http` serving requests and `node:sqlite`
holding coordinator state. Three OpenRC instances run on the Threadripper guest: `reader-a`,
`reader-b`, and `publisher`. Readers are stateless and read-only against the store; the publisher
holds the coordinator and authority record. Caddy on Lisa sends every Stuff hostname to a primary
route with two health-checked upstreams. The guest's Versity store is the S3 backend; R2 replication
runs from it. OpenOrange, Rivet, and the Engine are not on the serving or publication path.

The OpenOrange deployment in `deploy/openorange/` is the shared host stack for the applications that
still use it: Lisa, Alpine 3.25, musl, x86_64, OpenRC, Docker, and a tailnet address. `apps.toml` declares the applications. Every
image is pinned by multi-arch index digest in `images.lock.json`, and `bin/pin-verify` re-checks
both the index digest and the `linux/amd64` manifest. The components are Rivet Engine, Versity S3,
Caddy with a Cloudflare DNS builder, and an identity base. The deployed stack uses per-app IAM users
and buckets, conditional writes, and an S3 conformance suite. OpenOrange provides public and tailnet
ingress, identity, storage, backup, and rollout/recovery. Stuff and Stats have moved to native Node;
the OpenOrange/Rivet retirement is in progress.

The details are in [publishing](PUBLISHING.md), [registry failover](registry-failover.md),
[OCI design](oci-design.md), [native host](native-host.md), and
[OpenOrange runtime](openorange-runtime.md).

## Fleet automation

`repomod` manages the repository fleet in `fleet/catalog.toml`. It syncs checkouts, checks policy,
opens pull requests for fixes, releases binaries, keeps the dependency inventory and dashboard,
plans upgrades, and ranks CI.

The catalog is a tagged inventory. Entries carry tags such as `rust`, `tool`, `library`, `build`,
`app`, `system`, `fork`, `fork-diverged`, `openorange`, `python`, `typescript`, `zig`, `go`, `swift`,
`c`, `cpp`, `extension`, `linux`, `macos`, `exempt-ci`, and `IGNORE`. It has per-repository overrides
with reasons for ignored rules, and `IGNORE` entries are outside the managed set.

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

The last recorded fleet run classifies the inventory as 36 owned, 800 mirrored through stuff, 26
substitutable, and 1,896 upstream package names. The recorded command inventory parses workflow
`run:` steps, Makefile recipes, shell scripts, and Dockerfile `RUN` lines with the pinned `ast-grep`
and reports 37 owned, 9 substitutable, 82 baseline, and 1,105 external command names.

`repomod upgrades` orders fleet upgrades from foundations to consumers and checks the evidence that
lets a consumer adopt a new foundation. The graph has 146 nodes and 215 edges: 186 observed, 1
declared, 28 canaries. It records 98 substitution opportunities and 96 upstream source inputs.
Coverage records 39 complete repositories, 55 partial, 42 excluded by `IGNORE`, and 5 failed
inventories. There are two bootstrap cycles, both explained: `python` (buildlib's bootstrap and CI run
python-build's CPython, and python-build builds with the buildlib wheel) and `llvm-image`
(llvm-prebuilt-musl builds inside the owned-tools image, which packages LLVM and CMake; cmake-build's
Linux builds use owned clang, and llvm-prebuilt-musl's macOS build uses owned CMake — the image edge
remains on Linux).

The real plan produced 37 targets and 72 actions: 16 eligible, 1 waiting, 55 blocked. Eligible now
include 12 fork refreshes, the crabtables, graviola, and ptytest upgrades, and buildlib's bootstrap
stage. Blockers include missing default-branch CI on 13 forks, conflicting PRs, failed inventories,
stats' CI exemption, and the now-repaired stuff CI.

The evidence schema has nine milestones: target researched, source prepared, candidate built,
producer validated, canaries passed, landed and default-branch green, published artifacts verified,
pins promoted, consumers verified. Evidence is rejected when heads, upstream refs, policy, pins,
digests, or graph inputs change, or when published bytes differ from the qualified candidate.

`repomod ci refresh --days 30` runs the owned `github-actions-report` collector and writes a dataset;
`ci rank` ranks repositories by default-branch time-to-green, with the critical job and queue time
reported separately; `ci steps` fetches step timings for the latest critical-path job; `ci snapshot`
writes the public repository aggregates.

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
- **Agentctl** is one quiet inbox for agents across Tailscale hosts. It is a personal web application
  for directing native coding agents while each harness keeps its own runtime, login, tools, skills,
  and session history. It has host services, a central hub, an inbox/transcript/composer UI, AHP/ACP
  adapters, Codex and Pi adapters, recovery, and a bridge observer/control surface.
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
exercises the native host and observability. Discover and Nanoshop exercise OpenOrange, SQLite, MCP,
and the TypeScript toolchain. Aincrad2 exercises browser clients and authoritative simulation. TF
exercises Zig/Metal. Obscura exercises the Rust renderer.

## How the loops close

The important thing is not that the projects exist; it is that they form loops with no silent
fallback.

1. **Build.** `llvm-prebuilt-musl` builds Rust and C/C++; `kache` makes it fast; Chromium is the
   stress test; `bctl` runs the result. If LLVM or kache regresses, Chromium and bctl regress.
2. **Runtime.** `rustls`, `graviola`, and `webpki` feed `python-build`'s TLS. If the crypto stack
   regresses, Python's TLS regresses. `python-build` feeds `buildlib`, `repomod`, CI, and every
   Python tool.
3. **Distribution.** `stuff` publishes the `buildlib` wheel, crates, npm packages, wheels, and OCI
   images; `usr` installs them through `buildlib.tools`; the fleet consumes them. If a registry
   generation is wrong, installs fail.
4. **Toolchain.** `llvm-prebuilt-musl` builds `zig-build`; `zig-build` builds `tf`; `big-pile-of-zig`
   is the intended consumer and remains an adoption gap; `kache` speeds the builds; the build
   repositories produce the releases that `usr` installs.
5. **Fleet.** `repomod` syncs the catalog, lints policy, inventories dependencies, plans upgrades,
   and releases producers; the producers publish to `stuff`; `usr` installs; the apps run; the
   apps' failures become tickets; the tickets become fixes in the producer.
6. **Browser.** `chromium-build` builds Chromium/Helium with Rust components; `manganese`
   reimplements the reduced browser in Rust using `smolith`, `rustls`/`graviola`, `turso`, `leveldb`,
   `zstd`/`brotli`, `harfrust`, and `rust-fontconfig`; `bctl` runs Hydrogen in a VM; `shadowdriver`
   automates it; `extensions` extends it.

The owned-tools-first policy is what prevents the loops from quietly breaking. If a repository needs
Meson, Ninja, CMake, Clang, Node, CPython, Git, OpenSSH, ripgrep, fd, jaq, ShellCheck,
ccache/sccache, pytest-xdist, or criterion/divan, it takes the owned producer's release. If the
producer lacks something, the consumer files or fixes it in the producer, not by falling back to the
upstream package. Each consumer is then a test of the producer, and a fix lands once for every
repository.

## Quality and automation

The quality regime is:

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

## Current state

As of 2026-11-30:

- **CI optimization (CI1–CI5)** is the active campaign, running before the fleet-wide
  `upgrade-the-world` because every upgrade waits on CI. `ci rank` and `ci snapshot` exist; the
  skill, CI rules, per-repository workflows, and regression gate remain.
- **Upgrade planning (UP1–UP7)** landed on 2026-11-30. The real read-only plan is
  `1171eb0a910b336e`; the fleet-wide upgrade is the next run of `upgrade-the-world`. Blockers
  include STUF-142, STUF-143, STUF-145, stats' CI exemption, conflicting PRs, and missing
  default-branch CI on 13 forks.
- **Fleet release 2026-11-28** is in progress. Stuff was released and installed through `usr`;
  CPython, LLVM, and Node are approved; 25 publications landed across 24 of 26 selected
  repositories; 17 `usr` install tasks completed with smoke checks. Remaining: hosted releases,
  owned-tool pin qualification, and Chromium runner capacity.
- **Native migration** moved production Stuff reads and publication authority to the native host
  with no OpenOrange app, Rivet, or Engine on the path. Stats moved to native Node/SQLite. The
  guest's old `oo-engine`, `oo-app.stuff`, and related units were removed. Open: the 24-hour
  observation, GC resume, and the Rust-serving decision (currently: keep the engine-free Node
  reader).
- **Platform floor** measured 3,741 findings in 58 of 75 checked repositories, 1,196 first-party.
  PL7 dropped the glibc uv fallback and moved build repositories to musl CPython; PL5 added
  acquisition filters for excluded wheel tags, npm platform packages, and OCI platforms. Remaining
  work is per-repository source trimming and CI on the supported runner set.
- **Owned tools first** closed on 2026-11-26 with zero `owned-tool-substitution` and
  `buildlib-usage` findings fleet-wide; residual upstream installs are reasoned exemptions linked to
  producer tickets.
- **Docker replacement** is the primary `ctrs` milestone. The engine matrix is 131 verified, 0
  unqualified, 0 wrong, and 9 refused across 140 rows; the native client's 604-case cell is 601/604;
  ctrs is the default engine and client on macOS and Linux, with OrbStack as fallback until the
  replacement milestone fully passes.
- **Manganese** is the Rust browser campaign: R0 scope reconciliation done, R1 TLS integrated,
  R1 A SOCKS egress integrated, R2 storage (SQLite/LevelDB) integrated, HTTP/2 on smolith's H2
  engine next.
- **Bctl** is in the Rust kernel adoption campaign; Reactor's 386 tests pass, and the phase ends
  when every C-ownership row has a qualified Rust owner.
- **Laputa** is in LAP-51, the owned desktop campaign: Tinyland, zlib-rs, Play text, and Venus
  pilots; the next slice is `linux-dmabuf` import and a measured comparison.
- **Chromium** needs an Apple Silicon runner with at least 80 GiB free after fetching inputs; the
  release preflight failed on capacity, and the procedure is recorded.

The details and the resume point are in the [roadmap](roadmap.md).

## Boundaries and risks

- **Maintenance surface.** 35 forks and 10 build repositories mean upstream drift, patch-stack
  rebases, CVEs, and platform changes. The upgrade planner helps, but it is only as good as the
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
- **Registry and host concentration.** Publishing authority is on one native host; failover is
  read-only; the replica lags. It is a single-writer system with a recovery procedure, not a
  multi-master service.
- **The evidence burden.** The upgrade planner requires nine kinds of evidence and invalidates it
  when inputs change. That rigor makes upgrades slower and more expensive; the CI campaign is partly
  about buying back that time.
