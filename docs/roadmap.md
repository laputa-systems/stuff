# Roadmap

This document records strategic direction, design and acceptance contracts. Execution intent and prerequisites live in [fleet/catalog.toml](../fleet/catalog.toml); concrete work lives in the owning repository's `work/tickets/` records, or its TODO.md until it is converted. Resume with `fleet/fleet brief`, `fleet/fleet ready` and the owning tracker. The [structured work cutover](work-tracking.md#rollout) is tracked by STUF-287–291. Unconverted legacy sections remain authoritative only until their checked migration; do not add a second mutable queue.

## Status

### Strategic programs

Owner direction, 2026-12-31. Use [investment tiers](fleet.md#investment-tiers)
for all scheduling, including work described in older handoffs. Staff as many
independent outcomes as hosts, agents and review capacity permit. No ceiling
applies. Campaign records describe parts of these programs. A record alone
does not earn staffing. New campaigns must name the program, measurable
outcome, work displaced and stop condition.

| Program | Outcome and exit test |
| --- | --- |
| Language | XSH executes real workloads natively and retires legacy orchestration and the daily fd, rg and gh binaries after parity. Crabc supplies the [native runtime](#consumer-owned-crabc-runtime-p0). |
| Laputa | Server and Desktop install offline from one ISO per architecture, update and recover. Prove XTTY, networking, Img, View, Play and FFmpeg in a usable desktop before XPS 13 9343 acceptance. |
| Construction | Buildlib, Freight, Forge and Kache replace duplicate ordinary build paths. Adopt XLD at verified consumers. |
| Agent infrastructure and operations | usr, XD and XFX deliver recoverable work and retire qualified FX and Pi paths. Stuff, IaC and Stats prove distribution, host recovery and resource attribution. |
| Compute | CTRS replaces Docker on ordinary developer workloads. Qualify XVMM isolation and XNet connectivity before incumbent removal. |
| Darwin CI | Move eligible jobs to hosted Linux ARM64 through action-macos-27-emulated and Darling. Require paired qualification and approval before replacing required jobs. Preserve native hardware and API checks. |
| Browser | Manganese and bctl pass everyday browsing and automation acceptance before retiring incumbent routes. |
| Cryptography | Use Graviola where supported and prove functional interoperability at each consumer. |

**Supporting work ends at the named result.** Finish the admitted ZXSH
comparison, then reassess. Use big-pile-of-xsh for specific language failures.
Lab must demonstrate a change in accepted work per hour that informs a real
decision. Boss must prove a coordination workflow needed by XD or XFX.
Keep Mac to existing ARM64 consumers and Niceforge to operational continuity.
Stop an experiment if it cannot establish its benefit. Do not renew it by
default. Keep Transfusion paused.

Ghostty is frozen for comparison and recovery during the XTTY transition.
Keep pinned utilities available as independent controls while XSH replaces
callers. Frozen forks have no independent feature or maintenance allocation.
Keep a working recovery revision when retiring an incumbent.

### P0 mandatory fleet adoption

Apply mandatory construction and policy work to maintained Tier 1 and admitted Tier 2 workloads. Preserve [construction requirements](fleet.md#mandatory-construction-stack), independent Lab work, scoped holds and actual consumer acceptance. [Fleet catalog](../fleet/catalog.toml) owns the P0 records: `freight-kache-adoption`, `freight-foundation-adoption`, `forge-kache-consolidation`, `forge-consumer-adoption`, `crabc-sdk-delivery`, `fleet-executable-policy`, `sequence-ci4` and `typed-work-tracking` with its prerequisite-gated rollout. The prior [owner direction and exact gates](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#p0-mandatory-fleet-adoption) remain reference evidence.

### Fleet restart, 2026-12-27

The owner resumed fleet work after the December 27 stop. Use this queue and the
[Fleet Creed](charter.md) when older handoffs say nothing is running. Preserve
project holds, owner-only submissions and deployment decisions. Live registry
repair has its own gate at decision:STUF-284/repair. The owner handles GPL removal
in sc4. Keep licensing report-only.

**Current assignments:** [structured fleet catalog](../fleet/catalog.toml) records the existing CI, Laputa/Asterinas kernel, Workstation, station, remote desktop, XSH observability, XWeb, distribution and provider-convergence lanes. See `sequence-ci4`, `laputa-kernel-integration`, `laputa-workstation-userspace`, `laputa-station`, `laputa-remote-desktop`, `xsh-linux-observability`, `xsh-xweb-browser`, `distribution-independence` and `stuff-convergence`. These reservations are not live-agent observations.

**What has run**

- [Asterinas](https://github.com/laputa-systems/asterinas/commit/086230a851d561a68f418c3bb4f93128bc62b228)
  now builds the default and XFS writer variants without ext4.
  [Laputa recovery](https://github.com/laputa-systems/laputa/pull/284)
  passed ten x86-64 rounds per backend at the earlier pin `680d844df`.
  The [clock correction](https://github.com/laputa-systems/laputa/pull/283)
  passed six cases per backend. Keep the native XSH corpus, writable XFS
  and qualification of a new kernel pin open.
- [Crabc #152](https://github.com/joshuarli/crabc/pull/152) qualified static
  and dynamic sysroot packaging on x86-64 and ARM64. Release checksums and
  generation-bound runtime and development packages still need adoption.
- [arm64emu-user #55](https://github.com/laputa-systems/arm64emu-user/pull/55)
  reduced the final comparison fetch to one second in the PR, against 15–20
  seconds in four main runs. Preserve all six guest shards. Measure more
  runs before drawing a conclusion about p90.

- The [STUF-225 candidate](https://github.com/laputa-systems/stuff/commit/0e4bdaf628724ffe0ba17c81b73932569306017b)
  covers December 19–25 UTC, 119 repositories in aggregate and 110 public
  rows. The [regression check](https://github.com/laputa-systems/stuff/actions/runs/52180384038)
  rejected it with 26 regressions, nine explained by queue time. Keep the
  accepted dashboard baseline. After macOS cancellations,
  [expat-parity](https://github.com/laputa-systems/expat-parity/actions/runs/51147138217)
  waited 28 h 50 min for a rerun and [fz](https://github.com/laputa-systems/fz/actions/runs/51584508756)
  waited 72 min. The 30-day rust-brotli fallback includes
  [a 30-second lint job](https://github.com/laputa-systems/rust-brotli/actions/runs/47244223475)
  that waited 109 min. Count these waits separately from runner use.
  Check Forge compilation and big-pile-of-zig arm64 checkout against repeat
  visits before ranking savings. After [FX build reuse](https://github.com/laputa-systems/fx/commit/f61d5d8de),
  three successful main pushes spent 363, 383 and 360 seconds in deterministic
  E2E. The slowest job on each was arm64 unit shard 4/6 at 800, 790 and 818
  seconds. [FX #25](https://github.com/laputa-systems/fx/pull/25) moved
  the workspace cluster to shard 1. In the PR run the arm64 maximum was
  685 seconds and amd64 was 678. The 21 jobs used 9,161 seconds combined
  against 9,724, 9,486 and 10,038. The [first main run](https://github.com/laputa-systems/fx/actions/runs/52196648889)
  passed with maxima of 700 and 693 seconds respectively, but used 9,801
  seconds overall. The six amd64 jobs used 3,916 seconds, above all three
  controls. Keep queue delay separate. Collect more pushes before claiming
  runner savings or a new p90. Continue the fleet refresh within the API reserve.
- [Laputa #280](https://github.com/laputa-systems/laputa/pull/280) approves shared
  Crabc for installed applications and utilities. Activate and roll back the
  loader and consumers together. Keep PID 1, bootstrap, rescue and standalone
  releases static. The runtime switch still needs qualification.
- [Laputa #277](https://github.com/laputa-systems/laputa/pull/277) restores
  the Workstation queue. [Installed candidate](https://github.com/laputa-systems/laputa/commit/643c4adaf48ac5b9c29ebb5ddeaa7d36a22a0d68)
  includes master `64cb803d`, the unlock helper proof and seat revocation
  retries. On x86_64, build `cc588cd9e54b` (PM generation `dcddb084726c`)
  passed interactive firmware installation, initial lock, wrong-password
  refusal, unlock and desktop startup. The installed privilege drill and
  automated firmware install passed, including persisted state and rescue.
  The clean trace begins at `/init`. Idle PSS was 155,376 KiB with 13
  processes and 28 threads. The 67-package inventory omits all six retired
  native tools. The `doas` link selects the XSH client. The negative
  control detected exactly the unknown probe on build `893d2741be65`.
  Seven boots took installed generation `31a61ce535ae` through activation
  of `4b149b11e0f2` and rollback. Both bundles used the current runtime
  with different kernel releases. An older second bundle still failed to
  launch the bar and terminal. Preserve that compatibility case separately.
  The Ghostty gate passed after a stale terminal screenshot in the Play
  check. The [audio drill](https://github.com/laputa-systems/laputa/commit/e3b6632234b3205ba1bc5fe32ade72d9fad32be8)
  passed both boots after a kernel message split a synchronization marker.
  Keep loaded audio open. During the Wi-Fi drill the service logged zero
  underruns but the USB recording fell below the required 500 for both
  tones (267 at 440 Hz and 47 at 1,000 Hz).
  [Later loaded runs](https://github.com/laputa-systems/laputa/pull/279)
  reproduced low USB levels. After the short-write fix one player stopped
  and a repeat passed at 1,102 and 1,384. Retain the 500 floor and incumbent
  until the player failure and startup timing regressions are resolved.
  The [Wi-Fi drill](https://github.com/laputa-systems/laputa/commit/36fcfb2e02987965bbabd986576ce8d2587c7a7f)
  passed with the incumbent supplicant, including cable failover, automatic
  rejoin while locked and forgetting the network after unlock.
  Station `30e25878` still lacks authenticated Wi-Fi. Keep independent
  security reviews open, including the lifetime of an active request when
  xinit stops the privilege service.
- [Tinyland #110](https://github.com/laputa-systems/tinyland/pull/110)
  exercises offline remote input. [XSH #1757](https://github.com/laputa-systems/xsh/pull/1757)
  omits arguments from private reports. Command output and process visibility
  remain separate concerns. The delegated cgroup check still needs a host.
- [Browser modules](https://github.com/laputa-systems/xsh/commit/539b3749e5b7a3411b56f1181cd97b7b2aa8a875)
  passed twelve differential cases and reproduced the XWeb predicate.
  Only one exported pure predicate with string or string-list inputs is supported.
- [Stats #165](https://github.com/joshuarli/stats/pull/165) retired upstream
  Deser from the producer and agent. Rust producer 0.4.0 is published.
  Consumers need the [Cargo registry settings](https://github.com/joshuarli/stats/tree/ce5c4966/packages/stats-producer#cargo-registry).
  Keep the receiver compatible with batch producer metadata. The agent's
  public types now implement the owned Rust traits.
- [Tansu #119](https://github.com/joshuarli/tansu/pull/119) consumes that
  release and shares laputa-graviola between WebAuthn and TLS. This removed
  the second Deser family and restored the previous active package count.
  Disabling unused LZ4 framing then retired twox-hash. Normal and build
  packages on x86-64 Linux musl fell from 200 to 199 and lockfile entries
  from 281 to 259. All 475 workspace tests passed on that target.
- [Kache #364](https://github.com/joshuarli/kache/pull/364)
  replaces six Deser packages. Reusing getrandom 0.4.3 through tempfile
  reduces active packages from 78 to 77 on x86-64 and 77 to 76 on arm64
  Linux musl. The owner approved the breaking change to exposed Deser
  types in 2.0.0-rc.3. The local workspace check and hosted Linux checks
  passed. Keep registry patches local so standalone fixtures build offline.

**Rust displacement** — [campaign contract](#campaign-rust-displacement-and-xsh-standard-library-consolidation) and [structured catalog](../fleet/catalog.toml) (`rust-displacement-*`). Core server/desktop and fleet tooling, library-first, parity then optimized Rust-oracle performance and real retirement. Protect existing construction priority, scoped holds and independent compiler work; no game/simulation lanes.

**Next proofs by owner**

- **XSH and Stuff.** Start native adoption with the offline dependency inventory.
  The experimental loader at XSH e4e66fde omitted the real loader's missing
  field detail for an empty object. Require identical output, errors,
  interruption and tracebacks, reproducible static artifacts and interpreter
  rollback before changing defaults. Compare unchanged XLD, XTS, XFX and
  XSQLite inputs after this compiler tranche. Include startup, wall time,
  CPU instructions, peak memory, compilation cost, native boundary overhead
  and remaining interpreted hotspots. Keep Lab promotion independent of release timing.
- **Stats.** Compare UInt and byte buffers with the software reference, Rust
  and TypeScript on the wire corpus. Document gaps in the porting guide.
  Finish STA2 and all STB2 groups in both directions. Keep Rust as the
  performance baseline. Compare daily SQLite partitions with current
  retention for bytes written, durability, late arrivals and cross-day reads.
  Compare native server cost on matched traffic before setting targets.
  Preserve exact aggregates, delivery, release identity and missing observations.
  Follow with causal trace analysis, bounded diagnostic grouping, uptime
  checks and error budgets. Keep Devour an external reference.
- **Freight and Kache.** Run the controlled hosted comparison with trial jobs
  actually executed. Keep the five-change, dual-architecture, cancellation,
  native-link and macOS gates. Make compiler differential testing permanent
  (KACH-126). Charge background incremental work to total editing-session CPU
  and storage (KACH-151). Track Buildlib action caching and the upstream-outage
  drill separately.
- **Niceforge.** Exercise Core replication, release reads and real gh clients
  in isolation while NICE-87 and guest portability proceed. Require restore
  and failover proof and seven days of meaningful self-use with measured
  failures, throughput and intervention. Keep Tier 2 and current routing.
- **Graviola and Crabc.** Consolidate qualified provider releases and retire
  redundant consumers, preserving test oracles and legacy CPU exceptions.
  [XSH release 5f0d918f](https://github.com/laputa-systems/xsh/actions/runs/52161166766)
  verified Crabc `d783a643` linkage for both xsh and xsht on Linux arm64 and
  x86-64. Exercise the released products in downstream builds. Resolve the
  separate full-corpus timeout and apply the [runtime gates](#runtime-and-provider-gates)
  to each new consumer. Record linked providers and what disappeared.
- **Laputa.** Qualify S3 resume, the shared logger under bounded loss and
  independent typed lifecycle events. Keep the native Wayland chooser, keyboard
  fixes, authenticated time and SSH key generation visible in the installed
  candidate. Respect the Ghostty submission restriction and chromium-build hold.
  Continue xgit's fallback-free correctness, storage safety and interoperation work.

### Registry repair handoff, 2026-12-27

The repair team stopped earlier that day. Its changes are on `main`. The
licensing and convergence dashboard PRs #702 and #703 have also merged.

On `main` since 26 December, each read once by another agent and tested only against the tests' fake store, never a live store, gateway or registry:

- Publishing Cargo, npm, PyPI and OCI packages holds up when a run is stopped halfway, a disk is full or an object is damaged.
- `stuff republish` can rebuild a lost registry from the publisher's own copy, for all four kinds (STUF-279). It has never run against a real one.
- `stuff repair npm` puts back a damaged shared tarball (PR 652).

Next steps:

- PR 652 also changed the gateway. See decision:STUF-284/gateway for the deployment prerequisite and decision:STUF-284/repair for a live repair.
- STUF-271: pi-build's locks on native Linux still need a release run there.
- For whoever owns repomod: its Python lock reader (`lock_file` in `xsh/repomod/dependency_python.xsh`) calls a valid `uv.lock` without packages broken. A missing `package` list should count as empty.

The PyPI generation retention choice is decision:STUF-283/retention. Its copies grow with every publish until something removes them.

The other repos have their own handoffs: usr, Forge, Gluon, ish and python-build in `docs/roadmap.md`.

### Forge/kache adoption wind-down, 2026-12-30

The fleet-infra lane adopting Forge and kache in the laputa-systems Rust repos
that have no captain stopped at the final wind-down. Nothing is in flight; all
35 adoption PRs are merged on each repository's default branch. The recipe is
[xsh docs/forge-adoption.md](https://github.com/laputa-systems/xsh/blob/master/docs/forge-adoption.md)
(xsh #1780, merged `f3bfbdcb7`). Every touched Makefile selects `forge` when it
is on PATH (`CARGO ?= $(if $(shell command -v forge 2>/dev/null),forge,cargo)`)
and falls back to cargo. Lint jobs use `buildlib/setup` (`tools: forge`),
`forge-restore`/`forge-save` (save on the default branch only),
`.github/forge.env` (`FORGE_NO_LLVM_FALLBACK=1`) and the Forge lock
`release-a64817340a324123b77c432f0c6c04350fe098a2`; `forge check` is
metadata-only and works on the glibc runners. Linux test jobs stay on kache
(plus kache added where it was missing: fastermod, fz, rage, srv, tm, oxwifid):
the released Forge plugin requires a musl host for Linux code generation, so on
a glibc `xcode-27` runner only the macOS `aarch64-apple-darwin` backend can
compile, used by gluon `ci.yml`, vault's macOS job and expat-parity's macOS job.
`doas-rs` and `leveldb-rs` got the Makefile only; `oxwifid` got kache CI only.
`.github/workflows/actions.lock` is enforced at workflow startup and every
workflow that gained a buildlib action had its lock updated; the mutation gates
of diff-pretty, fastermod, fz, srv and ptytest classify `.github/forge.env` as a
gate input.

| Repo | PR | Merge SHA | Repo | PR | Merge SHA |
| --- | --- | --- | --- | --- | --- |
| jaq | 39 | `7395d820` | ast-grep | 19 | `bc76f094` |
| cargo-mutants | 15 | `22986b0` | rustls | 14 | `65bcd2b7` |
| rage | 29, 30 | `21ea3e5` | e | 71 | `e304be0` |
| lexopt | 15 | `5ef10b4` | rg | 40 | `3844f94` |
| rust-brotli | 10 | `4f13901` | crabtables | 22 | `e146643` |
| fd | 43 | `9fd8332` | harfrust | 11 | `067731dd` |
| kbvm | 19 | `ed73a81` | miniserde | 10 | `2edb4f8` |
| rust-fontconfig | 15 | `8e56277` | rustix | 19 | `097e2a82` |
| webpki | 12 | `99b358c` | zlib-rs | 17 | `a5aa589` |
| doas-rs | 53 | `5c228fe` | vault | 92 | `8ca100a` |
| oxish | 20 | `08b999c` | graviola | 37 | `f92404484` |
| deser | 25 | `39c1283` | fastermod | 73 | `fabf757` |
| rustybench | 65 | `129dafe` | fz | 88 | `f1233c3` |
| srv | 73 | `40cf2ec` | gluon | 186 | `edbe64e` |
| oxwifid | 4 | `c1d9633` | tm | 129 | `cf54412` |
| ptytest | 52 | `fdfd422` | hi-lite | 49 | `eff0169` |
| leveldb-rs | 11 | `4869eb0` | diff-pretty | 95 | `0ef3ac3` |
| expat-parity | 16 | `ba2fb7dc` | | | |

Excluded (no change): upstream-fork CI — libkrun, napi-rs, signatures, turso,
smolvm (also stable toolchain), rolldown (1.100.1), hickory-dns (no pin) and
forge itself (`nightly-2026-11-13`); toolchain or container mismatch — bbtree
(`nightly-2026-10-07`), tinyland (Alpine Docker test), voxl (Nix shell),
asterinas (bare-metal kernel targets), stuff (fleet policy), manganese (x86
offline cross), zstd-rs (cargo-hack/MSRV stable+nightly); vanadium has no CI
and local `forge check --locked` with `FORGE_NO_LLVM_FALLBACK=1` passes.
Crabc is deferred everywhere: Linux AArch64 only and x86-64 in development.

Next steps:

- The fleet compile-cache rule (`xsh/repomod/compile_cache.xsh`) recognises only
  `kache-restore`/`kache-save`; it does not know the forge actions and would
  flag the forge lint jobs. Update it before relying on `repomod ci check`.
- Linux glibc Forge codegen needs a glibc-host plugin from Forge; until it
  ships, test jobs stay on kache. A musl container could run Forge now, as xsh
  does.
- On 2026-12-30 m1-max was retired: its laputa-systems checkouts, buildlib
  caches and kache LaunchAgent/binaries were removed, and the two unpushed
  `stuff` commits found there were pushed as PR #813 (`rescue/m1-max-nf-proof`,
  `fce19697a`). An old uncommitted `fleet/catalog.toml` edit (adding
  `"joshuarli/porygon" = true` and `"joshuarli/tf" = true` under `[archived]`)
  was not included. Its Niceforge/smolrunners worker and an active opencode
  session were still running when that lane stopped.

How to resume: read `docs/forge-adoption.md` in xsh; each PR above records what
was changed and its local validation. On sentry the buildlib-installed Forge is
at `~/.cache/laputa-tools/forge/8ba27553fbeff491941c3398e437b2c911c2110c73face39dae14c3d830b7ad1/bin`
and `forge doctor` passes in a checkout.

### XSH feature policy, 2026-12-27

The owner lifted the general XSH feature freeze. [XSH owns the promotion criteria](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#continuous-qualified-evolution).
Keep the correctness, formal verification, differential testing, performance,
release and downstream acceptance gates. Track ordinary defects in XSH and
deliver fixes without reopening the stabilization campaign.

Run language and compiler work alongside fleet migrations. Prioritize inferred
ownership, compact representations, effect-aware optimization, native compilation
and incremental preparation. Use XLD, XTS, XSQLite, XD and Freight to check
correctness and measure benefits. Record what was demonstrated in an experiment,
what qualified, what shipped and which consumers actually adopted it.

### Fleet licensing audit, 2026-12-27

Use the [audit target](licensing.md#fleet-audit-target) across the fleet.
Record the largest blockers and the full list, including unresolved cases.
Keep this assessment report-only. Preserve the existing release checks and
upstream grants.

### Fleet dashboard limits, 2026-12-26

`make deps` is now the [fleet dashboard](dependency-dashboard.md). It shows only what a tracked
record says, so these gaps show as "not recorded" until a record exists:

- **Few replacement gates are recorded.** Evidence can carry `gate = "parity"` or `"performance"`, but
  most qualified campaigns don't say which comparison passed. Add it when a qualification states it.
- **No dependency between campaigns is recorded.** `requires` can say what a prerequisite holds back, but no
  approved plan or owner decision currently makes one catalogued campaign wait for another.
- **The Sequence table doesn't record completion.** Its chains are shown as order, never as blockers.
- **Dependency weight has no history.** It needs registry metadata of the day, which isn't tracked.

### Distribution independence

The [clean seed trial](#campaign-distribution-independence) passed on native
Linux x86-64 and arm64. Keep Alpine supported in usr. Deliver independently
obtainable SDKs and move a real build before replacing the pinned v12 builder.
After [Laputa #278](https://github.com/laputa-systems/laputa/pull/278), the
x86_64 SDK with musl 1.2.6-22 reproduced byte for byte. Two offline KVM boots
compiled usr's `su-exec` with the owned LLVM tools and passed all seven cases.
The host produced the same static PIE. The [x86-64 prerelease](https://github.com/laputa-systems/laputa/releases/tag/sdk-x86_64-linux-musl-64cb803d)
provides the SDK and matching musl loader separately. Its compiler manifest
pins the existing LLVM archive. A fresh download of all three inputs in a
clean directory reproduced the executable and passed all seven cases in
an offline guest. Alpine 3.25 and Debian stable-slim also built identical
static PIEs offline and dropped all IDs to 65534. Clang and LLD require
the explicit loader. Repeat the
publication and offline test on native arm64 before replacing host `cc`.

### Owned-tools v12

[STUF-280](../work/tickets/STUF-280.json)
remains open. At the December 27 checkpoint, 31 consumer PRs had merged,
including [Smolith #106](https://github.com/laputa-systems/smolith/pull/106)
and [Vault #91](https://github.com/laputa-systems/vault/pull/91). Keep the
approved musl image through Crabc qualification. A tool image pin proves
neither the C runtime nor the crypto provider linked into a shipped binary.

1. [LLVM #32](https://github.com/laputa-systems/llvm-prebuilt-musl/pull/32)
   passed all three builds and the three rules on the merge tree.
   The required macOS test on diff-pretty #94 timed out acquiring a runner.
   Keep hickory-dns #18 and #19 parked in that order.
2. [Crabc #150](https://github.com/joshuarli/crabc/pull/150) passed all
   three rules on the merge tree. After the approved pin changes,
   [CTRS #195](https://github.com/joshuarli/ctrs/pull/195),
   [Kache #363](https://github.com/joshuarli/kache/pull/363) and
   [FFmpeg #132](https://github.com/laputa-systems/ffmpeg-build/pull/132)
   still have 13, two and 17 manual findings respectively. Check actual
   usage before replacing packages. Keep Zig tool pins separate from
   the SSH peer builder change in [#210](https://github.com/joshuarli/big-pile-of-zig/pull/210).
3. Rebuild and publish XSH's two-platform test image before updating both
   lines in `dev/images.lock`. Keep the newer Gluon in usr pending producer
   review. Respect existing holds, the xgit campaign's ownership, Ghostty's
   owner-only update and Asterinas's next rebuild boundary.
4. The restart check covered 119 published defaults. Rerunning 20 changed
   trees and three affected by exemption edits, with 96 unchanged results,
   yielded 252 findings in 37 repositories, 27 fixable. Seven additional
   findings concern Darling package managers. [Play #175](https://github.com/joshuarli/play/pull/175)
   removes two findings on its branch. Its macOS build was cancelled.
   Keep the three-rule gate open on every active consumer.

### Repomod remediation, 2026-12-26

**Final inventory taken; what is left needs an owner, a hold lifted or a decision.**
The numbered steps are what to do next. The rest of the section is history. Keep
private verification records outside Git.

**Final inventory, 2026-12-26 21:12 UTC.** All 116 active repositories, 97 in
canonical checkouts and 19 at detached published defaults, linted with the fixes
of [Stuff #661](https://github.com/laputa-systems/stuff/pull/661).

| Findings | Before | Now |
| --- | ---: | ---: |
| Fixable | 372 in 36 repositories | 301 in 28 repositories |
| Manual | 31,588 | 32,745 |

The new manual total includes 1,022 documentation findings in big-pile-of-zig that
the earlier count missed because mdtool timed out. Without them it is 31,723. GitHub's
rate limit stopped two checks: branch protection in gh and in jaq.

| Fixable findings | Count | What they wait for |
| --- | ---: | --- |
| xsh, kache, big-pile-of-zig, ctrs, crabc | 151 | Coordination with the active work there |
| bctl, manganese, chromium-build | 63 | The owner's pause |
| hickory-dns, leveldb-rs, xgit, xmcp | 43 | Open pull requests |
| 16 other repositories | 44 | See step 3 |

| Manual findings | Count | Main sources |
| --- | ---: | --- |
| Documentation (mdtool) | 19,311 | sc4 has 14,486 and big-pile-of-zig 1,022; 578 are errors |
| Code migrations | 11,983 | Rust collections 10,071, platform support 1,330 |
| Dependencies and licences | 528 | licensing 165, registry sources 124, vulnerabilities 73 |
| Toolchains and owned tools | 500 | musl toolchain 119, command selection 112, formatters 84 |
| Repository setup | 423 | TypeScript stack 53, fork workflow names 52, workflow syntax 51, topics 44 |

**Mirrors.** The Cargo mirror gained the 18 versions Obscura and aincrad2 lacked
(generation `dfdccc2a24eb`) and the npm mirror gained xmcp's oracle packages
(generation `f0434a7a9582`). Obscura #16, aincrad2 #32 and pi-build #85 now use them.

1. Read the current Working Contract and fleet skills. Refresh default CI, PRs,
   claims, changes and holds. Leave #619 and other owners' work alone.
2. Land the open pull requests.
   [hickory-dns #18](https://github.com/laputa-systems/hickory-dns/pull/18) and
   [#19](https://github.com/laputa-systems/hickory-dns/pull/19) are parked until
   macOS capacity is available: GitHub cancelled the last macOS job of #18 in 28
   attempts, up to 2026-12-27, and every other job passed. Rerun that job, merge
   #18, then update #19 and rerun its two macOS jobs. The coordinator of
   xgit's campaign owns [xgit #2](https://github.com/laputa-systems/xgit/pull/2) and
   xgit's own switch to the mirror, which now holds every crate its lock names.
3. Repair the other fixable findings. ffmpeg-build, rustybench, xts, img,
   defuddle-rs and laputa's npm source have a clean plan. Leave pinned Rust
   nightlies alone. [STUF-280](#owned-tools-v12) tracks the owned-tools v12 and
   musl image rollout. discover's `.npmrc` needs a change by hand.
   Review the dependency upgrades in aincrad2 and gluon before applying them.
4. Take the manual groups by owner. Start with the 73 vulnerability findings and
   the 578 documentation errors. Preserve SC4 ticket IDs and its pending backlog,
   and leave TensorFold inference paused.

In a TensorFold checkout, plain `gh` resolves to the upstream project. Pass
`-R joshuarli/tf` to every command.

Keep the remaining rule-specific constraints: preserve logarithmic timer cancellation
and deadline order in Smolith (SMOL-12); keep Tansu's blocking dependency at 0.3
until its crates.io dependencies resolve; retain the FFmpeg encoder until the
pinned image passes its export check (FFB-14); and keep oMLX's Python findings
manual until its dependencies support Python 3.15. Prove Stats updates both Cargo
locks without changing its JavaScript lock and passes both Rust suites before a
mixed dependency refresh. Run Docker lint recipes after workflow repairs; review
Tinyland and Vault compiler wrappers when the shared toolchain handles redundant
`-no-pie` on static links. Keep scheduled outside watches serialized. Review the
doas-rs checkout credential warning and gluon release trigger warning separately.
Keep vulnerability checks enabled, lab #12 gated on hosted checks, and private
evidence out of public PRs. Review release serialization against the producer
contract; preserve XSH's separate queue for superseded releases. Keep Windows
excluded from ccache while preserving supported tests and release boundaries.

Resume on clean canonical main with the fleet-maintenance skill. Run
`fleet/repomod sync --keep-archived --json`, then `fleet/repomod lint --include-private --json`.
Replace results for preserved checkouts with reads of the default SHA using
`--repo OWNER/REPO --checkout PATH`. Retry operational failures by rule and repository.
After integration repeat sync and lint, verify each default SHA and its gates, and
prove a second repair produces no edits. Close only when each finding has published
proof, a tested detection correction, a documented exception or a named external blocker.
The [remediation chronology](https://github.com/laputa-systems/stuff/blob/2979593b82cc7280888c4ec5305a23d3bee3ba47/docs/roadmap.md#repomod-remediation-2026-12-26)
records earlier inventories and integrations.

**Added by the owner, 2026-12-26:**

- **Clippy is gone from the fleet.** No CI job, gate or instruction runs it; `cargo check` with warnings denied took its place where a repository had a lint gate. Paused repositories (bctl, Manganese, chromium-build) change when they resume. Two rules went with it: shadowdriver's ban on the standard `HashMap` and aincrad2's ungated determinism list.
- **CI: cut the wait for an answer.** `repomod ci rank` now reports a pull request's time to its verdict and to its first failure. Runner queues are the largest part: 80 minutes at the 90th percentile for XSH in the week of December 12. Every push to a default branch ran in full, so pushes now share one waiting run ([rule](policy-development.md)); Stuff, big-pile-of-zig, play, crabc, usr and Buildlib use it first. macOS jobs on usr and Buildlib pull requests run only for macOS changes ([usr #392](https://github.com/joshuarli/usr/pull/392), [buildlib #186](https://github.com/laputa-systems/buildlib/pull/186)). Kache's Freight trial no longer holds its verdict ([kache #347](https://github.com/joshuarli/kache/pull/347)). Tests selected by change are not built for XSH: 28 of its last 37 pull requests touched Rust, and selection would have narrowed one. Deferred: cached task results, snapshot runners, CI events through `xd` and a Stats dashboard.
- **Laputa: every Laputa-specific userspace program in XSH,** high priority and beside the other work. Stages and acceptance are in [Laputa's roadmap](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#campaign-xsh-userspace). The first stage replaces mdevd and its coldplug.
- **One temporary ARM64 worker on Google Cloud, with a cost ledger,** in `joshuarli/iac`. Removing the paid public IPv4 address comes first. Nothing is created before the monthly credit is confirmed; the limit is $10 a month for everything in the account.

**Work resumed, 2026-12-25 (owner).** The wind-down is over; the owner still restarts Threadripper when they choose, so push often. The order the owner approved that evening:

1. XSH: done. The P2 batch ([xsh #1662](https://github.com/laputa-systems/xsh/pull/1662)) and compression of bytes in memory ([xsh #1667](https://github.com/laputa-systems/xsh/pull/1667), XSH-697) are merged. Left: Stuff's file workaround in `xsh/repomod/artifact_contents.xsh` and xld's `src/elf/inflate.xsh` go away once each pins an XSH release with it.
2. Laputa: one bad service must not stop the others. LAP-182 is written (branch `feat/xinit-events`) and follows. LAP-197, LAP-198 and steps 1, 2 and 5 of [System operations in XSH](#system-operations-in-xsh-order-of-work) are in [laputa #213](https://github.com/laputa-systems/laputa/pull/213), which passes on the rebuilt x86-64 kernel in a VM. It merges once Laputa pins the XSH release of #1667. Then step 4 (LAP-182) and step 3 (LAP-179). That needs a release at or after `206b8933f` with a macOS archive.
3. arm64emu-user: done, and nothing changes. Two full runs with one test at a time per shard failed 125 and 122 tests, against 129 with two at a time. That removes five timing failures and lengthens the slowest shard from 77 to about 120 minutes, and other flaky tests still change between runs. So shards keep two at a time.
4. Kache as the first repository that Freight builds. The gate is five code changes in a row that are green on both architectures, with a median build no slower than Cargo's on each once caches are restored; one cancelled build that leaves no process behind; and binaries that are static, as hardened as Cargo's and identical when built twice. Then the owner decides on the switch. KACH-110 is the first of the five changes. No dependency resolution before that.
5. Reservations of 12 GB on Threadripper: such jobs used 15% of what they reserved on average. In all, 915 of 2,037 recorded jobs waited, for 41 hours together.
6. The upstream-outage drill is done ([record](evidence/upstream-outage-drill-20261231.md)): a prepared machine passes, and STUF-321 covers what a new one lacks. Next, an agent that works inside Laputa Developer without a credential, once xfx has its headless version (BOX-31).
7. Native compilation: the first program and the unmodified XTS scanner are compiled as static executables ([xsh #1675](https://github.com/laputa-systems/xsh/pull/1675)). XSH's own `dev/ratchets.xsh check` follows in [xsh #1678](https://github.com/laputa-systems/xsh/pull/1678): 26 of its 51 functions compile, and it takes 11 to 13 s of CPU against 47 s interpreted with the same output, so it passes the "twice as fast" rule. Next is the profile that is left: 27% regular expressions, 15% copying.
8. Beside these: the two [small tools](#system-operations-in-xsh-order-of-work) ([xsh #1670](https://github.com/laputa-systems/xsh/pull/1670)), a fresh size map of `xsh` and one group of checker maps on a shared integer map, and `optimize_for_size` tried on two other Rust tools that already rebuild the standard library.
9. After item 7's first half: Stats' Linux agent in XSH, as a pilot. It runs in shadow beside the Rust agent and encodes the same bytes. Memory decides it: a small XSH loop peaked at 30 MB, 2.8 MB of it private, against 3.6 MB for the Rust agent and a budget of 16 MiB. XSH's Rust porting guide is written from that port. The receiver and `statsctl` stay as they are.

The [December 25 handoff](https://github.com/laputa-systems/stuff/blob/91760e4bcbc642d9ac3ec09b15538b4466794244/docs/roadmap.md#handoff-2026-12-25) preserves parked refs. Host-only and

00. **ThinkPad X200: ready for the laptop** (owner, 2026-12-25). On an emulated Core 2 Duo (Penryn), the ordinary `host/setup.sh` gives a usable server or desktop environment without variables, manual preparation or compiling anything large, with every file from published releases and usr's `main` ([usr #345](https://github.com/joshuarli/usr/pull/345), [#355](https://github.com/joshuarli/usr/pull/355)). XSH publishes one program for plain x86-64 beside a release, as `portable-<sha>` ([xsh #1579](https://github.com/laputa-systems/xsh/pull/1579)); every other artifact keeps its x86-64-v3 flags. Left: the owner's laptop, including whether the desktop draws on its Intel graphics. Each XSH pin in usr needs a portable build too, or usr drops the portable lock.

0. **Forge 0.2.4: merged, released and in use** (2026-12-25). [forge #57](https://github.com/laputa-systems/forge/pull/57) merges upstream `v0.2.4` at `8df6d5b6` and keeps our musl support, determinism and fixes; an independent review found nothing lost. The toolchain stays `nightly-2026-11-09` (Rust 1.102), so upstream's support for stable 1.101.0 is left out.
   - **Release.** [`release-a6481734`](https://github.com/laputa-systems/forge/releases/tag/release-a64817340a324123b77c432f0c6c04350fe098a2) has Linux musl for amd64 and arm64 and macOS arm64, with `SHA256SUMS`. A local amd64 build from another clone is byte-identical. The release workflow failed because no hosted `macos-15` runner took the job; the macOS archive was built on `m1-max`, and the workflow moves to `xcode-27`.
   - **Consumer.** XSH is the only one, and it moved with [xsh #1631](https://github.com/laputa-systems/xsh/pull/1631). Its CI log shows the arm64 backend from this release (`1ac7808a`) with no LLVM fallback. XSH's own releases stay on LLVM, and PGO is not used.
   - **`Cell` miscompilation.** 144 copies at four optimization levels: 8 wrong at O2, O3 and Os with upstream 0.2.3, none with any release of ours.
   - **What it gives the fleet.** Building XSH in three new worktrees at once takes 47 s and 309 s of CPU, against 111 s and 1,283 s with LLVM. An unchanged checkout elsewhere, a copied store or a copied Rust install builds in 1 to 4 s instead of about 50. Four worktrees with their store take as much disk as with LLVM, 10.1 GB. After an edit in a warm checkout, Forge takes as long as LLVM or longer and uses more CPU (FRG-9). 0.2.4 is no faster than our 0.2.3 release: the gain is upstream's fixes. Numbers are in [Forge's benchmarks](https://github.com/laputa-systems/forge/blob/main/docs/benchmarks.md).
   - **Upstream.** Four fixes are offered with the owner's consent: [0xtlt/forge #1801](https://github.com/0xtlt/forge/pull/1801), [#1802](https://github.com/0xtlt/forge/pull/1802), [#1803](https://github.com/0xtlt/forge/pull/1803) and [#1804](https://github.com/0xtlt/forge/pull/1804). Asterinas is qualified before the freestanding work is offered. From now on: a look at upstream's commits for correctness fixes every day, and a merge when enough has collected, about weekly.
   - **Rust pins.** Images now read the channel from `rust-toolchain.toml` in fz ([#84](https://github.com/laputa-systems/fz/pull/84)), srv ([#70](https://github.com/laputa-systems/srv/pull/70)), rustybench ([#58](https://github.com/laputa-systems/rustybench/pull/58)) and diff-pretty ([#91](https://github.com/laputa-systems/diff-pretty/pull/91)), and Smolith has one toolchain file instead of four ([#100](https://github.com/laputa-systems/smolith/pull/100)). Only amd64 images were built. On purpose elsewhere: bbtree stays on `nightly-2026-10-07`, because the standard `BTreeMap` later changed its drop order and bbtree's tests compare with it ([#7](https://github.com/laputa-systems/bbtree/pull/7), closed); Freight tests against both November nightlies; Gluon follows upstream's pins; rattle and antt stay on `nightly-2026-08-15`; usr's hook and xld's donor image stay on 1.100.1; oxwifid's release image stays on `rust:1.97.0-alpine3.23` for its reproducible arm64 build.

1. **XSH: stabilization is closed on Linux; native compilation has started** (2026-12-25). Buildlib's, Stuff's and Laputa's suites pass on published files, no known P1 or P2 correctness defect is left there, and XSH's roadmap says what happens to each open platform issue. The release that consumers pin is `93f6b993`, for Linux on both architectures and macOS. The first compiled programs, a lexer and Stuff's inventory reader, need 5% and 8% of the interpreter's instructions on arm64, without unsafe code and with the same output on 1,610 inputs (branch `feat/native-lex`; the limit was 20%). Generated Rust compiled with Forge against a prebuilt runtime takes about 5 seconds per program. Open: the same checks on Linux, and tracebacks that match the interpreter before a product runs compiled code. The owner approved native compilation on 2026-12-25. Verified XSH is translated to Rust and compiled with Forge at build or release time. Item 7 above has the state. No product runs compiled code before the measurements are reviewed. A deadline for `fs.lock`, a decode option that refuses unknown fields and one shared redaction helper are merged ([xsh #1578](https://github.com/laputa-systems/xsh/pull/1578)). The burn-down goes on beside it: every open GitHub issue is a ticket in XSH's `TODO.md`, and a ticket that isn't worth fixing goes to the owner with the reason and isn't closed quietly. A merge to XSH's master replaces a release that is still waiting, and the newer one covers both; one that is building is not touched. Other agents also merge there from hosts this coordinator can't see. **`xsht fmt` is for people only** (owner, 2026-12-24): agents, CI and scripts don't call it.
2. **Container limits: in force on Threadripper** (2026-12-24). Each environment has a budget of 4 GB and 4 CPUs ([iac #44](https://github.com/joshuarli/iac/pull/44)), and all of them together have one limit ([iac #47](https://github.com/joshuarli/iac/pull/47)). With the host full, `exec` is refused with exit 75 and the reason. `rm` still works on a full host ([iac #54](https://github.com/joshuarli/iac/pull/54)). Threadripper runs ctrs `93944248`, installed on 2026-12-24. Restarting ctrs takes the crate registry offline for about 40 seconds and failed an XSH release, so check for running builds first.
2b. **Agents in a container without a network: the trial passed** (BOX-31, 2026-12-24, [iac #51](https://github.com/joshuarli/iac/pull/51)). The agent had no network and no credentials. A proxy on the host, reached through a socket, held the key, allowed only the model and stopped at the spending cap. It fixed USR-248 for $0.066 ([usr #334](https://github.com/joshuarli/usr/pull/334)). The attack run had all 82 forbidden requests blocked and leaked no key. Six agents with a real model then worked at the same time in their own containers; all six results were accepted, in 36 minutes and for $4.52 (BOX-28, [iac #55](https://github.com/joshuarli/iac/pull/55), [usr #337](https://github.com/joshuarli/usr/pull/337)). `xfx` is to be the first lasting user of the proxy (owner).
2a. **mold 3.1.0 as the default linker** (owner, 2026-12-24). Our build is released for Linux on both architectures and for arm64 macOS ([mold #17](https://github.com/joshuarli/mold/pull/17), `mold-musl-3.1.0-5464524`), Buildlib installs the macOS build ([buildlib #169](https://github.com/laputa-systems/buildlib/pull/169)), and usr installs and links with it ([usr #327](https://github.com/joshuarli/usr/pull/327)). Owned-tools image v11 and the musl toolchain image carry it on native amd64 and arm64 ([#560](https://github.com/laputa-systems/stuff/pull/560)). The repositories that pin these images have moved. joshuarli/lab (a frozen benchmark snapshot), chromium-build and manganese (paused) and Asterinas (moves at its next rebuild) stay on older images on purpose. Linking `xsht` on Threadripper took 0.68 s and 963 MB with 3.1.0, 0.72 s and 986 MB with 3.0.0. USR-75 did not reproduce with either version. On macOS, Apple's `ld` stays the default and repositories choose mold for one target at a time; XSH, Niceforge and Node are qualified and Ghostty is not ([results](stack.md#linkers)). Buildlib 0.16.1 rejects a lock that lists the macOS archive, so shared locks list only the Linux ones until consumers have moved to a newer Buildlib. XSH links its macOS debug and test builds with mold. Its pin sits in its own `dev/tools.lock.json` until its workflows use Buildlib 0.17.0.
3. **Laputa Developer did a real fleet change** (2026-12-24). The VM cloned usr, passed `tools/swarm/tests/test.sh untrusted` before and after the change, committed it and wrote a Git bundle, in 276 s with nothing in the image replaced. A script on the host supplied the edit. The host pushed that commit unchanged as [usr #331](https://github.com/joshuarli/usr/pull/331). An earlier run needed two tools from an XSH branch; both fixes are released. [laputa #159](https://github.com/laputa-systems/laputa/pull/159) (2026-12-25) moves Laputa to XSH `93f6b993`, builds the kernel in confined tasks as an option, makes the canonical image 11% smaller, and includes the offline drill. Next: `make seed-smoke` and the Developer guest on that main, then the [upstream outage drill](#campaign-laputa-self-hosting-fleet-os-approved-2026-12-21-tier-1).
3a. **Laputa on a Google Cloud VM: done** (LAP-143, 2026-12-24, [laputa #152](https://github.com/laputa-systems/laputa/pull/152)). The image got its IPv4 and IPv6 addresses from Google's network. The machine and its disk are deleted.
4. **Freight: phase 1, planning without Cargo** (owner approved it 2026-12-24; [state](https://github.com/laputa-systems/freight/blob/main/docs/roadmap.md#phase-1-planning)). Phase 0 passed every gate. Freight's own plan equals Cargo's for Crabc, Forge, Kache and XSH, and Buildlib fetches the locked crates ([#5](https://github.com/laputa-systems/freight/pull/5), [#6](https://github.com/laputa-systems/freight/pull/6), [#7](https://github.com/laputa-systems/freight/pull/7), [buildlib #173](https://github.com/laputa-systems/buildlib/pull/173)). With nothing to do, a build of XSH took 111 ms against Cargo's 165 ms (an earlier copy; not measured again). XSH's one Git dependency, `fz`, is now in our registry as `laputa-fz` 0.1.0 ([fz #83](https://github.com/laputa-systems/fz/pull/83)), so Git dependencies stay unsupported. The first real job runs: Kache's x86_64 build in CI, beside the Cargo job and not blocking ([kache #344](https://github.com/joshuarli/kache/pull/344), 2026-12-25). The planner selects single packages ([#8](https://github.com/laputa-systems/freight/pull/8)), and with Buildlib `ef0be03` a start takes 30 ms instead of 510 ms ([#9](https://github.com/laputa-systems/freight/pull/9)). XSH's unmodified master and Forge build without Cargo ([#10](https://github.com/laputa-systems/freight/pull/10), [#11](https://github.com/laputa-systems/freight/pull/11)). [kache #345](https://github.com/joshuarli/kache/pull/345) gives the trial ARM64, the C/C++ oracle and an equal cache. Kache's release build moves to Freight only when the owner says so. **Confined tasks are merged** in Buildlib as an option that is off by default ([buildlib #166](https://github.com/laputa-systems/buildlib/pull/166), [result](#confined-build-actions-test)).
4a. **big-pile-of-xsh (BPOX): the campaign is complete** (owner, 2026-12-25). [#23](https://github.com/laputa-systems/big-pile-of-xsh/pull/23) accepted all eight lanes, and they are maintained on demand: no JetStream, WASI or distributed PostgreSQL. Its suite and reference comparisons run when its XSH pin moves, not in XSH's CI. Not met, and waiting for someone who needs them: 100,000 NATS messages a second (it carries 6,000 to 10,000) and Arrow tables of 10 million records (tested to 1 million). Compressed gRPC messages and saved Automerge documents wait for XSH-697.
5. **Typed Git in Stuff and usr: done** ([#536](https://github.com/laputa-systems/stuff/pull/536), [usr #328](https://github.com/joshuarli/usr/pull/328), 2026-12-24). Both read Git through `stdlib.git` on XSH release `e48e6c54`, without the `/usr/bin/env` launchers. A Release run's page shows the newest commit, not the one it builds, so read `RELEASE_SHA` in its log.
5a. **usr's Git hooks run on XSH: done** ([usr #342](https://github.com/joshuarli/usr/pull/342), 2026-12-25). prek, its pin and the shell dispatcher are gone. The follow-up in [usr #358](https://github.com/joshuarli/usr/pull/358) takes 15.0 ms for a commit of five files against the old hook's 25.5, and only a runtime that isn't installed lets a commit through. The full scan is still slower than prek (263 against 213 ms on x86-64); what is left there is interpreter time.
6. **SH2 on the Workstation image: done** ([laputa #147](https://github.com/laputa-systems/laputa/pull/147), 2026-12-24). The result is in Laputa's `docs/SELF-HOSTING.md`.
7. **Workstation W7: the change between cable and Wi-Fi is merged** ([laputa #148](https://github.com/laputa-systems/laputa/pull/148)). In the drill a pulled cable moves traffic to Wi-Fi without a measurable gap and moves back in 144 and 598 ms. Open: name lookups right after a pulled cable (Laputa's roadmap). Then Tailscale without an account (slice 3), W9 and W10.
8. **Asterinas.** [Laputa's kernel pin](https://github.com/laputa-systems/laputa/blob/master/docs/ASTERINAS.md) is `680d844df`. The December 24 paired cohorts passed with three of ten recovery rounds. Complete all ten and compare the full native XSH corpus by test ID before moving the pin. Run the Laputa workload on [upstream slice 4](https://github.com/laputa-systems/asterinas/pull/26) before promotion, followed by [slice 5](https://github.com/laputa-systems/asterinas/pull/30) and [slice 6](https://github.com/laputa-systems/asterinas/pull/34). Keep the fork's XFS device and crash-recovery gates independent of pin movement.
9. **XSH checker defects: done.** The silent failures, the lost `Err` of XSH-604 with its callers, and the forged `json.write_lines` argument are fixed on XSH's master through batches 7 and 8. So is XSH-620's panic.
10. **Stats campaign.** All parts are deployed. Open: a 24-hour reading of the agent on `boxes` (the command is in the host notes; the restart interrupts the receiver, so start it again), then the final report to the owner. Traffic of about 40 MB a month misses the 20 MB target and is accepted.
11. **Then:** arm64emu-user. The deep-path defect is fixed ([#51](https://github.com/laputa-systems/arm64emu-user/pull/51)), and its first regular job is Crabc's `crabc-rs` tests on pull requests and main ([crabc #71](https://github.com/joshuarli/crabc/pull/71)): 252 binaries in about 70 s, with the same result for every test as native arm64. It is a regression check only and never counts as release, parity, performance or memory-ordering evidence (owner). That job passed on Crabc's main on 2026-12-25, so the Rust port can start when a lane is free. The list of timing exemptions is down from 69 to 20. Also: XSH's pin in XTS; and the Asterinas work of item 8.

Only the owner can restart bctl or Manganese. On 2027-01-01 the owner retired
[chromium-build](https://github.com/laputa-systems/chromium-build), including
the Chromium upgrade, file chooser, static build and Kache work. This supersedes
earlier assignments. Keep the [frozen Hydrogen inputs](stack.md) available to
their existing consumers.

**Owner-approved licensing campaign (2026-12-22):** complete the [fleet licensing and distribution policy](licensing.md) implementation sequence, including repository provenance review and artifact-level release gates. Preserve upstream grants; no LLC formation or copyright transfers. Scope: Tier 1 and selected Tier 2, with inventory across both tiers.

**[North star](north-star.md) (owner, 2026-12-22): Laputa becomes a kernel, a few native programs and one typed XSH source tree that can build and safely switch to its own successor.** Approved now: self-hosting (SH1–SH3), then one C build engine in Buildlib.

Use the [strategic programs](#strategic-programs) and current catalog instead of the December 19 coordinator assignments. Preserve project holds in [Standing directions](#standing-directions) and use current usr delegation policy.

Order: green default branches, then the Buildlib XSH rollout, then the rest of the migration.

- **Buildlib XSH rollout**: policy approves the v0.17.0 actions (2026-12-24), which skip a kache save that a pull request can already restore and install mold on macOS. Besides stuff and graviola, only the repositories with slow CI or caches near GitHub's 10 GB limit take it now, one pull request each: ast-grep, cargo-mutants, defuddle-rs, deser, expat-parity, gluon, hickory-dns, img, ish, loc, mold, play, shadowdriver, shck, smolith, stats and zstd-rs. Every other repository moves the next time it changes, so its `mismatched-pin` finding is expected until then. 0.16.1, the last wheel, has reached tiers 2 and 3. The tier 2/3 mechanical burndown closed on 2026-12-20: 34 fixable findings remain of 807, each with an owner, recorded in [the compliance snapshot](evidence/2026-12-20-tier23-compliance.json). Tier 3 is back to demand-driven maintenance ([tiers](fleet.md#investment-tiers)). The tier 1 wave closed on 2026-12-21 (STUF-230): crabc #62, python-build #62, node-build #151 (its SHA-pin test duplicated the actions.lock rule and was deleted), kache #338, ish #110, big-pile-of-zig #79, gluon #113 and xsh #975 moved to v0.16.1, and `repomod lint --rule buildlib-usage --rule gha-syntax` is clean on the tier 1 set; `gha-syntax` skips git-ignored directories (#508); mdtool's comment lexer, duplicate finder and reference audit are linear (usr #280, #281, #282: sc4 `mdtool check` 46 s, shck 2.3 s, was 95 s); turso's duplicate `type` key is fixed (turso #8). The `dangerous-trigger` finding on gluon's `release.yml` (`workflow_run` with write permissions and checkout) is report-only and stops no work.
- **CI primitives**: `release-gate` is adopted by Kache, Ish, node-build and python-build. ctrs and chromium-build keep their own gates, because the shared gate does not fit their release shape. `ci-filter` is merged in Forge and big-pile-of-zig. Next: `ci-filter` in Laputa and XSH.
- **MetaISA**: the memory-tagging pivot's MT0–MT2 ended NARROW ([below](#hardware-backed-memory-tagging-mtt--mte)): Arm MTE in a TCG guest is a comparator and qualifies nothing on x86. [forge #52](https://github.com/laputa-systems/forge/pull/52) merged the harness, with an exact result inventory, failed guest waits counted as failures and artifact hashes in the receipt. [forge #50](https://github.com/laputa-systems/forge/pull/50) (R1 lowering) waits for Forge's merge of upstream `f1f01fa1`; then it is measured against that baseline, and only what still helps goes in. [forge #51](https://github.com/laputa-systems/forge/pull/51) (FRG-8 call forwarding) is closed, and its branch is kept. A further Arm-only compiler experiment is an owner decision, not started.
- **Stats Signal**: production Stats runs `stats-node-5ca0b420ddce` (deployed 2026-12-20; SIG-1A/B/C, SIG-2 traces, and the [stats #110](https://github.com/joshuarli/stats/pull/110) aggregate digests). **Stuff adopted producer 0.3.0 on 2026-12-21:** [stuff #491](https://github.com/laputa-systems/stuff/pull/491) merged and deployed as `native-68e5ae93bcec` (00:41:45 UTC, marker recorded) with the B1 ingress rename (STUF-147), giving native interval frames, 1% `registry.request` success sampling and five-minute runtime maxima. First full day on it (2026-12-21 00:49 to 12-22 00:48 UTC): 320,923 operations, none failed, reported in 2,591 interval frames and 864 runtime events. Stats' own self-frames ([stats #112](https://github.com/joshuarli/stats/pull/112)) are read after a full day of their own, from 2026-12-23 03:17 UTC.
- **XSH-543**: merged ([xsh #863](https://github.com/laputa-systems/xsh/pull/863)); its Darwin branch has never run on macOS. Its release unblocks Niceforge's `dev.mjs` port.
- **Fleet virtualization**: `vm.xsh` runs Laputa's guests and installed disk and usr's Alpine journey; aarch64 guests have not run. Done 2026-12-20: buildlib's `vm.qmp_query` (buildlib #130, #133), with Laputa's copied QMP client deleted (LAP-140, laputa #76); LAP-139's boot phase breakdown (laputa #75; LAP-141: the desktop session is 14.5 s of 23.5 s on a busy host); the q35/microvm/Firecracker comparison (buildlib #132). USR-233's udev-only fix is usr #255; it waits on usr CI, which fails on main's own agent-desktop and pnpm discovery tests. Next: usr checkpoints on the locked disk store and the [image factory contract](vm-foundation.md#open-work); LAP-141 and the microVM sweeps need a quiet host. Apple Silicon HVF and Niceforge macvm wait for the owner's laptop; SmolVM and libkrun stay paused. Owner steering 2026-12-20, in order: (1) host-wide resource admission with cgroup v2 budgets for experimental work (Niceforge runners, VM benchmarks, agent guests) and protected production capacity, built on Niceforge's existing boundary rather than a second scheduler, after the 15:58 UTC ctrs outage (STUF-194); in place on Threadripper since 2026-12-20 ([host resource admission](vm-foundation.md#host-resource-admission)), with login sessions still unbudgeted. (2) The corrected backend shootout (buildlib #135) under controlled host conditions, with launch-intensive XSH and Crabc workloads and compilation. (3) Firecracker snapshot restore at a reusable guest barrier with per-run state and fresh identity. (4) usr checkpoints: bind resolved dependency artifacts into the input identity, a retention policy, concurrent publication tests and aarch64 qualification, while CI keeps exercising the fresh install path when its inputs change. (5) Separate private test checkpoints, which keep test passwords, from sealed exportable images, which keep the raw-disk residue checks. Items 4 and 5 are done (usr #270), except aarch64 qualification and binding the tools `sync tools` resolves as "latest". Item 3 is done (laputa #79; see [vm-foundation](vm-foundation.md#open-work)). (6) Image factory mechanics in Niceforge where useful, without touching the paused SmolVM/libkrun forks. (7) LAP-141 and native macOS guests. VM disk forks use image overlays and large workspace forks use reflinks (#488). Production availability is a hard constraint; no general orchestration platform. Owner steering 2026-12-21: Firecracker restore, host admission and checkpoint lifecycle approved; move from vertical slices to routine fleet use. P0: route bridge workers, agent sessions and qualification through the launcher and retire the legacy `/sys/fs/cgroup/qualification`. Done 2026-12-21: usr #274 starts bridge workers (4G) and agent sessions (6G) in launcher leaves, asterinas #23 starts qualification runs in a leaf, and Threadripper no longer creates the old cgroup (its start script is kept as `qualification-cgroup.start.pre-admission`). usr #278, a per-host Niceforge CI budget of 8G, waits for owner review because it changes how much of the 24G tree agents can commit; resolve every dynamic usr provisioning input before VM execution, stage the artifacts and qualify the desktop journey offline; native ARM64 checkpoint qualification on m1-max (HVF) or a hosted arm64 runner with KVM. Both done 2026-12-21 (usr #275, merge 920bd27c): `host/alpine/vm/resolve.xsh` stages every input by digest, the guest reads only a read-only disk with a restricted network, and checkpoint keys bind the manifest digest. The desktop journey passed offline cold and warm on Threadripper KVM (1,134 s cold, 145 s warm), in CI, and on m1-max HVF aarch64 (368 s cold, 116 s warm). Hosted arm64 runners have no /dev/kvm. P1: the corrected shootout with XSH and Crabc, done 2026-12-21 ([buildlib #138](https://github.com/laputa-systems/buildlib/pull/138), 5 counterbalanced repetitions per cell, all launches admitted). Firecracker against q35 at p50: 0.69–0.74x cold and 0.39–0.42x restored on launch-bound guests; xsh shard 0.97x cold and 0.93x restored; crabc 0.91x and 0.85x; cargo 0.88x and a restore tie; 26–48% of q35's PSS after restore, but snapshots hold the whole guest RAM. microvm cold boot is 1.2–5.3x slower than q35 and its restore never beats Firecracker. q35 stays the default; real workloads reached only 8 guests (cargo 4) under the bench cap; Firecracker restore at 4/8/16/32 concurrent guests within admission, measured as time to completed useful work, done 2026-12-21 ([laputa #84](https://github.com/laputa-systems/laputa/pull/84), 14 paired rounds per cell, 160 MiB guests): at 32 guests restored work finishes at p50 90 ms (p95 157) against 966 ms (1,550) cold, aggregate PSS 290 MiB against 5.1 GiB, about 6% of the CPU, and a cached restore reads under 0.4 MiB from storage (64–68 MiB evicted); the 738 ms restored makespan is the single launcher's 22 ms per guest; persistent barrier snapshots with compatibility keys and bounded retention, done 2026-12-21 ([laputa #85](https://github.com/laputa-systems/laputa/pull/85), opt-in through `LAPUTA_FC_BARRIER_STORE`): the key covers the Firecracker, kernel, initramfs and harness digests, guest memory, host CPU, kernel and KVM module parameters; one flock per key coordinates lookup, publication and pruning, and a failed restore evicts its entry; invocations 2–5 of the trust-journal proof run at 0.52–0.59x of per-invocation wall time; reconcile the Firecracker pins: done in laputa #84, which moves Laputa to v1.19.0, the binary buildlib pins, after the restore, density and Asterinas host tests passed on it (the Asterinas bundle needs `make asterinas-build` for its new key). P2: Niceforge image factory, small QEMU harness migrations that delete code, LAP-141 and macOS guests. QEMU stays for full-system tests; Firecracker is promoted per workload on end-to-end gains; SmolVM/libkrun stay paused.
- **ARM64 userspace translation on AMD64** (Tier 2, owner decision 2026-12-21): [arm64emu-user fork](https://github.com/laputa-systems/arm64emu-user) is the CPU translation donor, not an obligation to maintain its entire Android-oriented Linux personality. S0/S1 [shootout](arm64-emulation.md) complete: RAX rejected; QEMU-user 11.1.4 remains the functional baseline until replacement qualifies. The fleet Armv8-A+crypto floor stands; optional M1 guest features require measured exposure and implementation. Explicit invocation only, no binfmt, no silent QEMU fallback, native ARM64 remains authoritative for release, weak-memory and architectural performance qualification ([policy](fleet.md#emulation-on-linux-hosts)). Phase 1 initial fixes and native-reference CI landed in fork #1–#6: musl thread-stack crash, PR_CAP_AMBIENT, FEAT_DIT, fchmodat2, TCP MSG_TRUNC, strict unsupported reporting, startup instrumentation. Crabc M1 Max: native 816 pass/9 fail, arm64chroot 803/17 (14 native-passing discrepancies after recvfrom fix), QEMU 768/52. Hosted XSH stride sample: 123 native-passing discrepancies, 79 openat2 ENOSYS, 23 missing tools, 21 other. Startup CPU: hello 1.3 ms vs QEMU 3.7; XSH 34.3 ms vs 93.3; passing-test throughput 1,145 vs 852 per CPU-hour (1.34x, not native-equivalent qualification). **Revised order:** P0 integrate relevant #7–#16 correctness fixes, equalize corpus environments, run full suites, pin a repaired buildable C reference with classified limitations; don't pursue universal Linux compatibility. P0 specialize before Rust: modern AMD64 Linux/musl only, retire Android/Termux, proot and other host backends, spike native kernel-backed filesystem/mount/permission/process delegation through approved isolation; compare against the reference and accept only measured simplification with native differential correctness. Investigate direct guest mapping vs soft MMU independently with fault/protection/invalidation parity. P1 extract and incrementally port only the retained decoder, interpreter, linear IR, AMD64 JIT and necessary Linux ABI machinery to Rust. In parallel run bounded Forge-build/Forge-DBT experiments on donor boundaries and persistent translation cache/tiered execution research; retain handwritten backend, measure compile latency and generated-code quality, cache hit/miss latency and correctness. P2 optimize Zen 5 and dogfood through existing CI tooling. Primary metric: native-equivalent successful ARM64 tests per CPU-hour; matched correctness and at least 2x QEMU throughput govern production replacement, not R&D investment. Full scope, sequence and acceptance gates live in the [fork roadmap](https://github.com/laputa-systems/arm64emu-user/blob/main/docs/roadmap.md) and charter. Upstream reports remain drafts pending owner consent. Progress 2026-12-21 (evening): correctness fixes #9–#21 merged; main `39af3f9f` is the C reference candidate, tagged `reference/c-2026-12-21` once its CI and corpus runs pass. On an XSH stride sample (ABBA, 2 jobs, bench admission) arm64emu passes 2.05x QEMU's useful tests per CPU-hour; the 41 ids that pass only under QEMU are all rootfs gaps (missing git, util-linux, perl and others), none an emulator defect. Landlock (#22) is dropped. Next: retire the i686/ARM32 host builds and the Android variant after the tag, then the larger deletions one PR each; a persistent translation-cache feasibility lane runs in parallel.
- **Review steering, 2026-12-22** (five outside reviews, checked against the repositories):
  - **XTS:** [xts #31](https://github.com/laputa-systems/xts/pull/31) merged (`c71d639c`) with the [Tier 1 readiness note](https://github.com/laputa-systems/xts/blob/main/docs/tier1-readiness.md). The owner approved switching both production builds once shadow builds pass. They pass ([xts #32](https://github.com/laputa-systems/xts/pull/32), `ff0bb5a2`): Stuff's five runtime test files pass against both Workers, and Voxl's bundles behave the same in Chromium (input, files panel, microphone, reconnect; H.264 and Opus playback not covered). **Neither build switches now (owner, 2026-12-22).** Stuff waits: XTS has no release to pin, and a first release is not worth making while Stuff still needs tsrs to type-check. Voxl stays on esbuild until XTS ships as one binary and minifies: it bundles during `cargo install voxl-server`, so each installer would need XSH and XTS instead of esbuild, for bundles 19% larger after gzip and a 2.9 s step instead of 8 ms. Stuff would also lose source maps. Next: the checker, with mitt's type test (0 diagnostics as written, 10 without its `@ts-expect-error` lines) as the milestone. Matching tsc's layout stays parked.   - **Stats:** the ongoing-incident read is in production since 2026-12-22 03:16 UTC ([stats #121](https://github.com/joshuarli/stats/pull/121), `stats-node-2ca6601147fb`), and the observer watches `stuff` and `stats` (iac `d6b3a32`). Alerts have no destination (STA-130). [stats #120](https://github.com/joshuarli/stats/pull/120) corrects the claim that an issue count covers every failure. Its rollback is `e067db938296`; the guest keeps a copy of the data from before that release at `/var/lib/stats-node/pre-e067db93`. Next: publish producer 0.4.0 and adopt it in Stuff.
  - **Virtualization:** the warm usr journey dropped from 102.4 s to 36.4 s on an M5 Max ([usr #283](https://github.com/joshuarli/usr/pull/283)) by removing two idle waits. Parallel Firecracker launch is deferred: the 22 ms per launch is measured only in Laputa's density harness, and no consumer launches such waves. microvm work stops.
  - **arm64emu-user:** [#36](https://github.com/laputa-systems/arm64emu-user/pull/36) (merged, `dc9fd5ec`) fixes the `exit_group` status race. The flush storm is fixed ([#37](https://github.com/laputa-systems/arm64emu-user/pull/37): 1,307 cache flushes became 17 on crabc's runner, for 1.66 to 2.13 GB of peak memory), and [#38](https://github.com/laputa-systems/arm64emu-user/pull/38) cuts translation cost. Together with [#39](https://github.com/laputa-systems/arm64emu-user/pull/39) they save about 22% of user cycles on crabc and 13% on XSH. The Threadripper subid change for kernel paths is not recommended; that work can continue in a disposable VM. The Forge experiment waits for the flush and translator results, which set its baseline.
  - **Building Rust without Cargo** (owner, 2026-12-23): [Freight](https://github.com/laputa-systems/freight/blob/main/docs/roadmap.md) replays Cargo's unit graph through Buildlib, in XSH. Phase 0 builds Forge's tool, Kache and XSH correctly without Cargo, and since 2026-12-24 as fast as Cargo with Kache: the [result](https://github.com/laputa-systems/freight/blob/main/docs/roadmap.md#phase-0-result) has the measurements. The owner approved phase 1, planning without Cargo, on 2026-12-24. No repository changes its build yet.
  - **Build infrastructure** (owner, 2026-12-22): no campaign, and no Bazel, `rules_rs` (GNU-flavored exec toolchains, 0.1.x), `actiond` (runs actions in a VM on Linux), NativeLink (FSL) or Remote Execution API. Four items instead, in order:
    1. **Measure duplicated work.** First reading, from the `repomod ci` dataset of 2026-12-12 to 12-19 (98 repositories, 184,416 job-minutes): 9,826 minutes (5.3%) repeated a job that had already passed on the same tree, and 98% of those were a push repeating its pull request. XSH was half of all minutes (92,345). Its Lean job alone took 22,828 across 1,238 runs, while 126 of 1,230 commits touched Lean. XSH fixed both on 2026-12-18 (`c86b83ce3`: skip on hashed inputs, reuse a passing tree), and the Lean job is absent from the top costs of 240 runs sampled from 12-20 and 12-21. There the release packaging jobs lead, with over half of 4,685 minutes. Kache, first reading (2026-12-22, threadripper, the 13 hours since its store was emptied): 1,661 hits in 5,370 cacheable compiles (31%, or 13.5% of compile time), 291 duplicates, no evictions, 185 minutes compiled on misses. The cause is real edits, not worktrees: 118 of those minutes are XSH, whose `xsh` crate takes minutes per compile, and most of its misses differ from the closest earlier compile only in dependencies or sources. In a controlled run with an isolated store and the same commit in two fresh worktrees, the second build of XSH hit 257 of 257 (76 s became 3 s), and gluon's tests hit 79 of 84; its 5 misses are test files that embed a path from the environment. The store was emptied by deleting its files, not by `kache clean`, which keeps the event log; who did it is unknown. **Release packaging, first reading** (XSH run 51021670967): 113 of 180 job-minutes are tests. The x86_64 test step spends about 15 minutes recompiling the tree under the `verification` profile, 9 on Rust tests that CI already passed at that commit, and 23 on the native suite, all against binaries that are not shipped; the shipped `dist` binaries get only smoke tests. The `dist` build also compiles the tree twice (11.6 minutes for `xsh` and `xshi`, 11.3 for `xsht`). Next, in order (owner, 2026-12-22): kache reports why compiles missed, in total and in CI; then XSH's release runs its native suite on the shipped binaries and drops the rebuild. Reusing already qualified artifacts follows only where provenance, inputs and target match. Still open: CI hit rates and CPU time per change. Agent transcripts show 706 of 2,692 local check commands repeated with no edit seen in between; that is an upper bound, because edits made by scripts are missed.
    2. **Share the checks from Buildlib.** Artifact invariant checks (static ELF, no interpreter), each with a fixture that must fail. Tree reuse stays in the three repositories that have it: XSH (`dev/ci_reuse.xsh`), kache (`scripts/ci/reuse.sh`) and crabc. A shared version for Stuff and Forge was built and dropped on 2026-12-24 ([buildlib #164](https://github.com/laputa-systems/buildlib/pull/164), closed): their jobs fetch inputs that no pin covers, so in a week only about 188 job-minutes for Stuff and 244 for Forge could be reused safely. Look at it again if those jobs pin what they fetch.
    3. **Pilot input-digest skipping** on one expensive task after the Buildlib XSH cutover, such as repomod's tests (about 7 GB peak). XSH's `formal-pass` key is the working example. Expand only if item 1's numbers justify it.
    4. **Try persistent test workers in one suite**, with fresh guest state for every test.
    Resource-aware scheduling extends `agent-admit`; no second scheduler.
  - **Graviola:** Verified Garbage stays off by default. All ten consumer PRs for the ChaCha counter fix are merged; the owner decided on 2026-12-22 not to publish `laputa-graviola` 0.4.6 for the registry consumers, because none can reach the bug. No AES-GCM or ML-KEM work starts until a fleet profile shows them costing something.
- **Second review round, 2026-12-22** (six reviews; the owner accepted these recommendations the same day):
  - **Small fixes, done:** Niceforge's idle runner no longer uses a full core (NICE-96, [niceforge #29](https://github.com/joshuarli/niceforge/pull/29)); arm64emu-user's corpus workflow fails on any change from a pinned list of known differences ([#40](https://github.com/laputa-systems/arm64emu-user/pull/40)); Stats' incident rules ([stats #126](https://github.com/joshuarli/stats/pull/126)) are merged and wait for the next production deploy.
  - **Stats alerts (STA-130):** a scheduled GitHub Actions check opens an issue when production stops answering ([stats #123](https://github.com/joshuarli/stats/pull/123)). The second step shows the observer's age and open incidents where that check can read them, and needs a Stats deploy.
  - **Disk stalls (NICE-94), done 2026-12-22:** the pinned load gate passed twice in a row (12 of 12 workflows, worst fsync 254 ms) after space was freed and continuous TRIM turned on. Follow-ups: batch checkpoint release (NICE-97), and a free-disk floor in `agent-admit` with USR-246, so a nearly full disk refuses new work. The instance is stopped. Before starting it, put back its reservation, which was set to 0 on 2026-12-22 (owner-approved): `echo 8G | doas tee /sys/fs/cgroup/experimental/niceforge/memory.max`, and set `experimental_niceforge_memory_max="8G"` in `/etc/conf.d/experimental-cgroup`, which keeps it at 0 across reboots since 2026-12-24.
  - **Laputa Developer as a working system:** a persistent `/home` and state disk, an unprivileged account, SSH and a normal usr setup, reusing the maintained profile's first boot and OxiSH. Acceptance: one real fleet change written, built, tested and committed inside the guest. The host pushes it, so no credential enters the guest.
  - **Image storage (LAP-146):** done. Builds are pruned under a lock, the second copy of each image is gone, and zeros are written as holes.
  - **Native `gh` (GHCL-11):** GH0 is merged ([gh #28](https://github.com/joshuarli/gh/pull/28)), with the pinned owned `jaq` as a subprocess for `--jq`. Next: GH1 in that repository's `docs/xsh-port.md`.
  - **Cloud Hypervisor:** the first experiment is done ([laputa #103](https://github.com/laputa-systems/laputa/pull/103)): the unmodified maintained image boots on v55.0 with the same assertions passing, in about the same time and with 43 MiB less memory out of 1.6 GiB. The owner reopened it on 2026-12-22 for two questions; no backend is planned yet, and crosvm, libkrun and Apple VZ wait.
    - **UEFI, passed 2026-12-23:** with Cloud Hypervisor's EDK2 build (`CLOUDHV.fd`, `ch-97eeb7b09`) and the default console, Laputa's unmodified installer installs in 24 seconds and the installed disk reaches the ready marker ([laputa #112](https://github.com/laputa-systems/laputa/pull/112)). No kernel command-line workaround is needed. Two Laputa kernel defects had blocked it. Directories were linked breadth-first where Kbuild goes depth-first, so PCI came up before ACPI and every device got a new address, which Cloud Hypervisor refuses. And `CONFIG_SERIAL_8250_PNP` was off, so the serial port asked for an interrupt this VMM does not have. Not tried: the graphical session, and `rust-hypervisor-firmware` 0.5.0, which rejects the ISO's partition table (`ViolatesSpecification`).
    - **Control channel:** the named port `laputa-ctl` is used only by test drills, so no guest contract depends on it. The x86_64 kernel has vsock built in, the aarch64 one does not, and XSH cannot open vsock sockets yet.
- **Third review round, 2026-12-22** (GH and Laputa, Stats, arm64emu-user, Graviola, Crabc). These start after the Niceforge load gate, except where noted:
  - **`gh`:** put GH0 in the Developer image and use it there for read-only queries of public repositories, which need no credential. Widen the differential tests to the endpoint shapes the usage audit found, not to 71 repositories. Guard terminal escapes before anyone uses it interactively. GH1 follows.
  - **Laputa:** the Developer system above comes first, then LAP-128 and LAP-130. DHCPv6 (LAP-143) belongs to Server on an IPv6-only host.
  - **Stats:** report too few producers as its own state. Today a service that expects three and only ever hears from two counts as reporting. The outside watch had no scheduled run in the 3.5 hours after its merge; its schedule was registered again on 2026-12-22. It is not proven until a scheduled run, a notification and an automatic close have been seen.
  - **arm64emu-user:** close the environment gaps, and make the corpus gate also fail when a test fails natively but passes emulated, which it ignores today. The Forge experiment need not wait for the performance comparison; the Rust port follows it.
  - **Graviola:** give all consumers one source when the next release has a reason to be published. Until then nothing changes.
  - **Crabc:** measure the new `memcpy` on Zen 5 with real XSH work before XSH's `dev/crabc.lock` takes it, because XSH links Crabc and would get it without choosing to.
  - **arm64emu-user:** close the test environment's gaps before the next comparison with QEMU; the Forge experiment is next when capacity allows, then the Rust port.
  - **Zig safety:** O7–O14 stay paused. Run CLR and Zean, as their authors ship them, on our 10 known bugs before building an export hook, and try `checkAllAllocationFailures` on the HTTP library first.
- **jdix, the Rust Nix reimplementation** (reviewed 2026-12-22 at `3f9c2f766c0ed38aa8f4223acf3d303d05ef9ffe`, MIT; the owner agreed): a reference to read when we hit a specific problem, not a project to start. Its source was read, not run. By its own results it built 86 of 213 selections, with a median of 43.9 s cold and 6.2 s warm against Nix's 11.6 s and 1.2 s.
  - **Adopt:** no Nix or mise. BLIB-23 keeps its explicit recipe epoch.
  - **Use now:** its garbage-collection tests (`crates/jdix-store/src/store/tests/gc/`) as a checklist for our cleanup code: recheck references after taking the lock, commit a removal by rename, recover from an interrupted cleanup, and never treat a listed candidate as permission to delete. Two of these found gaps in LAP-146.
  - **Later:** automatic action identities belong to phase 3 of the [north star](north-star.md) and need confined builds first. Benchmark mise or jdix only if the paused speed campaign resumes. Consider developer environments outside a VM only once the Developer system shows a gap.
  - **Not now:** relocating Nix packages (our own producers cover LLVM, Node, Python, CMake and Git; reopen for a named macOS tool that is painful to package), sharded signed indexes (our largest catalog is 747 KB and loads in 16 ms), and an experiment with external flakes (no consumer, and mostly glibc).
- **Kernel tuning and CachyOS** (reviewed 2026-12-22; both steps approved, then put behind all other work by the owner the same day: start no lane while other tier 1 work is ready): CachyOS is a source of ideas, not settings. Prefer mainline Linux and carry no patches by default.
  - **First, when there is room:** turn on `CONFIG_LRU_GEN` (enabled at boot) and `CONFIG_PSI` in Laputa's kernel, which has both off with no recorded reason. Measure one real build in the Developer guest before and after.
  - **Then, on a quiet host:** compare a fleet build on Threadripper with cache-aware scheduling on and off, through its runtime switch (`/sys/kernel/debug/sched/llc_balancing/enabled`), then restore the original value. Its Ryzen 9950X has two L3 caches.
  - **Later:** MGLRU-FG once it is in mainline; zram or zswap once PSI shows memory stalls; AutoFDO, then Propeller, once Laputa runs steady workloads on real hardware. Threadripper spent about 24% of its busy CPU time in the kernel since boot, so a kernel 5% faster would save about 1.2%.
  - **Not now:** the NAP idle governor, or one fixed threshold for every change.
- **Critical path** (owner, 2026-12-22): Buildlib's Python removal (BLIB-19) and SH1, then the shared C build engine (BLIB-23). The engine merged on 2026-12-23 ([buildlib #154](https://github.com/laputa-systems/buildlib/pull/154)); Laputa builds all its C packages and Linux through it, and `pm/make.xsh` is deleted ([laputa #112](https://github.com/laputa-systems/laputa/pull/112), 2026-12-23; x86_64 only, no arm64 kernel has been built since). git-build stays on upstream configure and make: a complete trial port added 192 lines to remove 9 ([buildlib #155](https://github.com/laputa-systems/buildlib/pull/155)). SH3's installed lifecycle merged on 2026-12-23 ([laputa #113](https://github.com/laputa-systems/laputa/pull/113)): an installed disk upgrades, confirms, falls back and rolls back with its state kept. SH2 is next: that installed system builds the successor itself.
- **SH1:** Laputa's own suites pass inside its x86_64 Developer guest ([laputa #100](https://github.com/laputa-systems/laputa/pull/100), 2026-12-22). The guest clones Laputa, Buildlib and usr, builds XSH, and passes `test-pm`, `test-system`, `test-xinit`, `test-linux`, `ci-pins` and Buildlib's three native suites, on an empty work disk (23 minutes) and again on the kept one (2 minutes); [the results](https://github.com/laputa-systems/laputa/blob/master/docs/SELF-HOSTING.md) are in its self-hosting guide. The drill exposed product defects in `epsh` ([ish #113](https://github.com/joshuarli/ish/pull/113)), in the first trust generation, which could be left half written or readable only by root, and in the guest proof, which did not sync its disk. The Asterinas backend is XSH (laputa #92 to #97) and boots in Firecracker on x86_64. Open: XSH's full suite in the guest needs `perl`, `dnsmasq` and util-linux. The owner approved them on 2026-12-22 as test-only tools, so they go into a separate test input for the drill and never into the Developer profile or a build input; the lane starts after LAP-146, which changes the same files; some permission tests skip because the guest runs as root (LAP-148); aarch64 guests have not run.
- **Python removal from the build repositories** (Buildlib BLIB-19, ahead of the C build engine): Buildlib's macOS jobs, zig-build, bun-build, node-build, cmake-build, ffmpeg-build and pi-build run on XSH, as do the small consumers img, shck, play, obscura and ctrs ([buildlib #139](https://github.com/laputa-systems/buildlib/pull/139), [zig-build #25](https://github.com/laputa-systems/zig-build/pull/25), [bun-build #6](https://github.com/laputa-systems/bun-build/pull/6), [node-build #152](https://github.com/laputa-systems/node-build/pull/152), [cmake-build #179](https://github.com/laputa-systems/cmake-build/pull/179), [ffmpeg-build #119](https://github.com/laputa-systems/ffmpeg-build/pull/119), [pi-build #79](https://github.com/joshuarli/pi-build/pull/79)). All of them are proved by full x86_64 Linux builds only; their release workflows are the first real run of the arm64 and macOS builds. niceforge ([#27](https://github.com/joshuarli/niceforge/pull/27)), usr ([#287](https://github.com/joshuarli/usr/pull/287)) and Stuff's two images ([#515](https://github.com/laputa-systems/stuff/pull/515)) followed. crabc's port ([#63](https://github.com/joshuarli/crabc/pull/63)) passes CI and waits for the owner, because it changes the core image's ID while its files stay the same. No active consumer now needs the library: crabc, python-build and tf pin published wheels, and sc4's one script is macOS-only and waits. Buildlib's Python library is deleted, with its tests ported to XSH and the gaps a mutation check found closed first ([buildlib #145](https://github.com/laputa-systems/buildlib/pull/145), 2026-12-22). Left: two smoke scripts (BLIB-24) and a full mutation run on a quiet host. The C build engine (BLIB-23) has started. Full builds found what the tests missed: strict `is_file()` on symlinks, tests calling the removed `python3`, and gluon defects ([gluon #114](https://github.com/laputa-systems/gluon/pull/114), [#116](https://github.com/laputa-systems/gluon/pull/116), [#119](https://github.com/laputa-systems/gluon/pull/119)). Run one before merging each port. Comparing gluon with Ninja 1.13.2 then found manifests that ran a different command without an error ([gluon #117](https://github.com/laputa-systems/gluon/pull/117)) and commands that outlived an interrupt ([#118](https://github.com/laputa-systems/gluon/pull/118)); all are in `release-fca5e0e6`. cmake-build's final run found that our Graviola 0.4.5 rejects 2 to 4 percent of signatures from RSA keys that store the smaller prime first. OpenSSL writes the larger one first, so few keys are affected. Upstream fixed it after 0.4.6 (`4c9d7936`); the backport is in the Graviola fork ([#34](https://github.com/laputa-systems/graviola/pull/34)) and went through [ssh-build #52](https://github.com/laputa-systems/ssh-build/pull/52) and [#53](https://github.com/laputa-systems/ssh-build/pull/53). XSH takes it in [#985](https://github.com/laputa-systems/xsh/pull/985), which waits for the running release.
- **Google Cloud control host** (owner, 2026-12-22, first priority): `boxes` runs our Alpine image on the free `e2-micro`, switched through IaC's engine, with rollback shown. The first real XSH change was tested and committed there. It suits one light lane: editing, affected tests and commits; full suites stay on Threadripper ([measurements](https://github.com/joshuarli/iac/blob/master/docs/boxes/architecture.md#what-the-control-host-can-do)). It is in IaC's inventory, reached over Tailscale only, and stays within the free allowance (2026-12-22). Next: give it light work regularly, then make `inventory/hosts.toml` the one host registry that usr places work from (USR-246).
- **ZXSH**: the frontier over XSH's own test corpus is recorded on `main` ([big-pile-of-zig #87](https://github.com/joshuarli/big-pile-of-zig/pull/87)): 1,235 files, 1,187 check clean, 944 pass every test. The native suite passes on macOS arm64 and Linux x86_64 ([#90](https://github.com/joshuarli/big-pile-of-zig/pull/90)). Next: the inference gaps in BPOZ-289.
- **Zig ownership research** (owner, 2026-12-22): the one audit experiment the owner allowed is finished ([zig-build #27](https://github.com/laputa-systems/zig-build/pull/27)). On 10 reintroduced big-pile-of-zig memory bugs, our checker caught none and Zwanzig 0.18.0 caught 2; each also found one new product bug ([#91](https://github.com/joshuarli/big-pile-of-zig/pull/91), [#88](https://github.com/joshuarli/big-pile-of-zig/pull/88)). Recommendation: keep the compiler work paused, and use these 10 cases as its gate if it resumes. Resuming it or building a smaller export hook is an owner decision.
- **Red, not ours to fix here:** bctl's hosted CI does not start (account billing), and it merges on recorded local verification. FX main is repaired by its own session (#11–#13).
- **npm mirror glibc allowlist** (owner decision 2026-12-20, option A): the `[[npm_glibc]]` table of `fleet/policy/platforms.toml` lists the packages whose linux-x64-gnu and linux-arm64-gnu variants the mirror acquires for stats and tansu. Not yet published; the next `stuff publish npm` run acquires them.
- **Incident 2026-12-21 00:10:46–00:12:27 UTC (public registries 500/503):** cloudflared (`stuff-tunnel`) was OOM-killed inside its 128 MiB container limit under npm tarball traffic; supervise-daemon restarted it, but the new container took 94 s to start. Tailnet sites stayed up. Fixed: the live cgroup was raised to 512 MiB and iac `7054b3fe` plus the installed `/etc/init.d/stuff-tunnel` (backup `.pre-oom`) make it persistent. The outage overlapped B1 step 1's first reload, which was rolled back and then reapplied at 00:16:35 without errors; the edge now sends both ingress names (iac `2f836954`, `accept-scope edge` shows no drift). The cause of the 94 s start is unknown: the container runs with `--log-driver none` and `/var/log/messages` has since rotated, so no record of it remains. The repository copy of the init script matches since `3444ec7b`.
- **Laputa Workstation** (owner, 2026-12-22, tier 1): Laputa becomes the owner's everyday computer in place of macOS. Everything a VM can prove comes before the first install on a real machine. The plan, stages and install gate are in [Laputa's roadmap](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#campaign-laputa-workstation); Tinyland, usr, mdevd-rs and the released chromium-build browser take part. The owner approved a Hydrogen desktop build in chromium-build on 2026-12-23 to replace the interim Helium package. It does not lift the Manganese pause. The Chromium 159 build ([chromium-build #94](https://github.com/laputa-systems/chromium-build/pull/94)) is paused part-way and runs once more just before the first real install; after that, Chromium builds only for a security fix that matters to someone using it (owner, 2026-12-23).
- **[Laputa self-hosting fleet OS](#campaign-laputa-self-hosting-fleet-os-approved-2026-12-21-tier-1)** (owner, 2026-12-21, tier 1): starting with Laputa's IPv6 lane and a read-only `gh` audit, alongside the GCP cutover that finishes first.

Parked, each with its retry condition:

- stuff `fix/stuf-197-offline-linux-tests` (`a2cbb531`), `retire/npm` (`7a874a82`): unreviewed, no PR; retry with a reviewed PR.
- stuff `feat/stuff-worker-xsh` (`4756d55d`): replayed into #472, head not integrated; retry only if a diff remains after re-checking #472.
- stuff `feat/fleet-claim-client` (`85c5d97b`): pushed, no PR, bridge lease `usrw_6d9086bd` active; retry after a bridge-capable session settles the lease.
- stuff `.work/wt/standards-gate-ca5cd0053855` (`ca5cd005`, detached): gate scratch superseded by #471; delete after confirming no unique patch.
- xsh `perf/selective-lto` + forge `exp/selective-lto` (`b04d9306`): spike; retry only with a measured whole-compilation win. Rattle `exp/dogfood-stuff`, `exp/verify-perf`, `exp/evolution`: research only; retry when a lane is explicitly started.
- niceforge `dev.mjs` port: waits for the XSH release with the XSH-543 fix. Crabc next step: joint-guest requal (`review/crabc-requal-<sha>`); retry when the stuff mirror covers the 87 missing packages.
- laputa `.work/wt/lap-134` / `.work/wt/lap-137`: merged, but bridge leases block `worktree-retire` from a native-only session; settle via a bridge-capable session, then retire. Bridge lanes require `vault unlock --for 30d` first (15-minute idle cache otherwise).

Parked history and owner directions are preserved verbatim under [Standing directions](#standing-directions).

## Strategic era framing

The [six eras in the North Star](north-star.md#six-eras-of-the-fleet) describe the increasing depth of fleet integration. They are a strategic lens, not new campaigns, investment tiers, promotion gates or a replacement for Sequence.

| Era | Existing work that advances it |
| --- | --- |
| 1. Component sovereignty | Dependency ownership, owned-tool maintenance, release archives, platform floor, registry provenance, and Forge sovereignty / CI independence. |
| 2. Vertical integration | Owned stack integration, shared in-process foundations, continuous foundational delivery, consumer-shaped forks, Forge and Crabc qualification against real consumers, and fleet virtualization. |
| 3. Semantic integration | Consolidation around XSH, XSH-native fleet, Buildlib tasks and thin Make shims, the one-C-build-engine boundary, the confined-build-actions experiment and Laputa's incidental-command census. |
| 4. Self-evolving system | Laputa self-hosting (SH1–SH3) is the first approved concrete step: build a successor from the installed system, boot it and prove recovery. The North Star's later self-editing and targeted activation ambition remains prospective. |
| 5. Language sovereignty | XSH native compilation (step L1) is under way. XSH in XSH waits for the conditions in the XSH roadmap. The Lean definitions, XTS, Forge and Crabc lead here for reasons of their own. |
| 6. Kernel sovereignty | Nothing is approved. Asterinas qualification builds the tests an XSH kernel would have to pass, and Boxes would be its first user. |

The current center of gravity is the transition from Era 2 to Era 3. Continue delivering and maintaining earlier capabilities while building the foundations for Era 4. A campaign may advance more than one era, and self-hosting does not certify semantic integration or general safe self-modification.

Use this framing when reviewing the portfolio: does an investment merely add another owned component, integrate existing components, eliminate a semantic or operational boundary, or make the running system more able to understand and safely evolve itself? Prefer higher leverage where evidence supports it; do not bypass a necessary lower-layer dependency, invent work to fill an era, or delay rapid prototypes with premature production gates.

Existing owner approvals, holds, tier boundaries, CI priorities and acceptance criteria are unchanged. Status and Sequence continue to govern execution.

## Standing directions

### Resume work

Apply [P0 fleet adoption](#p0-mandatory-fleet-adoption), the [restart queue](#fleet-restart-2026-12-27) and
[December 27 XSH policy](#xsh-feature-policy-2026-12-27) ahead of
older consolidation directions. Keep project-specific holds and production
decisions in force.

**Owner direction, 2026-12-20: consume the infrastructure.** XSH consolidation shifts from building infrastructure to adoption, stabilization and deleting superseded implementations. In order: (1) finish Buildlib 0.16.1 propagation and its residual producer and runtime defects, including the cmake-build regression; (2) retire Python Buildlib consumers by removing their imports, launchers and interpreter dependencies (an action-pin upgrade is not a retirement), then remove Buildlib's Python implementation once consumer qualification permits; (3) restore dedicated capacity to the TypeScript, Makefile and shell migrations, with Niceforge and Stuff as primary consumers, consuming existing Buildlib task, CI and VM primitives, expanding authoritative XSH task graphs and enforcing bootstrap-only shell boundaries; (4) XSH-225 and measured value-representation, call and collection costs; (5) dependency-aware selective testing and artifact reuse to cut aggregate runner minutes, keeping exact-green verification; (6) refresh the fleet CI and language inventories and measure migration progress against them. Research and new capabilities stay subordinate to adoption. XSH's fdu summary-only mode should eventually stream natively rather than build the tree; XMCP waits at its adoption gate for a real fleet consumer.

**Owner direction, 2026-12-19: CI optimization and the XSH-native migration run in parallel.** They are complementary and no longer serialize. The migration has dedicated lanes again: Buildlib's native XSH executor qualification, its default flip and the remaining Python consumers; Stuff's worker ports and authoritative XSH task graph; usr's Python retirement; and Niceforge's eligible Python and TypeScript ports, started independently. The shell-based CI path filtering, aggregation and release selection that the CI campaign duplicated across repositories is consolidating into reusable XSH-native Buildlib primitives, built from the working XSH, Stuff and Laputa implementations. A lightweight repomod language inventory tracks the remaining eligible entry points and interpreter dependencies by role: first-party orchestration, application, upstream, independent test oracle, and unavoidable bootstrap. A repomod rule keeps new legacy scripting out of migrated surfaces. POSIX sh only acquires and verifies the pinned XSH runtime and hands off; necessary shell configuration and real Make file-dependency graphs stay. XSH deficiencies are reported upstream and their qualified fixes consumed promptly. There is no new tracker, framework or speculative rewrite.

**CI optimization (P0).** Keep [CI optimization](#campaign-ci-optimization) alongside the adoption campaign. The target is a bottleneck job of about 8 minutes at p90 in every repository ([STUF-225](../work/tickets/STUF-225.json)); the slowest first, starting with XSH (about 22 minutes on master) and Kache (about 23). Work already in flight finishes; keep delivery capacity reserved for adoption.

**Owner direction, 2026-12-17: consumer-shaped forks.** [Source minimization](#campaign-consumer-shaped-forks-and-source-minimization-approved-2026-12-17) follows the Forge/FX precedent: physically remove unused product surfaces where a stable consumer contract and sustained ownership justify divergence. Prioritize FX, then bounded oMLX, Kache, Asterinas, Rustix and Ghostty slices in their existing campaigns; Hickory, Rustls, curl, Pi and media work stay consumer-driven. SmolVM, libkrun and Turso specialization are **paused pending explicit owner decision**. Fast CI remains P0; existing holds, compatibility and security gates remain in force.

**Owner direction, 2026-12-17: consolidate around XSH.** The fleet continues
to integrate its components around XSH, proved by daily
dogfooding. The objective (owner, 2026-12-17): **XSH is the fleet's default and sole first-party systems scripting, automation and workflow orchestration language.** Other languages remain where they serve a distinct application, implementation or toolchain role. POSIX shell establishes the initial XSH environment and hands off immediately. The
[XSH-native fleet campaign](#campaign-xsh-native-fleet-approved-2026-12-17)
runs the Python, TypeScript, shell and Makefile migrations as four tracks of
that one objective. Follow [the consolidation campaign](#campaign-consolidation-around-xsh-approved-2026-12-17)
for order, investment posture and acceptance. [XSH native compilation](#campaign-xsh-native-compilation)
runs alongside it. Owner holds, pauses and production boundaries stay in force.

**Owner direction, 2026-12-17: delivery latency and Buildlib.**
[Continuous foundational delivery](#campaign-continuous-foundational-delivery-approved-2026-12-17)
is on the critical path alongside XSH development. Buildlib's XSH cutover is
the next shared-infrastructure priority: native Linux qualification on both
architectures, migration of the remaining Python-importing consumers, XSH as the
default executor, then removal of the Python implementation. The shell track
starts with XSH's own development, release and qualification tooling, followed by
Stuff, Buildlib and usr. Niceforge's TypeScript ports start now, independent of
Stuff's worker scripts. The central plan is settled; execution now goes through
each repository's own roadmap and queue.

**Stuff automation (STUF-223, closed 2026-12-17).**
The [cutover](https://github.com/laputa-systems/stuff/pull/457) merged as
`252c6555`: every command, rule, fixer, repair publication and release
propagation runs through `fleet/fleet` and `fleet/repomod` on XSH
[`release-702157aa`](https://github.com/laputa-systems/xsh/releases/tag/release-702157aa0d86d7d4a03cbfa89cd9f373fd450cc4),
and the Python console package is gone. Its Linux CI passed on x86-64 and arm64.
`docs/fleet.md` already describes the XSH paths. On native macOS arm64 (m1-max,
2026-12-22) every fleet and repomod test passes and none is skipped, since #516 and
#517. At background priority the `tools_golden_test` shards pass the 2-minute limit;
run them at normal priority. Follow-ups have their own
tickets: an installer to replace [the npm installer](https://github.com/laputa-systems/stuff/tree/retire/npm)
(STUF-205), and performance qualification (STUF-95).

**Owner refinement, 2026-12-16: OpenSSL replacement remains strategic.** Continue STUF-148 and the existing Node OpenSSL-free campaign; CPython and other owned producer crypto integration remain eligible, even when those distributions otherwise run in maintenance mode. Prefer Graviola/Rustls shared fixes, exact link/ABI and real consumer qualification, and independent interoperability controls. No ICU expansion, alternate static loaders, JIT or unrelated runtime modernization is reopened. Do not infer a separate BoringSSL elimination mandate from this decision. Play remains active as a real Forge codegen workload; FFmpeg-build, SSH-build/Oxish, Pi-build and IaC are demand-driven around named consumers, security and compatibility. Small upstream forks default to upstream tracking and narrowly scoped consumer fixes. Avoid fleet-wide utility substitutions unless a measured aggregate benefit justifies maintenance.

**Owner direction, 2026-12-21: OpenSSL-free Node is paused; Node displacement replaces it.** The fleet aims to displace Node (via XSH/xts), so stop investing in OpenSSL ABI emulation, Node-specific X.509 compatibility, Node crypto adapters or Node crypto API parity done only to remove OpenSSL. Preserve the existing branches (node-build `product/x25519-engine-integration` at `9c205eb7`); Git keeps the history. Node's bundled OpenSSL becomes a scoped transitional exemption under STUF-148, not a blocker for closing it. OpenSSL elimination from owned images continues (P1); OpenSSL-free CPython is maintenance (keep it, do not expand). STUF-148's long-term objective sharpens to a minimal, high-performance, formally verified cryptographic foundation for XSH and Laputa with the smallest practicable trusted computing base.

**Integrated strategic milestone.** Reuse the existing Forge critical-path, Crabc runtime and Laputa R10 campaigns: Forge builds XSH, XSH links Crabc, the exact artifact executes on Asterinas, and it manages one isolated Laputa lifecycle (rebuild, stage, confirm, rollback). Buildlib owns acquisition and publication; measure cold codegen and warm Kache behavior separately. Retain independent component gates, exact provider evidence, reference/rollback routes and production authorization. Do not create parallel tracking machinery for this milestone.

**Owner portfolio decision, 2026-12-16.** Concentrate sustained work on XSH/XSHT, ZXSH, Forge, Laputa, Manganese, crabc, Gluon, ctrs (added by the owner 2026-12-18: the container engine every dev environment runs on), and shared delivery infrastructure (Buildlib, Kache, Stuff, usr, Niceforge, Chromium-build, Graviola). Beyond maintenance, commission work only for a named strategic capability, real workload, demonstrated operational constraint or expressly authorized research objective. Prefer pinned upstream acquisition and provenance to implementation ownership; transition qualified distributions to demand-driven maintenance. This decision supersedes older execution queues: Zig ownership O7–O14 and its BPOZ consumer lane are paused indefinitely (ZXSH stays active); Node and Python are maintenance-first; Bun closes only existing Kache equivalence/release needs; CMake remains parked; Stats speculative performance and Obscura fleet dispatch are paused; Niceforge owns runner integration, with Smolrunners retained for maintenance and verified consolidation. Keep Asterinas storage, bctl ownership and desktop graphics bounded by named consumer needs. No speculative dependency rewrites, synthetic benchmark programs or tracker expansion; typed work tracking stops after one read-only pilot unless it demonstrates reduced coordinator cost or incorrect closure. Preserve evidence, required product checks and deployment boundaries. Generic resume does not reopen paused research.

**Coordinator application, 2026-12-16.** ZXSH is owner-run outside coordinator dispatch; lanes do not start ZXSH work, and XSH language changes are not held for ZXSH parity. Of work tracking, keep only issue claims and the `fleet changes` overlap check, which prevent duplicate lanes on repositories other agents also merge into. When a lane's reviews keep rejecting its own verification machinery (an oracle, guard or harness) rather than the product, narrow the checked scope instead of extending the machinery. A port or rewrite of a working component that grows well past its source, or needs repeated lifecycle rework, ships the parts that port cleanly and keeps the rest as a recorded exception.

**Immediate fleet task work (2026-12-14).** [Buildlib tasks and thin Make shims](#campaign-buildlib-tasks-and-thin-make-shims) starts with a small Buildlib producer pilot, then Stuff, without changing existing `make` callsites or interrupting GitHub Actions work.

**Owner priority, 2026-12-16: Forge is on the critical path.** Prioritize the owned Forge compiler for XSH and Asterinas. Reconcile [Forge #10](https://github.com/laputa-systems/forge/pull/10) and the [reviewed checkpoint](https://github.com/laputa-systems/forge/commit/0feb2d653ea9dd4a120f48ec6eecec519dd8ea10), qualify native compiler/runtime closure and real consumer builds, then promote the exact reviewed artifact into Buildlib and consumer pins after their existing acceptance gates. XSH native Linux qualification and a real Laputa workload booting on Asterinas are the first production-facing targets. Fix compiler defects at the producer, including necessary compiler-builtins archive coverage; LLVM remains a differential/rollback control, not a reason to bypass Forge qualification. Do not widen into unrelated compiler parity or weaken acceptance to promote.

**Owner direction, 2026-12-17: Play's performance work moves to Forge.** Play
moves toward stabilization and Linux completion. Its measured wins (22× on the
vertical interpolation kernel, threading efficiency from 2.82× to 3.72× at eight
threads) came from incremental, measured changes. The larger lever is now Forge:
in [PLAY-78](https://github.com/joshuarli/play/blob/main/docs/fearless-simd-verdict.md)
identical kernels ran 1.2× LLVM time with explicit NEON but 20–26× with
Fearless SIMD abstractions, so the deficit is abstraction elimination, not
instruction lowering. Prefer narrow, upstreamable compiler fixes that benefit
the fleet over Play-specific complexity. Keep this off the XSH and Asterinas
promotion gates: host-side optimization never delays compiler qualification.

1. **Play loose ends.** Fix the Linux checkasm invocation (a missing vendored
   build directory, not a playback failure) without weakening the gate.
   Reconcile [play #95](https://github.com/joshuarli/play/pull/95), keeping its
   strict-Forge provenance and native x86 evidence. Finish the independent
   Deckard-player conformance work and native Linux RUST-8 qualification as
   hardware permits.
2. **Fleet SIMD guidance.** Done in [explicit SIMD](fleet.md#explicit-simd-in-rust):
   target-feature composition, native qualification on both architectures,
   and `#[simd]` judged on its code rather than its dependency.
3. **Forge witnesses.** Move Play's performance witnesses into
   laputa-systems/forge with exact source, flags, expected results and
   generated code, using the corrected production kernel structure rather than
   superseded witnesses. Investigate inlining and abstraction elimination before
   assuming missing instructions. Keep the column-strided interpolation kernel
   where Forge beats LLVM about 6×: do not copy LLVM's strategy blindly.
   Compiler deficiencies, in order: P0 SIMD intrinsic correctness and
   completeness; P1 portable-SIMD abstraction elimination, and loop
   vectorization with widening and narrowing recognition; P2 vector register
   allocation, redundant lane extraction and moves, and vectorizer
   profitability.
4. **Fearless SIMD under strict Forge.** Qualify its upstream test suite on
   native x86-64 and aarch64. Review [forge #36](https://github.com/laputa-systems/forge/pull/36)
   (missing AVX-512 range and float-classification intrinsics) and
   [forge #37](https://github.com/laputa-systems/forge/pull/37) (NEON float
   horizontal-reduction order).
5. **Bounded Forge-host SIMD spike.** Profile real compilations of XSH, Play and
   a large Rust workload with caches disabled, port one measured hot
   dense-data kernel to Fearless SIMD, and keep it only if whole-compilation
   throughput improves. Once Forge's SIMD support qualifies, compare the
   current and SIMD compilers, each built with LLVM and with Forge, by the
   resulting compiler's throughput.
6. **Parked.** The end-to-end narrow-width H.264 rewrite and further AV1
   optimization wait for new profiling evidence. The performance-parity
   objective stands; rav1d's remaining gap is deferred work, not an established
   limit of Rust transliteration.

**Owner focus, 2026-12-14.** Invest only in the Laputa and XSH universe: XSH,
Laputa, crabc, Asterinas, Forge, the ZXSH second implementation in big-pile-of-zig
(staffed by a Claude session on m1-max), and the work that serves them, including
Python to XSH ports across owned repositories. This coordinator owns XSH releases. It also
owns the [CI independence](#campaign-ci-independence) campaign: it is outside the XSH
universe but adds owned CI capacity. It also owns Chromium-build's
[Kache campaign](https://github.com/laputa-systems/chromium-build/blob/master/docs/roadmap.md#campaign-kache-across-the-chromium-build)
on m1-max (KC1, KC2, KC4, KC5 for macOS); KC3, the Linux GN integration, waits so
Threadripper is not overloaded. This coordinator also owns crabc and its Asterinas follow-ups after the crabc
session stopped (2026-12-14).

**bctl and Manganese paused, 2026-12-23 (owner).** Neither starts a lane without an explicit
owner instruction. Browser and kernel builds crowd out other work on the shared hosts. bctl's merged
work and its daemon on sentry stay as they are, and its open branches are on origin; its roadmap
says what is still to qualify. This supersedes the resumptions of 2026-12-22 and 2026-12-15 and
Manganese's place in the 2026-12-16 portfolio list. Their Threadripper scratch was cleared (about 78 GB); each
roadmap's Status says what was kept and what to rebuild.

**bctl and Manganese resumed, 2026-12-15 (owner; superseded).** With host headroom, the owner restarted
both campaigns on Codex lanes. This coordinator runs them: Manganese on Threadripper
(its standing host rule), bctl on sentry for arm64 development, with x86_64 batches on
Threadripper. Each repository's own roadmap holds the lane list and gates.

**TODO issue mirrors, 2026-12-15 (owner).** TODO.md stays the source of truth;
`fleet todo sync` mirrors every ticket to a `todo`-labelled GitHub issue so the claim
protocol covers tickets. The backfill created 746 issues across the fleet, and a
second pass created 77 more once agentctl, aincrad2, nanoshop and tm were
fetched. Each mirrored issue also carries its ticket's `p0`–`p4` priority label.
Repositories with issues disabled or no TODO.md are skipped by design, and about 26
catalog repositories have no checkout on Threadripper. The stale `gcsf` catalog
entry, an old name for `gdrive-fuse`, was removed. GitHub's secondary limit
stopped the first run after 513 creates; a rerun an hour later resumed it.
Coordinator lanes claim the tickets they work, for example `joshuarli/bctl#47` and
`#53` for the fs-times lane. Follow-ups are in STUF-215.

The [December 11–12 handoff](https://github.com/laputa-systems/stuff/blob/2979593b82cc7280888c4ec5305a23d3bee3ba47/docs/roadmap.md#standing-directions)
records its historical queue and parked refs. Reconcile those refs against live Git
before acting. Preserve the IGNORE dispositions, production and deployment boundaries,
and the Laputa fixture expiry check: its 30-day lead begins 2027-01-30, with expiry
2027-03-01 16:31 UTC unless superseded. Manganese work, when its owner hold is
lifted, is restricted to Threadripper. Do not treat Linux qualification as native
macOS proof, or dynamic artifacts and loader bundles as static-musl passes.
Keep named workload, independent oracle, cancellation, rollback and native-platform
gates with their owning campaigns; a handoff does not authorize deployment,
publication, access changes, spending or branch deletion. Current priorities and holds are in
[Resume work](#resume-work) and the [restart queue](#fleet-restart-2026-12-27).

### Eliminate glibc from fleet execution

The owner confirmed the [no-glibc fleet policy](policy-development.md#no-glibc-in-fleet-controlled-linux-environments)
applies to owned CI and build userspace, tool bootstrap, images and deployed
services, not only published binaries. The existing static-musl release gate
remains mandatory. Do not promote a package solely because it uses musl.
The [GitHub Actions campaign](#campaign-github-actions) owns the shared
Buildlib bootstrap and workflow enforcement slices.

1. Close the native Alpine Node pilot in Extensions and record both arch
   receipts. [PR #32](https://github.com/joshuarli/extensions/pull/32) merged to the research
   campaign at `42fad4c6`; both Linux architectures passed the unchanged archive
   test under pinned Info-ZIP. Move its
   remaining Ubuntu-side bootstrap into musl before calling the job fully
   migrated. Do not convert both jobs wholesale to `container: alpine`: the
   [runner packaging](https://github.com/actions/runner/blob/main/src/Misc/externals.sh#L166-L174)
   supplies Alpine Node for its JavaScript actions on x64, not arm64. Moving
   owned Node onto PATH does not change the injected runtimes used by checkout
   or Buildlib's cache action. First move the locked installer and pnpm fetch
   into the pinned Alpine container, retaining the existing Info-ZIP test and
   both architectures. Treat provider transport and post-actions as migration
   debt until independently verified on arm64. Keep Hydrogen and real browser qualification on their separate
   gates; no substitute Chromium and no coverage waiver.
2. Eliminate glibc first in owned build and test paths with no deployment
   effects: Pi bootstrap and Stats statsctl; verify exact native modules and
   dependencies. Inventory host-side setup steps separately from the musl test
   payload. Keep external compatibility controls out of fleet build inputs.
3. Prepare Stats and other owned service image replacements in isolation;
   inspect actual base and final filesystem on both Linux architectures and
   run the application with identical inputs and rollback checks. No rollout
   before separate authorization. Then make owned Linux CI runner userspace
   musl-native and remove provider bootstrap debt from the transitional jobs.
4. Enforce at existing toolchain/static-ELF boundaries, with a probe that
   rejects a glibc artifact and a glibc-backed image. No second verifier and no
   clean-fleet claim without inventory coverage and exact evidence.

### Consumer-owned Crabc runtime (P0)

Owner direction, 2026-12-31. Remove mimalloc and musl libc from owned
Linux and Asterinas workloads across the maintained fleet. Converge on the
native Crabc allocator shared with XSH. Retire both C and Rust mimalloc
paths, duplicate allocators, bundled objects, build flags, fallbacks and
obsolete inputs. An SDK pin or a static ELF alone cannot prove closure.

Start with XSH and XTTY on x86-64 and ARM64. Verify startup, TLS, loader
ownership, C and Rust allocation, threaded fork, pressure, reclamation and
OOM recovery on the target. Compare peak memory and CPU on real workloads.
Require Forge and Buildlib to identify libc and allocator inputs, invalidate
cache entries on either change and fail on a missing provider. Verify final
link inputs and executable behavior, including installed boot, update,
rollback and rescue. Keep existing checks until each replacement passes.
Use independent controls during qualification and remove obsolete providers
afterward. Existing Alpine provisioning remains supported. Keep Apple ABI
requirements separate from the Linux runtime migration.

Start the [Crabc-owned static runtime slice](https://github.com/joshuarli/crabc/blob/main/docs/roadmap.md#consumer-owned-static-runtime-p0) now for XSH and selected Laputa userspace on Linux and Asterinas. First pin the retained symbol and provider closure and add clock/descriptor assumption tests; harden only the boundaries exercised by those consumers. Compare named hot paths against a same-codegen musl control on a fixed kernel, then replay exact candidate bytes on the existing guests. Crabc owns libc; XSH supplies the real workload; Asterinas owns kernel ABI behavior. Laputa may preview a qualifying guest, not switch the base image. The existing no-glibc/static-musl fleet floor and release defaults stay unchanged. Use this same proof for the fleet rollout below.

**Promotion and adoption (owner steering, 2026-12-18).** Close XSH's remaining acceptance gaps rather than add qualification machinery. The 2026-12-16 matched run ([evidence](https://github.com/joshuarli/crabc/blob/main/docs/evidence/xsh-promotion-b19c6521.md)) had no Crabc-only failure: 17,579 identical native outcomes per architecture. It was NO-GO because the comparison requires a complete inventory, and the same environment-skipped cases (namespaces, fixtures) skipped on both providers. The ARM reflink, lint budget (XSH-509) and XSH-512 gaps have since closed. CRAB-42, the 1 GiB startup arena against `RLIMIT_DATA`, is the open runtime defect to fix before XSH ships on Crabc. For current XSH release evidence see [the restart queue](#fleet-restart-2026-12-27). As of December 28 qualify these consumers in parallel once their shared ABI and tooling inputs are ready. Each ships on its own evidence:
1. XSH/XSHT.
2. Laputa userspace: PID 1, device management, lifecycle.
3. Small owned Rust utilities.
4. kache and buildlib tooling.
5. FX and the Codex fork.
6. Remaining maintained consumers through deletion of musl inputs.

**Scope (owner, 2026-12-19).** Crabc is the target userspace runtime for eligible Linux and Asterinas consumers, co-developed with Forge and Rustix. It is not a general-purpose musl or glibc competitor, and this supersedes every older general-purpose libc compatibility expansion proposal. Measure success by real workloads running routinely on a smaller, coherent runtime, not by libc features implemented. Ship adoption before breadth: finish the native and joint guest promotion gates and make Crabc XSH's normal runtime once qualified. Complete the shared Rustix, Rust std and C runtime boundary, with direct-syscall exceptions recorded. Extend to selected Laputa userspace, deriving compatibility only from the linked consumer closure. Keep removing unused APIs, ambient state, redundant implementations, dependencies and historical qualification machinery, and preserve exact semantics, hardening and independent correctness evidence for everything retained. Use strict Forge wherever qualified. Allocator adaptation, dynamic linking and broad performance work keep their existing authorization and prerequisites. No NSS, PAM, general localization, broad DNS frameworks, arbitrary package compatibility or legacy libc facilities without a named fleet consumer.

Stay consumer-driven: implement only interfaces a real consumer imports. Record existing musl paths per workload until it qualifies. Never fall back silently.

Co-develop [Laputa Rustix](https://github.com/laputa-systems/rustix/blob/main/AGENTS.md#xsh-and-crabc) and Crabc for owned XSH/Laputa userspace:
keep Rustix's typed API but route it through Crabc where practical. Qualify
the existing libc backend in the [XSH gate](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#crabc-linked-xsh-on-asterinas) before touching shipping
defaults. Raw Rustix + musl is the baseline, libc Rustix + musl isolates the
routing change, and libc Rustix + Crabc isolates the runtime change; retain
temporary comparisons only until the corresponding workload passes.

### Node runtime consolidation pass (2026-12-11)

**Rule:** for fleet-owned build, CI, and deployment execution, use the same
approved `laputa-systems/node-build` release and platform digests from the
[Stuff tool lock](../.github/tools.lock.json). Do not substitute official
upstream Node by matching the version string. Existing upstream compatibility
matrices and frozen benchmark controls keep their exact identities; managed
runtimes are tracked separately. The current owned Node 26.14.0 runs with
dynamic musl; using it is not evidence of static-musl compliance. Do not
promote a new product release or migrate a service just to change the pin.

First pass scanned the 100-repo dependency index for Node tool, setup action
and image references, then checked current source in 13 candidate repositories.
The index has partial coverage; this is not a fleet-wide pass certificate.

| Consumer | Verified source and next step |
| --- | --- |
| Stuff, usr, Bleep, Laputa UI dashboard, Shadowdriver, Buildlib smoke | Their locks select owned 26.14.0. Keep those exact assets. A later node-build tag has byte-identical Linux tarballs but a different macOS tarball, so never promote it based on the version alone. Stuff's Linux and macOS smokes both use the owned binary. The macOS smoke installs the locked darwin asset through buildlib, proves the selection, and takes npm from the musl image's integrity-checked pin; it passed natively on macOS 27.2 arm64 on 2026-12-12. |
| Extensions | Default CI selects upstream Node 22; old research runs used 24.22.3. [Pilot #32](https://github.com/joshuarli/extensions/pull/32) merged to the research campaign at `42fad4c6`. On the exact candidate [run 48910430505](https://github.com/joshuarli/extensions/actions/runs/48910430505), arm64 and x86-64 each passed typecheck, 874 tests and lint (three skips each); SQLite/Node tests ran in the pinned Alpine environment with fleet-owned Node 26.14.0 and the unchanged Info-ZIP control. Default-branch CI was not changed. The mixed glibc host reproduces the [earlier native-binding failure](https://github.com/joshuarli/extensions/pull/30), even when both binding flavors are installed; the x86-64 musl binding itself loads. Keep the default browser check until an approved Hydrogen path can replace it. Do not provision that browser in research qualification or treat a skipped browser check as success. After portable qualification, bring the same Node selector to default and qualify real bundle/capture on the approved browser separately. |
| Pi build bootstrap | [`bootstrap.lock.json`](https://github.com/joshuarli/pi-build/blob/main/bootstrap.lock.json) and [`sources.lock.json`](https://github.com/joshuarli/pi-build/blob/main/sources.lock.json) still select Node 26.13.0: official archives for the execution bootstrap and unofficial Linux musl archives for checks. Reconcile each role against the owned package layout (which ships Node but not npm), then qualify Linux build and musl checks with the pinned npm separately. Native Mac and publishing remain deferred. |
| Stats | [Release workflow](https://github.com/joshuarli/stats/blob/main/.github/workflows/release.yml) uses upstream setup-node for statsctl; the Node and Orange images use upstream Alpine/Bookworm bases. Qualify the statsctl build on pinned owned Node and separately qualify the exact native lib/workerd runtime tuple before preparing a service-image replacement. No release workflow or production rollout for this audit. |
| Upstream or frozen controls | Preserve Turso's upstream N-API matrix and CTRS/XSH/Manganese benchmark/oracle images until an explicitly paired replacement is justified. The CTRS devcontainer Node image is a compatibility fixture, not the fleet runtime. Voxl remains ignored. |

### Fleet execution workstreams (2026-12-11)

The catalog is the portfolio index; the linked repository owns the gate and handoff.
Run independent Linux work in parallel. Do not schedule GitHub-hosted macOS as a fleet
fallback; required Mac proof waits for the owner's connected laptop and is not waived.
Keep paused heavy builds paused. Record exact revisions, platform and proof in the
owning roadmap when a gate resolves; do not infer qualification from a merge.

| Workstream | Owning record and next gate |
| --- | --- |
| Static musl for owned Linux builds | [Fleet requirement and existing verifier](policy-development.md#static-musl-for-owned-linux-builds). Inventory final executables and helpers in public/private releases, packages and images, including both Linux architectures. Continue Chromium and other applicable static products; keep Node and CPython conversion parked under their narrowly scoped product-contract exceptions. Use already-static outputs as positive controls. Qualify producer behavior before updating consumer pins. |
| Research CLI/MCP | [Extensions research roadmap](https://github.com/joshuarli/extensions/blob/campaign/research-cloud/docs/roadmap.md#status). Build one typed CLI and MCP core entirely in Codex Cloud, reuse the owner's sandboxed prebuilt Chromium, and independently verify the live bzip pilot. The owning roadmap holds the gates and status. |
| Git-native work tracking | [Typed work-tracking design](work-tracking.md). First prove a no-roadmap `work ready`/`work show` packet in usr XSH fixtures, then shadow one real XSH campaign before Stuff aggregates the repo-local records. Current roadmaps and todo readers remain authoritative until cutover; do not add a hosted tracker. |
| Python-free fleet bootstrap and retirement | **Owner priority, 2026-12-12: port owned automation from Python to XSH.** This coordinator owns everything outside `~/usr` and the XSH repository, which other sessions own. Live lanes: buildlib's standalone module archive (`xsh/module-archive`) and Stuff `repomod tools` (`port/xsh-tools`). Build-repo scripts wait on buildlib; toolbox and iac are independent. No published XSH release contains `30a551d1`, the commit Stuff CI builds from source, so native `fleet` commands fail on every host that uses usr's `5cafd2c0` pin. Cut an XSH release once its `master` is green, then move usr, Stuff CI and buildlib to that one pin. [Buildlib acquisition and rollout](https://github.com/laputa-systems/buildlib/blob/main/docs/roadmap.md#python-free-bootstrap-acquisition-and-rollout-plan) → [usr XSH sync](https://github.com/joshuarli/usr/blob/main/docs/roadmap.md#campaign-xsh-sync-executor) → [native fleet commands](fleet.md#xsh-compatibility). On clean Linux x86-64 and arm64: POSIX entry point, exact XSH and immutable module archive, `sync plan`, then read-only `fleet brief`, `show`, `ready` without Python or uv; repeat warm offline. Linux x86-64 wheel-free sync is proven on review branches; immutable publication, arm64, the exact native Stuff runtime, and required platform gates remain. Scratch results are not live fleet qualification. Only remove old paths after parity, caller migration, and a proved rollback. |
| Codex Cloud preflight | [Cloud preflight review](https://github.com/laputa-systems/stuff/pull/317) is a prototype; use XSH with minimal POSIX bootstrap before adopting it. Verify the actual usr revision, named skill sources and tools; report skill instructions read separately from commands run. Do not claim Cloud-native hooks or subagent routing from manual reads. The current usr-pinned XSH returned failure but left a descendant after SIGINT in the portable preflight control; the conversion stays blocked until cancellation cleans the whole owned process tree. |
| Claude Cloud preflight | First lane, 2026-12-12, at Stuff `58938f11` and usr `840c6b94`: session metadata showed Opus 5.5 at high effort; usr skills were read by hand and no usr hooks ran. `make repomod-lint` passed and `make repomod-test` passed 2640 with 94 skipped. `cargo test --locked --workspace --no-fail-fast` passed 872 and failed two host-bound tests: myoci `r2_staging_is_removed_when_blob_copy_fails` runs as root, and mypypi `requires_native_runner` sees a glibc host outside the platform floor. PR 317's prototype ran (exit 0) and verified the usr HEAD and skill bytes; its musl loader and locked assets stayed unverified. usr's pinned `xsh` (`5ba7b2e8`) verified and ran through `xsh-run`, whose own test failed one mode-based case as root. `buildlib-run`'s musl CPython needs a host musl loader at 1.2.5 or newer, and Ubuntu ships 1.2.4. That is a dynamic host dependency, not an image gap: Cloud lanes stay independent of the host libc, and buildlib gates wait on [static musl](policy-development.md#static-musl-for-owned-linux-builds) and the Python-free fleet bootstrap above. Until then, Claude Cloud takes only work provable without buildlib. |
| XSH release correctness | [XSH roadmap status](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#status). Add one bounded check-to-verified-runtime route comparison to existing soundness checks; test that a missing or differing result fails. Lean, exact process-test draft and allocator qualification are separate; do not promote based on a partial pass. |
| XSH SX clean-room authoring | [Existing SX harness](https://github.com/laputa-systems/xsh/blob/master/bench/codemode/README.md) and [XSH roadmap](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#status). Verify the actual Luna Medium allocation, score first-shot XSH vs TypeScript on matched tasks, and qualify compact guide changes on a fresh held-out set. No live Luna result yet. |
| ZXSH port and standalone borrow checking | [BPOZ roadmap](https://github.com/joshuarli/big-pile-of-zig/blob/main/docs/roadmap.md#status). Finish and promote Z5–Z7 on native Linux x86-64 musl first, subject to existing release and production approval boundaries. Cross-builds, emulation and glibc smoke tests do not qualify; native macOS arm64 and Linux arm64 need their own evidence and do not block Linux x86-64. Standalone [zig-build ownership research](https://github.com/laputa-systems/zig-build/blob/master/docs/roadmap.md#status) and its BPOZ consumer qualification are paused indefinitely by the owner; preserve the archived replay evidence. ZXSH remains active. |
| Gluon/Muon | [GLU-41](https://github.com/laputa-systems/gluon/blob/main/TODO.md#glu-41--p3--run-muon-as-an-independent-meson-oracle). Compare a small matched Linux corpus across three frontends on the same pinned Ninja; Muon is diagnostic, not a new required gate. |
| CTRS Docker compatibility | [CTRS D2 long Linux buildx load](https://github.com/joshuarli/ctrs/blob/main/docs/roadmap.md#d2-long-linux-buildx-load-checkpoint). A bounded fixture smoke is not engine qualification. Run the paired isolated Linux engines with prebuilt data, separate export and API-load paths, then qualify representative Compose workflows. |
| Laputa self-hosting | [R10](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#r10-close-the-self-hosting-loop). Converge on a single XSH-owned rebuild, stage, confirm and rollback path; keep only real platform/tool boundaries. Qualify a normal one-package A→B→A and failure controls on Linux KVM, not a world rebuild. |
| Agent-first Laputa | Extend [Laputa R5/R10](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#agent-first-preview-and-promotion) with a disposable XSH service preview, exact-generation promotion, and reconnect after host rollback. Use that workload to expose [Asterinas lifecycle and isolation gaps](https://github.com/laputa-systems/asterinas/blob/main/docs/roadmap.md#laputa-agent-workload-and-fast-kernel-handoff) through existing gates. Measure host-driven reboot first; signed Asterinas `kexec` is a follow-on, not a dependency. |
| Node distribution | [Maintenance only](https://github.com/laputa-systems/node-build/blob/main/docs/roadmap.md#status) (owner, 2026-12-16). Keep releases, security updates, reproducibility and consumer compatibility in scope. ICU expansion is closed; Node-specific OpenSSL replacement is paused (owner, 2026-12-21): the fleet aims to displace Node instead; its branches are preserved. |
| Toolbox XSH port | [Toolbox roadmap](https://github.com/joshuarli/toolbox/blob/main/docs/roadmap.md#planned-xsh-migration). Begin with a portable read-only command and verify CLI parity; native disk and Apple video work wait for the Mac. |

**Completion campaign, started 2026-12-05.** The owner lifted the foundational-work-only restriction and asked for the whole roadmap to be finished: implemented, merged, qualified, published and adopted, or blocked with evidence. The coordinator reconciled every campaign against current revisions, PRs, releases and pins on 2026-12-05 and runs parallel lanes from that reconciliation. On a fresh session run `fleet/repomod sync --workers 2` from canonical Stuff main, then check for existing work. Recover the last pre-campaign Status with `git show 505ebb33:docs/roadmap.md`.

- **Hosts, 2026-12-05.** The owner released Threadripper (`ssh josh@threadripper`, 32 cores, 60 GiB) as a Linux amd64 build host. Sustained builds take a shared build slot, containers capped at 8 CPUs and 16 GiB on Threadripper, and the single build slot on lisa, whose disk is 95% full. Native linux/arm64 checks run in Docker on m1-max. Never build on the Mac or the Crabc ARM VM. On m1-max the docker CLI context points at a missing colima context, so set `DOCKER_HOST` to the ctrs socket there. ctrs's macOS work runs on m1-max (owner, 2026-12-18), so it is not deferred to the owner's laptop.
- **Owner decisions recorded 2026-12-05.**
  - Third-party interop peers keep their own crypto library when the code under test links none and a substitute would lose coverage: hickory's BIND and unbound peers, and big-pile-of-zig's LibreSSL OpenSSH peer.
  - FND9's donor is `chemicalpeace/expat-parity`, forked into `laputa-systems`.
  - The Hickory fork's `main` tracks upstream. The fleet consumes the `release/laputa-0.26` line built from v0.26.3 with the OpenSSL-free commits and the owned `laputa-hickory-*` package names, which are published to the Stuff Cargo registry.
  - ctrs's damaged-xz behavior (no directory where the old decoder made an empty one) is accepted.
  - No benchmarking: the campaign aims for feature completion, so open slices carry no benchmark or performance-measurement acceptance.
  - `xsh-codec` stays unpublished and is consumed by git revision of a tag on XSH master.
  - The platform floor exempts upstream-tracking forks, carried upstream trees and agent-skill symlinks, each with a recorded reason.
  - Stuff keeps Node `release-0d7ecf8` as its approved Node; node-build decides about `release-e82f968`.
  - The Cargo mirror backlog may be published.
  - nanoshop and niceforge are exempt and tagged `IGNORE`. Their checkouts are deleted on sentry, Threadripper, m1-max and lisa. Lisa's `nanoshop-native` container stays; it mounts only `/etc/nanoshop-native` and `/var/lib/nanoshop-native`.
  - Production restarts, GC, the guest reboot, tunnel and QEMU changes, and credential changes stay owner-gated.
- **Coordinator decisions, 2026-12-05.** The owner may overrule each one.
  - The Hickory release branch keeps the name `release/laputa-0.26`. The stale upstream copy `release/0.26` stays untouched, and nothing is force-pushed.
  - ctrs keeps guest kernel HZ=250, and bctl relaxes its check that a 50 ms `SO_RCVTIMEO` reads back exactly (CTRS-239).
  - usr's `bin -> ../.local/bin` link is exempt from `platform-support` as the user's tool-directory link.
  - discover drops pnpm `libc: [musl]` to match the other 10 pnpm projects and Stuff #240, applied when discover resumes (STUF-189).
  - No rule auto-explains CI queue regressions. `repomod ci check` gets an explicit queue-skew explanation that stays visible and never counts as a pass (STUF-190).
  - Stuff policy approves buildlib 0.13.0 in `fleet/policy/actions.toml` and `fleet/policy/buildlib.toml` `[artifact]` once the 0.10.0 rollout finishes and 0.13.0 is tagged with green PR CI, and rolls it out in batches of 8; #277 applied the approval. 0.11.0 and 0.12.0 are not approved separately.
  - gh may become a buildlib tool, because `fleet/policy/owned-tools.toml` lists `joshuarli/gh` as its owned producer. The 23 `owned-command-selection` findings in dispatch-only workflows get hand PRs, not exemptions.
  - In STUF-148, openssh-server test peers are interop-peer exemptions, because an independent peer is the point of the test. Bun's and Chromium's bundled BoringSSL remains a separate upstream-owned boundary; Node's bundled OpenSSL is a scoped transitional exemption (owner, 2026-12-21), retired with Node itself.
  - ctrs drops Intel Mac host support, because the platform standard excludes Intel macOS (ctrs #66).
  - chromium-build keeps Chromium's own CPU baseline. GN sets only `target_cpu` and Chromium selects SIMD at run time; raising the baseline needs a compiler-config patch and a multi-hour browser build.
  - python-build's research toolchain locks (`rust-cpython/*toolchain.lock.json`) keep `-march=x86-64`, because only the research lane uses them.
  - smolith is ignored by `laputa-rustix` as a whole repository (#292). Four flagged crates publish to crates.io first, and a crates.io crate cannot depend on a Stuff-only crate. The ignore also covers the unpublished `h12tiny-client-hickory`, which shares the published crates' rustix, because the rule has only whole-repository ignores.
  - `release-archive-format` exempts pi-build's `tools/pack.py`, which writes npm-pack tgz build inputs, and aeneas's `.github/workflows/release.yml`, which is upstream's release workflow (#295). It did run in the fork and published a prerelease, so aeneas #6 limits it to upstream.
  - The asterinas osdk image keeps upstream's Ubuntu base. `libssl3t64` and `libgnutls30t64`, which coreutils, python3, gdb and apt pull in, are a distribution-base residual ([ledger](evidence/stuf148-openssl-ledger.md) item 12).
  - usr gets no `buildlib-run` shell-portability exemption, because the buildlib 0.14.0 bootstrap reports no finding.
  - The repomod runner fixer keeps a job's architecture: unsuffixed labels become `ubuntu-26.04` and `-arm` labels `ubuntu-26.04-arm` (#283).
  - #293 (`c684e04b`) removes the seven `buildlib-run` shell-portability exemptions (Stuff, play, node-build, cmake-build, ffmpeg-build, zig-build and shck's `buildlib-run` path) before the 0.14.0 rollout, because the fix flow rejects a rollout plan while a stale exemption exists. Each consumer still on the old shim shows one `shasum` finding until its 0.14.0 PR merges.
  - The cmake-build pin roll and the producer releases that bring the CPU floor flags into binaries wait for the final fleet release, subject to the December 16 owner decision: FND11 is parked until a named CMake consumer requires it.
  - `deploy/oci-mirror.toml` keeps the manylinux_2_28 images until it is proven that dropping an entry keeps published images readable (STUF-186).
  - F2's remaining glibc acceptance is superseded by the platform floor; kache #104 (`82554bc9`) shipped in release `274cd481`.
- **Reconciled state.**
  - **Done since the last record:** STUF-160/161 (#238), the Worker buildlib adoption (#229 on v0.9.0 and Node 26.14.0), STUF-105–113, XSH #41 (archive boundary), #45 (kmod) and #53 (explicit DNS), llvm-prebuilt-musl #19, cmake-build #151 and #153, CI1–CI3 and CI5–CI7, PL1, and PL7 for buildlib, policy and the usr installer. OS5 is adopted through about 45 consumer Dockerfiles. Kache needs no FND3 migration: it already archives in-process with `tar` and `zstd`. Also done on 2026-12-05:
    - **Registry:** STUF-154 in #252 (`94165e26`): native Cargo publication packages registry dependencies with the public index (`<public_base_url>/current/registry/`) and rejects a loopback index on upload. STUF-157 in #255 (`e7e43311`): mypypi follows a launcher script's shebang to its ELF interpreter, and `pypi_publish` (12/12) and `pypi_first_party` (11/11) pass on x86_64 musl. Mirror publication: #253 (`a3774c91`) leaves checksumless Cargo.lock entries out of publication and pins the first-party npm scope in the relock sandbox, and #262 (`3869422c`) makes pnpm tarball-URL entries read their own version. `repomod deps mirror` then ran clean, and its dry run reports nothing missing on Stuff.
    - **Archive (FND2, FND3):** [ctrs #30](https://github.com/joshuarli/ctrs/pull/30) (`a5578e5f`) decodes bzip2, xz and zstd in process for engine import, archive upload and client copy through `xsh-codec` `cd136a88`, with no codec child process. Stuff #228 (`d8dab01f`) decodes Cargo crate gzip through the same `xsh-codec` revision; flate2 remains only for the re-encode in `sources.rs`.
    - **XML (FND9):** [expat-parity #1](https://github.com/laputa-systems/expat-parity/pull/1) (`d73244d4`) is the owned Rust Expat producer. `make staticlib` installs `libexpat.a`, `expat.h`, `expat_external.h` and `expat.pc` for the three floor targets. `XML_GetBuffer` takes its storage from the caller's memory suite, so the PyMem canary passes without the python-build patch. All 57 pyexpat symbols link and Miri is clean. Upstream drafts expat-parity #2–#4 wait for the owner to decide whether they go to `chemicalpeace/expat-parity`.
    - **DNS (FND6, FND8):** [smolith #53](https://github.com/laputa-systems/smolith/pull/53) (`ea3cf945`) adds Hickory loopback tests. [smolith #54](https://github.com/laputa-systems/smolith/pull/54) (`795c9533`) adds the opt-in `h12tiny-client-hickory` crate on the async-io reactor, without tokio; its 7 integration tests pass on x86-64 musl, macOS arm64 and Linux arm64 musl.
    - **CI3:** #248 (`04d46f6b`) adds the `test-network-isolation` rule: 136 warnings in 83 repositories.
    - **CI6 residual:** #247 (`b3e44152`) adds `fleet/policy/compile-cache.toml` and exemption support to the `compile-cache` rule, and #258 (`065b0821`) adds 22 exemptions and drops vpn's buildlib exemption. 15 repositories moved to the kache store: defuddle-rs #44, ish #71, lz #31, vpn #6, loc #50, tansu #64, diff-pretty #67, e #51, hi-lite #37, rustybench #40, ptytest #39, smolith #52, vault #57, gluon #84 and graviola #20. The lane checked each of the 38 flagged repositories on its default branch and found no unexempted finding.
    - **Owned stack:** OS4 in #251 (`09ef3f5c`): the owned-tools image build runs a whole-stack Rust smoke that the v9 image passes on amd64 and arm64. OS7 in [play #48](https://github.com/joshuarli/play/pull/48) (`88658224`): play's Linux container tests run through released ctrs on hosted `ubuntu-26.04` as a non-required job. Its first runs filed [ctrs #43](https://github.com/joshuarli/ctrs/issues/43) and [ctrs #44](https://github.com/joshuarli/ctrs/issues/44). OS2 selection receipt in [buildlib #87](https://github.com/laputa-systems/buildlib/pull/87) (`0195bb00`): `buildlib tools receipt` and the setup action write `$RUNNER_TEMP/laputa-tools/selected.json` and fail when another copy of a locked tool is first on `PATH`, tested on `ubuntu-26.04`, `ubuntu-26.04-arm` and `xcode-27`. It shipped in buildlib 0.11.0 (buildlib #89, `d9282394`, tag `v0.11.0` on `9ddabfab`), which is published to the Stuff PyPI registry.
    - **Platform floor:** X0 in #245 (`fd06d62d`): reasoned exemptions in `fleet/policy/platforms.toml` took the fleet from 3,802 to 1,355 `platform-support` warnings. PL4 for laputa in [laputa #14](https://github.com/laputa-systems/laputa/pull/14) (`24c52afa`): 139 to 30 findings. PL5 for the Stuff publisher in #249 (`4a7b7784`): `stuff publish npm|pypi` and `myoci` inventory enforce the floor in `crates/stuff-catalog/src/platform.rs`.
      - PL6: committed symlinks were removed in bctl #18, cmake-build #154, kache #221, big-pile-of-zig #16 and Stuff #243.
      - PL4: kache #222 (`c11c0105`) trims kache to Linux x86_64 and aarch64 musl and macOS arm64, removing the Windows daemon transport and the BSD, Android and Intel-mac arms; its macOS lanes were skipped on the PR, so the macOS proof is local. smolith #56 (`a03c6831`) went from 84 findings to 0 by dropping hermit-abi and the event-ports backend. tf #11 (`be594a02`) deleted the Windows platform layer, 72 findings to 3. laputa #15 (`9e6c965b`) restores upstream Kbuild's `x86_64-linux-gnu`, `aarch64-linux-gnu` and `i386-linux-gnu` clang triples for the kernel. Verification builds on Threadripper showed that the ABI-less triples from laputa #14 change code generation: 198 `memcmp() == 0` call sites stop lowering to `bcmp`, while `.config` is identical and a control rebuild differs only in build ID and initramfs timestamps. big-pile-of-zig #18 (`198588ed`) trims its first-party code; its remaining 135 findings are the exemptions below.
      - PL4 for the small repositories: 30 PRs in 28 repositories: discover #54, img #41, ish #74, loc #52 and #54, play #49, shadowdriver #21, shck #53, slsk #19, stats #60, tansu #66, usr #69 and #70, vpn #7, crabc #23, buildlib #88, crabtables #9, gluon #86, git-build #26, jaq #27, llvm-prebuilt-musl #21, node-build #113, oxish #9, ptytest #41, python-build #53, rage #18, rustybench #42, ssh-build #37 and zzz #21. The lane reports that 20 of its 34 repositories have no `platform-support` finding and the other 14 have only `tree` findings or the exemptions below. discover #54 merged without a CI run because its job never started. usr #69 and #70 merged with Ubuntu `test_sync_bridge_offline` already red on main. python-build #53's serc-overlay Rust edits were not compiled locally.
      - Exemptions in `fleet/policy/platforms.toml`, as the coordinator decided them, cover 265 findings: big-pile-of-zig 135 (donor snapshots and Baskingspot-tracked libraries), laputa 83 (the kernel recipe's upstream Kbuild triples), python-build 9, crabc 7, manganese 7, buildlib 6, chromium-build 6, bctl 5, usr 3, and one each for obscura, llvm-prebuilt-musl, zig-build and kache's recorded reports. The python-build serc-overlay entry covers two files whose flagged lines are upstream Serc 0.1.11 code at the pinned `astral-experiments/serc` commit `bc563167`.
    - **STUF-148:** [cmake-build #155](https://github.com/laputa-systems/cmake-build/pull/155) (`91c5ee43`) with Stuff #250 (`fdf2d745`): the Graviola Cargo for `nightly-2026-09-15` is published to the fleet/cargo OCI repository, and cmake-build's Linux Cargo links no AWS-LC. [asterinas #6](https://github.com/laputa-systems/asterinas/pull/6) (`193f7700`): the osdk image builds Cargo, rustup and cargo-udeps on the Graviola stack without LibreSSL, proven on x86_64 and arm64.
    - **Fleet rules:** V1 `gha-test-workflow`: 24 repositories merged at zero findings: bctl #17, obscura #3, mactop #14, shadowdriver #19, usr #66, ish #73, kache #220, tansu #65, tf #10, iphone #2, mold #5, aeneas #4, voxl #4, ccache #4, cargo-mutants #4, hickory-dns #4, leveldb-rs #2, zstd-rs #9, millipede #3, git-build #25, llvm-prebuilt-musl #20, ssh-build #36, zig-build #7 and laputa #13. #256 (`d44265de`): `gha-ubuntu` and `gha-macos` skip repositories tagged `fork`. Shell-portability batch 1 took the fleet from 446 to 99 findings through mold #6, hickory-dns #5, turso #4, big-pile-of-zig #17, jaq #25 and Stuff #246. V1 `make-clean-target`: scoped, symlink-refusing clean targets merged in 12 of 13 repositories (iac #2, iphone #1, mold #3, tf #8, cargo-mutants #3, ccache #3, hickory-dns #3, leveldb-rs #1, manganese #7, millipede #2 and #4, turso #3, voxl #3, zstd-rs #8). A1 mode: release tar lines carry `--mode=0755` in ish #72, kache #219, loc #51, diff-pretty #66 and #68, e #50, srv #56, tm #64 and vault #56, so `binary-release-standard` reports no mode finding there; no release was dispatched.
    - **Release hand-off (F4):** #254 (`b225d706`): `repomod release --repo OWNER/REPO --propagate` opens consumer PRs through the fix flow for Cargo requirements, git rev pins, Cargo.lock, `sources.lock.json` and `tools.lock.json`, documented in [release hand-off](upgrades.md#release-hand-off). It does not cover branch git pins, vendored copies, submodules, action or image digests, or npm and PyPI pins.
    - **Native host (NM7, NS4, STUF-147):** #269 (`9e4cfa3d`) records the read-only observation in [native host observation 2026-12-05](evidence/native-host-observation-20261205.md) with the owner-gated procedures. Neither reader has served a read 5xx since the guest last started at 01:23:56 UTC on 2026-12-04, no public read has failed in the instance logs since the cutover, and public and tailnet health are `ok`. Threadripper's earlyoom killed the guest at 01:23:16 UTC on 2026-12-04 (about 41 s down); that restart and an unrecorded planned reboot at 21:12 UTC on 2026-11-30 both started `stuff-store` before the publisher and readers. The guest runs release `db5c4ad01313` (source `bb011147`), which accepts only `X-OO-Ingress`, while main since `85e9167c` requires `X-Stuff-Ingress`, so `make deploy` from main breaks tailnet publication until Lisa's edge sends the new header. Threadripper still runs `openorange-rollout-watchdog`. NS4's controlled improvement cannot come from an observation and stays for the Stats roadmap owner.
    - **STUF-148:** [play #51](https://github.com/joshuarli/play/pull/51) (`fb39dd4a`) drops `aws-lc` from play's apk set, and its Cargo reports rustls with Graviola. [cmake-build #157](https://github.com/laputa-systems/cmake-build/pull/157) (`ea263095`) makes `tests/tls/run.py` install the build-kache wrapper; the sealed TLS suite was not run after the change. #264 (`3d556650`) updates the ledger.
    - **Pin roll:** python-build `release-eba18a20` reached `tools.lock` in toolbox #35 (`79f1e19b`) and loc #51 (`62596eb5`). FFB-8's [ffmpeg-build #100](https://github.com/laputa-systems/ffmpeg-build/pull/100) (`7516b7af`) merged with its mutation qualification.
    - **ctrs:** #46 (`29c194f1`) enforces a single-threaded agent for clone3 and fork and a PID-safe agent take-over (CTRS-217). #47 (`a53c2518`) fixes the buildgrpc window credit (CTRS-234) and keys the gateway registry by container PID (CTRS-219). #48 (`fc4ddbed`) unmounts image-mount overlays with their last container (CTRS-216) and closes CTRS-157 as a test defect. #52 (`a35e159f`) fixes CTRS-224 and CTRS-225 with guest kernel patches 0022 and 0021; the new e2e cases fail 10 of 10 on the old kernel and pass 10 of 10 with the patches, and they ship with the next guest kernel. #54 (`3e023d70`) adds the upgrade and rollback runbook to `docs/install.md` and `qualify_release.py --images`. usr #71 (`8c8b7346`) pins release `29c194f1`.
    - **ctrs fixes in `release-772088ff`:** #51 (`307e1141`) fixes CTRS-231 and CTRS-233. On macOS the guest holds data-disk allocation to the Mac's free space minus 2 GiB, so a full Mac returns ENOSPC instead of aborting the ext4 journal. A disk whose superblock records an ext4 error mounts read-only and shows in `/info` Warnings and `ctrs engine status`, and the offline `ctrs engine check-disk` and `repair-disk` work on an APFS clone and need e2fsprogs. #53 (`292c86b3`) fixes CTRS-187: mounted engine-socket bytes travel over framed vsock port 1039, so `docker run -i` sees stdin EOF after bulk input in 9 of 9 runs, against 5 of 9 before. #55 (`9a8a4981`) fixes issues #43, #44 and #45 and CTRS-218, each with a regression test. #56 (`772088ff`) fixes CTRS-232: the guest kernel enables `CONFIG_SECURITY_YAMA` and `CONFIG_AF_UNIX_OOB`, and the host boots it with `kernel.yama.ptrace_scope=0`, so ptrace behaves as before. kernel-features passes 67 of 67 and e2e 625/0/0. Release `release-772088ff` (run 47562239206) ships #48, #51, #52, #53, #55 and #56, and usr #73 (`0d7fa527`) pins it. #57 (`7c5bc6e0`) records `release-29c194f1` as qualified (CTRS-240 to CTRS-243).
    - **DNS (FND6–FND8):** [hickory-dns #2](https://github.com/laputa-systems/hickory-dns/pull/2) (`b0814789`) merges the release line into `release/laputa-0.26`, tagged `laputa-v0.26.3-1`, with hosted Test and Conformance green at its head. `laputa-hickory-proto`, `laputa-hickory-net` and `laputa-hickory-resolver` 0.26.3 are published to the Stuff Cargo registry (generation `8ebbbc82…`) and resolve from a fresh cache on macOS and x86-64 musl. The resolver tree has no tokio, TLS or DNSSEC provider on the three floor targets. smolith #58 (`d1bbab29`), ctrs #58 (`19e9f101`) and xsh #71 (`757e28bf`) take `laputa-hickory-*` =0.26.3 from the registry. ctrs and xsh compile the same source as `bd37caf`, and smolith differs from `08a36d60` only in lint attributes and docs.
    - **Release archives (A1):** fastermod #56 (`f54710fd`), shck #50 (`cf8de74e`), fz #64 (`86f2e01a`) and mold #4 (`967cac2e`) publish tar.xz archives, and buildlib #86 (`b20023dc`) accepts mold tar.xz. shck #51 (`e8dbe8f7`) checks out the repository before the green-CI gate, and shck #52 (`fcad5f2e`) builds x86_64 musl on an x86 runner again. The releases shck `release-18874625`, fz `release-83cb523f`, fastermod `release-f54710fd` and mold `mold-musl-3.0.0-967cac2` pass SHA256SUMS, extraction and `--version`. Their aarch64 Linux archives were checksummed, not executed. A1 mode: shck (`cf8de74e`), fastermod (`f54710fd`) and fz (`c37c2204`) tar with `--mode=0755`, and `binary-release-standard` reports no finding for them.
    - **Platform floor:** PL5 for standalone mynpm and mypypi in #261 (`e5d92a1a`): both refuse targets outside the floor, and `ecosystem-smoke`, `pipeline-independence` and `mypypi-linux-native` run in the canonical musl toolchain image `deploy/musl-linux.Dockerfile` with owned musl Node through buildlib v0.10.0. The glibc and Intel macOS paths are gone. PL2: default branches report no unrestricted uv or pnpm resolution (26 uv and 11 pnpm projects) and no excluded platform in OCI build lists. PL4: kache #224 (`18cf5611`) drops the clang-cl dialect, so clang-cl and `--driver-mode=cl` run uncached (STUF-177), and tf #12 (`cde0d6f4`) creates and documents the `macos-ci` label (STUF-178). PL6: laputa #16 (`fc8154e6`) creates its baselayout links in `build()` and copies the shared guest fixture at staging, and shck #55 (`dd204564`) moves rule specs and contracts to the paths `build.rs` reads. Both clear their `tree` findings.
    - **npm floor in CI:** since #249 the npm mirror no longer acquires linux-gnu native packages, so pnpm on a glibc runner skips the missing optional binding with exit 0 and the job fails later at addon load, proven with rolldown 1.3.4. bleep #2 (`bbe89430`) and laputa-ui-dashboard #25 (`5d5d3650`) run their pnpm jobs in Alpine containers with owned musl Node. buildlib #90 (`ba89efe7`) files BLIB-11 because the setup action failed in container jobs, so both use a v0.9.0 checkout workaround.
    - **Fleet rules:** #265 (`cc3c55f6`): `platform-support` no longer treats a bare "windows" file name as evidence, which took the fleet from 513 to 506 warnings; all 7 removed were false positives in stats, tm, tf, expat-parity and gluon's meson module. The static-ELF `TRACE_FORBIDDEN` check uses the single `-linux-gnu/` marker, and `docker/musl/verify-static-elf` changed with it, effective at the next musl image build. `owned-command-selection` maps ninja and meson to gluon and stops reporting usr dev-host shims, which took it from 180 to 97 findings. The stale laputa buildlib exemption is gone. #268 (`ca693fdc`) adds the `owned-command-selection` fixer.
    - **Owned stack:** OS3 and the Stuff canaries of OS1/OS6 in #270 (`b5cfcc82`): CI proves which locked cpython, git, kache and node binaries ran in the rust, lint and worker-runtime jobs (runs 47561059092 and 47561082499 on `xcode-27`), and `scripts/dev-tools`, which `setup-dev` uses, installs the lock locally, proven on macOS 27 and Debian 13. buildlib #92 (`936dfda0`) documents local lock installs.
    - **STUF-148:** #271 (`3641b72d`) records the fresh fleet audit in [STUF-148 crypto audit](evidence/stuf148-crypto-audit-20261205.md): no inspected release binary links a listed crypto library (96 ELF, 96 Mach-O). Its residuals are STUF-180 to STUF-184; #275 (`5d039bb9`) closed STUF-184. #275 also refreshed the dependency inventory, which no longer lists LibreSSL for Asterinas.
    - **CI2 and F4:** usr #74 (`8020eee9`) adds three notes to the optimize-ci skill, and the CI2 skill check passed. xsh #69 (`adf5c052`) takes laputa-ptytest 0.5; its guard strips the 16-hex suffix from the rustix runtime module name, and no calls were migrated.
    - **XML (FND10):** done. python-build #55 (`13761cde`) ships CPython linked against expat-parity `a34c6fb7`. expat-parity #5 (decision D-071) made several external entity parsers created outside a handler work, a case CPython's `test_pyexpat` `ParentParserLifetimeTest` found. The base build fails if a shipped file loads a shared Expat, contains C Expat internals or defines `XML_ParserCreate` outside pyexpat; the pinned C Expat 2.8.1 remains only as input to the OpenSSL reference build. The 12 XML suites, the probe against C Expat 2.7.4, the canary and the nm checks pass natively on macOS arm64 and x86_64 musl, and on arm64 musl in hosted run 47582362449, which runs no native canary or probe. No CPython test is skipped. Consumers get it with the next python-build release. #291 (`dac48870`) tracks expat-parity in `fleet/upgrades.toml` with python-build and cmake-build canaries.
    - **Platform floor:**
      - PL3: done. The gluon (#86), usr (`0d6b507b`) and xsh release matrices name no excluded target. CPU floor flags merged in python-build #54 (x86_64), node-build #115 and ffmpeg-build #102 (Linux), and cmake-build #160, zig-build #10, llvm-prebuilt-musl #22, git-build #27 and ssh-build #38 (all three targets). Each takes effect at that producer's next release; STUF-202 lists the targets not yet built with the flags. bun-build's Rust `target-cpu=nehalem` (below the floor), ssh-build's `SECURITY.md` wording and ffmpeg-build's x86_64 Linux release build, which fails at dav1d (`cpuid.obj` missing) since the gluon adoption, went to their own lanes.
      - PL4: #280 (`29aa094e`) takes Stuff from 76 `platform-support` findings to 0. cmake-build #161 and ffmpeg-build #101 remove Windows test skips, kache #227 (`9d183b97`) removes kache-e2e's Windows-only code (STUF-195), and ctrs #66 (`af195328`) removes Intel Mac host support while keeping linux/amd64 images on Apple silicon through Rosetta. Policy batch 4, #292 (`e37821c1`), adds the `platform-support` exemptions for ctrs (36 findings), expat-parity (10) and cmake-build (4), the `shell-portability` exemption for ccache's `test/suites/fileclone.bash` and the `laputa-rustix` ignore for smolith. Each of those repositories reports 0 unexempted findings for its rule.
      - PL7 buildlib 0.10.0: done for about 65 repositories, including every enrolled consumer. The hand PRs ctrs #49, usr #67, stats #61, gluon #85, bun-build #1, ghostty #6 and ffmpeg-build #99 merged. bun-build has no catalog tags, so it cannot be enrolled.
    - **Release archives (A1):** #282 (`eb0a6998`) approves mold `mold-musl-3.0.0-967cac2` tar.xz. The srv #59, e #54, tm #67, diff-pretty #72, fastermod #59 and fz (`e9d6ae31`) Dockerfiles, the img #43 and mdevd-rs #41 locks and usr's `tools/sync/tools.lock.json` (`b726aa52`) take it. ctrs #60 (`c724f905`) publishes tar.xz archives (mode 0755, owner 0, mtime 0) beside its zips from the next release. #295 (`3215bd2e`) scopes `release-archive-format` exemptions to paths and reports stale ones; only ctrs's 2 findings remain. srv releases still ship mode-0644 executables.
    - **Release gates:** the release workflows of fd #35, rg #27, jaq #29, ast-grep #11, mactop #15, syncthing #14, chromium-build #53 and rage #20 ran the green-CI gate script before checking out the repository, so every release attempt would have failed. All eight are fixed; no release has run a fixed gate yet. cmake-build #159 and gh #22 fixed the same defect. #290 (`3df32ed7`) adds the read-only `workflow-script-checkout` rule (error severity, every repository and workflow), which reports 0 findings on the 100 non-IGNORE default branches.
    - **cmake-build release:** `release-e1ea9105` (prerelease from main `e1ea910`) includes PL3 #160 and PL4 #161, after release workflow repairs #159 and #163 (musl loader for the release job). On all three targets cmake, ctest and cpack report `rustls-ffi/0.15.7/rustls/0.23.46/graviola`, with no aws_lc or OpenSSL-family symbol; `verify-static-elf` passes on 6 ELFs and SHA256SUMS verify.
    - **buildlib:** 0.14.0 is released: tag `v0.14.0` on `33193d4e` (buildlib #94), wheel `laputa_buildlib-0.14.0-py3-none-any.whl` sha256 `92daf7a3…` on the Stuff PyPI registry. It adds the shuck tool (joshuarli/shck, with a shellcheck link) and requires `sha256sum` in the bootstrap, with no shasum fallback. #288 (`e3d829ed`) approves it and locks shuck at `release-18874625`. Lane fleetRoll rolls it out with at most 4 open PRs until the XSH release is cut. usr stays on 0.13.0 until its XSH executor qualification is done, then moves `bootstrap/python.lock`, `bootstrap/xsh-library.lock` and its three action pins together. gh: joshuarli/gh #21 and #22 publish `release-2ebe3acf` with SHA256SUMS, which passes buildlib's lock, install and receipt on the three floor targets (the arm64 Linux binary was not executed). buildlib #95 (`abbf568a`) adds the gh ToolSpec, which is unreleased.
      - 0.15.0 is released: tag `v0.15.0` on `251b059b` (buildlib #102), wheel `laputa_buildlib-0.15.0-py3-none-any.whl` sha256 `4049f36b…` (73,460 bytes) on the Stuff PyPI registry. Stuff's policy, workflows, musl Dockerfile and owned-tools bootstrap approve it; rolling it out to fleet repos is not started.
      - 0.16.0 is released: tag `v0.16.0` on `dfc5e9af` (buildlib #127), wheel `laputa_buildlib-0.16.0-py3-none-any.whl` sha256 `886c92d6…` (178,627 bytes) on the Stuff PyPI registry. It is the first tagged release in which the setup action runs XSH by default (#120, #123). Stuff's policy, workflows, musl Dockerfile and owned-tools bootstrap approve it. Next: roll it out to fleet repos through `repomod fix` with buildlib-usage.
    - **repomod guards:** #283 (`51e98124`): `fix` publishes only with merged policy and caps open fix PRs with `--max-pull-requests` 1..8 (branches past the cap stay local and the run exits 1). It replaces a stale `repomod/fix*` branch whose commits are all fixers' and otherwise fails naming the branch. The runner fixer keeps a job's architecture, PARSER_VERSION is 11 with a digest guard test, the buildlib setup-pin fixer moves `kache-restore` and `kache-save` with `setup`, and `compile-cache` no longer flags Stuff. #287 (`0309ab4d`): `repomod ci check` explains queueing only when asked. STUF-165, STUF-188 and STUF-190 are closed.
    - **Registry:** #272 (`bc57eafc`) runs the myoci writer container on the musl image (STUF-167). #278 (`52ea370e`) saves the remote-held blob list so `myoci verify --state-dir` accounts for blobs held only in the bucket (STUF-187), pins oras 1.3.6 by checksum and runs `make test-oci-publish-linux` in the pipeline-independence job; no arm64 CI job runs the script. #279 (`ade08da4`) makes `repomod deps mirror` read only the lockfiles Git sees, and #285 (`274b5ed6`) skips and lists a `uv.lock` whose requires-python admits no CPython 3.15, which removed the onnxruntime, magika, markitdown and pygit2 holds. #284 (`2de3c066`) publishes first-party platform wheels through `stuff publish pypi --wheel`. shadowdriver 0.1.0 (cp315-abi3, three floor targets) is published, toolbox #37 uses it, and #289 (`aa3ffa74`) lifts the shadowdriver hold.
    - **STUF-148:** STUF-183's fixture cases are done except bctl: ctrs #61, laputa #18, asterinas #7 and hickory-dns #8 (on `release/laputa-0.26`); #286 (`b52fe4ee`) narrows the ticket. Ledger item 10: laputa #19 (`5732098d`) signs the trust-update fixtures with the Graviola fixture signer. asterinas #8 (`a86441ea`) pins klint `3b092315` (STUF-166), builds cargo-udeps with fat LTO over Graviola staticlibs with renamed internal symbols (STUF-162) and replaces the osdk image's apt curl, git and wget with the Graviola curl and the owned git, proven on x86_64 and arm64. The [ledger](evidence/stuf148-openssl-ledger.md) records both.
    - **Shell portability batch 2:** #267 (`9023e4a1`) ends command arguments at shell separators (STUF-164), clearing 15 false findings. millipede #5, tinyland #27, ish #77, usr #72, kache #226 and ccache #5 merged, and the fleet went from 100 to 53 findings.
    - **CI3 and CI6:** cmake-build #158 (`4bc6f4da`) runs `test-ci` under a visible `docker run --network none`. 56 merged PRs moved the `kache-restore` and `kache-save` pins to the approved `2da717c9`, taking `gha-syntax` from 482 to 219 findings.
    - **Small residuals:** smolith #60 (`4244c13a`) retires `tests/hickory-loopback` (STUF-192). The ast-grep #10, fd #34, rg #26, gh #20 and syncthing #13 static-ELF verifier copies use `-linux-gnu/` (STUF-193). shadowdriver `e96f7ed` retired IG (STUF-89). usr #76 (`fa585b5d`) fixes `test_sync_bridge_offline`.
  - **In flight:**
    - **STUF-148:** STUF-180 (stock-root migration) and STUF-181 (package closures) remain open. Stuff's `docker/owned-tools/Dockerfile` fetch stage still uses stock Alpine and installs `ca-certificates`; changing it needs a fetch-stage build and package-closure verification on both Linux targets. The bctl parts of STUF-180 and all of STUF-182 (Hydrogen guest) and STUF-183 (WebMCP fixtures) are outside the cloud environment's scope. Keep the `aws-lc` approval for smolith's nginx HTTP/3 interop box until it is retired or moves to another TLS library; hickory-dns's test-only `rcgen` still builds `aws-lc-sys` in upstream CI. laputa's test X.509 PKI is still reference-only (STUF-200), and its trust-update fixtures expire on 2027-01-19 UTC (STUF-199). The asterinas fork has had no Actions run since 2026-11-26 (STUF-150).
    - **DNS (FND6–FND8):** the Hickory fork's `scripts/gen_certs.sh` and test key scripts still call openssl by hand; no CI job runs them. The xsh session owns the arm64 flake `core/tests/test-ss.xsh::test_ss_extended_and_timer_text`, a timing race.
    - **XML (FND11):** cmake-build's Expat integration is parked unless a named CMake consumer needs it (owner, 2026-12-16).
    - **Intl:** FND4 is met by node-build's qualified `Intl.Segmenter` and closed at its landed state (owner, 2026-12-13); FND5 covers Manganese Rust-side consumers only. ctrs `sources.lock.json` and tansu `docker/linux-e2e-baselines.Dockerfile` pin node-build `release-0d7ecf8`.
    - **CI:** snapshot 2 is parked (see parked branches). CI6: buildlib #91 (`43403a7b`, in 0.13.0) makes setup, `kache-restore` and `kache-save` work in container jobs. The kache actions are unproven in a container. As the buildlib rollout reaches them, bleep, laputa-ui-dashboard and github-actions-report move back to the setup action and lose their three `[exempt]` entries in `fleet/policy/buildlib.toml`, and the crabtables and asterinas compile-cache branches (closed PRs crabtables #8 and asterinas #5) are repinned (STUF-168). bctl's `ci` job waits on bctl #20.
    - **Owned stack (OS):** the OS2 findings. The #268 `owned-command-selection` fixer rolls out in two batches, crabc, defuddle-rs, play, slsk, stats, kbvm, python-build and smolith, then zig-build. The tools-lock fixer follows on img, chromium-build, cmake-build, node-build and xsh (STUF-172). gh's findings clear once a buildlib release carries its ToolSpec; 23 findings sit in dispatch-only workflows. The shellcheck→shuck alias leaves one live `owned-command-selection` finding, usr's `pk.yml`. The other OS1/OS6 consumer canaries (loc, kache, kbvm, ctrs, cmake-build, play, mdevd-rs and buildlib) prove selection as the buildlib rollout reaches them; their declarations are in `fleet/upgrades.toml`. Buildlib cannot install ctrs, whose releases ship zip assets and no buildlib product, so ctrs's buildlib install waits for the A1 ctrs slice.
    - **Platform floor:**
      - PL2: discover sets pnpm `libc: [musl]` per the usr standard, so its glibc lint job fails, hidden by the billing block. The other 10 pnpm projects keep the host default (STUF-189).
      - npm floor in CI: github-actions-report #5 makes the Alpine move and is parked. stats (workerd is glibc-only, and Playwright) and tansu (a glibc Playwright image) break at their next native-package upgrade unless the owner decides the npm mirror allowlist.
      - PL4: xsh remains open. At `c5adca9e`, `platform-support` reports 79 source conditionals and six excluded-target references. The 36 fixture symlinks are PL6: [xsh #73](https://github.com/laputa-systems/xsh/pull/73) removes them and now carries the parser/grammar fix.
      - PL5: #274 (`6f48304b`) adds bubblewrap and patchelf to `mirror/alpine.toml`; this sync did not verify that the mirror is published. The myoci writer container now runs in the same musl image (STUF-167); the owner rolls it out on the writer host by the procedure in [PUBLISHING.md](PUBLISHING.md#containerized-writer) (STUF-185), and the OCI mirror seed still mirrors the manylinux_2_28 images (STUF-186).
      - PL6: `platform-support` still reports 36 committed fixture links in xsh. xsh #73 replaces them with a `T.links.tsv` beside each fixture tree and a `create_fixture_links` helper, and is parked (see below).
    - **Fleet rules:**
      - Shell portability: 53 findings remain after batch 2. usr's `bootstrap/buildlib-run` shasum finding and the old-shim findings in play, node-build, cmake-build, ffmpeg-build, zig-build and shck clear as each moves to buildlib 0.14.0. usr's `tools/sync/xsh-qualify` (3) is new from the xsh session. Rule backlogs with no roadmap slice: `test-network-isolation` 155, `linux-musl-toolchain` about 230.
      - V1 `make-clean-target` for iac: lint still reports that iac's root Makefile has no clean target (2026-12-18). The checkout that blocked sync is clean now, so `sh fleet/repomod fix --rule make-clean-target --repo joshuarli/iac` can run.
      - V1 `gha-test-workflow`: ghostty runs `make test` only on release (owner choice in `1ddd2b924`); a pull_request trigger is the owner's decision. discover is held during its rearchitecture.
      - From #278: `workflow-script-checkout` covers local `uses: ./` actions, with manual repair for checkout ordering.
    - **Pin roll:** F4's first live hand-off is `repomod release --repo laputa-systems/ptytest --propagate` for ptytest 0.5 (fz, e and defuddle-rs on 0.4, slsk on 0.3, lz on a git pin), once CI has capacity and xshPty lands. The cmake-build pin roll waits for the final fleet release (see Next).
    - **Release archives (A1):** The [xsh release at `5cafd2c0`](https://github.com/laputa-systems/xsh/releases/tag/release-5cafd2c0ba162a51e526c248c71a4af969303784) ships a checksum-verified core tar.xz and raw per-target executables. On master, the workflow still reports four `binary-release-standard` findings (tag creation, default-branch preflight, archive/checksum layout and mixed target spellings); reconcile them with the XSH lane before changing the workflow. The latest srv archives (`0086b352`) pass SHA256SUMS on all three targets but still contain mode-0644 executables; the release workflow added `--mode=0755` after that tag. ctrs #60 adds mode-0755 tar.xz beside zip, but the latest ctrs release (`772088ff`) predates it. [usr #75](https://github.com/joshuarli/usr/pull/75) picked up the Pi MCP exposure test fix; Ubuntu now passes the test step but fails at the pre-existing USR-182 lint errors. ctrs `release-4a262b94` ships tar.xz and usr installs it, so ctrs can drop its zips from the next release. Remaining usr and buildlib fallbacks are tracked in STUF-203.
    - **ctrs:** release `772088ff` runs on all four hosts. Lisa cut over 22:51:13–22:51:30 UTC on 2026-12-05 (17 s): the script restarted stuff-caddy, stuff-dns, stuff-identity, stuff-store and stuff-tunnel, the six restart-policy containers came back, public endpoints answered 200 throughout, and all post-install checks passed with RESULT ok, including 60 starts under stress with 0 failures. m1-max (20:15 UTC, 27 s), Threadripper (20:50 UTC, stats-edge gap 16 s) and sentry (21:15–21:17 UTC) cut over earlier. Sentry's `check-disk` exited 1 (59 deleted inodes with zero dtime, bitmap and directory-count differences, no directory-entry damage); `repair-disk` exited 0 with nothing in lost+found, and the next `check-disk` exited 0. `~/.local/share/ctrs/data/vm/data.img.before-repair` stays on sentry for the owner to delete; the coordinator removes it only if sentry's free space drops under 60 GiB. Rollback copies: `/usr/local/libexec/ctrs.previous` (`29c194f`), `.02e67a18` and `.db14ef92` on the Linux hosts, `~/.local/share/ctrs/previous` (`29c194f`) on the Macs. Upgrade hazard: a data disk that already records an ext4 error boots read-only until `repair-disk` runs. ctrs #59 (`5f7a7cd1`) records `release-29c194f1` and `release-772088ff` as qualified in the macOS arm64, Linux amd64 and emulation cells; the Linux arm64 cell has no host. usr #77 (`dbd6caf7`) carries ctrs's OpenRC service with the CTRS-235 stop window (TERM/150/KILL/5, overridable), and `/etc/init.d/ctrs` was replaced on Threadripper and lisa without restarting the engine, so the window applies from the next stop. Fixes merged for the third release: #62 (`1c5b4cbc`) fixes the gateway hairpin under br_netfilter (CTRS-244) and the service stop windows (CTRS-235); #63 (`462284b1`) and #65 (`a14be0a9`) let a virtiofs directory without owner read be listed (CTRS-238; STUF-179's premise was wrong) and retry preload on HTTP 429; #64 (`8170b53b`) sends `Connection: close` on answers that end the connection (CTRS-245); #66 (`af195328`) removes Intel Mac host support; #68 (`e8fba1a9`) zero-fills fallocate and retries failed virtio-blk writes (CTRS-237). #63, #65 and #68 need a new guest kernel and initramfs. CTRS-247 (root on a virtiofs bind) and CTRS-248 stay open, bctl's `syscall_edges` expectations wait on CTRS-239, The third release, [`release-4a262b94`](https://github.com/joshuarli/ctrs/releases/tag/release-4a262b94b927e57da7f7b5b7a48a554fc6af72ed) (2026-12-09), ships these fixes, with its guest built from the same tree, and tar.xz assets, and usr `614ced20` pins its tar.xz assets. ctrs has not recorded its qualification or the hosts' cutover to it.
    - **Fleet images and builds:** `fix/musl-image-gaps` fixes the musl toolchain image source: `/usr/lib/libgcc_s.so` serves proc macros for every nightly rustup installs (STUF-169), `clang++` links the static libunwind and the image carries cmake (STUF-176) and bubblewrap (STUF-163). Candidates built natively on Threadripper (amd64 `f8b5b231…`) and m1-max (arm64 `d7a2153a…`) check smolith on `nightly-2026-09-15`, build laputa-systems/ccache with CMake, run a bwrap sandbox and pass `verify-static-elf`. The image is not republished, so `[image]` still pins `5f6f992e` and `deploy/musl-linux.Dockerfile` keeps its `c++` libunwind wrapper until a publication lane rolls the digest. zig-build #9 (`454f90f1`) builds producer `79a87118`'s recipe from the stuff Alpine repository, and its Build jobs pass on both Linux targets (STUF-170); llvm-prebuilt-musl main already installs from it. #294 (`5e682846`) builds the Graviola staticlibs in `docker/musl` with `-Zstaticlib-rename-internal-symbols` (STUF-162); consumers get it at the next digest roll. ctrs #67 (`f4764c76`) files CTRS-248: `buildx --load` fails after a long build on Threadripper with `no active session … context deadline exceeded`.
    - **Registry:** rooster 0.1.1 is the only mirror hold in `fleet/policy/mirror-holds.toml`: its upstream wheel RECORD uses hex digests, so validation stays strict. It has no fleet consumer. pygit2 is not held: it came from python-build's gitignored Serc scratch lockfile, has no fleet consumer, and no wheel is built for it. A `repomod deps mirror` dry run shows npm `@cloudflare/workers-types` 5.20261203.1 and `flatted` 3.6.1 missing on Stuff; the fix flow's mirror step publishes them.
    - **Parked branches:**
      - Stuff `feat/ci-snapshot-2` (`5f2a403c`, only `fleet/ci/v1/index.json`): `repomod ci check` exits 1 with 42 regressions driven by hosted-runner queueing during the campaign's PR volume. Stuff's queue p90 went from 0.6 to 139 min and the fleet default-branch TTG p90 from 350 to 1,643 s, so the snapshot is no valid before and after for the kache rollout; kache itself went from 104.2 to 83.3 min. Retake it when hosted queues are back to normal after the campaign's PR batches end. The collector defects it hit are STUF-191.
      - xsh `fix/prepared-cache-home` (`2c171603`): it adds a root assertion to the linux_priv PCI test beside an unwanted product change, and master `9bdfc7bbc` already fixed the defect. After the XSH release cut, take only the assertion.
      - xsh #70 (buildlib rollout) and xsh #72 (kache pins): held by the XSH release freeze. Retry after the release cut; #70 moves to buildlib 0.14.0.
      - xsh #73 (`fix/fixture-links`, PL6): `59399da6` makes the reference grammar share the parser's statement-start classification for `cd`, fixing the disagreement on `{ cd|i| i }`. The grammar regression suite and `soundness::mutants_get_ordinary_diagnostics` passed locally; land only after PR CI and the release freeze.
      - bt branch `build/mold-tar-xz` (`68908628`, no PR) moves bt's mold pin to the approved `mold-musl-3.0.0-967cac2` tar.xz release. The Actions billing block that held it is gone (its companion PRs bctl #20–#22, bt #9 and #10, obscura #4 and github-actions-report #5 were merged or closed on 2026-12-12), so it needs only a PR.
    - **Paused:** `laputa-systems/tm` is out of scope for fleet modernization. The fleet catalog marks it `IGNORE`.
  - **Next, after their prerequisites:**
    - A python-build release that ships the expat-parity CPython to consumers.
    - Refresh the small owned forks, worst drift first, once the CI P0 lanes settle; see [small tool and library forks](#small-tool-and-library-forks-keep-them-current).
    - Qualify ctrs `release-4a262b94` in its release-qualification cells, the macOS cells on m1-max, and record which hosts run it.
    - The next buildlib release with gh, then `[tools.gh]` in `fleet/policy/tools-lock.toml` and `TOOLS_LOCK_TOOLS`.
    - The `laputa-rustix` rollout through the existing fixer (lane fleetRoll): ish, play, tansu, diff-pretty, doas-rs, fastermod, fz, manganese, oxish, ptytest, ssh-build, turso, vault and xsh.
    - The final fleet release and a rerun of the combined fleet qualification. The cmake-build pin roll to `release-e1ea9105` (11 entries in 10 repositories still on `release-973009dec3f6`: ghostty, img, kache, bun-build, ffmpeg-build, zig-build, llvm-prebuilt-musl, python-build and Stuff's tools-lock and owned-tools lock; laputa's PKGBUILD pins an older prerelease) and the producer releases that bring the CPU floor flags into binaries wait for it.
- **Blocked.**
  - STUF-133, STUF-75, STUF-147, STUF-301 and STUF-302 still need the owner. See the [procedures](evidence/native-host-observation-20261205.md). The guest runs `db5c4ad01313`, which accepts only `X-OO-Ingress`, while main requires `X-Stuff-Ingress`, so `make deploy` from main now breaks tailnet publication.
  - **Owner decisions:** decision:STUF-186/seed, decision:STUF-186/publication, decision:STUF-301/collect, decision:STUF-302/watchdog and decision:STUF-302/instagram.
  - **Lane incidents, 2026-12-05:**
    - Lane pl5Standalone ran `docker ps -q | xargs -r docker rm -f` on m1-max and force-removed three running containers (48633f3ac804, cb2fcfcd4a81 and 0f86abadc8a9) that may have belonged to other lanes or sessions. No owner is identified. Lanes now touch only their own named containers.
    - Lane ctrs-wedge's shell helper sent commands to sentry's live engine at 15:55–15:58 UTC: it pulled public.ecr.aws alpine:3.22, re-tagged alpine:3.22 to the same image ID, ran two `--rm` containers and built wedgebox:latest. Nothing was stopped or reconfigured, and the coordinator removed wedgebox:latest.
    - Lane fnd10's first `gh pr create` defaulted to the upstream remote and opened [chemicalpeace/expat-parity#55](https://github.com/chemicalpeace/expat-parity/pull/55) at 19:26:44 UTC, on a repository outside the owner's organizations and without the owner's consent. The lane closed it 28 s later with no comments and reopened the change as laputa-systems/expat-parity #5, which merged. Lanes now pass `-R` with an owned repository.
  - **External:** FND5 waits on a Manganese Rust-side i18n consumer; Manganese's JS Intl already matches frozen Hydrogen through its retained engine's own ICU. STUF-91's bctl VM acceptance needs a smolvm runtime and a Chromium-built Hydrogen image. STUF-135: the first XSH release attempt failed on all three targets (Linux root-owned scratch, fixed in `9721cd94f`; the darwin test step lacks the Rustls Python its TLS fixture needs, and `ci.yml` has no macOS job). The release cut is now expected between 03:00 and 04:00 UTC on 2026-12-06, and xsh master stays frozen until then. The xsh PRs parked below merge after it.
- **Python and CMake producer pins.** python-build `release-eba18a204a0a33a6470be0469390eb7ff3583eeb` CPython: x86_64 musl `cd45df11…`, aarch64 musl `440a1906…`, aarch64 Darwin `1afacadb…`. owned-tools v9 index `sha256:17b15658eaa48a259182d74f7b3cef5269a3f706f88a29ac07ce511db32ede1e`. cmake-build archives: x86_64 `754720a0…`, aarch64 `d1e3d8dc…`. The full qualification record is in `git show 505ebb33:docs/roadmap.md`.
- **April Cargo.** Laputa #8 pins the Graviola Cargo component and curl companion for `nightly-2026-04-20` by blob digest from `fleet/cargo`.

## Campaign: Consumer-shaped forks and source minimization (approved 2026-12-17)

**State:** approved portfolio direction, not a blanket dispatch. The fast-CI
P0 (STUF-225), XSH qualification, Buildlib stabilization, Forge promotion, and named
owner holds take precedence. Work already underway may finish; new capacity
goes to CI first. Prefer cuts that directly reduce the measured critical path.
Do not open a second campaign in a repository for work already covered by its
roadmap. The owner specifically pauses SmolVM, libkrun and Turso specialization
pending a fresh decision; normal maintenance and existing consumer commitments
are unaffected. No automatic reactivation, experiment, source deletion, or
catalog onboarding of those three under this campaign.

### Doctrine and execution contract

The [Fleet Creed](charter.md), especially fewer and faster, applies to
upstream ownership. Own the smallest useful version of the product when its
consumer boundary is stable and sustained local development justifies the
upstream adaptation cost. Prefer a tracking fork or a narrow distribution
profile when upstream security/compatibility cadence matters more than the
maintenance saved by source deletion. A feature flag is not a source cut;
physical deletion is preferred in an intentionally diverged fork when the
feature is genuinely outside the product. Do not fork a general-purpose
library into a brittle list of today's call sites.

Use existing [tagging semantics](tagging.md): `fork-diverged` already
exists and implies maintained changes, not a permission or a new workflow
exemption. FX, Forge, Asterinas and Rustix are already tagged. Ghostty,
Hickory and Rustls are tracking forks today; change their catalog tags only
when substantial maintained divergence is accepted. Kache, Pi-build,
FFmpeg-build and Play are not catalogued as forks: apply the engineering
principle without relabeling them. oMLX and SmolVM are not active catalog
entries at the inspected revision; libkrun and curl have empty pending
entries. Do not silently onboard these projects or change portfolio standing.
Use a named consumer and the existing onboarding rules if it becomes needed.

One coordinator owns sequencing, shared interfaces and integration. Each
repository's existing roadmap and TODO own concrete work after dispatch;
this section supplies product boundaries, order and cross-repo gates, not
another tracker. Sync and check current heads, open PRs, `fleet ready` and
`fleet changes` before claiming. Pin the consumed revision as well as the
current fork tip (a tracking main may not be the product). Establish
executable consumer contracts and baseline once; use disjoint lanes for
independent deletions and verification, and one writer for shared interfaces,
manifests and lockfiles. Commit small tested slices using usr's conventional
commit convention. No new heartbeat, review bureaucracy, mandatory
manifest, bespoke benchmark harness or generalized feature matrix.

For each admitted slice:

1. Inventory actual direct/transitive consumer calls, features, CLI/ABI/wire
   contracts, release inputs, platform exceptions, config/storage compatibility
   and recovery. Search current source/locks and use the existing fleet
   dependency inventory; a missing inventory edge is not proof of non-use.
   Name any unresolved consumer; defer that cut, not the whole campaign.
2. Freeze a reproducible baseline at exact revisions, tools, targets and
   fixtures. Separate production LOC, tests, generated data, vendored sources,
   assets and scripts. Report dependency closure, build/test wall time and
   peak RSS, binary/archive footprint and CI critical-path p90 where available.
   Use isolated, matched cold/warm runs; distinguish queue time, runner minutes,
   cached artifacts and native execution. Large data or test deletion is not
   evidence of simpler runtime code.
3. Write or recover retained contracts before removing a surface. Remove
   implementation, dispatch branches, exclusive dependencies, build flags,
   release/package entries and exclusively retired tests together. Keep
   useful conformance, security, fuzzing, formal proofs, negative controls,
   independent references, regression fixtures and readable evidence. Move
   bulky reproducible evidence only with an immutable accessible provenance
   pointer; do not erase evidence. Preserve license and attribution.
4. Simplify the remaining interfaces, avoid a rewrite or speculative
   abstraction, and run the component tests plus real consumer canaries
   against the exact candidate. Unknown data, failures, skips and inaccessible
   hardware stay distinct. Use existing owned tools, Buildlib and XSH for
   first-party automation; do not port tooling scheduled for removal.
5. Compare retained behavior, resource cost and actual CI critical path.
   Correctness/security/recovery must not regress; investigate measured
   performance losses before promotion. No universal LOC target, mandatory
   deletion quota or binary-size claim. Stop when marginal removal costs more
   than it saves. Publish immutable artifacts through existing producer
   workflows, qualify before coherent consumer repins and keep known-good
   rollback. Native macOS is local/owner-assisted where required, not a new CI
   gate. Linux native x86-64 and aarch64 musl remain the floor unless a
   documented project-specific contract (kernel, Metal or GUI) says otherwise.

For diverged products, follow
[Forge's refresh procedure](https://github.com/laputa-systems/forge/blob/main/.agents/skills/forge-rebase/SKILL.md):
review exact upstream ranges, bring relevant implementation and regression
tests forward with SHA provenance, retain deliberate cuts, inspect net diff
and range-diff for a rebase candidate, do not graft omitted changes as
integrated, and never force-push main. Keep generic fixes upstreamable.
Add a repo-local refresh skill only when useful; reuse Forge's procedure
rather than create fleet machinery.

### Sequence and portfolio dispositions

| Slice | Disposition and owner | Dependency and completion |
| --- | --- | --- |
| SLIM-FX | Active direction; FX, usr, qwen4 | Existing FX campaign; sole native runtime and consumer qualification below. |
| SLIM-OMLX | Approved next candidate; qwen4/oMLX owner | Pin active integration branch; local Apple Silicon gates; no conflict with active inference work. |
| SLIM-KACHE | Active direction within FKC and CI4 | Finish shared-store/Forge qualification first; measured build/CI wins may proceed in P0. |
| SLIM-AST | Approved bounded cuts; Asterinas owner | Preserve XFS, native ARM64, Forge/Crabc and Laputa/bctl/ctrs gates; no critical-path diversion. |
| SLIM-RIX | Approved bounded platform cuts; Rustix owner | Align Crabc acceptance and actual feature graph; preserve raw+musl control. |
| SLIM-GHOSTTY | Pending replacement qualification; Ghostty owner | Native minimal Wayland and consumer proof before removing GTK; honor Laputa's parked graphics scope. |
| SLIM-DNS | Conditional maintenance slice; Hickory owner | Work on consumed release line; only named DNS consumer and crypto closure work. |
| SLIM-TLS | Conditional maintenance slice; Rustls owner | STUF-148 and verified consumer feature graph; no speculative TLS rewrite. |
| SLIM-CURL | Pending consumer/ownership proof; git-build owner | Use actual curl producer revision; build-profile cut first. Pending catalog entry is not an active fork. |
| SLIM-PI | Demand-driven; Pi-build and usr | No Pi retirement or SDK removal; qualify actual distribution improvement. |
| SLIM-MEDIA | Existing Play stabilization and FFmpeg-build maintenance | Finish RUST-8 and independent oracle; no new media optimization campaign. |
| SLIM-SMOLVM | `decision:STUF-293/specialization` | No dispatch. Existing Niceforge integration and CTRS comparison unaffected. |
| SLIM-KRUN | `decision:STUF-294/specialization` | No dispatch. Existing Niceforge integration unaffected. |
| SLIM-TURSO | `decision:STUF-295/specialization` | No dispatch. Existing embedded consumers, upstream/NAPI controls and maintenance unaffected. |

The following prescriptions are the approved planning boundary. Reference
trees are research evidence, not mandatory checkout pins; use actual
consumer pins and refreshed branch heads at implementation. Partial
observations are not deletion-reachability proofs.

### SLIM-FX — native coding agent

Reference [tree 53dab767](https://github.com/laputa-systems/fx/tree/53dab7679d0a6d265f330273d236e35eeda00f04)
(6,808 tracked files, 112.1 MB versus initial upstream 6,815/112.08 MB).
The existing fleet binary already excludes much of upstream at compile
time; source complexity remains. Retain interactive TUI (Pi-like footer,
Ctrl+G and replay tests), headless structured CLI, ACP, session v2
persistence/resume, compaction, native child profiles/worktrees, MCP, hooks,
skills, permission/cancellation, native tool composition, images/clipboard,
accounting and recovery. usr owns delegation and model/tier policy;
qwen4 independently needs native children and patch handoff.

- Establish offline contracts with usr bridge/installer/Code Mode and
  qwen4 config. Delete SDK/examples, NAPI/WASM/libfx entry points, JS host
  adapters, browser/npm packaging, unsupported platforms and exclusive tests.
- Collapse `src/core/gateway/provider_set.zig`, `src/core/config/model_provider.zig`,
  configured provider/auth/catalog code and `src/gateway/` to approved OpenCode
  Go, OpenRouter ZDR and loopback oMLX via Chat Completions/SSE. Preserve
  command auth/session affinity, env bearer, no-auth loopback, connection
  binding, routing constraints, model metadata, usage, cancellation and
  fail-closed permission review. Reject retired configurations explicitly;
  never silently reroute. Preserve any protocol-independent transport helpers.
- Delete upstream/fleet duality, string-neutralization hacks and unused
  protocol/provider branches. Temporarily accept the old fleet build flag
  as an alias if downstream needs it. Remove vendor web products, upgrades,
  title generation, autonomous warming (not prefix cache), hosted account/
  billing/feedback, mods and team features after retained contract checks.
- Keep formal and fuzz contracts for the surviving runtime, native render
  goldens and replay of actual provider-shaped events; delete exclusively
  retired suites and build inventory. Update FX charter and Forge-style
  refresh skill. Qualify exact CLI/ACP output, cache ledger, local-only
  oMLX, session resume, native worktree/concurrency, musl releases and
  native macOS use; no paid calls needed for offline implementation. Reconcile
  usr and qwen4 pins only after immutable release acceptance. Do not retire Pi.

### SLIM-OMLX — local inference server

Reference the actual qwen4 pin
[d476a3ab](https://github.com/laputa-systems/omlx/tree/d476a3ab85904461777f78ad92d289ea9ae9f8dd)
on `qwen4-integration`, not merely the tracking main
[020e17c5](https://github.com/laputa-systems/omlx/tree/020e17c5b327fd263f30bf9251e6922b940ae366).
The consumed tree includes 64.83 MB of eval data/code, 24.32 MB of apps and
8.29 MB of admin code; these are candidate surfaces, not proven removable
production LOC. qwen4 setup, serve, status, lock/attestation and fixtures
are the authoritative local consumer.

- First isolate the headless entry point and preserve `serve`, models and
  settings files, endpoint health/model/status probes, model acquisition,
  native kernel build/ABI attestation, model lifecycle and operational
  metrics. Keep the current MLX/nanobind pin and Python runtime; XSH policy
  is not an instruction to rewrite the MLX inference engine.
- Remove SwiftUI app and browser UI, frontend assets, app packaging and
  UI-only admin handlers/deps. Keep any headless management endpoint actually
  consumed. Remove independent cluster orchestration and hosted/search
  products. Trim general eval runners/data only after preserving qwen4
  benchmark fixtures, calibration data and exact independent correctness
  controls.
- Preserve text inference, tokenizer/chat templates, structured outputs and
  tool parsing, reasoning preservation, batching, cache identity and SSD/PLE
  offload, MTP/DFlash, speculative decoding and Metal kernels. Remove audio,
  embeddings, image generation, unused APIs and model-family patches only
  after import/feature closure checks; keep any vision or adapter support
  required by real named consumers. Don't hardcode Qwen4 or discard shared
  MLX patches. Check native extension build inputs, no new dependency or
  unconditional import of a removed modality.
- Qualify qwen4 setup/serve/stop/status and rollback, exact request/response
  semantics, concurrent parent+2 children, context and cache tests, and
  isolated cold/warm TTFT, prefill/decode, cache hit, peak memory, swap and
  output correctness against the pinned runtime. Preserve 128K everyday
  config and owner-opt-in longer contexts; recheck 192K/256K only where
  host capacity permits. No claim of live speedup from offline tests.
  Keep normal upstream tracking as a donor/reference; deliberate divergence
  on the consumed product branch is justified only by measured maintenance
  reduction and the above gates.

### SLIM-KACHE — one shared compilation cache

Reference [5d5a7080](https://github.com/joshuarli/kache/tree/5d5a7080df3cc6319d52948583091343aec5e081).
Current platform trimming already removed Windows daemon transport and
unsupported platform arms; do not repeat. Retain Rust/Cargo/Forge and C/C++
(including Chromium), content-addressed store, daemon/wrapper protocol,
concurrent processes, local/shared semantics, build-directory GC and
integrity/recovery. Kache owns reuse, not compiler or Buildlib release state.

- Use FKC-00..04 in [Kache's roadmap](https://github.com/joshuarli/kache/blob/main/docs/roadmap.md#campaign-forge-cache-consolidation)
  to converge compatible store/key/lookup/eviction paths. Retain explicit
  uncached control and rollback; remove displaced paths only after output,
  invalidation and live-store migration proof. No gratuitous rekeying.
- Inventory workspace crate and wrapper/client/daemon boundaries; collapse
  proven duplicate execution or needless crate crossings, not crate count
  for its own sake. Retain transport and store separation where isolation,
  independent tests or shared clients benefit. Remove legacy formats only
  after deployed stores are migrated or safely refused.
- The 16.4 MB `campaigns/` evidence is not runtime bloat. Preserve raw
  accepted evidence, immutable references and reproducible oracles; retire
  only superseded harnesses and regenerable duplicate artifacts. Keep paused
  MBX/GC work paused: Kache's TODO still calls KACH-96 (beat mbx 2.0) an immediate P1, and it waits under this pause. Reuse CI4 for critical-path wins. Correctness defects come before consolidation: KACH-92, KACH-94 and KACH-95 (cache bypass and macOS wrapper hangs) have a lane as of 2026-12-18.
- Gates: real clean/warm/changed Cargo and strict Forge, Clang/GCC and
  Chromium C/C++ samples; artifact agreement and key under-invalidation
  controls, failed/partial output, concurrent worktree and GC cases, store
  corruption/recovery, actual restore/save and p90. Compare build overhead
  and runner minutes with matched compiler identities. No false cache hits
  for speed. Publish through existing release automation.

### SLIM-AST — bounded Asterinas kernel/platform specialization

Reference [d7237b01](https://github.com/laputa-systems/asterinas/tree/d7237b01bc8532d2c4c003c2c8697563a1b18a45).
Asterinas owns Linux-compatible kernel guarantees, not the Laputa distro.
Current OSDK and kernel target x86-64, RISC-V and LoongArch; AArch64 is
an existing future/active consumer path, not an already qualified replacement.

- Preserve x86-64 and active ARM64 work; remove RISC-V/LoongArch target
  code, OSTD paths, boot/SDK scripts and architecture-only fixtures only
  once shared code and active qualification branches are reconciled. Keep
  reference Linux and independent QEMU controls. Start with build/platform
  inventory and disjoint distro/documentation cut, not a broad kernel rewrite.
- Retire upstream NixOS distribution if no boot/test fixture depends on it;
  keep Laputa-owned image/install/recovery and required guest initramfs.
  Simplify OSDK to retained build/boot/debug/kernel-test tasks as Buildlib,
  owned Forge and image inputs qualify. Keep toolchain/linker/ELF support
  required for real consumers and exact fallback/reference identities.
- Narrow unused device backends only against explicit KVM/QEMU, VZ,
  physical reference hardware and graphics contracts. Keep Linux syscall,
  namespace, seccomp, IPC, memory, network, VFS and durability behavior
  demanded by substantially unmodified ctrs/bctl/Chromium/Laputa workloads.
  Don't remove ABI just because current traces miss it. Keep safe-kernel/
  OSTD unsafe boundary. No security policy or recovery weakening.
- The Asterinas fork retired its ext4 implementation. Its XFS writer remains
  experimental. Keep ext2 as a temporary boot fixture through XF-15. Preserve
  Linux reference kernels that mount that fixture through ext4, along with
  installer, repair and rollback support for existing generations. Require
  crash replay, reflink and image migration proof before retiring those paths.
- Acceptance: existing kernel tests, Linux differential syscall/cgroup/
  namespace and isolation gates, native x86-64 boot and ARM64 when supported,
  storage fault/recovery, pinned Forge/Crabc XSH and isolated Laputa
  rebuild/stage/confirm/rollback; real ctrs/bctl workloads. Compare boot
  and working-set/build cost. No delay to critical-path Forge or storage
  qualification solely for cleanup.

### SLIM-RIX — Rustix platform/ABI reduction

Reference [ed6a0160](https://github.com/laputa-systems/rustix/tree/ed6a0160b17de17834eaf78ef637f8b401a66a6b).
Retain the typed public API and feature names needed across the fleet;
not merely XSH's current calls. Inventory exact enabled features including
transitive packages, tests and standalone consumers before narrowing.
Preserve Linux x86-64/aarch64 and macOS arm64; remove other OS/arch cfgs,
target dependencies, CI legs and exclusive implementations where no
supported consumer/interop test needs them. Start with leaf platform cfgs
then simplify common backend dispatch; do not replace typed ownership.
Follow [Rustix's Crabc contract](https://github.com/laputa-systems/rustix/blob/main/AGENTS.md#xsh-and-crabc):
use existing libc backend and Crabc sysroot rather than create a new
backend. Keep published defaults and raw+musl, libc+musl, libc+Crabc
differential controls through native qualification. Verify errno, layout,
flags, descriptor lifetimes, filesystem semantics, process/thread/signal,
network/poll and time contracts on both Linux architectures and native
Darwin. Run all enabled-feature suites and real XSH, e, tinyland and other
identified consumers; account for existing APFS-vs-ext4 failures rather
than weaken tests. Only remove a backend after supported consumers and
rollback no longer need it.

### SLIM-GHOSTTY — native macOS and minimal Wayland

Reference [d813fb2d](https://github.com/joshuarli/ghostty/tree/d813fb2d146b5da9ebdbd43f44099ba1794fa1f3).
The [software Wayland profile](https://github.com/joshuarli/ghostty/blob/master/docs/SOFTWARE-WAYLAND.md)
exists, but Laputa explicitly parks Ghostty graphics qualification.
Preserve the existing GTK reference and current roadmap prohibition on
removing it until replacement acceptance and owner scope are reconciled.
Product boundary: native macOS arm64 app, Linux minimal Wayland for
Laputa (software path and any qualified accelerated path), terminal
core/VT and native libghostty-vt for real embedders. Audit WASM and C ABI
consumers before any cut.

- After minimal Wayland native input/clipboard, resize, IME, font shaping,
  rendering, selection, keyboard, PTY/job control and release qualification,
  delete GTK/Adwaita/X11 and unused desktop-specific integration from the
  product. Preserve current required keyboard sound/mute, accessibility and
  config behavior where applicable; don't silently regress usability.
- Remove FreeBSD/Intel Mac and other unsupported packaging/build surfaces
  where exclusive; simplify build/renderer dispatch, not terminal core
  semantics. Keep fonts, fallback/shaping, terminal conformance corpus and
  golden grids; cut large screenshots/examples only if regenerable.
- Qualify native macOS app, Linux x86-64/arm64 where supported, Tinyland/
  Laputa real desktop and libghostty-vt consumers, byte-exact terminal
  behavior, paste/resize/Unicode/IME, dependency closure (GTK/X11 absent),
  startup/RSS and render performance. Native macOS proof uses existing
  Niceforge/owner capacity, not a new required CI gate. Do not reopen
  Laputa graphics work automatically.

### SLIM-DNS — Hickory consumer release, not upstream main

The fleet consumes `release/laputa-0.26` (v0.26.3 owned packages), while
main tracks upstream. Preserve published `laputa-hickory-{proto,net,resolver}`
names/versions and release provenance. Inventory XSH/ctrs/Smolith and
other real transport and feature users. If server/bin/metrics/systemd
products are independent of retained libraries, remove from the owned
release workspace, not upstream main. Simplify optional runtimes and
transport/crypto variants only when proven unused; retain UDP/TCP fallback,
EDNS, IPv4/IPv6, DNSSEC/negative caching, encrypted DNS where required,
timeouts, cancellation, host/container/VPN policy and malformed-input
bounds. Don't assume one DNS query path covers the resolver. Keep BIND/
unbound independent peers, conformance and fuzzing even when they link a
different crypto provider. Qualify exact resolver packages, native targets,
Smolith async-io integration without unintended Tokio/crypto linkage,
container routing and real HTTP clients; maintain upstream security
updates. This is bounded consumer maintenance, not a wholesale DNS rewrite.

### SLIM-TLS — Rustls/Graviola delivery

Reference [fafba0d3](https://github.com/laputa-systems/rustls/tree/fafba0d353179aee2cc814533014c99ab13f8ee8).
Do not confuse tracking main with consumed Rustls 0.23 lines and
Manganese's pinned 0.24-dev fork revision `9ab29597`.
Use STUF-148 and existing crypto provenance/closure work. Resolve actual
Rustls/Graviola/webpki API/feature/provider dependencies for XSH, Smolith,
Manganese, git-build/CMake, Node/Python and other identified consumers.
Keep TLS 1.2/1.3 and ALPN, certificate/path validation, roots, client and
server/mTLS, resumption, QUIC interfaces and algorithms where required;
do not weaken verification or narrow protocol security based on today's
network traces. First remove unwanted crypto backends from shipped closure
with typed provider selection and static symbol/feature proof. Physically
trim exclusively unused provider packages/examples/distribution only in a
maintained release line if this pays; preserve independent AWS-LC/ring/
OpenSSL peers as test controls outside shipped artifacts, Bogo/fuzz,
certificates, interoperability and security vectors. Keep tracking main
available for security merges. Qualify real consumer handshakes, malformed
and invalid-cert rejection, resumption and link/ABI closure on supported
targets, including independent interop peers. No separate cryptography
implementation or blanket removal of upstream TLS features.

### SLIM-CURL — actual owned transfer closure

Reference [f2f00771](https://github.com/laputa-systems/curl/tree/f2f00771e0b555da635753b18d7cf130ae0dff76);
curl is a pending catalog entry, and git-build uses static libcurl with
rustls-ffi/Graviola. Verify the source archive/commit and consumers
(git-build, possible owned tools/CMake and other packages) rather than
assume this checkout is the shipped dependency. First shrink the build
configuration: one approved TLS provider and required HTTP(S) protocols/
features; keep proxy/CONNECT, auth, redirects, certificates, compression,
streaming, cancellation and Git smart HTTP semantics. Retain HTTP/2 or
other protocols if required by real consumers; don't equate fleet's own
HTTP server protocol preferences with Git/Internet compatibility. Delete
unsupported OS/backend/protocol code only on a proven consumer-owned line
if feature flags alone do not suffice. Preserve public libcurl ABI,
symbol/version behavior and test peer coverage, including failure paths,
against upstream reference. Qualify static link/crypto provenance,
clone/fetch/push/auth/proxy/TLS error cases, native targets and real named
consumers. No catalog onboarding or standalone libcurl fork project
until that ownership benefit is demonstrated.

### SLIM-PI — consumer-driven distribution only

[Pi-build roadmap](https://github.com/joshuarli/pi-build/blob/main/docs/roadmap.md)
is maintenance/demand-driven. It already ships a reduced distribution
profile; upstream snapshots under `sources/` (117 MB at
[d39f0ad2](https://github.com/joshuarli/pi-build/tree/d39f0ad2025140452d92d5f0c099979cb67cc82d))
are provenance, not all executed code. Keep interactive CLI, SDK and
extensions used by usr, direct-API launchers, pi-subagents, Code Mode and
actual provider routing (OpenCode Go needs Anthropic, Google and OpenAI
protocol adapters; FX's one-protocol boundary cannot be copied blindly).
Preserve resume, hooks, tools, model/effort restrictions and credentials.
Remove unused provider packages, distribution assets and duplicate lock/
build machinery only against current usr policy and test invocations.
Do not rewrite Pi or retire it, drop SDK extensions, or delete locked
upstream snapshots without reproducible exact acquisition and rollback.
Qualify scratch-home install, three native artifacts, interactive and
headless SDK/extension consumers, model-scope denial and Code Mode,
reproducibility and measured installed closure. No independent runtime
campaign; only actual consumer or CI benefit justifies a slice.

### SLIM-MEDIA — finish existing replacement, don't trim the oracle

[Play roadmap](https://github.com/joshuarli/play/blob/main/docs/roadmap.md)
records production Rust demux/decode on macOS and RUST-8 Linux VA-API
still needing hardware. FFmpeg survives as test-only oracle in Play;
removal of `vendor/ffmpeg` follows Linux qualification, not a new
source-minimization campaign. Finish that gate and native x86/Forge
validation; preserve independent frozen Deckard/FFmpeg reference outside
candidate tree and its reproducible source/fixture identities. Trim
retired paths and exclusive dependencies after equivalence, keeping
decode corpus, seek/timestamp/color/audio/video sync, hardware fallback,
malformed input and codec/container interoperability. Retain needed
software and native hardware paths; no new SIMD/perf campaign outside
current Forge direction.

[FFmpeg-build](https://github.com/laputa-systems/ffmpeg-build/blob/main/docs/roadmap.md)
separately serves usr, Toolbox, Stuff owned-tools image and any remaining
Play release/oracle consumers. Its maintenance-only decision stands.
Inventory actual CLI commands, codecs/filters/formats and API consumers,
including yt's external FFmpeg where applicable; only remove unused
shipped components with an executable consumer case and security/
reproducibility evidence. Preserve existing release profile and reference
until replacement is qualified. FFB-2 Chromium shared-profile research
is not reopened by this campaign. Do not confuse Play removing its
production dependency with the fleet no longer needing FFmpeg.

### Paused candidates — plans retained, no implementation

**SLIM-SMOLVM (`decision:STUF-293/specialization`).**
Reference [5d7b110a](https://github.com/laputa-systems/smolvm/tree/5d7b110ab2a2d994a602f05ab547d113a73e72fb).
Niceforge consumes a dedicated `feat/macos-arm64` line, not necessarily
main. Only reopen if Niceforge/CTRS selects sustained ownership and the
headless runtime is a demonstrated bottleneck. Keep actual KVM host/
guest execution, OCI import, rootfs/checkpoint/freeze/recovery, isolation,
networking, resource limits and runner teardown; HVF only for named
supported Linux guests, not macOS guest provisioning (Niceforge owns VZ).
Candidate cuts: Windows/WHP, CUDA shim/guest/codegen/NVML families,
unused GPU and S3FS products, standalone packaging, CLI surfaces and
vendor code only after consumer reachability. Preserve credential
boundaries and network policy; don't remove required runner snapshot
semantics. Keep upstream Smol Studio/SmolVM stock benchmark arm frozen
for fair CTRS comparison. Reopen only with exact consumed branch, proof of
need, native KVM runner jobs and lifecycle/recovery controls, then static
musl and real CI workload qualification.

**SLIM-KRUN (`decision:STUF-294/specialization`).**
Reference [e09efbd9](https://github.com/laputa-systems/libkrun/tree/e09efbd909d0f9ef93863ee9ce23697f8a6a5e98).
Niceforge has a `niceforge/native` consumer branch. If reopened, coordinate
as one VMM/SmolVM boundary with one writer per shared ABI; keep KVM/HVF
only where real consumers require them, stable C API, guest init and
firmware, virtio block/net/fs/vsock, memory/interrupt and resource
lifecycle, isolation and teardown. Candidate cuts: Windows/WHP, AWS
Nitro, SEV/TDX and unused GPU/display/input/vhost devices after hardware
and downstream checks. The 105 MB examples footprint is largely assets,
not proof of runtime complexity. Keep guest fixtures and independent
VM/host controls; preserve baseline source. Gates: real Niceforge native
KVM runner with nested workloads, static linkage and firmware provenance,
failure/kill/restart and leak/isolation checks; native HVF where retained.
No ownership or dispatch until an explicit decision; maintenance fixes to
the existing runtime are unaffected.

**SLIM-TURSO (`decision:STUF-295/specialization`).**
Reference [1e8dd67e](https://github.com/laputa-systems/turso/tree/1e8dd67ee5e0b9a750568c777d6ef25f065072c3).
The default tree has 12.78 MB PostgreSQL subtree and 7.77 MB bindings
among 88 MB tracked. Manganese vendors Turso; the fleet explicitly retains
an upstream NAPI matrix/control. Don't assume all consumers are embedded
Rust or the current main is Manganese's donor. On explicit reopen, pin
the actual vendor revision and every consumer API/feature/ABI, then
consider retaining SQLite core, Rust API, necessary CLI/bindings and
extensions while removing independent PostgreSQL server/dialect, cloud
sync/serverless, unused SDK/bindings and packaging. Keep the NAPI control
outside a narrowed product if independent, and any binding needed by
actual users. No changes to SQL semantics, durability, concurrency,
on-disk/sidecar compatibility or file-format support merely to remove
code. Preserve SQLite differential corpus, SQL fuzzers, concurrent/crash
simulators, corruption and recovery tests; verify existing data read/
write, migrations and real Manganese/database consumers against an
independent pinned SQLite oracle, native builds and measured workload
latency. No dispatch, reclassification or repin now.

### Small tool and library forks: keep them current

Most fleet forks sit outside the slices above: tracking forks such as rg,
mold, ast-grep, syncthing, ccache, gh and cargo-mutants, and lightly diverged
ones such as fd, jaq and rage. They get no minimization slice. Their cost is
drift from upstream, which accumulates security and compatibility fixes the
fleet's installed tools miss. `fleet/upgrades.toml` declares each one's
tracking strategy, so the gap is running refreshes, not policy. Refresh them
by the [upstream sync](upgrades.md#upstream-sync) procedure, worst drift first,
as maintenance slices that run upstream and local tests; a fork that needs a
deliberate cut moves into a slice above first.

| Fork | Strategy | Behind upstream, 2026-12-18 | Merge base |
| --- | --- | --- | --- |
| rage | merge, diverged | 67 | 2026-07-14 |
| fd | merge, diverged | 99 | 2026-10-24 |
| rg | merge | 83 | 2026-10-23 |
| mold | merge | 81 | 2026-10-11 |
| jaq | merge, diverged | 69 | 2026-11-19 |
| ast-grep | merge | 62 | 2026-11-24 |
| syncthing | merge | 30 | 2026-11-02 |
| ccache | merge | 26 | 2026-11-22 |

### Non-goals and stop conditions

Chromium-build, Node-build, Zig-build, CPython and other general-purpose
producer distributions keep their present ownership and compatibility
contracts, maintenance/owner holds and approved crypto/build work. Prefer
owned acquisition, profiles, and narrow patches over a private browser,
compiler or language dialect. Forge is the established successful
precedent; preserve its existing trimmed platform floor, refresh skill,
strict codegen/no-fallback qualification and critical path, not a new
deletion campaign. Graviola, webpki and compression/format libraries
retain algorithms, interoperability, architecture acceleration and
security verification; trim unused delivery features only with named
consumers. Small forks default to tracking, demand-driven fixes and regular upstream refreshes (above).
Do not turn this campaign into a fleet-wide LOC mandate, generic rewrite,
new enforcement subsystem, or automatic work on paused repos.

## Campaign: Consolidation around XSH (approved 2026-12-17)

### Goal and state

Make XSH the fleet's sole first-party systems scripting, automation and
workflow orchestration language, stable and proved through sustained
dogfooding. This is not a maintenance-only phase: it
completes the transition to XSH that is already under way. Stuff exercises XSH
as an engineering automation language, Laputa exercises it as a systems
language, and Forge and Crabc exercise the foundations beneath it.

Open TODO tickets on 2026-12-17:

| Repository | P1 | P2 | P3 | P4 | Total |
| --- | --- | --- | --- | --- | --- |
| Stuff | 4 | 10 | 19 | 1 | 34 |
| XSH | 1 | 26 | 42 | 38 | 107 |
| Laputa | 0 | 6 | 20 | 1 | 27 |

Stuff's backlog is a finite cleanup, mostly residue of earlier migrations.
XSH's backlog holds correctness, runtime semantics, type checking, liveness,
performance and verification defects, which must be settled before the fleet
depends on XSH further.

### Sequence

This is the order of primary investment, not a serialization barrier.
Consumer-discovered XSH fixes and serious Laputa defects proceed immediately.

1. **Stuff: close out the backlog.** Resolve 85–95% of it rather than insist on
   zero. Priorities:

   | Ticket | Disposition |
   | --- | --- |
   | [STUF-75](https://github.com/laputa-systems/stuff/issues/377): backup and restore proof | Prioritize operational integrity |
   | STUF-194: Stuff guest killed by earlyoom | Done 2026-12-17: earlyoom avoids `^qemu-system-`. On 2026-12-20 at 15:58 UTC the ctrs engine took SIGTERM during a VM benchmark load spike (load 47), most likely from earlyoom, which then picked the next-largest process. Every container stopped with it, so the registries answered 530 and the Stats edge was down for 13 minutes until `rc-service ctrs restart`. earlyoom now avoids `^(qemu-system-\|ctrs$)`; the previous file is `/etc/conf.d/earlyoom.pre-avoid-ctrs`. VM benchmark lanes keep MemAvailable above 25% On 2026-12-20 the host gained kernel-enforced admission ([host resource admission](vm-foundation.md#host-resource-admission); usr #265, niceforge #25, buildlib #136): experimental work runs in a 24G `/sys/fs/cgroup/experimental` budget, and production keeps memory.min and memory.low floors. A leaf hog was OOM-killed inside its budget with production untouched. Login sessions remain unbudgeted |
   | STUF-148: OpenSSL elimination | Continue the strategic campaign. Owner, 2026-12-20: qualify pyca's verified-garbage and its Rustls provider against Graviola (performance, static musl, conformance, proofs). Graviola stays the provider until that evidence warrants a change; current Node and CPython work does not wait for it. First result, [graviola #26](https://github.com/laputa-systems/graviola/pull/26) (draft research record), **experiment further**: on x86_64 musl, verified-garbage 0.1.1 passes 13 Wycheproof/KAT groups and 32 cross-provider TLS 1.2/1.3 handshakes, builds static-PIE binaries 1.7x larger than Graviola's, and was faster on 18 of 19 benchmarks on a busy host (HMAC-SHA256 tied, Graviola 0.4% ahead). Still open: quiet-host benchmarks, an independent Lean proof check, sign-off on the timing assumptions (AMD, VSHA512*, no Spectre model), review of the unverified Rust glue, and the arm64-musl and macOS gates. For OpenSSL removal it would replace RustCrypto KDFs (PBKDF2, scrypt, HKDF, Argon2), AES-CBC and MD5/SHA-1, but has no X.509, key encodings, C ABI or RNG; Node main still links OpenSSL and python-build main is already free of it. Owner steering after the first result (2026-12-20): continue, with no architectural commitment until the remaining gates pass. P0: reproduce the Lean proofs on a pinned toolchain, and review the unverified Rust glue (about 28,600 lines, 340 `unsafe` blocks) and the constant-time assumptions, particularly on AMD and Apple Silicon. P1: native Threadripper and M1 Max qualification with controlled benchmarks; whether removing unused algorithms shrinks the binary; and a map of Node-build's remaining OpenSSL uses against verified-garbage's coverage. P2: whether Graviola can adopt individual verified primitives without replacing its provider. Selective adoption is a live alternative to replacing the whole provider. Other OpenSSL elimination work keeps moving independently Second round (2026-12-20, [graviola #26](https://github.com/laputa-systems/graviola/pull/26) §10):
- **Lean proofs:** reproduced on a pinned Lean 4.36.0 with no Mathlib cache. `lake build` passed, the emission check passed, and all 5,548 regenerated asm sources match the shipped crates byte for byte.
- **Glue review:** no memory-safety bug. The proofs rest on about 320 unchecked call-site preconditions. Three minor upstream defects (an AVX512F detection gap, DOITM ignored, a stack-residue doc contradiction) are not reported upstream, because that needs owner consent.
- **Timing basis:** vendor gaps remain (`VSHA512*`, AMD Zen, GoFetch, Spectre), and each needs a sign-off or a forced-off path.
- **Node-build:** VG does not shorten Node-build's path (X.509, key encodings, TLS context and RNG keep OpenSSL there), and that path is now paused (owner, 2026-12-21).
- **Owner steering, 2026-12-21:** Graviola stays the production baseline; VG qualification is driven only by the long-lived stack (Graviola, XSH, Laputa, Crabc, Smolith, SSH-build, Forge). P0 native qualification: Threadripper, M1 Max and Linux arm64 conformance, controlled benchmarks and per-platform timing assumptions. P0 verification boundary: executable checks of the Rust-to-assembly preconditions and memory safety, plus an Aeneas feasibility spike. P1 selective adoption behind Graviola's existing APIs, starting with P-384 and ChaCha20-Poly1305 once controlled measurements confirm their lead (busy-host ratios: P-384 sign 9.35x, verify 4.73x, ECDH 2.43x; ChaCha20-Poly1305 3.13x). P1 footprint: keep exactly the algorithms and CPU dispatch paths those consumers need; measure binary size, compile cost and runtime. P2 consumer rollout of each adopted primitive through real XSH and Laputa workloads. No general abstraction layer or new permanent crypto framework unless demonstrated necessary. Progress 2026-12-21: verification boundary in [graviola #29](https://github.com/laputa-systems/graviola/pull/29) (draft): a checking shim enforces 2,433 of VG 0.1.1's 2,787 dispatcher preconditions (all memory, overlap, stack and table rules) and found no violation over 62.9M calls from VG's own suites (398 of 404 dispatchers reached), with Miri and guard-page negative controls; the 326 unchecked rules are cross-call state, randomness and scratch hygiene. Aeneas spike proved `ChaCha20Poly1305::decrypt` meets the scalar precondition, but only on a patched copy: Aeneas cannot translate raw pointers and has no memory model, so it cannot state 77% of the rules. Decision: no Aeneas investment until it has a memory model; the shim covers the scalar rules. Selective adoption in [graviola #28](https://github.com/laputa-systems/graviola/pull/28) (draft): the MXCSR panic is fixed by restoring default floating-point control around VG calls, with regression tests under seven caller states; workspace tests pass with VG on x86_64 and on native arm64 Linux (m1-max container). Before any default change: timing and security sign-off of the glue, and a decision on the over-length seal panic. |
- **Owner steering, 2026-12-21 (evening):** move selective VG from research to production qualification without widening scope. P0 before any default-backend change: BTI/IBT landing pads and kept GNU property notes, one CPU-feature control semantics for both backends, no test-only dispatch control reachable through Cargo feature unification, assembly provenance as a repeatable gate, ctgrind coverage of ChaCha20-Poly1305 keys (the current harness never marks them secret), and the arm64 boundary checker. Keep the P-384 fault checks (about 14% ECDH latency on M1). Consumer qualification runs now as non-release experiments in XSH and Laputa, and first measures how often real fleet workloads negotiate P-384 and ChaCha20-Poly1305 (SSH's chacha20-poly1305@openssh.com is the likely main user). The #30 over-length fix propagates to consumer-pinned branches without VG. Uncontended benchmarks wait for a quiet host. Aeneas, new algorithms, whole-provider replacement, OpenSSL-free Node and macOS stay parked; upstream reports wait for consent. Progress 2026-12-21: #30 is on every consumer-pinned branch (manganese, python-build, git-build, ssh-build, vpn, cmake-build, laputa, apk-tools, libssh2); no consumer reached it (TLS records ≤16 KiB, SSH packets ≤64 KiB). Workload measurement: 20 real fleet TLS handshakes all negotiated AES-128-GCM (15 with X25519MLKEM768); ChaCha20-Poly1305 carried 0 bytes and P-384 key exchange never occurred, so P-384 appears only as ECDSA chain verification (1–3 per handshake). The fleet-level benefit of adopting VG is therefore small; that bears on whether P1 adoption is worth its cost. Hardening and verification gates are in [graviola #31](https://github.com/laputa-systems/graviola/pull/31) (draft, `admin/vg-qualify`): stock VG fails the landing-pad gate (109 x86-64 and 51 aarch64 naked entries without `endbr64`/`bti c`, 23 and 6 of them reached through dispatch pointers), so the feature stays off until VG emits pads or the consumer patches them; the gates also found that `GRAVIOLA_CPU_DISABLE_avx` was ignored (fixed).
   | STUF-168: container compile caching | Finish qualification |
   | STUF-222: dynamic-musl exceptions | Resolve each one explicitly |
   | [STUF-223](https://github.com/laputa-systems/stuff/issues/455): Python retirement | Its own campaign, step 2 |

   Do not improve Python machinery that is about to be deleted. STUF-210,
   STUF-205 and the Python-only parts of the repomod fixer, benchmark and
   mutation-testing backlog fold into step 2. Re-evaluate tickets inherited from
   paused projects, and close an obsolete one with its rationale instead of
   implementing it to shrink the count.
2. **XSH-native fleet automation.** Four tracks of one campaign; see
   [Campaign: XSH-native fleet](#campaign-xsh-native-fleet-approved-2026-12-17).
   The Python track is a decisive cutover: port the remaining fleet and repomod
   rules, fixers, scripts, benchmarks and tests. Establish parity on real fleet
   repositories. Fix XSH defects in XSH rather than adding consumer workarounds.
   Delete the Python implementations, compatibility dispatch, redundant fixtures
   and obsolete dependencies, and enforce the boundary with an executable fleet
   contract. Python stays allowed as a third-party build or application
   dependency where it is genuinely required. It stops being a first-party fleet
   implementation language.
3. **XSH evolves continuously.** Deliver correctness fixes as they qualify.
   Compare runtime and compiler optimizations with the reference and measure
   performance on real workloads. Exercise additive APIs through real consumers.
   Language proposals can start without an immediate blocker. Compatible changes
   need an RFC, formal semantics and qualification. Breaking changes also need
   explicit owner approval and a tested fleet migration.

   [Lab](https://github.com/joshuarli/lab/blob/master/docs/roadmap.md#breakthrough-research)
   can explore several generations ahead, including self-hosting and radical
   error and control semantics. Require independent qualification before
   promoting an experiment through XSH's existing checks.
4. **Laputa: the fleet's system-level acceptance test.** Make these reliable and
   reproducible: bootstrap and self-hosting; package build, installation,
   upgrade and recovery; trust, signing and artifact verification; process
   supervision and device management; backup, restore and failure recovery; and
   resource use and performance under real system workloads. A real operating
   system exercising the language, compiler, libc, cryptography and build
   machinery together is worth more than each project passing synthetic
   benchmarks alone.

### XSH stabilization checkpoint

XSH closed this campaign on 2026-12-25. Both Linux architectures passed
release tests for `36d6927d6`. On the published x86-64 binaries, Stuff,
Buildlib and Laputa recorded 3,548 passes, no failures and seven infrastructure
skips in Laputa. [XSH records the consumer revisions and platform decisions](https://github.com/laputa-systems/xsh/blob/master/docs/roadmap.md#stabilization-results).

Follow [XSH’s iteration rules](https://github.com/laputa-systems/xsh/blob/master/AGENTS.md#commands-and-invariants):
focused checks during development, green Test and Lint on the exact integration
candidate, and benchmarks for performance changes. Follow
[XSH’s release policy](https://github.com/laputa-systems/xsh/blob/master/docs/RELENG.md#publish-a-release)
for publication; a merge is not consumer acceptance or a consumer pin change.


### Investment posture

| Project | Posture |
| --- | --- |
| Stuff | Immediate backlog burndown and migration |
| XSH | Primary engineering focus |
| Laputa | Primary system integration and dogfooding |
| Forge | Critical path: continue qualification and adoption |
| Crabc | Continue toward reliable XSH integration |
| Buildlib | Demand-driven improvements and stabilization |
| Kache | Prove adoption in real build workloads |
| OpenSSL replacement | Continue the authorized strategic campaign |
| Asterinas | Bounded work supporting Laputa |
| ZXSH | Continue bounded existing work without widening scope |
| node-build, zig-build | Paused for discretionary development |
| Other applications | Maintenance and demonstrated consumer needs |

Prioritize Forge and Crabc work that XSH consumes.

### Capacity

Illustrative split while consolidating: XSH engineering 40%, Stuff and
fleet migrations 25%, Laputa stabilization 20%, supporting foundations 15%.
The percentages are guidance, not lane limits: the coordinator allocates work
by dependencies and available resources (owner, 2026-12-17). Move Stuff's share
to XSH and Laputa as its backlog retires. Send the backlog,
migrations and regression tests to the cheaper worker and expert lanes; keep
frontier reasoning for language semantics, architecture, formal verification
and cross-project integration decisions.

### Acceptance

The phase is complete when:

- Stuff has no unresolved critical obligations and few actionable TODOs.
- First-party fleet automation is Python-free, and the TypeScript, shell and
  Makefile tracks meet their
  [acceptance](#campaign-xsh-native-fleet-approved-2026-12-17).
- XSH met its [stabilization checkpoint](#xsh-stabilization-checkpoint) on
  2026-12-25. Keep testing new releases against the fleet.
- Representative consumer benchmarks guard XSH performance regressions.
- Laputa has reproducible self-hosting, upgrade and recovery proofs.
- Forge and Crabc are qualified through real consumers.
- Compatibility code, duplicated machinery and operational complexity have
  measurably decreased.

These are the targets, not claims about the current state.

## Campaign: XSH-native fleet (approved 2026-12-17)

Owner priority, 2026-12-31. P0 covers Python, TypeScript/JavaScript, Bash/sh
and Make orchestration alongside daily `fd`, `rg` and `gh` retirement.
Start with shell and Make where most eligible work remains. Move workflow
ownership to the XSH graph and keep only verified acquisition and immediate
handoff in bootstrap. Verify supported callers and failure paths before
deleting old implementations and interpreter dependencies. Keep application,
SDK, upstream and independent oracle exceptions visible in the inventory.
Use Migration and Progress for fleet and Desktop evidence under STUF-322.

### Goal and state

**XSH is the fleet's default and sole first-party systems scripting, automation
and workflow orchestration language.** Other languages remain where they serve a
distinct application, implementation or toolchain role. POSIX shell establishes
the initial XSH environment and hands off immediately.

An agent in almost any owned repository should meet the same scripting
language, task model, module conventions, test system and bootstrap. The
migrations exercise XSH on real workloads. Each port reports language and
standard-library deficiencies to XSH so all consumers get the fix.

| Track | State | Direction | XSH capabilities it exercises |
| --- | --- | --- | --- |
| Python | Advanced; the Stuff cutover is in qualification | Finish decisively and delete the old implementations | Collections, structured data, filesystem, algorithmic performance |
| TypeScript and JavaScript | Active; usr, agentctl and finances shipped | Accelerate: port eligible first-party scripting, keep application and SDK code ([track](#campaign-typescript-scripting-to-xsh-approved-2026-12-15)) | Type inference, records, JSON, async, SQLite |
| Shell | Active | Reduce shell to runtime bootstrap and unavoidable invocation boundaries | Processes, pipelines, signals, capabilities, descriptors, environment |
| Makefile | Pilot did not qualify | Revive with narrower requirements; Buildlib's XSH task graph becomes authoritative ([track](#campaign-buildlib-tasks-and-thin-make-shims)) | DAG execution, concurrency, resource exclusion, cancellation |

Laputa exercises privileged system operations, lifecycle management and
durability alongside these tracks.

### Ownership

Stuff owns the inventory, policy and rollout, using existing repomod inventory
and rules; there is no separate migration tracker. XSH owns language
deficiencies. Buildlib owns the reusable bootstrap and execution machinery. Each
repository owns its consumer implementation.

### Shell track

Shell exists to establish the XSH execution environment, not to implement
application or fleet policy. The bootstrap uses one canonical Buildlib
acquisition mechanism wherever possible: acquire the pinned XSH artifact, verify
it, install it atomically and `exec` XSH. No independent shell implementation of
dependency resolution, configuration management, JSON processing, process
supervision or deployment logic survives past that boundary. Ports also retire
incidental `jq`, `sed`, `awk`, `cut`, `xargs` and similar uses for internal
data processing.

| Surface | Disposition |
| --- | --- |
| Standalone shell scripts | Port to XSH |
| GitHub Actions `run:` blocks | Invoke XSH entry points |
| Dockerfile `RUN` instructions | Delegate nontrivial logic to XSH after bootstrap |
| Makefile recipes | Move orchestration into XSH tasks |
| Deployment and service scripts | Port to XSH |
| Test harnesses and fixture generators | Port to XSH and XSHT |
| Git hooks | Direct XSH invocation or a minimal launcher |
| Initial runtime installation | Keep minimal POSIX sh |
| Vendored upstream shell | Leave intact |

XSH writes a shell-to-XSH porting guide beside the
[TypeScript porting guide](https://github.com/laputa-systems/xsh/blob/master/docs/typescript-porting-guide.md).

### Makefile track

The goal is to replace Make as a workflow orchestration language, not to
implement Make in XSH. Two contracts:

- **Semantic parity** is mandatory: equivalent work, dependencies, ordering,
  cancellation, outputs, artifact generation and safe failure behavior.
- **GNU Make behavioral parity** (recipe echo conventions, failure status
  normalized to 2, obscure invocation options) is required only where an
  existing caller depends on it. XSH may deliberately behave better.

Make the XSH task graph authoritative, keep thin Make shims while existing
callers need them, and move callers to the native task entry point where
appropriate. Investigate the warm-run overhead measured in the Stuff pilot, but
do not treat it as a reason to keep Make orchestration. Leave genuine file
dependency graphs in GNU Make, Ninja, Cargo and other specialized build systems.

### Measures and acceptance

Track remaining first-party code and runtime dependencies per track, not the
number of completed ports. A track is done when its consumers reach parity on
native XSH, the legacy paths are deleted, and an executable fleet contract keeps
them from returning. Do not port TypeScript application code or rewrite upstream
build systems to raise XSH line counts.
## Campaign: Continuous foundational delivery (approved 2026-12-17)

**Objective.** Minimize the time from finding a defect in a foundational
producer to running its fix in the consumer that found it. This campaign is on
the critical path alongside XSH development. The target is one engineering
iteration: a defect Laputa finds can be fixed in XSH, Crabc or Forge, packaged,
consumed and regression-tested in Laputa without anyone waiting on unrelated
work.

**Three delivery levels.** Each has an exact revision and artifact identity.
Promote the same bytes rather than rebuilding them after qualification.

| Level | Available when | Used for |
| --- | --- | --- |
| Development candidate | The producer's focused build and validation pass | One consumer, in an isolated checkout or job |
| Qualified release | Automatically, once the producer's release gates pass | Reproducible general consumption |
| Fleet-approved default | The required consumer gates pass | Ordinary builds, CI and deployments |

There are no floating `latest` dependencies and no silent fallback. Production
promotion keeps its existing gates; only development waiting is removed. A
cache hit never stands in for a cold-build result: Kache and Forge canaries keep
cold-build and warm-cache controls separate.

**Ownership.** Buildlib owns the reusable release primitives and candidate
acquisition. Stuff/repomod owns dependency discovery, promotion policy and pin
propagation. Extend the [upgrade planner](upgrades.md), tool locks, release
metadata, CI timing reports and owned runners. All new orchestration is XSH. Add
no daemon, tracker, merge queue, second dependency graph or management layer.

**Findings (2026-12-17).**

- XSH releases each exact green default-branch commit, Linux first. Kache,
  Buildlib, Forge and Gluon still release by manual dispatch.
- `repomod release` with no repository selects only releases at least
  `release_stale_commits` (10) commits behind. One correctness fix waits for
  nine unrelated commits or a manual dispatch.
- `--propagate` covers Cargo, standard tool and source locks, and Git revision
  pins. It does not cover action pins, vendored bootstrap copies, image digests,
  coordinated Buildlib module and bootstrap locks, Forge/Crabc provider tuples or
  Laputa package inputs.
- `fleet/upgrades.toml` has no entries for XSH, Forge, Crabc or Laputa. Kache's
  only canary is `bt`; Chromium-build installs no Kache from a tools lock.
- Forge publication waits for all three host builds and for the whole
  XSH/Asterinas/Laputa sequence.

**Sequence.**

1. **F0, measure (done 2026-12-17).** Record median and p95 for four intervals: defect found to
   fix merged, fix merged to artifact available, artifact available to consumer
   start, and consumer start to focused validation. Use GitHub events, release
   metadata, consumer PRs and the existing CI timing reports, without a new
   metrics service. Name the dominant interval: compilation, queueing, release
   orchestration or propagation. Proposed budget for a simple fix: 30, 15, 5 and
   20 minutes. Compiler and kernel builds get their own budgets.

   **Result (2026-12-17).** Window 2026-11-15 to 2026-12-17. 18 fix releases
   from five producers (gluon 7, kache 3, XSH 5, Buildlib 2, Forge 1), and 23
   producer-to-consumer pin pairs across Stuff, usr, Buildlib, Asterinas,
   Play, Chromium-build and Laputa. Crabc has no consumed release in the window.
   Forge's fix reached Asterinas by source revision and manual KVM runs, not a
   pin, so it has no intervals 3 or 4. Minutes; p95 is nearest-rank, so at
   these sizes it is close to the maximum.

   | Interval | Median | p95 | n | Budget | Dominant cause |
   | --- | --- | --- | --- | --- | --- |
   | 1. Defect found to fix merged | 58m (42m without one outlier) | 12.4d (134m without it) | 8 | 30m | Fix authoring and priority. Recoverable only for gluon (7) and Forge (1); the outlier is GLU-45, filed 2026-11-29 and merged 2026-12-12. |
   | 2. Fix merged to artifact available | 129m | 800m | 18 | 15m | Release orchestration (manual dispatch idle) for gluon, Kache and Buildlib; compilation (release matrix) for XSH. |
   | 3. Artifact available to consumer start | 5.7m (first consumer per release: 1.6m) | 38h | 23 | 5m | Propagation. About 1 minute when a lane is waiting for the fix; 3h to 55h in 6 of 23 pairs where nobody was. |
   | 4. Consumer start to focused validation | 7.7m (focused pins) | 74m | 12 | 20m | CI run time (median longest job 7m). Queue spikes of 14m to 19m in bursts of simultaneous XSH pin PRs. |

   Per producer, median / p95 (n):

   | Producer | 1 | 2 | 3 | 4 |
   | --- | --- | --- | --- | --- |
   | gluon | 42m / 12.4d (7) | 7m / 800m (7) | 1m / 16m (8) | 7m / 23m (6) |
   | kache | n/r | 156m / 658m (3) | 1.7m / 29.6h (3) | 6m / 7m (2) |
   | xsh | n/r | 178m / 234m (5) | 24m / 38h (9) | 19m / 74m (4) |
   | buildlib | n/r | 17m / 28m (2) | 5.5m / 55h (3) | bundled only |
   | forge | 74m (1) | 114m (1) | no pin | no pin |

   Per sample ("n/r" is not recoverable, "*" a pin PR that also carried
   other work, "red" a consumer check that failed on the next defect, "draft"
   an unmerged consumer branch). Interval 1 is the consumer CI failure
   or ticket filing that reported the defect; elsewhere the earliest
   record is the fix PR itself, whose open-to-merge median is 26m (n=18).
   Interval 3 ends at the pin commit; interval 4 runs from it to PR merge or
   the last push check.

   | Producer | Fix | Release | Consumer pin | 1 | 2 | 3 | 4 |
   | --- | --- | --- | --- | --- | --- | --- | --- |
   | gluon | gluon#68 | b05cc1a6 | stuff 0765a5bc | 42m | 11m | 9m | 7m |
   | gluon | gluon#69 | 147737fd | stuff 12dabe74 | 2.2h | 7m | 1m | 7m |
   | gluon | gluon#70 | 98582731 | stuff cd058cc1 | 23m | 9m | <1m | 6m |
   | gluon | gluon#71 | 2cb44faa | stuff 4b929e89 | 21m | 5m | <1m | 7m |
   | gluon | gluon#90 | c9b2a7e8 | stuff #331 | 12.4d | 13.3h | 2m | 23m |
   |  |  |  | asterinas #14 |  |  | 16m | no CI |
   | gluon | gluon#13 | 494abcc6 | play #13 | 13m | 3m | <1m | red |
   | gluon | gluon#14 | dd4b9664 | play #13 | 2.1h | 3m | <1m | 8m |
   | kache | kache#200 | 1a57ddd8 | stuff 98127dce | n/r | 2.6h | 2m | 6m |
   | kache | kache#207 | d7e00e2c | stuff 5cb6d1d4 | n/r | 11.0h | <1m | 7m |
   | kache | kache#238 | 7ba33eb6 | chromium-build #86 | n/r | 2.6h | 29.6h | 44m* |
   | xsh | xsh#530 | f3cfaf1d | usr b28a6705 | n/r | 3.0h | 11.1h | 14m |
   | xsh | xsh#277 | a9b1734f | usr #146 | n/r | 3.3h | 19m | 15m |
   |  |  |  | stuff #373 |  |  | 22m | 23m |
   |  |  |  | buildlib #112 |  |  | 24m | 74m |
   | xsh | xsh#167 | 439ecf3d | usr #100 | n/r | 2.4h | <1m | 36m* |
   |  |  |  | stuff #329 |  |  | 2.9h | 8m* |
   |  |  |  | buildlib #106 |  |  | 28.8h | 2.9h* |
   | xsh | xsh#638 | 702157aa | stuff #457 | n/r | 2.6h | 6m | 2.3h* |
   | xsh | xsh#80 | 087ac355 | laputa f1e1f93d | n/r | 3.9h | 38.3h | draft |
   | buildlib | buildlib#110 | 936cf2c0 | stuff #365 | n/r | 5m | 6m | 8m* |
   |  |  |  | usr 537473e8 |  |  | 2.3d | no CI |
   | buildlib | buildlib#109 | 48dfb74c | stuff #365 | n/r | 28m | 1m | 48m* |
   | forge | forge#5 | f69f1891 | none | 74m | 114m | - | - |

   **Conclusion.** The dominant interval is the second, fix merged to artifact
   available: median 129m against its 15m budget (8.6x), while the other
   medians are 58m, 5.7m and 7.7m. Of its 2,561 minutes over the 16 releases
   with a release run (gate and release workflows matched by commit), 56% is
   a release that nobody had dispatched yet (Kache d7e00e2c waited 10.4h,
   gluon c9b2a7e8 13h, and all 16 matched release runs were manual `workflow_dispatch`), 22% is the
   release run itself (XSH 132m to 191m, one job up to 121m; 73% of XSH's
   three decomposed releases), 9% is the commit's CI gate, 5% is waiting for a releasable commit, and 8%
   is runner queueing
   (Kache 7ba33eb6: 79m of CI queue; Forge 30m; XSH f3cfaf1d 28m in release). So
   the cause is release orchestration first and compilation second; queueing is
   episodic and propagation (interval 3) dominates only when no lane is waiting.
   For gluon, the one simple-fix producer with enough samples, medians 7m, 1m and 7m
   are inside budget; only interval 1 (42m) is over.
   Compiler releases (XSH, Kache, Forge) need their own budgets. F1 should aim
   at dispatch lag and the Darwin wait first.

   **Limits.** Consumers were found by a release SHA in a commit subject or body,
   so pins by other means are missed (21 of 37 releases in the window were so
   named). Interval 3 is biased low because most pins were made by a waiting lane.
   The XSH 439ecf3d release run failed at 02:55 and was published at 04:51 by a run
   the API did not list, and no release run was found for 702157aa, so neither is
   in the decomposition. Existing CI reports were absent (`.work/ci-report` is not
   generated here), so durations come from the same GitHub Actions job timestamps.
   The pin to gluon 494abcc6 stayed red until the next defect (dd4b9664) was fixed.

   **Reproduce** (POSIX sh, read-only):

   ```sh
   gh release list -R laputa-systems/xsh -L 100 --json tagName,createdAt,publishedAt
   gh api repos/$R/commits/$SHA/pulls --jq '.[]|[.number,.created_at,.merged_at]|@tsv'
   gh api repos/$R/commits/$SHA --jq .commit.committer.date
   git -C $CONSUMER log --all -i --grep=$SHA7 --format='%H|%cI|%s'
   gh api "repos/$R/actions/runs?head_sha=$SHA" --jq '.workflow_runs[]|[.id,.name,.event,.created_at,.updated_at,.conclusion]|@tsv'
   gh api "repos/$R/actions/runs/$RUN/jobs" --jq '.jobs[]|[.name,.created_at,.started_at,.completed_at]|@tsv'
   gh api repos/$R/pulls/$N --jq '[.created_at,.merged_at,.head.sha]|@tsv'
   gh run list -R laputa-systems/kbvm -L 60 --json databaseId,createdAt,conclusion
   ```

   Producers: laputa-systems/xsh, joshuarli/kache, laputa-systems/buildlib,
   laputa-systems/forge, laputa-systems/gluon, joshuarli/crabc. Interval 1:
   `git -C gluon log -S GLU-45 -- TODO.md`; kbvm and play failures by run time.
   Medians and p95 are `sort -n` and nearest rank of each column.
2. **F1, automatic releases.** Generalize XSH's release model through Buildlib:
   - trigger on the required workflows passing on an exact default-branch commit;
   - release that commit even after the branch moves;
   - publish Linux without waiting for Darwin;
   - deduplicate by revision and platform;
   - resume interrupted packaging without rebuilding finished parts.

   Order: Kache, Buildlib, then Forge, Gluon and other frequently consumed
   producers. For expensive compilers, build requested revisions and the newest
   green revision, not every superseded one. The manual-release fallback stays an
   exception.

   **Progress (2026-12-17).** Buildlib's `release-gate` action
   ([buildlib#117](https://github.com/laputa-systems/buildlib/pull/117)) is the
   shared exact-green decision, an XSH port of XSH's `dev/release_ci.xsh`.
   Buildlib now releases itself on green `main`: its merge commit was
   published as `release-cc4e57be` with no dispatch. Kache adopted it
   ([kache#298](https://github.com/joshuarli/kache/pull/298)): its merge
   commit `60917d25` was published as the pre-release `release-60917d25`
   (four static musl archives and `SHA256SUMS`) 33 minutes after the merge,
   14 of them CI, with no dispatch; the Darwin job appends its archives
   afterwards and holds nothing. Gluon adopted it
   ([gluon#111](https://github.com/laputa-systems/gluon/pull/111)): its merge
   commit's Linux archives were published 11 minutes after the merge and the
   complete release, Darwin included, at 15, inside F0's 15-minute budget
   (against a 129-minute median before). Forge adopted it
   ([forge#39](https://github.com/laputa-systems/forge/pull/39)) with one
   shared concurrency group, so a two-hour build releases the newest green
   commit and skips the ones it superseded. Consumers must not lock a
   Linux-first release before its Darwin append: Buildlib BLIB-18
   ([buildlib#119](https://github.com/laputa-systems/buildlib/pull/119)) makes
   `tools lock` refuse a release that lacks a target the tool ships. Resuming
   interrupted packaging and per-platform deduplication remain open.

   **Progress (2026-12-18).** Forge's merge commit `f71217ce` released itself
   with no dispatch: Linux was published 58 minutes after the merge and Darwin
   appended at 65. The builds took 11 minutes; the rest was 30 minutes of CI and
   18 of runner queueing. Buildlib released BLIB-18 (`release-7f256669`) the same
   way. XSH moved to the same newest-green group
   ([xsh#740](https://github.com/laputa-systems/xsh/pull/740)). Each XSH release
   builds for about 37 minutes and tests the LLVM binaries for about 55 per Linux
   target, and per-SHA groups had two releases packaging at once on five runners
   while PR tests queued for over 30 minutes.
3. **F2, candidate consumption.** Buildlib gives consumers one way to resolve,
   run against and qualify an exact producer candidate in an isolated checkout or
   job. It reuses Buildlib's acquisition, digest verification, cache and locks,
   not a new package manager. A qualified candidate produces the ordinary
   consumer lock update. Forge to XSH and Play is the first pair.
4. **F3, propagation.** Critical producers (XSH, Forge, Kache, Buildlib, Gluon,
   Crabc, Asterinas, Laputa) get an explicit continuous-delivery policy that
   replaces the staleness threshold, with `upgrades.toml` entries. Extend
   `--propagate` to the missing forms, reusing the existing action-pin and
   provenance-aware bootstrap fixers.
5. **F4, real canaries.** Each canary runs a real workload and proves that the
   intended candidate was selected, beyond a version check:

   | Producer | Consumer canaries |
   | --- | --- |
   | XSH | Stuff, Buildlib, usr, Laputa |
   | Forge | XSH, Play, Asterinas |
   | Kache | XSH, Chromium-build, Buildlib |
   | Buildlib | Stuff, usr, one build producer |
   | Crabc | XSH, selected Laputa userspace |
   | Gluon | Chromium-build, LLVM builds |
   | Asterinas | Laputa, XSH guest execution |
   | Laputa | Maintained-VM lifecycle, self-hosting |

   A passing canary opens the qualified pin PR automatically.
6. **F5, incremental Laputa qualification.** Rebuild and test changed package
   closures, reuse unchanged content-addressed artifacts, and run the full
   lifecycle proofs as a separate, slower gate.

**Acceptance.** F0's intervals, measured again after F1 through F4, show the
reduction. Correctness, provenance, reproducibility and production
authorization are unchanged.

## Campaign: XSH native compilation

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`xsh-native-compilation`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-xsh-native-compilation).

## Campaign: Rust displacement and XSH standard-library consolidation

Within displacement work, catalog priorities 1, 2 and 3 represent P0, P1
and P2. Daily search and GitHub parity and performance stay at P0 with the
consumer inventory. P1 covers `jaq`, `loc`, `rawzip` and `fz`. Take general
Rust ports at P2 only for a demonstrated usr or Laputa benefit, dependency
removal or a specific XSH deficiency. Preserve native substrate and holds.

**Owner direction, 2026-12-29.** Core server, desktop and fleet tooling:
XSH implements applications and algorithms, not just orchestration. Absorb
generic utilities into typed stdlib routines; keep domain policy in existing
libraries/applications. Reduce maintained Rust to justified native mechanisms.
No games/simulations, speculative personal clients, tier changes, new
per-utility repositories or competing compiler/product campaigns.

**Execution authority.** [Fleet catalog](../fleet/catalog.toml), entries
`rust-displacement-*`, defines the scope, priority, next step and actual
prerequisite graph. Use `fleet/fleet brief`, `fleet/fleet ready`,
`fleet/fleet show --json`, and existing ticket claims/acceptance evidence.
Project-local concrete tasks stay in their existing tracker. Do not
duplicate readiness, queue state or dependencies in this document.
Use [verified typed tickets](work-tracking.md) for enrolled repositories.
The owner inbox stays read-only. Registration grants no dispatch authority.

### Native Utility Displacement

**Owner direction, 2026-12-30.** Make `~/usr` the daily production environment
for portable XSH commands. Reduce the installed Developer and Workstation
closures in Laputa. Eligible utilities include Go, C and C++ as well as Rust.
This supersedes the December 19 managed `fd` retention decision and the
exclusion of a `gh` replacement. Keep both binaries until each replacement
qualifies. Preserve the native floor, independent oracles and unrelated holds.

Before dispatch, inspect actual worktrees, pin each lane's reference revisions
and record consumed commands, flags, inputs and outputs. A and B are independent.
Neither waits for the full inventory or native compilation.

- **A · Filesystem search (P0, XSH-763).** Extend the existing `fd` and `rg`
  lanes. Use one `fs.discover` walker, one ignore implementation and one typed
  streaming match interface. Keep traversal policy, filtering, formatting and
  command behavior in XSH. Justify any native regex and low-level I/O mechanisms.
  Compare raw paths, NUL output, symlinks, ignore rules, binary files, regex
  semantics, errors, exit codes, cancellation and bounded streaming.
- **B · GitHub (P0, XSH-764).** Inventory all clients and `gh` calls. Start
  with usr's `tools/ci-campaign/src/ghapi.xsh` and XSH's typed Git operations.
  Consolidate REST and GraphQL over direct HTTP in one shared module. Migrate
  usr, Stuff, Buildlib and other first-party XSH callers to typed imports.
  Keep a thin `gh` command for people and agents. Exclude external `gh` and
  `curl` transports. Compare auth, API, repository, PR, issue, workflow run and
  release behavior including structured output, errors, credential isolation,
  pagination and rate limits. Use isolated fixtures and disposable repositories
  for authorized mutation tests.
- **C · Inventory (USR-319, LAP-179).** Join usr sync registrations, builds,
  release downloads, host packages, aliases, harnesses, skills, bundled files
  and transitive runtime dependencies to the existing censuses below. Classify
  each executable for deletion, existing library use, pure XSH compatibility,
  justified native mechanism/product retention or development/bootstrap/oracle
  use only. Delete unused tools. Rank by closure savings, usage and cost.
  Continue Defuddle and the P1 jaq/jq, loc, fz and rawzip lanes. Verify actual
  installation before admitting tree (P1), curl or ast-grep (P2), or less
  (later). Candidate status says nothing about what ships.
- **D · Runtime.** Keep these workloads in XSH performance and profiling.
  Measure interpreter startup, selective preparation, incremental AOT,
  streaming, allocations and process overhead. Fix general defects upstream.
  Interpreted XSH source remains canonical. Share runtime artifacts across
  commands and accelerate the same source where qualified.

Apply the acceptance contract below per utility on macOS arm64, Linux amd64
and arm64 and applicable Laputa profiles. Measure cold startup, warm runs and
installed bytes. Preserve command names. Exercise real human, agent and
application workflows without the original executable. Remove obsolete
production download, build, packaging, install and update paths. Isolate
pinned references in oracle environments. Require negative checks for
reintroduction and report actual retirements, closure deltas, performance
and justified exceptions per profile.

### Architectural contract

- **Library first.** Reuse existing fs/path/text/regex/bytes/json/archive,
  HTML/URL, TUI and Git modules. fd/rg share one traversal and typed search;
  jaq becomes collection/query operations, not a mandatory jq interpreter;
  rawzip, loc and fz become reusable routines. Defuddle retains extraction
  and site policy as a domain library; share generic tree/selector/Markdown
  functions. CLI ports are temporary oracle exercises or thin compatibility
  projections only when real callers need them.
- **Small footprint.** Opt-in checked imports for substantial modules;
  selective preparation/linking, no reverse dependency on Laputa/Buildlib,
  hidden subprocesses, monolithic loaded runtime or automatic full static
  runtime per applet. Reuse qualified runtime artifacts; measure unrelated
  startup, memory, installed bytes and incremental build cost.
- **Native floor.** Retain Asterinas/OSTD kernel and drivers, Crabc boot/ABI
  and allocator, Forge compiler integration, XSH evaluator/verifier and
  resource/FFI bootstrap, Graviola and qualified crypto/TLS, native socket
  and rooted-fs mechanisms, Tinyland DRM/buffer/input ownership, timing,
  isolation and qualified shaping/codec/render kernels. Port their host
  tools, formats, protocols and policy where safe. A measured hot path is
  transitional unless its precise native invariant justifies retention.
  No application-sized Rust intrinsic, weaker security, or premature
  self-hosting/kernel change.
- **Structured disposition.** Extend existing crate review/repomod schemas
  compatibly, with independent destination, artifact role, lifecycle,
  native justification, exact consumer roots and gates; not one flat enum.
  Separate authored/generated Rust, production/bootstrap/build/oracle and
  vendored/test code. Join `make deps-rust` with Laputa's
  [native census](https://github.com/laputa-systems/laputa/blob/master/docs/NATIVE-CENSUS.md),
  [execution census](https://github.com/laputa-systems/laputa/blob/master/docs/EXECUTION-CENSUS.md),
  package, install and release roots. Account Base/Server, Developer,
  Workstation, bootstrap/rescue and host profiles; validate exact pins,
  exceptions, unknowns, linked providers and negative closure evidence.
  New unjustified Rust and retired-path regressions become CI ratchets after
  the policy tests qualify. Do not gate existing pilots on census completion.

### Acceptance contract

1. Pin the optimized reference, toolchain, options, fixtures, real consumer
   and independent output oracle; qualify the admitted feature slice
   (values, failures, effects, safety, cancellation, bounds and recovery).
   No invented callsite, full upstream flag clone or self-comparison.
2. Performance work starts only after accepted parity; the catalog has
   separate prerequisite-gated lanes for search, GitHub and the other utilities.
   Compare interpreted/native/hybrid XSH with the optimized reference at equivalent
   completed work, same host/architecture and inputs, readiness-qualified
   interleaved samples (at least five pairs; more for tails), median/spread,
   CPU/instructions, allocations, memory, startup, throughput, build and
   closure cost. No cross-host ratio or fixture-specific shortcut.
   Ratchets: baseline, <=5x, <=2x, <=1.25x, <=1.0x execution-time ratio;
   target reference parity or better, independent workload resource gates.
   An explicit bounded owner exception can allow adoption, not claim parity.
3. Integrate generic improvements in existing XSH compiler/performance gates,
   with per-workload/architecture regression witnesses. Profile actual
   compiled/hybrid programs, not coverage alone. Use existing Defuddle
   168-fixture HTML/Markdown, loc linebench, jaq/jq, rawzip ZIP64,
   fz interaction and rg/fd scope oracles; establish fresh matched baselines.
4. Record actual consumer execution, old/new pins, output and cost receipts,
   rollback generation, negative fallback proof and verified deletion of
   exclusive build/install/runtime roots. Keep frozen reference source/artifacts
   and independent tests outside ordinary product builds. Generated Rust
   and linked native XSH runtime still count in their respective closures.
   A qualified slice may migrate callers before whole-tool parity, but
   retirement requires every admitted caller and the applicable platform gates.
5. Protect existing usr-hook, Stats and Stuff inventory delivery. Later
   application/control-plane records are proposed until scoped admission;
   recheck existing holds, claims, capacity and prerequisite gates before
   dispatch. No owner-hold release, live repair, host mutation, publishing or
   deployment authority follows. P0 mandatory construction and independent
   compiler qualification continue. Finish with finite justified native
   residuals per profile, real consumer retirement and ongoing parity
   ratchets, not a claim that all Rust or independent oracles are gone.

## Campaign: Fleet virtualization foundation

**Owner authorized 2026-12-19, with P1 delegated to the coordinator; P0's contract is approved and P1 has started.** One owner for reusable VM
mechanics (image clones, boot, guest commands, supervision, limits, cleanup),
while each consumer keeps its own orchestration and proofs. The measure is
validated work per physical host, and the VM code consumers delete. It is not a
cloud platform: no Kubernetes, libvirt requirement, distributed scheduler,
dashboard, custom VMM or mandatory daemon.

What exists at the 2026-12-19 default branches:

| Repository | Mechanism | Consequence |
| --- | --- | --- |
| Laputa | `system/qemu.xsh` and `system/qmp.xsh`: typed QEMU argv, KVM/HVF targets, firmware, QMP | Best starting point, but its run functions take Laputa profile and proof types |
| usr | `host/alpine/tests/vm.sh`: 296 lines of shell driving a serial console through `nc` and `grep` | First consumer; reinstalls stock Alpine on every run |
| Asterinas | Python `qualcore/qemu.py` and runner, `tools/qemu_args.sh`, a Firecracker argument script | Later consumer; its qualification evidence contract stays its own |
| Tinyland, mdevd-rs, crabc | Small separate QMP and QEMU helpers | Delete when they adopt the shared path |
| ctrs | `ctrs-vmm`: Rust on Virtualization.framework, Linux guests only. On Linux it runs no VM | Already 0.238 s from a stopped engine to verified container output on an M1 |
| Niceforge | `macvm`: Swift on Virtualization.framework, macOS guests only; patched SmolVM for Linux, with restore tests | Shares the Apple API with ctrs, not yet shown to share much else |
| bctl | Vendored SmolVM and libkrun; Nanos on libkrun in production; SmolVM pause, checkpoint and fork | The fleet's deepest microVM user |

Decisions:

- **One vertical slice before a toolkit.** P1 serves the usr journey end to end
  on QEMU/KVM. An interface enters the shared project when a second consumer
  uses it.
- **P1 lives in Buildlib** as one XSH module, `vm.xsh`, on the release and lock
  path usr already consumes ([design](vm-foundation.md#why-buildlib-and-not-a-new-repository)).
  It moves to `laputa-systems/vm` as soon as it needs compiled code, guest images,
  guest-booting CI or a consumer outside XSH.
- **One VM harness for the Laputa Workstation campaign.** Laputa's installer proofs
  (LAP-82) and its cached installed-disk harness (LAP-125) consume `vm.xsh`; they
  do not add a supervisor. Laputa keeps the machine shape, the base-disk key and
  promotion rule, and every installation, generation, graphical and lifecycle
  assertion ([Laputa roadmap](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#status)).
  usr's prepared base is the other cached disk. Share the key and promotion code
  only if both turn out the same once both exist.
- **Share supervision, not machine shape.** Consumers keep their own QEMU argv.
  Every guest runs with `exit-with-parent=on`, because a killed supervisor
  otherwise leaves QEMU running (reproduced 2026-12-19).
- **SmolVM and libkrun stay paused.** `SLIM-SMOLVM` and `SLIM-KRUN` still need an
  owner decision. P3 may benchmark the existing integrations unmodified; it may
  not fork, trim or adopt one.
- **This campaign owns the VM mechanics of [CI independence](#campaign-ci-independence)
  P4.** Runner lifecycle, admission and the SmolVM patch inventory stay there.
- **Linux first.** Apple work waits for the owner's macOS laptop. Threadripper
  has KVM, but its root is ext4 without reflinks, so its clones are QCOW2
  overlays. [Measured](vm-foundation.md#measurements-so-far), they are made in
  under 0.3 s and cost 20 MB for six booted guests, so VM disks do not justify an
  XFS volume. Workspaces of many files do gain from one.
- **Snapshots are opt-in.** A restored guest must get fresh identity, entropy,
  clock and network state before it runs anything.
- **Production guests are out of scope.** The Stuff and Stats guests on
  Threadripper are not restarted or reconfigured here.

| Phase | Deliverable | Gate |
| --- | --- | --- |
| P0 | Audit, shared contract, baseline measurements, first extraction boundary | Coordinator review of `docs/vm-foundation.md` |
| P1 | QEMU/KVM slice from Laputa's supervisor: prepared base image, overlay clone, guest commands, limits, teardown. P1a is Buildlib `feat/vm-module`; usr and Laputa's profile proofs (P1b) then adopt in parallel; Laputa's installer proofs and installed-disk harness follow (P1d) | usr journey passes with the same assertions, including the desktop step that a Helium version check broke ([usr #245](https://github.com/joshuarli/usr/pull/245)); `vm.sh`'s console driver is deleted; Laputa passes on the shared code; repeat time measured against P0. P1d: two scenarios run at once on overlays of one generation-keyed installed disk, each with its own firmware variables; the base is unchanged afterward; an interrupted install publishes nothing; the installer proofs' own supervision loop is deleted; cold and warm times are recorded before any time gate |
| P2 | Asterinas, Tinyland, mdevd-rs and crabc adopt it where it deletes code | Each consumer's own qualification passes |
| P3 | Linux microVM comparison on a fleet workload: QEMU `microvm`, Firecracker, existing libkrun/SmolVM; cold boot and restore | Matched guests and resources; a backend is added only for a named workload it improves |
| P4 | Dropped 2026-12-19. The P0 audit found that `ctrs-vmm` and Niceforge's `macvm` share only generic Virtualization.framework setup | [Audit](vm-foundation.md#fleet-audit) |
| P5 | Developer-guest checkpoint experiment (owner-approved 2026-12-22): restore a complete Laputa Developer guest with several GiB of RAM, warm toolchains and usr provisioned, against a cold start of the same installed disk. Uses Firecracker and Laputa's barrier store unchanged. **Starts after** the Laputa Developer system is finished and usr runs on it | [Measurements and decision rule](#p5-developer-guest-checkpoint-experiment) |

The proposed targets (clone under 100 ms, minimal Linux cold boot to command
under 1 s, restore under 250 ms, warm command dispatch under 5 ms, macOS clone to
command under 15 s, teardown under 1 s) are provisional. P0 replaces them with
measured baselines per architecture and backend.

### P5: Developer-guest checkpoint experiment

The 2026-12-21 restore results do not answer this question. They used 160 MiB guests;
the buildlib #138 workloads gained far less from restore than launch-bound guests did
(XSH shard 0.93x, Cargo a tie), and a snapshot holds all of the guest's RAM. Measure on
one host, in paired rounds inside an admitted `bench` leaf:

- time from request to the first useful command, and to the end of one real XSH or
  Cargo task, with the checkpoint in the page cache and evicted from it;
- total PSS and private memory of sibling guests at 1, 4 and 8, or as many as admission
  allows, at restore and after the task has made them diverge;
- checkpoint size, creation time and how often an input change invalidates it;
- fresh identity, credentials, entropy, clock and network state in every guest before
  its first command. The checkpoint itself contains no credentials.

Adopt it for a named consumer only if the real task finishes sooner, including the
cost of rebuilding invalidated checkpoints, and every freshness check passes. Otherwise
record the numbers and stop. It adds no service, scheduler, backend or volume.

[Virtax](https://github.com/boxd-sh/virtax), reviewed at `e63024dc` on 2026-12-22 by
reading only, is a reference for this work and not a donor: its core is PolyForm
Noncommercial with a small-company exception and its kernel module is GPL-2.0-only.
Portable checkpoints between hosts and live migration are deferred, because checkpoint
keys name the exact CPU and host kernel and no consumer needs to move one.

## Campaign: MetaISA research

**Owner authorized and activated 2026-12-19; R0 is running.** Strategic
research into a native semantic architecture co-designed across compiler and
runtime: preserve higher-level program intent, choose and verify hardware-aware
lowerings, and exploit exact runtime contracts rather than opaque external calls.
The physical ISA and conventional external ABI remain unchanged. This is not
a commitment to a new public ISA or an additional compiler IR.

The [canonical Forge research plan](https://github.com/laputa-systems/forge/blob/main/docs/meta-isa-research.md)
owns references, pinned inputs, R0–R5 sequencing, parallel lanes, measurement
and proof obligations, and GO/NARROW/STOP gates. The
[Forge roadmap](https://github.com/laputa-systems/forge/blob/main/docs/roadmap.md#separate-research-campaign-metaisa)
owns compiler execution; the
[Crabc roadmap](https://github.com/joshuarli/crabc/blob/main/docs/roadmap.md#separate-research-metaisa-compiler-runtime-co-design)
owns the runtime participation. Implementation is isolated on
[Forge's research branch](https://github.com/laputa-systems/forge/tree/research/meta-isa)
and corresponding research worktrees. This fleet entry coordinates interfaces
and acceptance, not a duplicate backlog.

- **Forge leads:** matched optimized Forge/LLVM baselines and real profiles;
  minimal semantic vertical slice and independently validated native lowering;
  offline superoptimization, CPU cost calibration and bounded joint machine
  optimization. Prefer evolving the existing IR/backend to adding a new layer.
- **Crabc co-designs from the start:** provider-bound exact memory contracts,
  independent synthetic-provider and mismatch controls alongside Forge R1,
  actual owned static-provider integration, then a bounded allocation/lifetime
  experiment. Keep conventional C/Rust interfaces and current promotion gates.
- **XSH and Asterinas are validation targets:** held-out real XSH/Crabc
  workloads and separately controlled kernel/userspace experiments. Native
  x86-64 comes first; AArch64 follows the x86 gate. No downstream code or
  language commitments before demonstrated benefit.

First checkpoint: R0 plus R1, including the integer/exact-memory vertical
slice, verification pilot, calibrated cost-model experiment and synthetic
Crabc identity negative control. Continue by the canonical plan's gates.
Initial research targets: 10% hot-kernel throughput gain, 5% held-out kernel
and XSH CPU-dominated gains, no unexplained semantic or ABI differences, and
at most 5% ordinary compile wall/RSS overhead. R4 isolates the incremental
runtime-contract effect and requires a new mechanically checked invariant
for the real provider. Report negative results; a narrow optimization or
correctness-only result may survive even if the larger architecture fails.

This campaign is separate from Forge's production qualification, Crabc's
native runtime gate, Rust-stack research, Rattle, and XSH native compilation.
It may inform those efforts after evidence, but is not a prerequisite for
them. No research activation on ordinary roadmap resume; no production
repins, release/default changes, new target support, or changes to the
current CI/migration priorities. Normal promotion requires separate owner
authorization and existing consumer qualification.

### Hardware-backed memory tagging (MTT / MTE)

Owner requested 2026-12-19. **MT0–MT2 ran 2026-12-20, verdict NARROW; MT3–MT4 parked.**
An Arm MTE control under `qemu-system-aarch64 -machine virt,mte=on -cpu max -accel tcg`
passed 10/10. The control ran a Linux 7.3.10 guest, nine arm64 MTE kselftests and a
tagged-allocation probe with 14/14 cases. The probe was built with clang, because
Crabc's AArch64 sysroot needs a native arm64 host. No x86 MTT processor, emulator,
compiler or Linux support exists, so the result is an audit and a comparator
fixture, not MTT qualification. Revisit when a conforming x86 MTT target and
toolchain exist with a named consumer. Evidence is in Forge PR #52, merged.
Emulator results are not performance evidence. Independent of the MetaISA optimization slices. Forge owns the
[canonical feasibility plan and pinned upstream source register](https://github.com/laputa-systems/forge/blob/main/docs/research/meta-isa-memory-tagging.md);
Crabc owns allocator/runtime boundaries and Asterinas owns OS and virtualization
feasibility. A verified executable target, concrete fleet consumer, and evidence
of advantage over ordinary compiler/runtime mechanisms gate further investment.
No new IR or runtime policy by default, no revival of stopped exact-copy work,
and no change to active campaign priorities or production qualification.
See the [Forge MTT archive and technical index](https://github.com/laputa-systems/forge/blob/main/docs/research/references/mtt/README.md) for the original specifications and page references.

## Campaign: TypeScript scripting to XSH (approved 2026-12-15)

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`fleet-xsh-typescript-track`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-typescript-scripting-to-xsh-approved-2026-12-15).

The scripting rule does not cover pi SDK, genuine application/browser or required npm library code. XWeb application displacement is independently qualified.

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Proposed cutover

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#proposed-cutover).

### Stays in TypeScript

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#stays-in-typescript).

### Status

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#status).

### Next

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#next).

## Campaign: Laputa self-hosting fleet OS (approved 2026-12-21, tier 1)

### Goal

Laputa becomes the operating system the fleet is developed in, not only one the fleet develops. Base, Server, Developer and Desktop are composable package closures of one canonical generation, not four distributions. OCI roots, QCOW2 disks, GCP raw disk archives and installer media come from that same generation. Laputa owns generation composition and profiles, Buildlib VM supervision and build tooling, iac cloud resources and deployment, Boxes development environments, and usr personal configuration and agent execution. There is no second distribution builder.

This campaign is phase 1 of the [north star](north-star.md).

| Profile | Closure | Runs on |
| --- | --- | --- |
| Base | Linux, musl, XSH, PM, xinit, trust, filesystem, networking | everything below |
| Server | Base plus SSH, Tailscale, backup, diagnostics, deployment, Boxes | the GCP control host, infrastructure nodes |
| Developer | Server plus compilers, Git, Buildlib, Forge, usr, agents | Threadripper, VMs, CI |
| Desktop | Developer plus Tinyland, Ghostty, graphics, audio | workstations |

The 1 GiB GCP host coordinates. It does not rebuild XSH: Laputa's self-hosting proof reserves 12 GiB for compilation.

### Levels

| Level | Meaning | State on 2026-12-21 |
| --- | --- | --- |
| SH0 | Boot, administer, inspect, update and recover Laputa with its installed tools | partly shown |
| SH1 | Clone XSH and Laputa, edit, compile and test them inside Laputa | in progress: a Developer guest builds XSH and passes its quick gate 186/186, and passes Laputa's own suites and Buildlib's native ones with installed tools only (laputa #89, #90, #100); XSH's full suite waits for the oracle decision |
| SH2 | Build a complete successor image with installed tools and pinned inputs | bounded proof with host-prepared inputs ([R10](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#r10-close-the-self-hosting-loop)) |
| SH3 | Deploy the successor, boot it, confirm its health and roll back | proven on an installed x86_64 disk in a VM, power cuts included (laputa #113); a kernel that dies before userspace does not fall back yet (LAP-154) |
| SH4 | Build, test, release and deploy the fleet from Laputa environments | the campaign's end state |

Bootstrap closure, rebuilding the compiler chain without trusted seeds, is a separate milestone (LAP-20). A useful Developer image does not wait for it.

### Sequence

The owner left the order to the coordinator (2026-12-21):

1. **Finish what is in flight first.** That is the iac CE-2 drill, CE-5 and BOX-3 on the Alpine image, and BOX-28. Laputa Server replaces Alpine on the control host later, through the same image path, engine and rollback, once it passes the GCP guest checks. There is no second migration now.
2. **Now, alongside 1, where nothing contends:**
   - Laputa's [R2](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#r2-persistent-vm-networking-and-time) IPv6 lane, covering SLAAC and router advertisements, DHCPv6 where the profile needs it, the resolver, firewall policy, Tailscale without its IPv6 switch-off, GCP's IPv4 gateway outside the /32, MTU 1460, and lease recovery. Its acceptance mirrors the checks the Boxes Alpine image passed on GCP, in an IPv6-only QEMU network on Threadripper.
   - A read-only audit of every `gh` invocation in the fleet.
3. **LAP-128 and LAP-130 go to P1.** These are the installed state partition and the installed upgrade and kernel. They stay with Laputa's installer and boot-media lanes.
4. **Developer closure to SH1.** Git comes from `git-build`, and Buildlib is packaged. Acceptance is a Laputa guest that clones XSH, builds it and passes `xsht` with no host-prepared tool roots. Recipes for Kache, Forge, ctrs, Boxes and iac follow. Lean, Zig, Python and Node wait for a named consumer.
   - **Started 2026-12-21, independent of DHCPv6, installed upgrades and GCP.** The first slice packages the owned static Git, Buildlib's XSH modules and the owned jaq on the existing LLVM, Cargo, musl and Linux-header recipes, boots a Developer VM on Threadripper under host admission and builds and tests XSH with installed tools only. The Developer image is a forcing function for XSH-native tooling: an interpreter enters it only for a named compiler or test oracle, never for unported first-party orchestration. **Progress 2026-12-21:** laputa #89 and #90 package git, jaq, Buildlib, rust-nightly, GNU make and gzip (pinned upstream source) and epsh (built from ish source, linked as `/bin/sh`). In a 5.5 GiB guest the packaged git clones XSH, cargo builds it (1,067 s cold at `--jobs 1`), and `xsht`'s quick gate passes 186/186. Laputa `test-pm` passes 416/416, `test-system` 460 with 5 failures, and Buildlib's XSH targets and usr's sync modules pass. The guest builds `laputa-mirror` itself, so Docker is not needed. No interpreter was added. Open: bash for the Asterinas shell tests (being ported to XSH), unzip, and the python3 TLS fixture (LAP-147); root-in-guest effects (LAP-148); a DHCP lease flake (LAP-145). XSH's full suite needs perl (about 58 tests), dnsmasq (1) and the util-linux references (up to 156) as test oracles. Packaging them or confining those groups to the CI image is an owner decision.
5. **Then:**
   - SH2 and SH3 from an installed system, by R10's acceptance.
   - A Laputa Server image through the Boxes and iac image path to a disposable GCP instance.
   - GH0–GH2 of a pure XSH `gh`, in `joshuarli/gh`, ordered by the audit. It sits on a typed XSH GitHub SDK that shares HTTP, OAuth and replay with iac and serves Niceforge too. The Go fork stays the differential oracle until the port qualifies. GHCL-11's `--jq` question is settled: the pinned owned jaq, run as a subprocess, until a measured need justifies an in-process evaluator.
6. **Later:**
   - Revision-bound offline documentation and capability receipts in every Developer image. The `laputa explain` and `doctor` commands come after SH1, generated from existing contracts.
   - Laputa OCI roots for CI and Niceforge runners.
   - AArch64 self-hosting, and Laputa on Asterinas.
   - **Upstream outage drill** (owner, 2026-12-23), once SH2 is done. On a prepared machine with every upstream site blocked, build and test XSH and stage a release without publishing it. The block covers GitHub, crates.io, npm, PyPI and Alpine; our own registries stay reachable. Each request that the block refuses is either served from our side or listed as a gap. It adds no new service or milestone: it tests SH4.

### Confined build actions test

**Passed on 2026-12-24, and merged as an option that is off by default** ([buildlib #166](https://github.com/laputa-systems/buildlib/pull/166)). All 24 build scripts of XSH ran confined in a whole cold build and wrote the same bytes, for about 10 ms each ([Freight's record](https://github.com/laputa-systems/freight/blob/main/docs/roadmap.md#after-phase-0-confined-build-scripts)). In a full build of Laputa's kernel, 3,497 of 3,501 tasks ran confined, and six confined runs each wrote the same 105,131 files as an unconfined one. A typical compile may read 7,299 of the 95,249 files and reads 663. Confinement adds about 23 ms to a task there. The cost to the whole build isn't settled: 6% more time and 14% more CPU at the median, on a busy host. The kernel build found two things nobody had declared, files that assembly sources embed and a linker default read from `/etc/os-release`; Laputa fixes both. Laputa uses the option on request only, until a kernel built through its package manager passes confined.

**A cache of confined actions waits** (owner, 2026-12-25). Kache keeps compiler caching, so the cache would serve only the other steps, such as code generation, archives and links. Start a pilot with one kind of action once a real build shows such a step that is slow and runs again with the same inputs.

Approved by the owner on 2026-12-23 as a test, not as the start of phase 3 of the [north star](north-star.md).

Buildlib's `c_build.xsh` actions already declare their inputs and outputs. The test passes them to XSH's existing `linux.run_confined`, as an option that is off by default. There is no new sandbox, and XSH's effect declarations do not change: they describe XSH code, not the programs it starts. The test used Freight's build scripts, of which XSH's build runs 24.

Accepted when:

1. A build script that reads an undeclared file, writes outside its outputs or opens a TCP connection fails, and the error names the action.
2. The XSH build scripts pass confined, each input they needed is declared, and their outputs are the same bytes as without confinement.
3. The added time is measured for each action and for a whole cold build.
4. A kernel without Landlock ABI 6 refuses the option instead of running unconfined.

Limits to state in the result: Linux only, UDP and other non-TCP sockets stay open, and file metadata outside the declared paths stays readable. So it can support reuse of build results, but it does not contain an agent. The Asterinas kernel that Laputa pins has no Landlock. No result is cached because of this test; that needs a separate decision.

Replacing configure steps with known platform facts waits until the configure time of Laputa's slowest package builds has been measured. A wrong fact could build the wrong thing without an error.

### System operations in XSH: order of work

Reviewed 2026-12-25 at the owner's request, from a proposal for a campaign of eight parts. There is no new campaign: most of it already has tickets, and the four steps below are the parts with a consumer that needs them now. Steps 1, 2 and 5 are done in [laputa #213](https://github.com/laputa-systems/laputa/pull/213) and XSH #1662 and #1667: the syslog receiver is the confined service, and every other one is listed as an exception with its reason. They start after the Forge 0.2.4 work and beside native compilation. Each primitive arrives with its consumer, as Laputa's roadmap already requires of xinit's triggers.

1. **xinit owns every process of a service.** First `unix.wait_pid1_event` also waits for readiness descriptors (XSH-632), which removes xinit's 100 ms poll (LAP-175). Then each service gets its own cgroup, so a descendant that starts its own session is stopped with the service (LAP-176). XSH-689, the PID 1 crash of a debug build at shutdown, belongs to the same work. Done when Laputa's guest tests leave no process of a stopped service alive and touch no other service.
2. **A confined command without network has no network.** `linux.run_confined` refuses TCP, but UDP and other sockets stay open, so a confined build action can still send data out or ask a DNS server. Add one policy that refuses every socket except Unix ones. Buildlib's confined actions and Laputa's kernel build are the consumers. Done when a UDP, a raw and a netlink attempt each fail in a test, the kernel build still passes, and a kernel that can't enforce the policy refuses it. This does not make it a boundary for an agent: those stay in a container or VM without a network.
3. **The census covers development and maintenance** (LAP-179). It decides which programs go next. `alsactl`, `amixer`, `aplay` and `su` are already marked for removal; each removal needs the owner's approval. `mdevd-coldplug` and `less` are marked to stay.
4. **xinit writes typed service events** (LAP-182), as a small trial that reads without Stats or a network.
5. **One service is confined by default.** No xinit service uses `linux.run_confined` today. After steps 1 and 2, one service declares the paths it reads and writes and whether it needs a network, and xinit starts it confined to them. Done when a guest test shows the service works and that a write outside its paths fails. Then make it the default for new services, with an exception that has to give a reason.

**Two small tools beside these** (owner, 2026-12-25):

- **A program's interface as data.** `cli main` already gives an XSH program typed parameters and generated help. `PROGRAM --help=json` prints the same signature as JSON, so an agent can read it instead of the help text. It is the first piece of [typed interfaces at every boundary](north-star.md#eras-5-and-6-what-we-want).
- **A report on one workload.** XSH's `core/workload.xsh` runs a command and its descendants in a cgroup of their own, keeps the exit code, and writes CPU time, time spent waiting for a CPU, and peak memory as JSON, without root or eBPF. Waiting time is partial until Threadripper reports pressure (`psi=1`, from its next restart), and the report says which figures are partial or missing. Tried on three jobs at once: a debug build of XSH used 180 s of CPU in 99 s and peaked at 5.7 GB with file cache, and waited at least 7.8 s for a CPU; the standard library's tests used 71 s in 9.5 s and peaked at 1.6 GB. Try `ptop` for questions this can't answer before building anything with eBPF.

**A trial after these: tracing system calls from XSH.** No shipped Laputa program starts `strace`; it is a test tool. Two integration tests use it, `activation_recovery.xsh` and `g2_lifecycle.xsh`, and both use it to interfere with `fsync` (fail it, delay it, or kill the program there), not only to report it. The trial replaces it in `activation_recovery.xsh` alone: start a program, follow its descendants, report `openat`, `renameat2`, `write` and `fsync` as records, and fail a chosen call or kill the program at it. Upstream `strace` is the reference. Stop if that needs a general decoder.

**Later, each with its trigger:**

- **Containers.** A package manager generation, run with steps 1 and 2 applied, may be simpler than an OCI runtime. Compare it with `youki` when Laputa's R8 starts. OCI would then be a format to import, not the model.
- **Profiling, symbol lookup and crash dumps.** Upstream `perf` does the job. Reopen for a question it can't answer.
- **More kernel events.** XSH already watches files, reads device events from netlink and uses pidfds. `CONFIG_PSI` is approved [above](#status). Add others with a consumer; no eBPF without one.

**Not adopted:** tracing in the kernel that ships (the census boots its own kernel, and LAP-179 excludes a permanent one), a scoreboard of sovereignty (the execution census already fails on an unlisted program, and Laputa's native census already lists each native component with its reason), and moving implementations into XSH as a goal in itself. The [north star](north-star.md#where-the-line-is) keeps its line through Era 4: XSH replaces glue, not products. Also not adopted from the review of a redesigned Linux userland: one sandbox for everything (Landlock doesn't contain an agent today), a new system ABI (Crabc owns that), and a separate document of principles. Declared application state waits for a feature that needs it, such as clean removal or backup.

### First milestone

1. A Laputa Developer VM is composed and booted on Threadripper.
2. It clones XSH, Laputa, Buildlib and usr with packaged Git, runs fleet tasks through XSH and Buildlib, and compiles and tests XSH inside the guest.
3. That XSH composes a successor generation, which boots, is verified and rolls back.
4. The same packages export a Server image, which iac deploys to a disposable GCP instance.
5. Boxes runs there, administered over IPv6 and Tailscale.

### Dependency closures

Reviewed 2027-01-01 at the owner's request. There is no new replacement campaign. Laputa's [closure order](https://github.com/laputa-systems/laputa/blob/master/docs/roadmap.md#closure-order) separates runtime, construction, bootstrap, maintenance and qualification dependencies, and puts the existing campaigns in sequence. The Developer profile converges on Base plus Git, Buildlib, one Rust toolchain and one C toolchain. The installer (LAP-264) keeps priority.

| Order | Work | Fleet dependency |
| --- | --- | --- |
| 1 | Recipe tools leave the Developer profile (LAP-272) | none |
| 2 | One trimmed Rust toolchain (LAP-273) | none |
| 3 | CMake (LAP-267 to LAP-270), then Mesa (LAP-271) | Producers of imported archives report what their own builds execute |
| 4 | Reproducible regeneration, Linux first (LAP-274) | none |
| 5 | pkg-config metadata in Gluon and PM (LAP-275) | Gluon |
| 6 | Rust without LLVM, then the full bootstrap | Forge, Freight, XLD and Crabc at their own gates |

macOS has the same rule for its build hosts under [STUF-328](../work/tickets/STUF-328.json): no Xcode, no Command Line Tools, and recorded exceptions.

**Maintenance counts.** A dependency is gone only when the next upstream version can be taken without it. Checked-in generator output needs its generator, pinned inputs and a command that reproduces it. Apply this to other repositories when one vendors generated sources.

### Boundaries

- Laputa's 2026-12-17 stabilization direction stands. This campaign is system scope, not desktop scope.
- Asterinas, Crabc and Forge qualification continue independently, and the first Server release does not wait for them. Linux and musl stay the reference.
- Production GCP changes, spending and deploys keep their owner approvals.
- Git is packaged, not rewritten.

## Charter

Read [fleet operations](fleet.md) and [fleet design](fleet-design.md) before fleet work. Sync first and preserve canonical checkouts and user data. Use each repository's current instructions, existing checks and tiered setup. Record local and hosted evidence separately. Do not treat unavailable runners or declarations as passing runtime proof. [TODO.md](../TODO.md) owns deferred tickets.

## Sequence

The former hand-written Sequence table is imported into [fleet/catalog.toml](../fleet/catalog.toml) under `sequence-*` records and existing canonical campaign IDs. [Immutable original table](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#sequence) retains its legacy IDs, exact acceptance language and prerequisite provenance. A proposed imported record is not permission to dispatch; reconcile historical acceptances before starting new dependent work. The dashboard reads the catalog's structured `requires` graph only; it no longer extracts dependency edges from this document.

## Fleet release of 2026-11-28

Use the [fleet-release skill](../.agents/skills/fleet-release/SKILL.md) to resume. Stuff release `c994575c4924` passed all three targets and was installed through `~/usr`. Gluon was qualified in `usr`, Kbvm and Kache. CPython, LLVM and Node are approved in fleet policy after verifying the new archives through buildlib. Stuff and `usr` passed CI with the updated Node pin. The generated owned-tools image built and passed its smoke checks locally on Linux ARM64. [Stuff](https://github.com/laputa-systems/stuff/releases/tag/release-c994575c49248c7d1aaecea830c7d18f1ff8b9f9) · [CPython](https://github.com/laputa-systems/python-build/releases/tag/release-fdb098969e501918275485685ef4298b4c9fb8e3) · [LLVM](https://github.com/laputa-systems/llvm-prebuilt-musl/releases/tag/release-0f53cf4d70cd763315fac18edadff298453c0542) · [Node](https://github.com/laputa-systems/node-build/releases/tag/release-ff57bab5e5c90bf9012c4516b781b07c2d34b790)

- Verified 25 publications across 24 of the 26 selected repositories, including both Pi profiles. Seventeen `~/usr` install tasks completed with smoke checks: Stuff, diff-pretty, e, srv, fastermod, fz, View, Soulseek, Lz, Vault, Ish, Tm, Gluon, CPython, headless Pi, Bylaws and Img.
- Bylaws 0.7.0 is installed through `~/usr` after verifying its published archive. [Bylaws release](https://github.com/joshuarli/swift-bylaws/actions/runs/46227106669)
- Xsh `600f4b1ed563` fixes the signed device-number output found by the macOS release job. The exact high-bit device ID reproduced the bug locally and the fix passed 293 focused tests. Release revision `804bd06c969b` includes the fix, passed CI, and passed its Linux ARM64 release. macOS reported the expected device IDs and failed one test after writes to the shared `/dev/null` changed timestamps between samples. Linux x86-64 failed a timing-sensitive profiler comparison that passed on the prior x86-64 run and in default-branch CI. Both jobs were retried at the same revision. STUF-135 tracked the outcome until `release-087ac355` published the macOS products (closed 2026-12-12). `9fbe430f9b4a` also replaces the shared character device with a private pseudo-terminal. Continuous writes reproduced the macOS fixture failure before the change and the fixed case passed on macOS and pinned Linux ARM64. [Release retry](https://github.com/laputa-systems/xsh/actions/runs/46276492878) · [Device-number fix](https://github.com/laputa-systems/xsh/commit/600f4b1ed56337c6996b39cfe65b4a158f5c78e1) · [Fixture fix](https://github.com/laputa-systems/xsh/commit/9fbe430f9b4a85b7ebb23575e1597fb253ca48a4)
- Img `8bdde4e2ec0f` published after a same-revision retry of the x86-64 release job that hit its timeout during compilation. The revision includes the package fix that reads the buildlib pin from `bootstrap/python.lock`. The published checksums matched the GitHub artifact digests, `sh sync tools img --json` installed the exact macOS binary, and the release verifier passed linkage and lossless image identity checks. [Img release run](https://github.com/joshuarli/img/actions/runs/46266182699) · [Published assets](https://github.com/joshuarli/img/releases/tag/release-8bdde4e2ec0f1665e9abe0406aa77224060c07d5)
- Kache `274cd4812985` passed CI and published for all three targets. The published client and engine archives matched their checksums and reported `2.0.0-rc.2` in a macOS staging directory. The host sync Kache task repairs a missing or invalid installation and has no explicit targeted upgrade operation. [Kache release](https://github.com/joshuarli/kache/releases/tag/release-274cd48129859a47a5fabb5a9d8c23dca4e900ee)
- The new CPython and headless Pi 1.5.0 releases are installed through `~/usr`. The Pi install passed 33 local tests and the host PR checks. The refreshed Node pin serves CI. [CPython and Node host pins](https://github.com/joshuarli/usr/pull/57) · [Pi host pin](https://github.com/joshuarli/usr/pull/58)
- Three CPython consumers still need hosted qualification. Loc's full mutation check exceeds its budget on all three hosted targets. Toolbox's fresh macOS run passed locally and hosted jobs need account billing restored. FFmpeg's native mutation receipts need regeneration under FFB-9. [Loc](https://github.com/joshuarli/loc/pull/40) · [Toolbox](https://github.com/joshuarli/toolbox/pull/33) · [FFmpeg](https://github.com/laputa-systems/ffmpeg-build/pull/91)
- Chromium needs an eligible Apple Silicon runner with at least 80 GiB free after fetching inputs. CHB-38 records the failed preflight and repeat procedure. [Chromium release run](https://github.com/laputa-systems/chromium-build/actions/runs/46216129122)

## Campaign: CI optimization

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-ci1`, `sequence-ci2`, `sequence-ci3`, `sequence-ci4`, `sequence-ci5`, `sequence-ci6`, `sequence-ci7`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-ci-optimization).

Preserve STUF-225's p90 goal, unchanged required checks, runner-minutes and queue/cancel/flake separation, and the historical CI5 approved regression threshold (larger of 20% or two minutes). The accepted baseline and actual observations remain in `fleet/ci/v1/` and the owning tests.

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

### First snapshot dispositions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#first-snapshot-dispositions).

### Rules for this work

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#rules-for-this-work).

### Step 1: ghostty warm measurement (CI4)

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#step-1-ghostty-warm-measurement-ci4).

### Step 2: finish CI1 and commit the first snapshot

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#step-2-finish-ci1-and-commit-the-first-snapshot).

### Step 3: CI6, one fleet-wide kache cache (the largest lever)

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#step-3-ci6-one-fleet-wide-kache-cache-the-largest-lever).

### Step 4: the other CI slices

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#step-4-the-other-ci-slices).

## Campaign: Owned stack integration

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-os1`, `sequence-os2`, `sequence-os3`, `sequence-os4`, `sequence-os5`, `sequence-os6`, `sequence-os7`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-owned-stack-integration).

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

### Plan

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#plan).

## Campaign: Distribution independence

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`distribution-independence`, `fleet-distribution-consumer-cutover`, `fleet-distribution-host-cutover`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-distribution-independence).

Alpine remains supported; Linux musl, macOS arm64 and explicit legacy profiles keep existing hardening/qualification. Native SDK publication, real caller cutover and live host changes remain separate gates; no deployment authority follows from SDK success.

### Era 1 · Prepare and run

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#era-1--prepare-and-run).

### Era 2 · Replace consumer inputs

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#era-2--replace-consumer-inputs).

### Era 3 · Change the host

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#era-3--change-the-host).

## Campaign: Fleet convergence

**Owner direction, 2026-12-27.** The milestone is a real consumer running
the qualified producer with the incumbent absent from the relevant closure.
Record the input commit, output digest, target, workload, before/after results
and negative control. A wrapper, a registry mirror, a passing producer suite
or the disappearance of a manifest row cannot establish that result alone.
Use [Convergence](dependency-dashboard.md#convergence) for the measured gaps.

Prefer XSH for applications, domain logic and orchestration. Share typed XSH
interfaces for systems services. Keep Rust or assembly where the runtime,
kernel, ABI, compiler, reviewed cryptographic implementation, codec or measured
hot path needs it. Favor existing producers and remove redundant work before
extracting another library. Preserve deployment holds and upstream grants.

| Work | First consumer proof |
| --- | --- |
| C0 · Stuff | Compare matched dependency snapshots. Inspect scope, source, actual artifact and exceptions before calling an alternative redundant. |
| C1 · foundations | Check Deser in Kache and Tansu, Smolith in Laputa's mirror and fleet Rustix in eligible native crates. Test real formats, cancellation and OS behavior. Preserve Stuff's independent bootstrap and crates.io publication constraints. |
| C2 · utilities | Review application uses of temporary files, traversal, CLI, signals, encoding and error helpers. Exercise cleanup, permissions and failure behavior before dropping a crate. Leave useful optimized kernels centralized. |
| C3 · shared systems | Compare npm and PyPI process capture and group termination under timeout, output limits and cancellation. Compare acquisition in mirror, npm, PyPI and OCI with separate redirect and registry policies. Share verified byte handling while preserving each publisher's atomicity and recovery. |
| C4 · applications | Replay Stats wire fixtures and a Stuff workflow through XSH. Qualify archives and streaming codecs with CTRS and Gluon. Check decoded images in img and media in Play against Manganese workloads. |
| C5 · adoption | Each new producer names an external consumer and a real workload in the [target list](../fleet/policy/convergence.toml). Record implementation, qualification, release, adoption and retirement separately in the existing campaign evidence. |

Keep xd's durable execution separate from product transactions and leases.
Use the existing publication coordinator for both hosts. Compare the XSH
network interfaces against Smolith, h12tiny and Hickory. Share headless
fixtures across browser control and Tinyland, and qualify generated XWeb
applications through browser parity and removal of handwritten application
code. Keep XTS shadow comparisons and xmcp pilots within their owner gates.
Buildlib targets every eligible build repo and Stats every long-running XSH
service. The table of first consumers records where to start.

### Runtime and provider gates

Crabc is the eventual Linux and Asterinas C runtime for eligible binaries.
Start with XSH and Laputa PID 1, then usr, Buildlib and Stuff, then Kache,
Forge, CTRS, BCTL and Stats, then other Tier 1–3 applications and compatible
external products. Keep macOS on the system runtime. Retain fleet Rustix as
the typed Rust interface. Minimize direct libc crate imports at application
boundaries. Its ABI declarations say nothing about linkage. Use the existing
[Rustix integration](https://github.com/laputa-systems/rustix/blob/main/AGENTS.md#xsh-and-crabc)
and compare raw Rustix on musl, libc-backed Rustix on musl, then
`rustix_use_libc` with the Crabc sysroot on the same kernel. Expand ABI
coverage from real failures. Keep the [release gate](policy-development.md#static-musl-for-owned-linux-builds)
until each target earns an explicit transition.

Extend STUF-148 to one owned Graviola release line wherever the operation,
protocol, CPU and target qualify. Inventory Git pins, forks, vendored copies,
upstream releases, OpenSSL, ring, AWS-LC and overlapping RustCrypto uses.
Preserve independent oracles, BLAKE3's separate role and necessary constant
time and zeroization support. Keep legacy protocol requirements isolated.
Test both modern hardware and the X200 class separately. Require a named
temporary exception and requalification trigger for unsupported paths.
Expose typed operations through XSH. Keep the implementations in the
reviewed provider. Require independent interoperability and workload checks,
output-bound linker evidence and a runtime observation of the selected
provider before claiming migration.

## Campaign: Shared in-process foundations

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-fnd1`, `sequence-fnd2`, `sequence-fnd3`, `node-build-icu`, `sequence-fnd5`, `sequence-fnd6`, `sequence-fnd7`, `sequence-fnd8`, `sequence-fnd9`, `sequence-fnd10`, `sequence-fnd11`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-shared-in-process-foundations).

Keep [shared foundation policy](fleet.md#shared-in-process-foundations), actual consumer adoption, independent archive/DNS/XML/Intl qualification and the existing FND5/FND11 named-consumer holds. Historical measurements are not current acceptance.

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Foundation work queue

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#foundation-work-queue).

### Baseline

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#baseline).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Plan

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#plan).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

## Campaign: Fleet verification

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-v1`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-fleet-verification).

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Baseline

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#baseline).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

### Needs environment

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#needs-environment).

### Execution boundary and non-goals

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#execution-boundary-and-non-goals).

### Reference

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#reference).

## Campaign: Fleet dependency friction

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-f4`, `sequence-f5`, `sequence-f6`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-fleet-dependency-friction).

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Baseline

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#baseline).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

### Needs environment

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#needs-environment).

### Execution boundary and non-goals

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#execution-boundary-and-non-goals).

### Reference

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#reference).

## Campaign: Owned-tool maintenance

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`fleet-owned-tool-controls`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-owned-tool-maintenance).

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Baseline

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#baseline).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

### Needs environment

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#needs-environment).

### Execution boundary and non-goals

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#execution-boundary-and-non-goals).

### Reference

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#reference).

## Campaign: Release archives

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-a1`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-release-archives).

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Baseline

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#baseline).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

### Needs environment

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#needs-environment).

### Execution boundary and non-goals

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#execution-boundary-and-non-goals).

### Reference

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#reference).

## Campaign: Native host

### Goal and state

Production Stuff runs on the native host described in [native host](native-host.md):
the existing Worker entry, its wasm planner and the publication coordinator under
plain Node, with `node:http` serving requests and `node:sqlite` holding
coordinator state. Cloudflare, the Lisa ingress, Versity and the bucket/version
identities are unchanged. Stats runs on native Node/SQLite too.

The cutover landed on 2026-11-26. Native readers took public reads at 04:49 UTC
and the publisher took publication authority at 05:14 UTC through the journaled
handoff. The guest's previous writer units and images were removed the same day.
The native readers reproduced the live contract byte for byte (2,545 requests
over 499 URLs, 0 mismatches), and the native reader is the supported final
reader; the Rust crates remain the publisher and the shared protocol/catalog
libraries.

### Recorded failures (2026-11-26)

| Window (UTC) | What clients saw | Cause | Disposition |
| --- | --- | --- | --- |
| 04:10:02–04:36:48 | Four 500s from the native reader out of about 75,000 requests | undici cancelled the body of a garbage-collected store Response before the entry forwarded it | Reads returned to the previous app at 04:36:48; fixed with a forced-GC regression test (`b013ec18c6`); failure logs now carry method, host and path |
| 05:02:28 | Eight probe requests reset | Caddy reload closed idle keep-alive connections that clients reused | Reload-based route changes stopped |
| 05:12:02 | Two probe requests reset at the reload that installed the health-checked route | same | Last planned reload of the Stuff route; reader restarts use `rollout-reader.sh` |

### Open

- NM7: garbage collection waits on [STUF-301](../work/tickets/STUF-301.json). The post-cutover observation is recorded in
  [native host observation 2026-12-05](evidence/native-host-observation-20261205.md),
  with the GC procedure. The native Node reader is the decision; operations,
  rollout and recovery are in [native host](native-host.md).
- NM8: the guest rename landed in `d1dadbccf53`. The cutover and bucket-copy
  receipts are `5edb1a088ab` and `ed3d84ea3c1`. The remaining live checks and
  cleanup are in [STUF-147](../work/tickets/STUF-147.json).

## Campaign: Platform floor

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-pl2`, `sequence-pl3`, `sequence-pl4`, `sequence-pl5`, `sequence-pl6`, `sequence-pl7`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-platform-floor).

### Goal and state

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#goal-and-state).

### Decisions

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#decisions).

### Enforcement

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#enforcement).

### Baseline

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#baseline).

### Acceptance

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#acceptance).

### Needs environment

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#needs-environment).

### Execution boundary and non-goals

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#execution-boundary-and-non-goals).

### Reference

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#reference).

## Campaign: Buildlib tasks and thin Make shims

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-task-f1`, `sequence-task-f2`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-buildlib-tasks-and-thin-make-shims).

## Campaign: GitHub Actions

Execution state and prerequisite edges: [fleet catalog](../fleet/catalog.toml) (`sequence-gha1`, `sequence-gha2`, `sequence-gha3`). Use `fleet/fleet ready` and the owning repository's existing tickets; unresolved imported rows require reconciliation, not dispatch.

[Original scope, design and evidence at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#campaign-github-actions).

### GHA3 pilot inventory (report only)

Historical design/evidence: [source at migration](https://github.com/laputa-systems/stuff/blob/d786cb7c1f23716a6c3dcaff22aebcc79743078d/docs/roadmap.md#gha3-pilot-inventory-report-only).

## Campaign: Forge sovereignty and GitHub portability

Owner-approved 2026-12-19 Pacific. Niceforge is **Tier 2, demand-driven**; it is not part of the Tier 1 coordinator's active universe by default. The Tier 2 coordinator owns implementation in [Niceforge's canonical campaign](https://github.com/joshuarli/niceforge/blob/master/docs/roadmap.md#campaign-forge-sovereignty-and-github-contract-parity); Stuff owns fleet-side dependency discovery, common portability rules and qualification. Do not divert Tier 1 campaigns or alter production routing. Read-only census may proceed across tiers within existing authority, not a general authorization to implement changes in held/excluded repositories. Preserve the existing scope of each tier coordinator; Stuff's shared contracts and bounded consumer changes require their normal owner/CI gates. Existing CI independence and smolrunners qualification continue independently. The bounded first handoff has landed: 111 eligible repos scanned, 123 fleet operation groups, Niceforge G0-source demonstrated, and one real hosted commit-list endpoint. [Stuff #484](https://github.com/laputa-systems/stuff/pull/484), [usr #251](https://github.com/joshuarli/usr/pull/251) and [Stuff #485](https://github.com/laputa-systems/stuff/pull/485) are merged. Execute the [parallel implementation push](https://github.com/joshuarli/niceforge/blob/master/docs/roadmap.md#sovereignty-execution-push-2026-12-20-pacific) in Tier 2: preservation, read API, domain foundations and consumer integration. Existing authority for deployment, persistent acquisition and cross-tier changes remains in force. Full G0/G1–G4 are open.

- FS0: enumerate the effective catalog (including explicit holds, exclusions, archived state and inaccessible checkouts); scan every eligible repository at a pinned commit for gh subcommands/flags, REST methods/routes/fields, GraphQL documents, SDKs, generated workflows, action locks, credentials/host assumptions, raw/archive/release and git URLs. Classify executable vs documentation/test/vendor, owned vs upstream, dynamic/unknown vs confirmed. Record per-repo scan coverage and failures. Produce a deduplicated machine-readable ledger with source/path/line/revision, semantics, priority, disposition and conformance status; augment using sanitized authorized test observations. Feed Niceforge backlog; no empty search result proves absence. For every consumer record actual pinned revision, installed gh version, source location, required fields/semantics and whether the disposition is native API parity, portable replacement, mirror-only, outage-degraded or unresolved. Include generated/dynamic calls, transitive actions, environment/command files, Git/submodule/LFS and OCI/GHCR dependencies and integration/agent credentials by reference only. Record denominator, scan exclusions, unreadable repos and unresolved queue; do not count sampled reconnaissance as a complete census. Explicitly inventory the [claim protocol](fleet.md#claim-protocol), [TODO mirrors](fleet.md#mirroring-todomd-tickets), xsh/fleet/claims.xsh and todo_issues.xsh: comments, labels, owner search, monotonic comment IDs, author association, timestamp/expiry and conditional legacy ref updates are P0 coordination contracts. Also inventory CLI git subprocesses/remote selection, GitHub-specific agent/MCP integrations, OIDC, deployment/status integrations and external services; mark unavailable dependencies with explicit substitutes or degraded modes rather than assume host substitution works.
- FS1: start read-only incremental GitHub export and replication immediately alongside FS0; preserve Git, metadata, release assets, rules and available CI evidence, with provenance, independent encrypted backups and restore drills. Own upstream source and action bytes via existing mirror and registry infrastructure; don't duplicate registry products. Separate capture/preservation from import and qualification; prioritize Niceforge/Stuff/usr/XSH bootstrap closure and open work before bulk history. Existing mirror manifest only covers installer assets, not GitHub metadata; extend existing storage where appropriate without treating it as a forge backup. Record export gaps, per-resource observation windows, verified generations and independently recoverable off-host backups. Verify critical cross-resource references and separately capture Core/CI/registry/config generations; last poll, observed change and recoverable generation are distinct. Preserve open work and claim/TODO metadata, but historical claims/actors cannot confer live authority. No automatic credential transfer, upstream impersonation or dual-writer mode.
- Fleet portability: evolve existing `xsh/fleet/github.xsh` and usr transport where needed; explicit forge host, distinct REST and GraphQL URLs, git/raw/artifact origins and host-scoped credentials, stable canonical repo identity, no hardcoded owned github.com assumptions. The merged host-profile PRs address the /api/v3 vs /api/graphql mismatch and select a separate enterprise credential; merged #485 scopes forge caches by API base. Qualify actual clients against Core and preserve GitHub defaults. Remaining Git/web/raw/artifact origins, authenticated visibility scope, multiple enterprise identities and cache freshness are consumer-driven work; no production host switch. External upstreams remain explicit and may be unavailable during outage. Keep upstream gh and the existing joshuarli/gh fork unmodified for Niceforge via enterprise host settings; record actual installed versions and prove each applicable command, not a new fork or universal provider abstraction. Add targeted repomod rules only after census and regression fixtures; grandfather existing callers until qualified. Coordinate bounded Tier 1 changes with their owners.
- Qualification: start with fleet.github read paths, repomod fix/PR/check/rules/auto-merge, fleet claim acquire/renew/release/gc, TODO sync and fleet prs, usr ci-campaign/review/sync and XSH release/bootstrap; then Forge, Buildlib, Crabc, kache, Laputa and representative Tier 2/3 repositories. Cover actual workflow semantics, exact assets, required checks, release gate, clean install and self-hosted CI. Prove clean Alpine and Apple Silicon operation with GitHub egress blocked and independently restored data. Apply the Niceforge G0–G4 gates separately (preserved data, read-only restore, development, build/release, promotion). Owner approval required before promotion; GitHub unavailability does not prove its writers are fenced. Stop owned publication/dispatch, record the verified generation, possible divergence and new write authority, quarantine recovered upstream history, reconcile branches, outstanding claims, trusted mirror authors and ticket IDs, and explicitly expire or re-establish claims before any new dispatch; reconcile before explicitly approved failback. No automatic fallback on write failure. Test bootstrap from independent backups even with the original host unavailable.

Initial audit is recorded in the linked Niceforge campaign: catalog enumerated, shared XSH clients inspected, 11 readable workflow directories from 12 probes, eight workflow bodies sampled. Indexed search was incomplete, not an exhaustive fleet scan. Observed surface includes repo/user discovery, Git refs/contents/compare, REST PR and branch protection/rules, status/check-runs, GraphQL batches/rollup/auto-merge/review threads, reactions, release assets, workflow runs/jobs/artifacts and CI contexts, local/reusable/composite actions, cache, matrix and permissions. The normalized census now contains 25 classified and 98 unreviewed fleet operation groups, not a conformance percentage. Prioritize by critical workflow and reach, with actual read/download, claim/TODO, PR/check and publish/install commands as integration gates; no requirement to finish all classification before implementing known slices. Track actual endpoint/field/command coverage, replication completeness/freshness, and resource budgets separately; gates certify a declared scope, and critical dependencies move ahead of their gate irrespective of tier. GitHub/original-host outage is the target, not an implicit promise that all third-party SaaS or the entire public internet can disappear. Target 100% required consumer operations and no unresolved critical dependencies, not GitHub product parity. Five-minute critical-data RPO and 30-minute prepared promotion RTO are stretch targets pending measurement, not guarantees. The Niceforge roadmap owns detailed gates and scope; avoid duplicate competing plans here.

## Campaign: CI independence

### Goal and state

Owner-approved on 2026-12-12. Own the fleet's CI execution in two steps. First,
smolrunners runs the existing GitHub Actions jobs in disposable SmolVM guests on
owned hosts. Later, Niceforge CI runs the same verification without GitHub
executing the job. `joshuarli/niceforge` (private) becomes the monorepo for the
owned CI stack, with `joshuarli/smolrunners` imported under `smolrunners/` and
its history preserved. State on 2026-12-15: P0 and P1 are accepted (Niceforge #2 and #6); P2-IaC
landed (#5), and local x86-64 Alpine runner qualification landed (#7). Linux
live qualification remains blocked by owner provisioning and a musl SmolVM
runtime. P2-macos-ghostty is now first, after the failed Ghostty release run
[49572601064](https://github.com/joshuarli/ghostty/actions/runs/49572601064).
The standalone smolrunners repository stays `IGNORE` as read-only history.
The coordinator owns the campaign (`fleet/catalog.toml`, `campaigns.ci-independence`).

### Decisions

- **macOS first (owner steering 2026-12-15).** P2-macos-ghostty is the immediate
  critical path: Apple Silicon host, disposable macOS arm64 guests with Xcode 27,
  official GitHub runner, and real Ghostty test/lint/release-build cutover. The
  Linux pilot, native Alpine live qualification and kache follow; none blocks
  macOS. Linux no-glibc policy is unchanged. This is a specific macOS delivery
  priority, not a fleet-wide macOS CI gate. See the owning
  [Niceforge milestone](https://github.com/joshuarli/niceforge/blob/master/docs/roadmap.md#p2-macos-ghostty).
  Use owner-approved hardware and scoped credentials; Ghostty is public, so
  isolate each job in a clean VM and enforce trusted workflow admission before
  offering capacity. No persistent personal-host runner, untrusted PR execution
  or implicit release publication.

- **Two engines, one repository.** Niceforge CI and smolrunners stay independent
  consumers of shared runner infrastructure and keep separately deployable
  binaries. Niceforge does not take on GitHub job semantics. smolrunners does not
  depend on Niceforge's compiler, forge, checkpoints or database.
- **No rewrite at import.** smolrunners is imported nearly unchanged. Shared
  libraries are extracted only in P4, after their overlapping implementations and
  semantic differences are identified. Shared host-side infrastructure is written
  in Rust; the TypeScript controller consumes a narrow typed native interface.
- **Deployment belongs to IaC.** Niceforge owns application builds, schemas,
  artifacts and app-specific activation. smolrunners owns job VM lifecycle and
  capacity. IaC owns standing-service deployment, upgrade, rollback, recovery and
  placement through its schema-2 artifact contract. Stuff owns repository policy,
  dependencies and releases; usr owns host provisioning. The iac LIFE session
  owns the IaC side of P2 and the iac roadmap entry.
- **Fleet hosts as they are.** The macOS pilot uses an approved Apple Silicon
  Mac; the independent Linux pilot runs on Threadripper's Alpine/OpenRC host.
- **Musl runners are primary (owner steering 2026-12-14).** The
  [no-glibc policy](policy-development.md#no-glibc-in-fleet-controlled-linux-environments)
  covers owned CI userspace, so a native Alpine/musl guest is the primary fleet
  runner. A Debian runner with a pinned musl build container is a transitional
  compatibility path, Debian/glibc userspace serves only external compatibility
  testing, and Niceforge native musl execution is the long-term independent CI.
  A narrow Debian pilot may still prove GitHub protocol compatibility; Debian is
  not optimized. The .NET runner's dynamic musl dependency closure is an open
  policy question: running on Alpine does not satisfy the static-executable rule.
- **IaC through its command boundary.** Niceforge packages and deploys through
  `iac package` and `iac deploy`, never IaC's implementation modules.
- **One SmolVM distribution, after an inventory.** Niceforge carries 21 patches
  on SmolVM v1.34.2; smolrunners uses v1.36.0 unmodified. The smolrunners pilot
  is not moved onto the patched runtime. In P4 each patch is dispositioned
  (upstream already, owned fork, move above the VM layer, delete with evidence,
  or keep with a contract). No `laputa-systems/smolvm` repository exists yet;
  creating it is part of P4.
- **Provider-agnostic verification.** Workflow YAML orchestrates; build and
  verification live in repository commands (make, buildlib, XSH) that run the
  same way locally, on smolrunners and in Niceforge CI.
- **Historical smolrunners VM results are not qualification.** Some earlier VM
  tests ran stale binaries; only results after the synchronization fix count.

### Sequence

| Phase | Work | Gate |
| --- | --- | --- |
| P0 | Import smolrunners into Niceforge with history; one root build interface, roadmap and TODO; no runtime redesign | Pre-import and post-import component checks agree |
| P1 | Readmit Niceforge to the fleet: remove `IGNORE`, run the repomod audit, reconcile owned tools, buildlib, registries, Rust, frontend and verification | Applicable fleet checks are clean, with exceptions recorded |
| P2 | First macOS arm64 Ghostty cutover; then live Linux smolrunners pilot on Threadripper | Real Ghostty test, lint, release build and verified DMG on owned hardware; live metrics, recovery and exact cleanup |
| P3 | Real fleet workloads (kache first, then XSH and build repositories) through smolrunners labels; CPU/RAM profiles; Docker networking, caching, concurrency and capacity enforcement | Repeatable label-only migration with measured improvement over GitHub-hosted runners |
| P4 | Shared execution infrastructure: one SmolVM distribution, telemetry, image preparation, host supervision, storage and capacity primitives | Both engines keep their independently verified behavior and duplicates are removed |
| P5 | Niceforge native CI runs the fleet's verification commands; compare with GitHub Actions; push-triggered execution and recovery | A representative repository verifies normally without GitHub executing the job |
| P6 | Niceforge becomes authoritative for selected repositories; GitHub stays as mirror, PR integration and status | Builds and verification continue during a GitHub Actions outage |

Execution order (owner steering revised 2026-12-15; prior Linux work retained):

| Slice | Work | Priority |
| --- | --- | --- |
| P2-macos-ghostty | Deliver native macOS arm64 smolrunners and replace Ghostty's `xcode-27` routing in test, lint and release; prove real jobs, artifact handoff, isolation, recovery and cleanup | Critical, first |
| P1-close | Fleet findings and npm mirror closure; Niceforge PR #6 records completion | Closed |
| P2-IaC | Replace the artifact builder's import of IaC's deleted Python modules with `iac package`, in XSH; verify the selected artifact against its descriptor and installed bytes | Critical |
| P2-live | Run the authorized, constrained Linux GitHub pilot; complete operational and repeatable qualification | After macOS |
| P2-musl | Complete live and static-policy qualification of the locally proven x86-64 Alpine runner | After macOS |
| P3-kache | kache as the first Linux fleet workload, with comparative benchmarks | After Linux P2 |
| P3-capacity | Concurrent jobs, job shapes, cache performance, and protection of Threadripper's non-CI workloads from memory and NVMe pressure | High |
| P4-runtime | Consolidate SmolVM and shared execution primitives; reusable VM mechanics move to [fleet virtualization](#campaign-fleet-virtualization-foundation) | Later |
| P5-native | Niceforge native CI adoption | Later |

P3 measures, in priority order: queue-to-start latency, jobs completed per hour,
cold and warm build latency (critical); runner startup overhead, kache hit rate
and transfer cost, CPU and RAM headroom, VM disk amplification (high);
checkpoint and snapshot optimization later. `run-job` starts Docker with the
`vfs` driver and iptables disabled, a limited compatibility baseline; qualify
the Docker implementation before making it a default runner feature. Checkpoint
optimization and a shared cache system are not prerequisites for P3.

### Acceptance

P3 measures GitHub-hosted against owned execution for queue-to-start latency, VM
startup, toolchain acquisition, cold and warm compilation, CPU saturation, RAM
high-water mark and total fleet throughput. The objective is more agents and
repositories making progress at once, not only faster single jobs.

### Needs environment

- P2-macos-ghostty: owner-approved Apple Silicon Mac, compatible macOS/Xcode
  guest inputs, scoped registration and trusted workflow authorization, IaC/usr
  deployment and real GitHub Actions access. See the Niceforge milestone for
  detailed gates; no signing keys or host secrets in the image or guest.

- P2-live: the GitHub App and the private pilot repository exist. The owner
  provisions `/etc/smolrunners/github.json` and `/etc/smolrunners/app.pem` on
  Threadripper (root-only; the key never enters Git or an agent prompt) and
  authorizes `iac deploy smolrunners:pilot --yes`, after P2-IaC reconciles the
  packaging contract (IaC IAC-3 records the host runtime and image as prepared).
- Niceforge's second-host qualification (NICE-52), host sleep fail-stop (NICE-18)
  and checkpoint capacity on Threadripper (NICE-73) remain open.

### Execution boundary and non-goals

- The standalone smolrunners repository becomes read-only history only after the
  import is verified. Its history is preserved throughout.
- No new temporary bootstrap: Niceforge adopts the fleet's accepted buildlib,
  Python-free bootstrap and static-musl capabilities as they land.
- Threadripper builds take a shared build slot and at most 8 CPUs. Avoid
  heavy IO there until IaC re-evaluates its risk.

## Later

- STUF-91: finish the stable Solid 2.0 consumer upgrade when its registry and VM prerequisites are met; Discover remains excluded during rearchitecture.
- STUF-95: qualify repomod performance comparisons and attribution.
- **Rattle feasibility, phase II (owner, 2026-12-19): continue and expand the research spike; no production adoption.** Phase I graduated Rattle into the owned fork [laputa-systems/rattle](https://github.com/laputa-systems/rattle) ([rattle#1](https://github.com/laputa-systems/rattle/pull/1), [stuff#470](https://github.com/laputa-systems/stuff/pull/470)). The fork keeps upstream's compiler, AnTT, skills and x86 model byte for byte at upstream `3237c14`. It publishes a self-hosted toolchain whose stages 4 and 5 are identical ([prerelease](https://github.com/laputa-systems/rattle/releases/tag/release-89219c7a3c973fe91df6983f9f4420112890830e), 38 MB, static musl for x86-64 Linux, with a recorded provenance caveat in RATL-1). Proving the standard library and the `cat` example from the unpacked archive took 487 s cold at an 11.5 GB peak. That number covers only a cold check and says nothing about interactive development. Phase I did not answer the experiment's questions: how hard real Rust ports are, how much agent effort functional verification takes, what proof maintenance costs during normal development, how fast the warm verified edit-to-executable loop is, and whether extending the compiler itself is economically feasible. The deciding question is whether agents can improve Rattle faster than the cost of maintaining its proofs accumulates. Three parallel lanes work from the published toolchain and the immutable upstream pin:
  - **A, dogfood.** Port `stuff-cargo-shard`, then `stuff-url`. Require functional equivalence against the original Rust, not just memory safety. Record dialect changes, proof volume, agent cost and unsupported operations.
  - **B, performance.** Characterize the verified loop against the fleet's Forge and rustc baselines, with proof generation, proof checking, compilation and linking measured separately. Targets, not measurements: warm verified no-op 250 ms or less, small function edit 1 s or less, contract-preserving change 2 s or less, small-crate contract change 5 s or less, aggregate throughput of four concurrent agents, and clean verification characterized first. Investigate reusable verified standard-library artifacts, dependency-precise invalidation, and AnTT cache correctness before any cross-worktree reuse. An unproved build never counts as an equivalent result.
  - **C, evolution (the most important lane).** On a disposable `exp/` branch: add a standard-library operation with its functional contract, make a bounded frontend improvement with a regression test, add one small backend optimization with its correctness proof, then make a later change that forces updating that proof. Recheck the backend proofs independently through AnTT. Record tokens, elapsed time, failed proof attempts, human intervention, compiler rebuild cost and verification outcome.

  The lanes produce a measured feasibility verdict in the fork's `docs/feasibility.md` before any further investment. The fork charter now allows disposable experiments on `exp/` branches while `main` stays the distribution fork. RATL-1 (fleet musl, P2) and RATL-2 (bootstrap resumability, P3) keep their priorities, and neither goes ahead of the research. Forge, XSH and the existing Lean work continue unchanged.
