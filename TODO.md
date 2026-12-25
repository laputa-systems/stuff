Prefix: STUF
Next: 257

New tickets use STUF. RPMD tickets were filed in repomod before it moved into stuff; they keep their IDs.

Review priorities are reviewer-assigned; existing owner-assigned priorities are retained.

## On hold

- **Cargo publish 403** (`PUT .../crates-io/gi/ml/gimli: HTTP 403: forbidden`): the owner authorized the write path on 2026-12-03. A retry no longer hit the 403. It conflicted on a stale local promoted-generation pointer instead, fixed in 175586bed1b. The mirror backlog (435 crates, 87 npm, 4 pypi as of 2026-11-14) is being published.
- **Mirror pollution**: 2006-era packages remain on the mirror, unactioned.
## Tickets

### STUF-225 · P0 · Bring every repository's bottleneck CI job to about 8 minutes at p90

- **Area:** CI optimization
- **Where:** docs/roadmap.md#campaign-ci-optimization; fleet/repomod ci refresh, ci rank, ci snapshot; usr tools/ci-campaign; usr optimize-ci skill
- **Problem:** Owner priority 2026-12-18: fast CI comes before everything else. The committed snapshot (`fleet/ci/v1/index.json`, 2026-12-16 to 12-23, 106 repositories measured) has 27 critical jobs over 8 minutes at p90, but its window predates most of the fixes. On 2026-12-24 the slowest job in each repository's latest successful push and pull-request run was checked instead. Finished since the snapshot: forge #54 (637 s to 402 s), stuff #550 (575-655 s to 413 s on its pull request, 501 s on main), hickory-dns #17 (1127 s to 524 s on Linux), expat-parity #13 (804 s to 406 s), aeneas #12 (940 s to 408 s) and vault #82 (657 s to 461 s); xsh no longer has a push or pull-request job over 8 minutes. Improved but still over: fx #20 runs E2E in the job that builds its binary, which drops one amd64 compile per run (935 s plus 426 s became 896 s; unit shards take up to 845 s), and asterinas #44 cut its firecracker job from 660-780 s to 306 s. asterinas #46 then moved its four jobs to a zstd copy of their image (docs/PUBLISHING.md#recompress-a-ci-image-with-zstd), which cut container start from a median of about 134 s to 88 s; on that pull request ktest took 410 s and regression, still over, 583 s. Still over, slowest job in seconds: tansu 1148, omlx 1107, cmake-build 908, hickory-dns conformance 413-674 (12 test threads gave no gain outside that spread), aincrad2 534 and usr `alpine-vm.yml` 481. stuff `rust` goes over only on a compile-cache miss (398-443 warm, up to 678). play `ctrs.yml` (1268) is advisory and cannot fail a commit. macOS jobs still over: img 1655, swift-bylaws 969, usr `pi-offline-verify.yml` 868, big-pile-of-zig 740, hickory-dns 650 and tm 637. ghostty (1381), mold and rustls have had no run since November. graviola is out of scope while GitHub runs no workflow there (since 2026-12-22). llvm-prebuilt-musl (9795) and zig-build (2674) are toolchain builds, which take a per-project target.
- **Recommendation:** Cut runner minutes first, since they set the shared queue: work that runs without need (xsh above all), then the list slowest first, one repository per lane, each with a P0 ticket in its own backlog and before/after evidence from ci-campaign. Cut per-shard serial setup to about 90 s warm before sharding; measured warm setup is mostly the per-job container image and cache restore (img x86_64: image 34 s and store 12 s of 63 s; asterinas still spends about 88 s starting its container in each job), while buildlib's per-invocation decisions take milliseconds (`tools cache-key` 11.8 ms), so cut image pulls before tuning orchestration (kache has built its Linux image once per run since 2026-12-19); balance shards by recorded duration; Python shards through pytest-parallel, never pytest-xdist. Keep every required check and its failure path. Close when every sufficient repository's critical job is at or under about 8 minutes at p90 and CI5's regression gate holds it there.
- **Fix with:** optimize-ci
- **Effort:** L

### STUF-75 · P1 · Add integrity-verified S3 backup copies and isolated restore proof

- **Area:** Native host durability
- **Where:** deploy/native/store.openrc, deploy/store-copy.py, docs/native-host.md; the store's data and version directories are one recovery unit; the publisher's coordinator state in /var/lib/stuff-native/main/state; crates/stuff-worker/src/coordinator.ts (`current`)
- **Problem:** Fenced backups and known off-host Mac copies are manually made. The native store unit installs log rotation but no recurring backup scheduler. There is no recurring independently verified S3 copy or restore freshness guarantee. Host or disk loss can lose writes after the latest independently verified off-host fence. The owner defers it: no S3 bucket is available (2026-12-18). It needs a bucket, a write-only credential and approval to install the scheduler on the native host. The backup also leaves out the publisher's coordinator state (activation receipts, retirements and the revision). If that database is lost, `current()` silently starts again at revision 0 with empty receipts, and the import path accepts state only while authority is still `legacy`.
- **Recommendation:** Use existing fenced artifacts for protected recurring S3 copies, complete manifests, integrity checks, retention and freshness monitoring. Add a non-production full restore rehearsal measuring RPO/RTO. Keep store data and versions together, distinguish backup storage from the store backend, and resume when the owner can provide a bucket. Include the coordinator state in the same recovery unit, and make starting from an empty coordinator an explicit operator action that is logged, not a side effect of a read.
- **Acceptance:** A full restore into an isolated host, from the S3 copy alone, brings back store data, versions and coordinator state with matching hashes and revisions, with RPO and RTO recorded; a missing coordinator database stops publication instead of reseeding.
- **Fix with:** durable-state
- **Effort:** M
- **Blocked by:** owner: resume the deferred S3 backup work

### STUF-148 · P1 · Remove OpenSSL from fleet products, images, and ordinary CI

- **Area:** Fleet dependencies / TLS
- **Where:** docs/evidence/stuf148-crypto-audit-20261205.md; docs/evidence/stuf148-openssl-ledger.md; fleet/policy/musl-toolchain.toml; the repositories named in STUF-180 to STUF-183
- **Problem:** The fleet's products, owned images and ordinary CI must use the owner's `laputa-systems/graviola` fork rather than OpenSSL. As of 2026-12-05, the graviola musl toolchain image is merged (Stuff #235) and qualified on both architectures, and the ordinary-CI migrations listed in [the ledger](docs/evidence/stuf148-openssl-ledger.md#progress-after-the-audit) are merged. Stuff #236 published that image (`sha256:5f6f992e…`); its srv and tm canaries passed on both architectures, and all twelve consumer digest PRs are merged. Stuff #237 republished the fleet Alpine root (`[alpine_image]` `sha256:2d75a801…`) with Rustls/Graviola libcurl and wget and without mbedTLS or GnuTLS, and its ten consumers are repinned.
- **Recommendation:** Remaining after the 2026-12-05 fresh audit (docs/evidence/stuf148-crypto-audit-20261205.md): no inspected release binary links OpenSSL, LibreSSL, AWS-LC, BoringSSL, mbedTLS, GnuTLS or wolfSSL, and the first-party residuals are STUF-180 (stock Alpine roots ship libssl3 and libcrypto3), STUF-181 (Alpine python3, nodejs, cargo, ca-certificates and similar packages pull OpenSSL, GnuTLS or mbedTLS into builder and test images), STUF-182 (bctl's shipped Hydrogen guest carries GnuTLS, mbedTLS and OpenSSL libraries), STUF-183 (fixture certificates and data made with the OpenSSL, LibreSSL or GnuTLS command-line tools); STUF-184 removed the unused openssl, gnutls-dev and mbedtls3 approvals, Asterinas #6 removed LibreSSL, and Asterinas #8 replaced the osdk image's apt curl, git and wget with the Graviola curl and owned git; by coordinator decision of 2026-12-05 (owner may overrule) that image keeps its Ubuntu base's libssl3t64 (coreutils, python3 and gdb) and libgnutls30t64 (apt, and gdb's libdebuginfod) as a distribution-base residual. Keep the owner-exempt interop peers (hickory-dns BIND and unbound, big-pile-of-zig's LibreSSL OpenSSH, smolith's aws-lc nginx box and its aws-lc approval); node-build's bundled OpenSSL is now an active replacement target (owner, 2026-12-16), with qualification owned by the node-build crypto campaign. By coordinator decision of 2026-12-05 (owner may overrule, recorded in the ledger) the Alpine openssh-server fixture peers in ssh-build, xsh and laputa are interop peers, and the BoringSSL that Bun and Chromium bundle (bun-build, chromium-build, manganese) remains a separate upstream-owned bundled-code boundary; the OpenSSL decision does not automatically reopen BoringSSL replacement. Keep the reference lanes of ledger item 10 out of ordinary CI (laputa #19 moved the trust-update signatures to the Graviola fixture signer; its test X.509 PKI is STUF-200), and finish only after STUF-180 to STUF-183 and the active owned-product OpenSSL replacement gates close, or an explicit owner decision changes their scope.
- **Fix with:** upgrade-the-world
- **Effort:** L
- **Blocked by:** STUF-180, STUF-181, STUF-182

### STUF-236 · P1 · Qualify and promote mold 3.1.0 across the fleet

- **Area:** Fleet · toolchains · CI latency
- **Where:** joshuarli/mold; laputa-systems/buildlib `src/buildlib/xsh/tool_cache.xsh`; `fleet/upgrades.toml`; `fleet/policy/tools-lock.toml`, `musl-toolchain.toml`, `owned-tools-image.toml`; `docker/musl/`; consumer locks; joshuarli/usr
- **Problem:** Owner request 2026-12-24: adopt [mold v3.1.0](https://github.com/rui314/mold/releases/tag/v3.1.0), upstream commit `8293c8b8f50c0fddb35cfb02ec1af445732841c0`. Current canonical musl toolchain uses owned 3.0.0 release `967cac2`; buildlib supports only Linux mold. Upstream now ships native macOS arm64 (Mach-O beta) and both musl targets, and adds ARM64 branch-protection support and several correctness fixes. Upstream reports 1.7x faster Chromium linking on macOS, not a measured fleet speedup.
- **Recommendation:** Run the existing upgrade-the-world campaign, preserving the owned producer and merge tracking. Coordinator owns release naming/layout and integration; parallelize the producer merge/release work, buildlib installer compatibility fixtures, and baseline/consumer inventory (no overlapping writers). Producer: merge the exact upstream commit preserving maintained deltas; retire redundant musl patches only after parity; publish size/SHA-256-verifiable owned archives for x86_64/aarch64 Linux musl and native arm64 macOS with platform aliases `ld.mold`/`ld64.mold`, checksums and provenance. Buildlib: keep legacy two-target lock reads valid while extending new-release generation and target selection to macOS; test archive/alias selection, missing target, checksum rejection and offline cache hit. Do not repoint locks to rui314/mold or add a parallel installer. Qualify producer tests and existing bt Linux canary on both native Linux architectures; additionally qualify XSH and representative C/C++ static PIE links, ELF interpreter/dependencies, hardening notes and segments (BTI/PAC/GCS where applicable), LTO, linker scripts, debug info and deterministic output. Run clean/warm real CI and isolated link timing with the same inputs, linker identity, peak RSS, and concurrency; investigate usr USR-75 rather than asserting it is fixed. Linux promotion: update approved release/locks, musl toolchain archive pins and owned-tools image, rebuild and qualify actual image digests before repinning consumers via repomod; inventory distro mold and hardcoded paths and eliminate unintentional shadowing. macOS promotion separately: use Apple ld as baseline, test native Rust/C/C++/Swift where applicable, Ghostty, XSH and Niceforge on Apple Silicon, then Chromium or a representative large Mach-O link; verify SDK/frameworks, deployment target, debug/dSYM, signing and actual launch. Use per-target explicit selection, retain Apple ld for unqualified consumers and a documented rollback. Keep Windows outside the platform floor; compact-debug remains opt-in. Coordinate usr host rollout only after the relevant producer/buildlib/platform gates. Acceptance: evidence via `repomod upgrades check` and actual selected executable/digest receipts; all applicable consumer CI green, no stale 3.0.0 pin except explicitly recorded fallback or reference, measured before/after link and end-to-end performance by platform, and usr native host qualification. No blanket global linker switch before canaries. Progress, 2026-12-24: The Linux part is done. The release, Buildlib, usr, both shared images and the repositories that pin them use 3.1.0; the images that pull request CI doesn't build were built by hand. Kept on older images on purpose: joshuarli/lab (frozen benchmark snapshot), chromium-build and manganese (paused), and Asterinas, whose image takes only Git, Gluon and CMake from the tools image and moves at its next rebuild. Laputa's ntpd-rs image moved with [laputa #150](https://github.com/laputa-systems/laputa/pull/150). Open: the macOS trials (XSH, Ghostty, Niceforge, a large Mach-O link) on a quiet Mac. `repomod upgrades check` has no evidence for this move: until 2026-12-24 the planner blocked every owned-tool upgrade on a cycle that `fleet/upgrades.toml` did not declare. The proof is each repository's own CI and the image builds, and none was written afterwards to fill the gap. The macOS move can use the planner.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-91 · P2 · Upgrade all Solid consumers to stable 2.0 using the changelog

- **Area:** Fleet · frontend dependencies
- **Where:** fleet/catalog.toml; affected Solid consumer manifests and lockfiles
- **Problem:** The owner reports Solid 2.0 left RC on 2026-11-17 and explicitly requests upgrading every consumer on campaign resumption. Existing consumers and migration requirements have not yet been inventoried. P2 assumed for the requested fleet upgrade; no production defect is claimed.
- **Recommendation:** Remaining: bctl's VM acceptance, which needs a smolvm runtime and a Hydrogen image built with a Chromium archive (bctl#10 moved its web UI to Solid 2.0.4 with typecheck, build and browser specs passing). Done: laputa-ui-dashboard 0.12.0 (#22), smolrunners (#2), stats (#55), bctl (#10) and discover (#48, 1f998fd2, solid-js 2.0.0) are on stable Solid 2; stonks, niceforge and agentctl are IGNORE in the catalog. Stable dev builds throw PRIMITIVE_IN_EFFECT_CALLBACK when an effect is created in a ref callback.
- **Fix with:** upgrade-the-world
- **Effort:** L
- **Blocked by:** external: a smolvm runtime and a Hydrogen image built with a Chromium archive for bctl's VM acceptance

### STUF-128 · P2 · The owned-tools image lacks a pip/venv cpython, other Python minors and an sshd

- **Area:** producers · owned-tools image
- **Where:** stuff `docker/owned-tools/Dockerfile`, `fleet/policy/owned-tools-image.toml`, the python-build and ssh-build exemptions in `fleet/policy/owned-substitutes.toml`
- **Problem:** The published image (v10, `sha256:cd325e1e…`, Stuff #331) ships cmake, cpython, fd, ffmpeg-runtime, git with HTTPS, gluon, jaq, kache and kache-engine, llvm, mold, oxish, rg and ssh on linux/amd64 and linux/arm64, and apk git, ccache and sccache now map to it. Still missing: (1) a pip/venv-capable cpython, which python-build excludes by product decision (its docs/product-targets.md); (2) any Python minor besides 3.15.1, which python-build does not release; (3) sshd: oxish-server is a pre-production server, not an OpenSSH sshd replacement, so xsh's interop fixture and asterinas's kernel-dev image keep openssh-server.
- **Recommendation:** Track pip/venv cpython and other Python minors in python-build and drop the python-build exemptions only when it releases them. Drop the ssh-build exemptions (xsh, asterinas) only when an owned OpenSSH sshd exists.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: python-build releases a pip/venv cpython and other Python minors, external: an owned OpenSSH sshd exists

### STUF-134 · P2 · Roll out one tunnel per native reader

- **Area:** Operations · Ingress
- **Where:** deploy/native/reader-tunnel.openrc and reader-b-tunnel.openrc; iac `inventory/workloads/stuff.toml` and `render/edge/Caddyfile` (iac branch `fix/stuff-ingress`)
- **Problem:** On Threadripper one SSH process, `stuff-reader-tunnel`, still carries both reader forwards (18493 and 18494). If it dies, both upstreams fail together and the health-checked standby cannot help: detection takes up to 45 s (ServerAlive 15 s x 3) plus the 3 s respawn, and public requests get 502s. The units, the Caddy upstreams and the iac records for one tunnel per reader are written and tested, but not installed.
- **Recommendation:** With the owner's approval, run the [ingress rollout](docs/native-host.md#pending-ingress-rollout). It also installs the memory floors of STUF-235 and the first step of the peer-header rename in STUF-147. Close this ticket when killing one tunnel's SSH process leaves the public hostnames answering, and delete the rollout section with it.
- **Fix with:** none
- **Effort:** S

### STUF-147 · P2 · Finish the live native host naming cutover

- **Area:** Native host · naming
- **Where:** Threadripper and its guest stuff-primary; iac `render/edge/Caddyfile`, `render/stats/stats-edge.Caddyfile` and `units/stats/stats-edge-identity.openrc`; deploy/native/, docs/native-host.md. Lisa is offline and out of scope
- **Problem:** The guest rename, the canary publication and the ingress-header rename are done, and the 24-hour window after the 2026-12-21 00:41 UTC release is clean: by 2026-12-24 neither reader had answered a read with 5xx. Four things are left.
  1. The identity service still runs `stuff-native/identity:1`, which reads only `X-OO-Peer`. Image `:3` is on the host and reads only `X-Stuff-Peer`.
  2. No reboot has proved the start order since the fix. The 2026-11-30 and 2026-12-04 boots started `stuff-store` first, but on 2026-12-19 at 20:16 it failed because the Docker daemon was not up, and the registries answered 500 until 00:10. The unit that waits for the daemon (9abf01d5) was installed after that and has not been through a boot. iac's record still had the unit without the wait; its `fix/stuff-ingress` branch corrects that, so merge it before any `stuff:store` deploy.
  3. The non-Stuff sites still send `X-OO-Ingress`, because Nanoshop requires it (`src/identity/tailnet_gateway.ts` at 2621d37).
  4. Old paths are still on the guest: `/root/native-rename-rollback`, five `/etc/{init.d,conf.d}/stuff-native*.pre-*` files, `/var/lib/stuff-native/retired-*`, and five releases older than the live and previous ones. Threadripper still runs `openorange-rollout-watchdog` and has `/opt/openorange-rollout`.
- **Recommendation:** Each step needs the owner's approval.
  1. The [ingress rollout](docs/native-host.md#pending-ingress-rollout) makes Caddy send both peer headers. Then set identity to `:3` in iac, install the unit and restart `stats-edge-identity`: every tailnet site, publishing included, refuses requests for a few seconds, and public reads are not affected. Going back to `:1` is the rollback. Remove `X-OO-Peer` in a later reload.
  2. Restart the guest with [procedure B2](docs/evidence/native-host-observation-20261205.md#b2-stuf-147-planned-guest-reboot). Expect 25 to 45 seconds in which public reads fail too: the R2 replica that B2 mentions was removed on 2026-12-23. Accept when the log shows `stuff-store` starting before the publisher and both readers.
  3. Remove the old header from the other sites after Nanoshop accepts `X-Stuff-Ingress`.
  4. Delete the old paths with [procedure B3](docs/evidence/native-host-observation-20261205.md#b3-stuf-147-retire-the-rollback-set-and-old-state) after steps 1 and 2. The Engine depot `/var/lib/stuff-native/engine` (521 MiB) needs its own decision.
- **Fix with:** none
- **Effort:** M

### STUF-150 · P2 · Decide catalog policy for remaining fork workflow actions

- **Area:** Fleet policy / GitHub Actions
- **Where:** fleet/policy/actions.toml; laputa-systems/hickory-dns, leveldb-rs, rg
- **Problem:** The deterministic workflow-pin sweep cannot finish several fork repositories because their workflows use actions with no approved catalog entry or require cross-major replacements: hickory-dns uses baptiste0928/cargo-install@v3 and codecov/codecov-action@v7; leveldb-rs's test workflow uses deprecated actions-rs/toolchain and actions-rs/cargo; rg's release workflow uses actions/checkout@v4, actions/upload-artifact@v4 and actions/download-artifact@v4, older than the approved v7 and v8 majors. buildlib's workflows now use only approved pins and local actions. Repomod correctly refuses to invent pins or perform unapproved major migrations, and coexistence of those manual findings currently prevents a partial pin PR.
- **Recommendation:** Decide each action's owner-approved disposition: approve exact pins, replace the action with an already approved owned/approved alternative, or record an exemption. After the policy exists, rerun the deterministic fixer; consider separately whether repomod should publish partial pin fixes when only manual unpinned actions remain.
- **Fix with:** gardening
- **Effort:** M
- **Blocked by:** owner: approve a disposition for each remaining fork workflow action

### STUF-180 · P2 · Move owned build, test and guest images off stock Alpine roots that ship OpenSSL

- **Area:** Fleet images / TLS
- **Where:** fleet/policy/musl-toolchain.toml [channels.stable]; the 37 Dockerfiles listed in docs/evidence/stuf148-crypto-audit-20261205.md#first-party-residuals-in-detail; python-build .github/workflows/release.yml runtime_image
- **Problem:** Stock alpine:3.24.2 ships libssl3 and libcrypto3 because its apk-tools links them (probe 2026-12-05: apk info -e and ldd /sbin/apk), while the fleet Alpine root ships neither. On 2026-12-12 the imagestls lane moved the builders and test images of img, loc, lz, srv, tm, vault, e, diff-pretty, fastermod, rustybench, doas-rs, fz, llvm-prebuilt-musl, ffmpeg-build, ssh-build, ctrs, stats, big-pile-of-zig, vpn, laputa's mirror and ntpd-rs, and python-build's runtime stage and release smoke onto the fleet root; each repo's PR merged with green CI, and images that CI does not build were built locally on linux/arm64. Since Stuff #327, linux-musl-toolchain reports stock Alpine bases. Still on stock Alpine: python-build's Dockerfile toolchain stages and bootstrap lock (kept on purpose) and benchmarks/Dockerfile; laputa seed/Dockerfile.host-tools; xsh dev/verify/aeneas/extract.Dockerfile; two manganese oracle Dockerfiles; bctl's Hydrogen rootfs base and ref-* images; and Stuff's docker/musl/Dockerfile BASE_IMAGE and deploy/native/edge images. The musl-toolchain lock still approves stock alpine:3.24.2 as the stable channel.
- **Recommendation:** Repin the remaining Dockerfiles, starting with bctl's Hydrogen rootfs base. The owner approved exemptions (2026-12-12) for python-build's toolchain stages and bootstrap lock, laputa xinfra/fixtures/alpine, xsh crates/oxish-client/fixture, and bctl's reference images. [[stock_alpine_exemptions]] in musl-toolchain.toml carries python-build bootstrap.lock.json, the only one linux-musl-toolchain reports today. Add an entry for each of the others when the rule reports it. Everything else still gets repinned, including xsh dev/verify/aeneas/extract.Dockerfile.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-181 · P2 · Replace Alpine packages that pull OpenSSL, GnuTLS or mbedTLS into owned images with owned producers

- **Area:** Fleet images / TLS
- **Where:** chromium-build config/packages*.lock worlds; manganese oracle/build/config locks; vpn docker/lab.Dockerfile; play docker/linux/Dockerfile; stats agent/build/Dockerfile; python-build, img, fz, llvm-prebuilt-musl and ffmpeg-build Dockerfiles that apk add python3
- **Problem:** On any root, Alpine python3, nodejs, cargo, rustfmt, ca-certificates, iperf3, ffmpeg-dev, mesa-dev and weston resolve libssl3, libcrypto3, mbedtls3 or gnutls (closure from the v3.24 indexes; apk add --simulate on the fleet root and canonical image confirms python3, ca-certificates, iperf3 and openssh-server). chromium-build's builder worlds resolve libssl3, libcrypto3 and mbedtls3 and manganese inherits them; vpn adds python3 and iperf3; play adds weston (GnuTLS, Nettle). Owned Python (python-build), Node (node-build), Cargo (canonical image) and libcurl already exist.
- **Recommendation:** Take python3, nodejs and cargo from their owned producers and ca-certificates-bundle instead of ca-certificates, drop or replace iperf3 and weston where the image does not test them, and re-resolve each builder lock until no closure contains libssl3, libcrypto3, mbedtls3 or gnutls; record any package that cannot move as an owner decision.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-182 · P2 · Remove GnuTLS, mbedTLS and OpenSSL libraries from bctl's shipped Hydrogen guest rootfs

- **Area:** bctl / guest image
- **Where:** joshuarli/bctl guest/audit/attribution.toml rule tls-and-crypto-libs; images/hydrogen/Dockerfile; nanos-hydrogen-* assets of release-445499b0
- **Problem:** bctl's own attribution audit records gnutls, mbedtls, libcrypto3, libssl3, nettle and p11-kit as a gap in the guest rootfs, pulled in by ffmpeg, cups and avahi from the Alpine chromium APK closure, and the nanos-hydrogen release assets ship that rootfs. It is the only shipped first-party artifact found carrying these libraries (STUF-148 audit 2026-12-05).
- **Recommendation:** Trim the ffmpeg, cups and avahi closures from the staged rootfs or replace them with builds that link no TLS library, then make the attribution audit fail on the tls-and-crypto-libs packages and verify the released guest archive with apk info and readelf NEEDED.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: bctl builds and guest qualification are outside the cloud environment's scope.

### STUF-235 · P2 · Keep the public registry tunnel up when Threadripper runs short of memory

- **Area:** Operations · Ingress
- **Where:** /etc/conf.d/experimental-cgroup on Threadripper (owned by usr); docs/vm-foundation.md#host-resource-admission; deploy/native/edge/tunnel.openrc and caddy.openrc; deploy/native/reader-tunnel.openrc and reader-b-tunnel.openrc
- **Problem:** On 2026-12-24 the public registries answered 502 and an XSH release build failed fetching crates. cloudflared lost all four connections at 06:22:43 UTC and had them back by 06:23:52. At 06:23:59 earlyoom found 14.86% of memory available and killed a 29 GB `soong_build` that ran in the experimental tree, while three fx builds from a login session ran outside it. Memory pressure is the likely cause, not a proven one: the kernel has no pressure files to confirm the stall. Nothing on the public path has a memory floor. The engine's 4G does not reach its containers, because the cgroup2 mount has lost `memory_recursiveprot`, so cloudflared, Caddy and the reader tunnel all run with `memory.low` 0. The tree's 32G limit is also above what this host can give it: earlyoom acts before the tree is full.
- **Recommendation:** The units and iac records now set a floor for each of the four; install them with the [ingress rollout](docs/native-host.md#pending-ingress-rollout), which restarts neither cloudflared nor Caddy. Then the owner chooses the tree limit: 26G with memory.high 24G is the [largest round value that fits](docs/vm-foundation.md#host-resource-admission).
- **Acceptance:** With the floors live, a build fills the tree while the public hostnames keep answering. Run it only when the owner agrees to put this host under memory pressure.
- **Fix with:** none
- **Effort:** S

### STUF-237 · P2 · Answer 5xx, not 404, when a registry server cannot read its store

- **Area:** Registry servers
- **Where:** crates/myoci/src/serve.rs and crates/stuff-server/src/serve.rs; crates/stuff-worker/entry.ts (`ociFetch`, a listed manifest whose object is missing)
- **Problem:** `myoci serve` and `stuff-server`, which do not serve the public hostnames, turn every I/O error into 404. The native reader answers 404 for a manifest that its repository view lists but the store does not have, which is corruption rather than an unknown manifest. The native reader's other store failures already answer 500, and a missing bucket now does too, with a test.
- **Background:** The report that started this was probably not a 404 from the registry. On 2026-12-24 at 08:41 UTC an XSH shard failed with `oci.17166969.xyz/xsh/test@sha256:dab9277c...: not found` (run 51546002544). The manifest had been in the store unchanged since 2026-12-13, the OCI `current` pointer did not move that day before 09:51, and Versity answers 404 only for a missing file or bucket, never for a slow or failing one. containerd's resolver explains the message without a wrong answer: it asks `manifests/DIGEST` and then `blobs/DIGEST`, and a 404 on the second replaces a connection failure on the first. For this image `blobs/DIGEST` is always 404, because a manifest is not a blob. No log on either side records the request, so this is the likely cause and not a proven one.
- **Recommendation:** In the two Rust servers keep 404 for missing files and answer 500 for other errors. In `ociFetch` throw when the view lists the manifest and the store returns nothing.
- **Acceptance:** A read of an existing manifest during a store fault gets 5xx from each of the three servers, shown by a test.
- **Fix with:** none
- **Effort:** S

### STUF-239 · P2 · mypypi's networked prime stage can run build backends nobody approved

- **Area:** Registries · PyPI sdist builds · supply chain
- **Where:** crates/mypypi/src/build.rs (`sdist_build_requires`, `prime_build_requirements`); crates/mypypi/README.md; docs/PUBLISHING.md
- **Problem:** `mypypi add --allow-sdist` primes a build cache with the network on, from the requirements the sdist itself declares. The pinned backend file is passed to uv as `--constraints`, which limits versions but is not an allowlist, and nothing passes `--only-binary`. A hostile sdist can declare an unlisted package or a direct URL, and uv then builds it, which runs its code while the network is up. The docs promise the opposite: that an unpinned backend fails and that backends build with no network. Proven on 2026-12-24 with uv 0.13.7 (the repository pins 0.13.6) and the publisher's flags: a requirement `evil @ file://.../evil.tar.gz` compiled and its backend ran. With `--only-binary=:all:` uv refused it. The filesystem sandbox still applies and `--allow-sdist` is opt-in, which limits this to P2.
- **Recommendation:** Before any fetch, refuse a declared requirement that is a direct URL or is not in the pinned backend file. Pass `--only-binary=:all:` to both the compile and the install step, so a gap in that check still cannot run a build with the network on.
- **Acceptance:** A test sdist whose `build-system.requires` names an unlisted package, and one that names a direct URL to an sdist, both fail before any backend runs. The pinned backends still build.
- **Fix with:** security
- **Effort:** M

### STUF-240 · P2 · A stalled publication request body blocks a registry's coordinator and the publisher's shutdown

- **Area:** Native host · publication coordinator
- **Where:** crates/stuff-worker/native/main.mjs (`requestTimeout: 0`, `stop()`); crates/stuff-worker/src/coordinator.ts (`fetch`, the body read inside `blockConcurrencyWhile`); crates/stuff-worker/native/coordinators.mjs (`Serializer`); deploy/native/stuff-native.openrc
- **Problem:** The coordinator reads the request body while it holds the registry's serializer, and neither the server nor the serializer has a deadline for it. One client that stops sending partway blocks every other publication operation for that registry until it disconnects. Reproduced on 2026-12-24 against the built native app: with one stalled cargo body, a concurrent cargo `current` request returned 503 after 20.2 s, npm answered 200, and cargo recovered only once the body finished. From reading, not run: `stop()` ends only blob reads, so the same request also holds up shutdown, and the publisher's OpenRC retry never escalates to KILL.
- **Recommendation:** Read the body, with a size limit and a deadline, before entering the serializer. On shutdown, give open requests a drain deadline and then destroy their sockets.
- **Acceptance:** A native test holds a publication body open: another operation on the same registry succeeds meanwhile, the stalled request ends at its deadline, and SIGTERM exits within the drain deadline.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

### STUF-241 · P2 · repomod fix reports success when a rule could not read its inputs

- **Area:** repomod · fix · error handling
- **Where:** xsh/repomod/apply.xsh (`manual`, `policy_errors`, `attempt`)
- **Problem:** Lint separates violations from operational findings, which mean that a rule could not run, and exits 2 for them. Fix keeps only `kind == "violation"`, so an operational finding vanishes. Proven on 2026-12-24 with a malformed `generated-artifacts.toml`: the check returned `kind=operational`, and apply returned no commit and no message, the same as a clean repository. From reading, not run: the guard against a fixer introducing new errors drops the same rows, so a fix that makes another rule unreadable passes.
- **Recommendation:** Return operational findings from apply as failures, and count them in the guard that compares errors before and after a fix.
- **Acceptance:** Tests show that apply fails with the rule's message when its policy file is malformed, that `repomod fix` exits nonzero for it, and that a fixer which makes another rule operational is rejected.
- **Fix with:** error-model
- **Effort:** S

### STUF-95 · P3 · Qualify repomod performance comparisons and attribution

- **Area:** repomod · benchmarks
- **Where:** xsh/ci/deps_perf.xsh, xsh/ci/suite.xsh, xsh/bench/engines.xsh
- **Problem:** The isolated preview workload verifies content and reports child process resources including XSH startup, and `xsh/bench/engines.xsh` records XSH-versus-Python wall time for offline fleet reads and upgrades ([2026-12-17 baseline](docs/evidence/engine-baseline-20261217.md)), but there is no regression gate, process-tree or memory attribution, or isolated coverage of lint, fix, sync, snapshot and live status. Existing live workloads can access canonical checkouts and external services.
- **Recommendation:** Add isolated representative workloads and process-tree attribution, then qualify interleaved comparisons and a regression gate on an appropriate host. Keep Full manual-only.
- **Fix with:** bench-pyramid
- **Effort:** M

### STUF-96 · P3 · Qualify and retain a small hosted publication mutation check

- **Area:** repomod · publication
- **Where:** xsh/repomod/fix_push.xsh; xsh/repomod/fix_push_test.xsh; xsh/repomod/fix_publication.xsh
- **Problem:** The hosted publication mutation check was once called required but no job, selection or retention was ever qualified, so it is advisory. Publication is protected only by the ordinary suite; six of 127 push_fix_branch mutants survive as recorded equivalence dispositions.
- **Recommendation:** Only if wanted: choose an explicit list of publication functions and a critical regex naming them (push_fix_branch and its refusal checks), never a whole file or the whole inventory. Accept when (1) a hosted job runs the shared gate with that declared scope and fails on a missed mutant, (2) negative controls fail it: delete a refusal test and weaken one refusal branch, (3) the 3x timeout replay selects exactly one mutant, (4) runner cost and wall time are recorded and within a stated budget, and (5) the job is retained by registering the repository in fleet/policy/retention.toml [mutation-lane]. Run it first as advisory, then block only after those controls pass.
- **Fix with:** test-audit
- **Effort:** M
- **Blocked by:** owner: decide whether a hosted publication mutation check is wanted

### STUF-115 · P3 · Verify repomod mutation scope beyond the eight protected decisions

- **Area:** Fleet tests
- **Where:** xsh/ci/mutations.xsh (make repomod-mutants); .github/workflows/repomod-mutation-trial.yml; docs/repomod-mutation.md
- **Problem:** The mutation check protects checkout refusal, upstream fetch, workflow matrix, snapshot entry, fixer publication, checkout path, catalog loading and policy selection decisions (each of the last three added with negative controls); the snapshot beyond entries, the catalog writers, the ignored-rule filtering in lint and fix, and whole-file scope are unverified, so the hosted workflow runs only on its trial branch, its two new shards have not run on a hosted runner, and it is not registered for retention.
- **Recommendation:** Choose the next bounded decision set (the snapshot beyond entries, the catalog writers, or the ignored-rule filtering in `lint_repositories` and fix), add its witness tests and shard, prove it with a negative control, run the shards on the hosted runners, and only then decide whether to register the workflow in fleet/policy/retention.toml.
- **Fix with:** test-audit
- **Effort:** M

### STUF-133 · P3 · Return the Stuff guest's idle memory to the host

- **Area:** Operations · Host
- **Where:** threadripper's Stuff VM unit (`qemu-system-x86_64 ... -m 8192 -drive file=os.qcow2 ...`)
- **Problem:** QEMU keeps every page the guest has touched, so the host holds about 8.2 GiB for the guest regardless of its use; the Stats guest showed the same pattern (4.1 GiB held, under 300 MiB used) until it got a balloon with free page reporting on 2026-11-26 (Stats `e41da366`).
- **Recommendation:** Add `-device virtio-balloon-pci,free-page-reporting=on` and size `-m` to measured need. The change needs a VM restart, which interrupts public reads; do it only with a second serving guest or in an announced window.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** owner: approve an announced restart window or a second serving guest

### STUF-138 · P3 · Finish auditing terminal version output across owned commands

- **Area:** Owned-tool CLI
- **Where:** `fleet/policy/owned-tools.toml`; usr `dotfiles/base/.agents/standards/design-cli.md#owned-tools`; audit in this TODO's introducing commit
- **Problem:** The inventory covered 141 command registrations, including 33 exemptions. The first macOS pass probed 28 owned commands. Eighty in-scope commands still need a runtime probe, and mactop timed out under the tested selector. The introducing commit lists all remaining commands and their evidence status.
- **Recommendation:** Audit both required entry points, `--version` and the `version` subcommand, in each verified producer build. Record missing forms, exact footer matches, redirected machine output, and exit behavior separately. `-v` is optional and must keep its established meaning, including verbose. Record Git's terminal `version` subcommand as a follow-up to its qualified terminal flags. File confirmed gaps in producer backlogs and reuse the existing tickets listed in the audit commit.
- **Fix with:** none
- **Effort:** L

### STUF-155 · P3 · Run the docs-refresh blinded ablation evaluation across the fleet

- **Area:** fleet · docs
- **Where:** ~/usr docs-refresh skill (references/ablation.md); every active managed repository's residual agent instructions
- **Problem:** The fleet docs refresh (closed 2026-12-04) finished maintenance for all 100 active managed repositories, but blinded ablation evaluation ran for none of the 94 that keep repository-resident agent instructions (6 had none, so evaluation was vacuous). No isolated harness exists that runs fresh solvers with an auditable record of injected instructions and tool access, plus blinded grading. The Buildlib pilot on Threadripper verified only the filesystem control: a git-archive seed mounted read-only in image 334e2a27ea1a, networking off, no capabilities, read-only root, private tmpfs; an unprivileged process could not read the original checkout, global usr tree or Docker socket. Residual agent text stays provisional until evaluated. Per-repository receipts: each repository's refs/notes/docs-refresh, or the deleted inventory via `git show <close commit>^:fleet/docs-refresh-inventory.toml`.
- **Recommendation:** Build the harness in usr: fresh solver inside the pilot container with exposure records, a separate judge model grading anonymized diffs. Preregister the nine-slot A/B/C matrix on Buildlib first, then apply the locked prune rule repository by repository.
- **Fix with:** none
- **Effort:** L

### STUF-156 · P3 · Route the docs-refresh residual findings to their owning repositories

- **Area:** fleet · docs
- **Where:** the repositories named below; each repository's refs/notes/docs-refresh receipt
- **Problem:** The docs-refresh lanes recorded findings outside their docs-only slice that no owning backlog tracks yet. Product defects: zstd-rs ruzstd-cli compress defaults to an unimplemented level and panics; vpn CLI usage text may misdescribe server external-ip and a missing pipe; leveldb-rs `cargo test --workspace` fails at base with asyncdb feature-unification E0252; pi-build 9 of 72 tests fail locally; img webpkit comments cite a missing docs/benchmarking.md. Partly audited docs: crabc scope.md, lanes.md and completion-requirements.md still call D23 current; stats operations.md and roadmap.md; xsh SPEC, TESTING, ARCHITECTURE and reference docs; zig-build, python-build and manganese roadmap/evidence docs; kache docs/*.mdx and campaigns/; tf campaign/ reports and roadmap body; usr TODO.md and skill bodies (sampled); bctl unrouted root research.md; laputa-ui-dashboard suite not run (Node 26.12 vs pinned 26.13.1); big-pile-of-zig Z2 tickets BPOZ-21/22/24 and BPOZ-135's ~30 KB problem field, roadmap lines 200 and 867 and bun-supplement.md still calling native x86_64 deferred, and architecture.md's unverified x86_64 host rows and possibly stale host-OpenSSL test entry. Catalog: 19 public repositories with empty tags were never classified and so were not refreshed.
- **Recommendation:** File each product defect in its owning repository's backlog (doas-rs and pi-build already have entries). Audit the remaining docs when their owning campaigns resume. Classify the 19 pending-tag catalog entries, then refresh any that become active.
- **Fix with:** none
- **Effort:** M

### STUF-185 · P3 · The writer host still runs the glibc myoci writer image

- **Area:** registries · OCI writer · production rollout
- **Where:** writer host container stuff-myoci-writer; deploy/myoci-writer-container.sh; docs/PUBLISHING.md#containerized-writer
- **Problem:** STUF-167 moved deploy/myoci-writer-container.sh to the musl Linux image, but a running writer keeps the glibc image stuff-myoci-writer:2026-11-01-manylinux_2_28 until it is restarted from the new script, and agents may not restart production.
- **Recommendation:** Run the rollout in docs/PUBLISHING.md#containerized-writer on the writer host (lisa) with no push in flight, verify the image, Alpine release and unsigned-upload refusal, then after a clean window remove the old image and the .work/linux/*-writer caches. Roll back with the worktree procedure in the same section.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** owner: restart the production writer on lisa

### STUF-186 · P3 · The OCI mirror inventory still mirrors the glibc manylinux_2_28 images

- **Area:** registries · OCI mirror · platform floor
- **Where:** deploy/oci-mirror.toml, deploy/oci-mirror.lock, crates/myoci/tests/mirror.rs, crates/myoci/README.md, docs/PUBLISHING.md
- **Problem:** The mirror's two seed entries copy quay.io/pypa/manylinux_2_28_x86_64 and _aarch64, chosen because the writer image was built on them. After STUF-167 nothing in stuff consumes them, so deploy/ still names manylinux. Replacing or dropping them changes what stuff publish oci mirrors into R2, and what happens to the already published destinations when an entry leaves the inventory is unverified.
- **Recommendation:** Pick the replacement seed (the musl toolchain index the Linux images build from is the natural one), resolve its lock, rewrite the mirror seed test around the new entries, prove with a fake S3 that removing an entry keeps its published repositories readable, then publish with stuff publish oci.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** owner: choose the OCI mirror seed and approve its R2 storage

| Mix | Build | CPU ms per 1,000 requests, median (range) | RssAnon MiB |
  | --- | --- | --- | --- |
  | probes, 10 a second | bb011147 | 410 (360-490) | 74 |
  | probes | a75b7b6b | 1,270 (1,240-1,600), 3.1-3.5 times bb011147 | 111 |
  | probes | a75b7b6b, 0.2.0 producer | 1,180 (1,140-1,340) | 113 |
  | probes | bd137581^ | 420 (350-510) | 75 |
  | probes | bd137581 | 1,300 (1,180-1,750), 3.1-3.95 times its parent | 112 |
  | probes | a75b7b6b with the fix | 460 (400-530), 0.26-0.39 times a75b7b6b | 82 |
  | reads, 10 a second | bb011147 | 2,670 (2,320-3,250) | 127 |
  | reads | a75b7b6b | 2,200 (2,030-2,730), 0.76-1.00 times bb011147 | 140 |
  | reads | a75b7b6b, 0.2.0 producer | 2,440 (2,270-2,700), a75b7b6b is 0.89-1.09 times it | 130 |
  | idle, per minute | all three | 59 ms each | 70 |

Reads plus two probes a second, and a wider read mix (llms.txt, pages, 404, HEAD, conditional, range), showed a75b7b6b at 0.85-0.99 and 0.78-1.08 times bb011147: the extra probe CPU is hidden by the cheaper telemetry in a read-heavy mix, so only 8092 (probes alone) shows it directly. At 120 probes a minute the local extra is about 100 ms a minute against the observed +297 at 8092 (local ratio 3.4 times, observed 4.4 times), so the host's store reads cost more than the fixture's. What is not explained: 8090's rise is about +660 ms a minute, and the local read paths do not reproduce more than the probe share. The guest's Node version before and after the release, and the real store's transport, were not available.

### STUF-189 · P3 · discover's glibc lint CI fails because its pnpm config sets libc: [musl]

- **Area:** Platform floor / discover
- **Where:** joshuarli/discover pnpm-workspace.yaml (supportedArchitectures libc); its lint workflow on the glibc runner
- **Problem:** discover sets pnpm libc: [musl] per the usr standard, so pnpm on the glibc lint runner installs no usable native binding and the lint job fails; the job never runs because private repositories have no hosted CI (docs/fleet.md#private-repositories-merge-without-hosted-ci). The other 10 pnpm projects keep the host default, as Stuff #240 does.
- **Recommendation:** Coordinator decision 2026-12-05 (owner may overrule): drop libc: [musl] from discover to match the other 10 pnpm projects, when discover resumes after its rearchitecture.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** external: discover resumes after its rearchitecture

### STUF-197 · P3 · deploy/test-linux.sh has no offline mode for container tests

- **Area:** CI · network isolation
- **Where:** deploy/test-linux.sh; deploy/musl-linux-image.sh; Makefile test-oci-publish-linux, pipecheck-linux; .github/workflows/ci.yml pipeline-independence
- **Problem:** test-network-isolation reports Stuff's pipeline-independence job (and ecosystem-smoke and mypypi-linux-native) because deploy/test-linux.sh builds the musl image and runs cargo, which fetches crates, inside the test step with no network denial. test-oci-publish's test phase talks only to a fake S3 on 127.0.0.1 and could run offline; pipecheck needs the network because mypypi add downloads six from pypi.org, which is what it proves.
- **Recommendation:** Give deploy/test-linux.sh an offline mode: a networked step that builds the image and runs cargo fetch and the builds, then a test step whose docker run carries a literal --network none; move test-oci-publish-linux onto it. For pipecheck, add a per-step test-network-isolation exemption (coordinator approved one on 2026-12-05; the rule supports only whole-rule catalog overrides today) or give it a local index fixture. Progress, 2026-12-17: branch `fix/stuf-197-offline-linux-tests` (`a2cbb531`) adds `deploy/test-linux.sh --offline` (networked prepare, then `docker run --network none`) and moves `test-oci-publish-linux` onto it. Running the native rule (`network_isolation.check`) on that branch still reports pipeline-independence. Any command in a test job that the rule cannot resolve counts as an exposure, and here the sourced `musl-linux-image.sh` image build is one. The rule also reports six other Stuff jobs on main: ecosystem-smoke, mypypi-linux-native, rust, worker-runtime, and release build and publication-roundtrip. So this branch alone clears nothing. First make the rule count only exposures on the path to a test command, with a per-job exemption for pipecheck. Then land the branch and the other jobs' offline steps against that rule.
- **Fix with:** none
- **Effort:** M

### STUF-201 · P3 · workflow-script-checkout has no validated fixer

- **Area:** repomod · rules
- **Where:** xsh/repomod/workflow_checkout.xsh, docs/policy-development.md, Stuff #290 (3df32ed7)
- **Problem:** The rule reports repository scripts and local `uses: ./path` actions before checkout and distinguishes a later same-job checkout candidate from none. Repair still needs review of checkout inputs, conditions, step dependencies, and existing workspace contents. The historical shck and chromium-build preflight fixtures have no checkout in the affected job; checkouts in their build jobs cannot supply its workspace.
- **Recommendation:** Keep findings manual unless a validated plan can prove that changing checkout preserves the intended repository, ref, path, conditions, and all relevant step and workspace effects. A later checkout cannot safely cross the reported arbitrary script or local action on workflow text alone.
- **Fix with:** none
- **Effort:** M

### STUF-202 · P3 · No producer binary has been built and run with the PL3 CPU floor flags on every target

- **Area:** Platform floor / producers
- **Where:** python-build #54 (c5a3ee6a), node-build #115 (38886120), cmake-build #160 (f0d758d9), ffmpeg-build #102 (728b3157), ssh-build #38 (f5072d38); docs/roadmap.md Platform floor
- **Problem:** The CPU floor flags merged in eight producers take effect at each producer's next release. python-build release-13761cde (2026-12-06) now carries the x86_64 floor flags in its CFLAGS and Rust target cpu (artifact-x86_64-unknown-linux-musl.json) and its release smoke passed on all three targets; cmake-build release-e1ea9105 (2026-12-06) built all three targets. No Node binary has been built with the flags yet; ssh-build's latest release (2026-11-29) predates #38, ffmpeg-build's latest release (2026-11-29) predates #102, and ssh-build and ffmpeg-build were not built for arm64 Linux. A flag mistake in those producers would first show in a released binary.
- **Recommendation:** At each producer's next release qualification, confirm that the build log carries the floor flags and that the binary runs on each target it ships; record the result here and close when node-build, ssh-build and ffmpeg-build are confirmed.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** external: next releases of node-build ssh-build and ffmpeg-build

### STUF-203 · P3 · usr's XSH sync still requires bctl's image zip and handles legacy ffmpeg runtime .tar.gz archives

- **Area:** Release archives / usr
- **Where:** usr tools/sync/sync_archive_tools.xsh (`install_bctl`, `runtime_asset`), tools/sync/sync_locked.xsh, tools/sync/tools.lock.json; buildlib src/buildlib/xsh/tool_lock.xsh and tool_install.xsh
- **Problem:** usr's Python tools/sync/installer.py was retired in usr 03ea18f0 (USR-187, 2026-12-12), and the XSH sync now carries these paths. `install_bctl` downloads the `bctl-*-<triple>.tar.xz` archive and still requires bctl's `nanos-hydrogen-<triple>.zip` image from the latest release. The `release-<sha>` ffmpeg path uses release manifests, while `runtime_asset` keeps the legacy `ffmpeg-*-<triple>-runtime.tar.gz` selector for other tags. usr and Stuff (#297) now pin mold-musl-3.0.0-967cac2 tar.xz; buildlib still accepts older mold .tar.gz asset names in tool_lock and tool_install. The same migration for aincrad2 (IGNORE in the catalog) is pushed at [`1260d70f`](https://github.com/joshuarli/aincrad2/commit/1260d70fbbc6859e3ebffb9a609b20f610e0fefb), not yet landed. Owner: the usr and XSH session.
- **Recommendation:** Have the usr/XSH session move the bctl consumer off the image zip requirement once an equivalent tar.xz release exists, and remove the legacy ffmpeg selector once no supported install path uses it. Keep buildlib's mold fallback until a consumer pin audit proves it is unused; include aincrad2 before claiming the fleet no longer uses mold tar.gz. bctl release qualification is outside the cloud environment's scope.
- **Fix with:** none
- **Effort:** M

### STUF-231 · P3 · Native reader CPU after 68e5ae93bcec: confirm the readiness-probe fix on the host

- **Area:** Native host · Telemetry
- **Where:** crates/stuff-worker/native/main.mjs (readiness route); stuff.native.runtime events; joshuarli/stats#113
- **Problem:** After `native-68e5ae93bcec` (2026-12-21 00:41 UTC) the CPU that `stuff.native.runtime` reports rose at the same request rate: reader 8090 from 857 to 1,518 ms a minute at about 550 requests a minute, reader 8092 from 88 to 385 ms at about 120. 8092 is the standby: Caddy's two sites probe each reader once a second (120 a minute), so its requests are readiness probes alone. Local A/B (2026-12-21, Node 26.14.0 musl, interleaved rounds, process CPU from /proc, fake store and sink) found the cause in bd137581 (`gate replica startup and store readiness`, in #481): the readiness answer went from a static JSON reply to a signed store GET of the `MYCRATES` `current` pointer on every probe (SigV4 through the thread pool, a fetch, two timers, a body read). The producer is not the cause: 0.3.0 and 0.2.0 on the a75b7b6b tree cost the same on probes (1,270 against 1,180 ms) and 0.3.0 is cheaper on reads because it sends 1% of request events. The fix caches a successful store read for two seconds (failures, withdrawal and draining are not cached) and has a regression test. It is on `main` but not on the host: all three instances still run `native-68e5ae93bcec`. By 2026-12-24 its `/metrics` showed 8092 at 335 ms a minute since the start, with one store GET for each of 733,950 probes, and 8090 at 1,335 ms.
- **Recommendation:** After the next native release that carries the fix, read `stuff.native.runtime` for both readers over the first 30 minutes. Close when 8092 is back near 100 ms a minute and 8090 is near 857 at the same request rate. If 8090 stays high, compare the guest's Node version against the previous release's and profile one reader in place with `--cpu-prof`; the readiness path is no longer the suspect. Reproduce with: build `git archive bb011147` (own scratch directory, `node scripts/build-native.mjs`) and this tree (`pnpm run build:native`, wasm-opt on PATH), then `node benches/reader-cpu.mjs --mode probes --variant bb=DIR1 --variant now=build/native/app`, and `--mode reads` or `--mode mix` for the read paths.
- **Fix with:** make-it-fast
- **Effort:** M

### STUF-234 · P3 · Mirror the Alpine packages that mdevd-rs and tinyland's guests pin

- **Area:** Artifact mirror / pinned Alpine packages
- **Where:** laputa-systems/mdevd-rs guest/packages.sha256 and tools/build-qemu-guest.sh; laputa-systems/tinyland tinyland/guest/packages.sha256, tinyland/guest/libinput-packages.sha256 and tinyland/harness/prepare-guest.sh; pins_in_sums in xsh/repomod/dependency_apks.xsh
- **Problem:** `repomod deps apks` skips these three lists, so nothing mirrors their archives. Their paths read `main/PACKAGE.apk`: the scripts supply the x86_64 architecture and the branch, v3.20 for both `packages.sha256` files and v3.23 for the libinput list. The scan reads `REPOSITORY/ARCH/PACKAGE.apk` and assumes the branch of mirror/alpine.toml, v3.24, so adding only the architecture would make it look for the wrong URLs. On 2026-12-23 Alpine still served all 130 rows (44 mdevd-rs, 49 and 37 tinyland; the 44 are also in tinyland's 49). An archive that Alpine drops would break that guest build.
- **Recommendation:** Let `pins_in_sums` also accept `BRANCH/REPOSITORY/ARCH/PACKAGE.apk`, with tests. Then write the lists that way in both repositories, have their scripts fetch `$MIRROR/$PACKAGE` directly, and update tools/test-build-qemu-guest.sh and tinyland/harness/test-guest-lock.py. Refill the mirror with `repomod deps apks --write`, and close when the scan counts the rows and loses none.
- **Fix with:** none
- **Effort:** S

### STUF-242 · P3 · Repository rules skip files and directories they cannot read

- **Area:** repomod · rules · error handling
- **Where:** xsh/repomod/shell_portability.xsh (`walk`); xsh/repomod/language_sources.xsh (`scan_manifests`); xsh/repomod/registry_sources.xsh (`walk`); xsh/repomod/workflows.xsh (`composites`); xsh/repomod/legacy_scripting.xsh; xsh/repomod/ci_workflow.xsh (`default_branch`)
- **Problem:** Several rules walk the checkout themselves and treat a failed directory listing as an empty one, and some do the same for a failed file read. A checkout that is partly unreadable then lints clean. `default_branch` maps a failed git command to null, the same value as a checkout with no recorded default branch. Confirmed by reading. No current checkout is known to be affected.
- **Recommendation:** Give the rules one shared walk that returns an operational finding naming the path when a listing or read fails, and keep the documented skip for files that are not UTF-8. Move the listed rules to it.
- **Acceptance:** A fixture with an unreadable directory gives an operational finding, and lint exits 2, for each listed rule.
- **Fix with:** error-model
- **Effort:** M

### STUF-243 · P3 · A malformed TODO.md stops ticket sync and nothing catches it before merge

- **Area:** Fleet · work tracking
- **Where:** TODO.md; xsh/fleet/todo_issues.xsh; the repository's lint entry point
- **Problem:** The `todo` tool refuses the whole file when one ticket has an unknown field, and `fleet todo sync` and ticket claims read the backlog through it. A `Progress` field did this twice: 3de51f31 removed one from STUF-119, and main carried another in STUF-236 on 2026-12-24, when `todo list` and `todo check` both failed. The file was also out of priority order. No check runs `todo check`, so the breakage shows only when someone next uses the tool.
- **Recommendation:** Run `todo check` from the lint entry point that contributors and CI already use, with the owned `todo` release.
- **Acceptance:** A ticket with an unknown field, or one out of order, fails the repository's ordinary lint.
- **Fix with:** none
- **Effort:** S

### STUF-244 · P3 · A failed release leaves a tag that blocks every rerun

- **Area:** Release workflow
- **Where:** .github/workflows/release.yml (`Create release tag at triggering SHA`, `Create pre-release`, and the two checks for an existing tag)
- **Problem:** The workflow pushes the tag before it creates the GitHub release. If release creation fails, the tag stays, and both existing-tag checks refuse the next run for the same commit. Someone then has to delete the tag by hand. Confirmed by reading; no such failure was looked up. A half-uploaded release is not a risk, because gh uploads to a draft and publishes it last.
- **Recommendation:** Let `gh release create --target` create the tag when it publishes, or let a rerun continue when the tag points at the same commit and has no release.
- **Acceptance:** A rerun after a failure between the two steps publishes the release with no manual tag deletion, and a tag at another commit is still refused.
- **Fix with:** durable-state
- **Effort:** S

### STUF-245 · P3 · repomod release dispatches a second run when it cannot look up the first

- **Area:** repomod · release
- **Where:** xsh/repomod/dispatch.xsh (the `find_run` call before `dispatch_workflow`, and `advance` for the handling that is right)
- **Problem:** Before dispatching, repomod looks for a release run already in progress, but it uses only a successful answer. When the GitHub request fails, it dispatches anyway, so a transient API error can start a duplicate release run. `advance` reports the same failure as an error. Confirmed by reading.
- **Recommendation:** Return the target as an error when `find_run` fails, as `advance` does.
- **Acceptance:** A test with a failing run lookup shows an error state and no dispatch request.
- **Fix with:** error-model
- **Effort:** S

### STUF-246 · P3 · The Python floor rule rewrites a higher minimum down to the fleet's

- **Area:** repomod · Python policy
- **Where:** xsh/repomod/python_requirements.xsh; the same literal in python_standard, python_ci, python_project_edit, lint_workflow, mirror_locks and rule.xsh
- **Problem:** The rule treats the floor as the only accepted value. Running it on 2026-12-24 showed that `>=3.15.1` and `>=3.16` are reported and rewritten to `>=3.15`, and `>=3.16,<4` to `>=3.15,<4`. A project that needs the newer minor would get a pull request that claims support it does not have. No fleet project is affected today. The floor is also written out in about seven modules, so raising it means finding each one.
- **Recommendation:** Accept any lower bound at or above the floor, and only raise lower ones. Define the floor once and import it.
- **Acceptance:** Tests keep `>=3.15.1` and `>=3.16,<4` unchanged and raise `>=3.14`; the floor literal has one definition outside tests.
- **Fix with:** single-source-of-truth
- **Effort:** S

### STUF-247 · P3 · Choosing another catalog does not change the policy the rules read

- **Area:** repomod · configuration
- **Where:** fleet/repomod (sets `REPOMOD_CATALOG`); the rule modules that read `REPOMOD_CATALOG` with a `fleet/catalog.toml` default; xsh/repomod/cli.xsh (`--catalog`)
- **Problem:** `--catalog` selects the catalog for a command, but about 40 lookups in the rules find their policy directory through the `REPOMOD_CATALOG` environment variable instead. The launcher also overwrites that variable, so a value the caller sets is lost. A run meant to be isolated therefore reads the canonical policy files with the other catalog's repositories. Confirmed by reading.
- **Recommendation:** Resolve the catalog once at the command line and pass its policy directory to the rules. Until then, have the launcher keep a value the caller set.
- **Acceptance:** A test runs lint with `--catalog` at a fixture whose policy differs from the canonical one, and the findings follow the fixture.
- **Fix with:** single-source-of-truth
- **Effort:** M

### STUF-248 · P3 · A fix branch that failed to rebuild can still be published at its old tip

- **Area:** repomod · fix publication
- **Where:** xsh/repomod/fix_repository.xsh (the recovery path that restores `branch_head`); xsh/repomod/fix_publication.xsh (`candidate`)
- **Problem:** When rebuilding an existing fix branch fails, the outcome records a failure but still carries the branch's old head. `candidate` refuses only outcomes with a recovery worktree or a `publish` failure, so the stale branch can still go on to publication and automatic merge. Unproven: this comes from reading, and no run was made to show the full path.
- **Recommendation:** Have `candidate` refuse an outcome whose rebuild failed, with a distinct failure rule or state for it.
- **Acceptance:** A test whose rebuild fails on an existing branch shows the failure and no push, pull request or merge.
- **Fix with:** audit-implicit-state-machine
- **Effort:** S

### STUF-249 · P3 · Owned-tool policy names files that usr has removed

- **Area:** Fleet policy · owned tools
- **Where:** fleet/policy/owned-tools.toml (`[producers."joshuarli/usr"]`: `installer` and the `help` sources and tests); xsh/repomod/tools.xsh (`installed`)
- **Problem:** usr replaced its Python tools with XSH (its installer went in usr 03ea18f0 on 2026-12-12), but the policy still names the Python files. On 2026-12-24 `repomod lint --rule owned-tool-support joshuarli/usr` reported missing sources or tests for todo, agent-mail, decide, usage, pi-subagent-bridge and others, and `repomod tools coverage` exited 1 because `tools/sync/installer.py` is gone. A real gap would be lost among these, and the installer's repository references are no longer checked.
- **Recommendation:** Point each entry at the current source and test. Replace the installer scan, which parses Python, with one that reads the lock or XSH file usr installs from, or remove the `installer` field if the lock check already covers it.
- **Acceptance:** `repomod tools coverage` exits 0, and the lint command above reports nothing for usr.
- **Fix with:** single-source-of-truth
- **Effort:** M

### STUF-250 · P3 · Substitute exemptions wait on a ticket that is already closed

- **Area:** Fleet policy · owned substitutes
- **Where:** fleet/policy/owned-substitutes.toml (entries that cite STUF-117, among them the asterinas jq exemption)
- **Problem:** About ten exemptions give STUF-117 as a reason and a condition to reassess them, and STUF-117 is closed. The jq exemption for asterinas cites nothing else, so nobody will be prompted to revisit it. The Python ones also cite STUF-128, which is open. Nothing checks that a cited ticket still exists.
- **Recommendation:** Reassess the jq exemption against the current owned jaq release and drop it if that binary runs there. Remove the closed ID from the others.
- **Acceptance:** No exemption cites a closed ticket, and `repomod lint --rule owned-tool-substitution` stays clean.
- **Fix with:** none
- **Effort:** S

### STUF-251 · P3 · mypypi's macOS deployment target is 15 while the fleet floor is 27

- **Area:** Registries · PyPI wheels · platform floor
- **Where:** crates/mypypi/src/platforms.rs (`MACOS_DEPLOYMENT_TARGET`); crates/mypypi/src/build.rs; docs/platform-floor.md; fleet/policy/platforms.toml
- **Problem:** The platform floor says macOS 27.0 with deployment target 27.0, but mypypi has its own constant, 15.0, for choosing wheels and building sdists. A wheel tagged for a newer macOS than 15 would be refused although every supported Mac can run it. Confirmed by reading; no refused package was found. The Linux and architecture floor is held equal to the policy by tests, and this value is not.
- **Recommendation:** Record the macOS deployment target in `fleet/policy/platforms.toml`, expose it from `stuff-catalog`'s platform module with the existing equality test, and use it in mypypi.
- **Acceptance:** mypypi has no macOS version of its own, a `macosx_26_0_arm64` wheel is accepted, and one newer than the floor is refused.
- **Fix with:** single-source-of-truth
- **Effort:** S

### STUF-252 · P3 · Publishing many large objects can exhaust the publisher's memory

- **Area:** Publishing · object upload
- **Where:** crates/stuff/src/publish/r2/sync.rs (`execute_with_concurrency`, `upload_single`); crates/stuff/src/publish/r2/client.rs (`request.body.to_vec()`); crates/stuff/src/publish/r2/parallel.rs; crates/stuff/src/publish/r2/multipart.rs (`DEFAULT_SINGLE_PUT_MAX`)
- **Problem:** Up to 32 single uploads run at once, each for an object of up to 300 MiB, and each holds the file twice: once as read and once copied into the request. The limit counts objects, not bytes, so the worst case is about 19 GiB. Sixteen 200 MB image layers need about 6.4 GB. Confirmed by reading; memory was not measured.
- **Recommendation:** Move the body into the request instead of copying it, and limit the bytes in flight as well as the number of uploads.
- **Acceptance:** Peak memory for a publication of sixteen 200 MB objects to a fake S3 is measured and stays under the chosen byte limit plus a fixed overhead.
- **Fix with:** make-it-fast
- **Effort:** M

### STUF-253 · P3 · Nothing tests the script that activates and rolls back a Worker release

- **Area:** Native host · deployment
- **Where:** deploy/native/activate-worker.mjs; docs/PUBLISHING.md (the activation and rollback contract)
- **Problem:** The script runs as root on the host and switches the live release, and its documented behavior includes restoring the previous release when activation fails. No test runs it, so a mistake in the recovery path would first show during a failed deployment.
- **Recommendation:** Test it against a temporary root with fake service commands: a good activation, a failed health check that rolls back, and an interruption between the two.
- **Acceptance:** The three cases run in the existing native deployment tests, and breaking the rollback step makes one fail.
- **Fix with:** test-audit
- **Effort:** M

### STUF-254 · P3 · The optional myoci writer keeps abandoned uploads and has no overall request deadline

- **Area:** Registries · OCI writer
- **Where:** crates/myoci/src/writer.rs (`handle_connection`, upload sessions); crates/myoci/src/serve.rs (`read_request`); deploy/r2-multipart.py
- **Problem:** Upload files are removed only on completion, a failed verification or a cancel. A client that disconnects leaves its partial file, up to 20 GiB, for good. Timeouts apply to each read, so a client sending one byte at a time holds a connection slot indefinitely. The multipart helper also gives up on the first 429 or 5xx response, and the whole upload must restart. Confirmed by reading. Push is off on the public readers, so only the separate writer is exposed.
- **Recommendation:** Remove upload sessions idle past a fixed age at startup and periodically, put one deadline on reading a request head, and retry 429 and 5xx in the multipart helper as `deploy/r2-put.py` does.
- **Acceptance:** Tests show that an idle session is removed while an active one is kept, that a slow request head is closed at the deadline, and that one 503 on a part does not fail the upload.
- **Fix with:** lifecycle-concurrency
- **Effort:** M

### STUF-256 · P3 · Five Python test files for shipped helpers are run by nothing

- **Area:** Tests · edge identity · musl and Darwin toolchains
- **Where:** deploy/native/edge/identity/test_identity.py; docker/musl/test-cargo-trust.py; docker/musl/test_archive_cargo_component.py; docker/darwin/test_static_providers.py; docker/darwin/test_cargo_component.py
- **Problem:** No Makefile target, workflow or script names these files, and `make test` runs pytest only in crates/mycrates. The code they cover still ships, including the public edge's identity service and the scripts that package the fleet's Cargo. A regression there would go unnoticed until an image build or the edge failed. Checked by search on 2026-12-24. Run by hand that day, the identity tests passed (11), and the Darwin files gave 1 passed and 3 skipped for lack of native inputs.
- **Recommendation:** Run the ones that need no native inputs from the existing `make test`. Give the others a documented command next to the build that produces their inputs. Delete any that no longer cover shipped code.
- **Acceptance:** Each file is run by a make target, named in a documented release step, or gone, and breaking `identity.py` fails `make test`.
- **Fix with:** test-audit
- **Effort:** S

### STUF-205 · P4 · The macOS smoke's npm installer is new Python automation

- **Area:** CI / XSH migration
- **Where:** .github/workflows/scripts/setup-npm.py, .github/workflows/ci.yml (ecosystem-smoke-macos)
- **Problem:** Stuff #328 moved the macOS ecosystem smoke onto owned Node 26.14.0 and added setup-npm.py, in Python, to install the pinned npm, because the owned Node package ships no npm and the macOS job had no XSH. Owned automation is XSH-first, so this adds to the Python surface the migration has to retire.
- **Recommendation:** Port setup-npm.py and its test to XSH once the macOS job acquires the pinned XSH through buildlib setup, and delete the Python script in the same change.
- **Fix with:** none
- **Effort:** S

### STUF-238 · P4 · Owned Rust release binaries carry their builder's paths

- **Area:** Build repositories / releases
- **Where:** the release profiles of the owned Rust tools; docs/build-repos.md
- **Problem:** Cargo's `trim-paths` profile setting, stable since Rust 1.101, replaces absolute paths in a binary. The installed `rage`, `rg` and `fd` still name `/root/.cargo` and `/root/.rustup` in more than a hundred places each, so the same source built in another directory can give another file. A build through Kache needs nothing: on 2026-12-24 (`nightly-2026-11-09`) one project built in two directories gave identical binaries and shared every cache entry with the setting off, and turning it on changed neither. `xsh` had no home directory paths.
- **Recommendation:** Do not start a campaign. When a release build of an owned Rust tool changes for another reason, set `trim-paths = "object"` in its release profile and check that two directories give the same file. Use a Kache that keys `--remap-path-scope` ([kache #343](https://github.com/joshuarli/kache/pull/343)); older ones warn for every crate.
- **Fix with:** none
- **Effort:** S

### STUF-255 · P4 · Syncing a generation flushes its directories but not its files

- **Area:** Registries · site storage
- **Where:** crates/stuff-store/src/fsync.rs (`sync_tree`); crates/mymirror/src/build.rs (the publish closure and `move_or_copy`)
- **Problem:** `sync_tree` calls fsync on directories only, and mymirror writes its generation with plain writes, renames and copies. After a power loss, a generation the pointer already names could hold empty or short files. Confirmed by reading. The local site can be rebuilt, and uploads check object hashes, so the likely cost is a rebuild.
- **Recommendation:** Have `sync_tree` sync each file before its directory.
- **Acceptance:** A test or trace shows an fsync for every file in a generation before its pointer changes.
- **Fix with:** durable-state
- **Effort:** S

