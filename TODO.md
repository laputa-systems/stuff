Prefix: STUF
Next: 266

New tickets use STUF. RPMD tickets were filed in repomod before it moved into stuff; they keep their IDs.

Review priorities are reviewer-assigned; existing owner-assigned priorities are retained.

## On hold

- **Cargo publish 403** (`PUT .../crates-io/gi/ml/gimli: HTTP 403: forbidden`): the owner authorized the write path on 2026-12-03. A retry no longer hit the 403. It conflicted on a stale local promoted-generation pointer instead, fixed in 175586bed1b. The mirror backlog (435 crates, 87 npm, 4 pypi as of 2026-11-14) is being published.
- **Mirror pollution**: 2006-era packages remain on the mirror, unactioned.
## Tickets

### STUF-225 · P0 · Bring every repository's bottleneck CI job to about 8 minutes at p90

- **Area:** CI optimization
- **Where:** docs/roadmap.md#campaign-ci-optimization; fleet/repomod ci refresh, ci rank, ci snapshot; usr tools/ci-campaign; usr optimize-ci skill
- **Problem:** Owner priority 2026-12-18: fast CI comes before everything else. The committed snapshot (`fleet/ci/v1/index.json`, 2026-12-16 to 12-23, 106 repositories measured) has 27 critical jobs over 8 minutes at p90, but its window predates most of the fixes. On 2026-12-24 the slowest job in each repository's latest successful push and pull-request run was checked instead. Finished since the snapshot: forge #54 (637 s to 402 s), stuff #550 (575-655 s to 413 s on its pull request, 501 s on main), hickory-dns #17 (1127 s to 524 s on Linux), expat-parity #13 (804 s to 406 s), aeneas #12 (940 s to 408 s) and vault #82 (657 s to 461 s); tansu #110 and #111 took its slowest job from 1128-1738 s to 263-435 s on 2026-12-25; xsh no longer has a push or pull-request job over 8 minutes. Improved but still over: fx #20 runs E2E in the job that builds its binary, which drops one amd64 compile per run (935 s plus 426 s became 896 s; unit shards took up to 845 s); fx #22 then builds the binary once per architecture (E2E 372 s, first shards 356 and 453 s; the arm64 build still takes 585 s and needs its own fix); and asterinas #44 cut its firecracker job from 660-780 s to 306 s. asterinas #46 then moved its four jobs to a zstd copy of their image (docs/PUBLISHING.md#recompress-a-ci-image-with-zstd), which cut container start from a median of about 134 s to 88 s; on that pull request ktest took 410 s and regression 583 s. asterinas #47 split `regression` in two, at 280-404 s each (747 s p90 before), and usr #343 split `pi-offline-verify.yml` on macOS, at 395-463 s each (923 s p90 before). big-pile-of-zig #159 moved work between its Linux shards: the slowest job went from a 504 s p90 to 461 and 398 s on its pull request. The p90 of all three on their default branches still has to be measured. Still over, slowest job in seconds: asterinas `ktest` 508-611 on two main pushes, omlx 1107 (a macOS test job; only more hosted macOS jobs would shorten it, and it uses pytest-xdist, which policy disallows, so it needs an owner decision), hickory-dns conformance 413-674 (4,338 `docker exec chmod` calls cost 243 of 1,270 s; hickory-dns #20 removes them and splits the suites), aincrad2 534 and usr `alpine-vm.yml` 481. stuff `rust` meets the target since #550 (45 runs: median 398, p90 457, maximum 527), but no full compile-cache miss has happened since. play `ctrs.yml` (1268) is advisory and cannot fail a commit. macOS jobs still over: img 1655, swift-bylaws 969, hickory-dns 650 and tm 637. ghostty (1381), mold and rustls have had no run since November. graviola is out of scope while GitHub runs no workflow there (since 2026-12-22). llvm-prebuilt-musl (9795), zig-build (2674) and cmake-build (577-938 when its inputs change, 75-130 otherwise) are toolchain builds, which take a per-project target.
- **Recommendation:** Cut runner minutes first, since they set the shared queue: work that runs without need (xsh above all), then the list slowest first, one repository per lane, each with a P0 ticket in its own backlog and before/after evidence from ci-campaign. Cut per-shard serial setup to about 90 s warm before sharding; measured warm setup is mostly the per-job container image and cache restore (img x86_64: image 34 s and store 12 s of 63 s; asterinas still spends about 88 s starting its container in each job), while buildlib's per-invocation decisions take milliseconds (`tools cache-key` 11.8 ms), so cut image pulls before tuning orchestration (kache has built its Linux image once per run since 2026-12-19); balance shards by recorded duration; Python shards through pytest-parallel, never pytest-xdist. The next cut in big-pile-of-zig is splitting its 1,298 ZXSH tests, which run in one process. Keep every required check and its failure path. Close when every sufficient repository's critical job is at or under about 8 minutes at p90 and CI5's regression gate holds it there.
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

### STUF-263 · P1 · Move every Lean project to the Buildlib-locked Lean 4.37.1

- **Area:** Fleet toolchain / CI
- **Where:** `lean-toolchain` files in xsh (three), aeneas (two), ish `formal/`, millipede, tansu `formal/` and rattle `x86-model/`; Buildlib source locks; laputa-systems/xsh branch `dot/xsh-lean-4-37-1`
- **Problem:** The owner asked on 2026-12-18 for the fleet to move to Lean 4.37 through a Buildlib lock, for faster proofs and CI. On 2026-12-25 xsh, ish, millipede and tansu pin 4.35.0, aeneas 4.36.0 and rattle 4.33.1. Only sc4 is on 4.37.0, and it is not locked by Buildlib. xsh goes first, as XSH-623.
- **Recommendation:** After XSH-623 lands, reuse its Buildlib lock (upstream release, archive size and SHA-256 per target) and move the others in parallel, one pull request each. Keep Lean and Lake from the same archive, align `lean-toolchain` and the Lake manifests with it, change the cache keys, and remove direct downloads. Keep theorem statements, proof coverage, the axiom policy and required checks: no new `sorry` or `admit`. Confirm first whether rattle is a fork that should follow its upstream instead.
- **Acceptance:** Every Lean project in the catalog resolves the locked toolchain, or its exception is recorded here with a reason; its proofs pass on Linux x86-64, and on arm64 where supported; each commit gives cold and warm proof build times before and after on the same machine.
- **Fix with:** upgrade-the-world
- **Effort:** M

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
- **Problem:** The guest rename, the canary publication and the ingress-header rename are done, and the 24-hour window after the 2026-12-21 00:41 UTC release is clean: by 2026-12-24 neither reader had answered a read with 5xx. Four things are left. (1) The identity service still runs `stuff-native/identity:1`, which reads only `X-OO-Peer`. Image `:3` is on the host and reads only `X-Stuff-Peer`. (2) No reboot has proved the start order since the fix. The 2026-11-30 and 2026-12-04 boots started `stuff-store` first, but on 2026-12-19 at 20:16 it failed because the Docker daemon was not up, and the registries answered 500 until 00:10. The unit that waits for the daemon (9abf01d5) was installed after that and has not been through a boot. iac's record still had the unit without the wait; its `fix/stuff-ingress` branch corrects that, so merge it before any `stuff:store` deploy. (3) The non-Stuff sites still send `X-OO-Ingress`, because Nanoshop requires it (`src/identity/tailnet_gateway.ts` at 2621d37). (4) Old paths are still on the guest: `/root/native-rename-rollback`, five `/etc/{init.d,conf.d}/stuff-native*.pre-*` files, `/var/lib/stuff-native/retired-*`, and five releases older than the live and previous ones. Threadripper still runs `openorange-rollout-watchdog` and has `/opt/openorange-rollout`.
- **Recommendation:** Each step needs the owner's approval. (1) The [ingress rollout](docs/native-host.md#pending-ingress-rollout) makes Caddy send both peer headers. Then set identity to `:3` in iac, install the unit and restart `stats-edge-identity`: every tailnet site, publishing included, refuses requests for a few seconds, and public reads are not affected. Going back to `:1` is the rollback. Remove `X-OO-Peer` in a later reload. (2) Restart the guest with [procedure B2](docs/evidence/native-host-observation-20261205.md#b2-stuf-147-planned-guest-reboot). Expect 25 to 45 seconds in which public reads fail too: the R2 replica that B2 mentions was removed on 2026-12-23. Accept when the log shows `stuff-store` starting before the publisher and both readers. (3) Remove the old header from the other sites after Nanoshop accepts `X-Stuff-Ingress`. (4) Delete the old paths with [procedure B3](docs/evidence/native-host-observation-20261205.md#b3-stuf-147-retire-the-rollback-set-and-old-state) after steps 1 and 2. The Engine depot `/var/lib/stuff-native/engine` (521 MiB) needs its own decision.
- **Fix with:** none
- **Effort:** M

### STUF-150 · P2 · Decide catalog policy for remaining fork workflow actions

- **Area:** Fleet policy / GitHub Actions
- **Where:** fleet/policy/actions.toml; laputa-systems/hickory-dns, leveldb-rs, rg
- **Problem:** The deterministic workflow-pin sweep cannot finish several fork repositories because their workflows use actions with no approved catalog entry or require cross-major replacements: hickory-dns uses baptiste0928/cargo-install@v3 and codecov/codecov-action@v7; leveldb-rs's test workflow uses deprecated actions-rs/toolchain and actions-rs/cargo; rg's release workflow uses actions/checkout@v4, actions/upload-artifact@v4 and actions/download-artifact@v4, older than the approved v7 and v8 majors. buildlib's workflows now use only approved pins and local actions. Repomod correctly refuses to invent pins or perform unapproved major migrations, and coexistence of those manual findings currently prevents a partial pin PR.
- **Recommendation:** Decided (owner, 2026-12-25): use only already approved actions from `fleet/policy/actions.toml` (replace or remove unapproved/deprecated actions and move older majors to the approved pins). rg is done. hickory-dns #19 and leveldb-rs #10 carry the other two and wait for GitHub macOS runners; leveldb-rs's tests pass on a local arm64 Mac in both feature sets. After merging them, run repomod's workflow-pin lint on all three.
- **Acceptance:** hickory-dns, leveldb-rs and rg workflows use only SHA-pinned actions approved in `fleet/policy/actions.toml`, and repomod workflow-pin lint passes on all three.
- **Fix with:** gardening
- **Effort:** M

### STUF-180 · P2 · Move owned build, test and guest images off stock Alpine roots that ship OpenSSL

- **Area:** Fleet images / TLS
- **Where:** Stuff docker/musl/Dockerfile and deploy/native/edge; laputa seed/Dockerfile.host-tools; crabc docker/Dockerfile, docker/Dockerfile.aarch64 and compat/allocator/Dockerfile.aarch64; chromium-build Dockerfile; oxwifid Dockerfile.release; ctrs examples/devbox/Dockerfile; lab lab/guest/Containerfile; gamefab dev/native/ffmpeg.Dockerfile; bctl and manganese; fleet/policy/musl-toolchain.toml [channels.stable]
- **Problem:** Stock Alpine images ship libssl3 and libcrypto3 because their apk-tools links them; the fleet Alpine root ships neither. A survey of every Dockerfile at origin/HEAD on 2026-12-25 found these owned images still on a stock root. Built and published by digest: Stuff's musl toolchain image (BASE_IMAGE alpine:3.24.2) and laputa's host-tools base (alpine:3.21, digest in seed/images.lock). Running on the live host: the Caddy and identity images in deploy/native/edge. Built only on arm64: crabc's three AArch64 images and oxwifid's release builder. Needs a Chromium build: chromium-build. Examples and test tools: ctrs's devbox (alpine:3.23), lab's guest (python:3.15-alpine) and gamefab's FFmpeg image (alpine:3.23). Paused: bctl's Hydrogen rootfs base, guest harness and webmcp images, and three manganese oracle images. Two more move on the unmerged branches `fix/alpine-roots` of python-build (benchmarks/Dockerfile) and xsh (dev/verify/aeneas/extract.Dockerfile). The musl-toolchain lock still approves stock alpine:3.24.2 as the stable channel.
- **Recommendation:** Merge the two branches. Repin the test and example images next, then each published image together with its next publication. The AArch64 images need an arm64 host. The edge images need an owned base for Caddy and Python and a deployment. The owner approved exemptions (2026-12-12) for python-build's toolchain stages and bootstrap lock, laputa xinfra/fixtures/alpine, xsh crates/oxish-client/fixture, and bctl's reference images. [[stock_alpine_exemptions]] in musl-toolchain.toml carries python-build bootstrap.lock.json, the only one linux-musl-toolchain reports today. Add an entry for each of the others when the rule reports it.
- **Acceptance:** Every owned Dockerfile outside the approved exemptions starts from the fleet Alpine root or the canonical musl image, and [channels.stable] no longer names a stock image as a base.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-181 · P2 · Replace Alpine packages that pull OpenSSL, GnuTLS or mbedTLS into owned images with owned producers

- **Area:** Fleet images / TLS
- **Where:** chromium-build config/packages*.lock; play docker/linux/Dockerfile; python-build benchmarks/Dockerfile; xgit tools/linux/Dockerfile; gamefab dev/native/ffmpeg.Dockerfile; ctrs examples/devbox/Dockerfile; laputa seed/Dockerfile.host-tools; crabc AArch64 images; iac boxes/image/packages.lock; niceforge smolrunners/sources.lock.json; Stuff docker/musl/Dockerfile; bctl and manganese
- **Problem:** On any root, these Alpine packages bring a listed TLS library (v3.24, checked with `apk add --simulate` on the fleet root on 2026-12-25). `ca-certificates` and Alpine `python3` bring libcrypto3, python3 also libssl3, and `perf`, `gdb` and `libva-dev` bring python3. `weston` brings GnuTLS through pipewire-libs and libcamera. Remaining users: chromium-build's three builder locks (ca-certificates, cargo, nodejs, python3 and ffmpeg-dev, which also brings mbedTLS), inherited by manganese; play (weston); python-build's benchmark image (python3 and perf); xgit's qualification host (apache2, curl-dev, gnupg and openssh-client-default for Git's own suite); gamefab (ffmpeg, also mbedTLS); ctrs's devbox (docker and python3); laputa's host-tools (ca-certificates); crabc's AArch64 images (ca-certificates, python3 and rustup); Stuff's musl image build stage (gpgme-dev, which brings GnuTLS). Two locks hold the libraries for something that runs outside a test: iac's box image (openssh, curl, tmux and apk-tools) and niceforge's arm64 runner (Alpine nodejs). bctl is in STUF-182. Two repositories lose their packages on the unmerged branches `fix/alpine-roots`: ffmpeg-build (ca-certificates and libva-dev) and vpn (iperf3, replaced by iperf 2).
- **Recommendation:** Merge the two branches. Owner decisions: whether xgit's Git suite servers, ssh-build's openssh-server and tmux fixture and python-build's benchmark interpreter, which its recorded baselines compare against, stay as named peers. Producer work first: an ffmpeg-build profile with the rawvideo demuxer, the fade filter, libx264 and libmp3lame for gamefab; a compositor for play's tests, from Tinyland or a weston build without PipeWire; and owned sshd, tmux and curl packages for iac. niceforge can take node-build's arm64 Node. Re-resolve chromium-build's locks with its next browser build, taking Python, Node and Cargo from their owned producers and ca-certificates-bundle.
- **Acceptance:** No owned Dockerfile or package lock outside a recorded peer or exemption resolves libssl3, libcrypto3, mbedtls3 or gnutls.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-182 · P2 · Remove GnuTLS, mbedTLS and OpenSSL libraries from bctl's shipped Hydrogen guest rootfs

- **Area:** bctl / guest image
- **Where:** joshuarli/bctl guest/audit/attribution.toml rule tls-and-crypto-libs; images/hydrogen/Dockerfile; nanos-hydrogen-* assets of release-445499b0
- **Problem:** bctl's own attribution audit records gnutls, mbedtls, libcrypto3, libssl3, nettle and p11-kit as a gap in the guest rootfs, pulled in by ffmpeg, cups and avahi from the Alpine chromium APK closure, and the nanos-hydrogen release assets ship that rootfs. It is the only shipped first-party artifact found carrying these libraries (STUF-148 audit 2026-12-05).
- **Recommendation:** Trim the ffmpeg, cups and avahi closures from the staged rootfs or replace them with builds that link no TLS library, then make the attribution audit fail on the tls-and-crypto-libs packages and verify the released guest archive with apk info and readelf NEEDED.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: the owner paused bctl; resume on the owner's explicit instruction. The Mac can build and qualify the guest and the cloud limit no longer applies.

### STUF-235 · P2 · Keep the public registry tunnel up when Threadripper runs short of memory

- **Area:** Operations · Ingress
- **Where:** /etc/conf.d/experimental-cgroup on Threadripper (owned by usr); docs/vm-foundation.md#host-resource-admission; deploy/native/edge/tunnel.openrc and caddy.openrc; deploy/native/reader-tunnel.openrc and reader-b-tunnel.openrc
- **Problem:** On 2026-12-24 the public registries answered 502 and an XSH release build failed fetching crates. cloudflared lost all four connections at 06:22:43 UTC and had them back by 06:23:52. At 06:23:59 earlyoom found 14.86% of memory available and killed a 29 GB `soong_build` that ran in the experimental tree, while three fx builds from a login session ran outside it. Memory pressure is the likely cause, not a proven one: the kernel has no pressure files to confirm the stall. Nothing on the public path has a memory floor. The engine's 4G does not reach its containers, because the cgroup2 mount has lost `memory_recursiveprot`, so cloudflared, Caddy and the reader tunnel all run with `memory.low` 0. The tree's 32G limit is also above what this host can give it: earlyoom acts before the tree is full.
- **Recommendation:** The units and iac records now set a floor for each of the four; install them with the [ingress rollout](docs/native-host.md#pending-ingress-rollout), which restarts neither cloudflared nor Caddy. Then the owner chooses the tree limit: 26G with memory.high 24G is the [largest round value that fits](docs/vm-foundation.md#host-resource-admission).
- **Acceptance:** With the floors live, a build fills the tree while the public hostnames keep answering. Run it only when the owner agrees to put this host under memory pressure.
- **Fix with:** none
- **Effort:** S

### STUF-264 · P2 · repomod lint repeats work inside three of its rules

- **Area:** repomod / performance
- **Where:** `xsh/repomod/platform_support.xsh`, `action_uses.xsh` (`offset`, `position`), `rust_collections.xsh` (`mask`)
- **Problem:** On 2026-12-25 a lint with 72 rules used 127 s of CPU on xsh, 51 s on laputa and 38 s on stuff, on a busy host. `xsht profile` shows repeated work: `platform_support` calls a regex find 2.6 to 3.3 million times per lint (16 to 32% of the run), `action_uses` counts characters from the start of the file for each use (up to 17%), and `mask` is 40% of the XSH run.
- **Recommendation:** Fix the three in their source; that is cheaper than compiling them. Then profile once more and stop if nothing of the same kind is left.
- **Acceptance:** The complete findings on xsh, laputa and stuff are identical before and after, the changed helpers have tests, and interleaved CPU times are recorded.
- **Fix with:** make-it-fast
- **Effort:** M

### STUF-95 · P3 · Benchmark repomod fix, sync, snapshot and status in isolation

- **Area:** repomod · benchmarks
- **Where:** xsh/bench/engines.xsh, xsh/bench/compare.xsh; xsh/ci/deps_perf.xsh, xsh/ci/suite.xsh
- **Problem:** `xsh/bench/engines.xsh` covers fleet reads, upgrades and a six-rule lint of a scratch clone, with process-tree CPU time, peak memory and a `--base` comparison that fails on CPU growth. On 2026-12-25 threadripper, with its agent memory budget fully committed, two comparisons of identical trees stayed within 3.5% at five rounds, an injected 11.0% lint slowdown failed the default 10% limit, and an 8.4% one passed it. Nothing runs the comparison automatically. `fix`, `sync`, `deps snapshot` and `status` have no isolated workload: they need a GitHub stand-in, and `deps snapshot` writes into its own source tree. CPU time is a total for the tree, not split by process. The live `make bench` phases can still read canonical checkouts and external services.
- **Recommendation:** Add those four commands against a local fake GitHub such as `xsh/repomod/lint_fake.xsh`. Then choose a quiet host for the gate and lower the limit to what identical trees show there. Keep Full manual-only.
- **Acceptance:** Each of the four commands runs in `engines.xsh` with no external request, and the gate runs on a named host with a limit its identical-tree runs support.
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

### STUF-115 · P3 · Verify repomod mutation scope beyond the ten protected decisions

- **Area:** Fleet tests
- **Where:** xsh/ci/mutations.xsh (make repomod-mutants); .github/workflows/repomod-mutation-trial.yml; docs/repomod-mutation.md
- **Problem:** The mutation check protects the ten decisions docs/repomod-mutation.md lists, each proved on Linux x86-64. The snapshot beyond its entries, the catalog writers and whole-file scope are unverified. The hosted workflow runs only on its trial branch, none of the ignored-rule shards has run on a hosted runner, and it is not registered for retention. All ten shards passed locally on Linux x86-64 on 2026-12-25 (`make repomod-mutants`, 22 s). The trial branch `ci/deslop-repomod-mutation` no longer exists on origin, so every pull request skips the job.
- **Recommendation:** Push the trial branch again and open a pull request from it, so the ten shards run on the hosted runners (Linux arm64 and macOS), then decide whether to register the workflow in fleet/policy/retention.toml. Take the catalog writers or the snapshot beyond its entries as the next decision set only if that trial earns its place.
- **Acceptance:** Every shard has passed on both hosted runners, and retention.toml either registers the workflow or the ticket records why not.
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

### STUF-138 · P3 · Finish the version output of the commands whose repositories could not take a change

- **Area:** Owned-tool CLI
- **Where:** `fleet/policy/owned-tools.toml`; usr `dotfiles/base/.agents/standards/design-cli.md#owned-tools`; the per-command results in `724071ec`
- **Problem:** The tier 1 and untiered producers are fixed or have an open change, and every other producer with a backlog has a ticket. Open changes: `bun-build` #13 (help footer) waits for the macOS and x86_64 jobs of its qualification run 51799647041; `ghostty` #10 (source revision) waits for the macOS jobs of run 51798582282; `xsh` branch `fix/version-contract` (terminal footer) waits for that repository's next batch. What is left has neither a change nor a ticket. (1) `chromium-build` (`chromium --version`), `obscura` (`obscura-print --version`), `tansu` and `toolbox` (`tool`) have a red default branch, so nothing was pushed. (2) `git-build` (`git version` prints no footer, unlike `git --version`), `zzz` (no `--version`), `aeneas` (`-version`), `voxl`, `ccache`, `cargo-mutants` (`cargo mutants --version`) and `github-actions-report` (no `--version`) are tier 3 and have no `TODO.md`; the tests of the first three forks assert that version output has no footer. (3) `bctl` refuses `--version` and is paused. (4) `stonks` and `iss` have no checkout here. (5) `mactop`, `view` and `bylaws` run only on macOS and were read in source.
- **Recommendation:** Merge the open changes when their runs pass, and turn the `bun` gap in the policy into a `help` entry (`patches/bun/owned-tool-help.patch`, `tests/qualification/maintainer.ts`). Fix `chromium-build` and `obscura`, and file the tickets for `tansu` and `toolbox`, when their default branches are green. Fix group 2 when one of those repositories is next changed. Leave `bctl` to its own lane. Probe the macOS commands when a Mac is available. Do not add `--version` to the usr helpers that take no option: `agent-admit-stats`, `agent-disk-pressure`, `docker-killall`, `ecount`, `git-bench`, `gr`, `model-attest`, `repo-status`, `reset-agent-home`, `reset-agents`, `worktree-create` and `worktree-remove`. Their help names the repository, and they run from the source tree. `setup-kache --version TAG` selects the release to install, and `buildlib` runs from the checkout or lock that pins it, so both keep that.
- **Acceptance:** Each command in the five groups prints its version as the contract asks, has a ticket in its producer, or has a recorded reason to keep the current output, and the three macOS commands have a runtime result.
- **Fix with:** none
- **Effort:** M

### STUF-155 · P3 · Run the docs-refresh blinded ablation evaluation across the fleet

- **Area:** fleet · docs
- **Where:** ~/usr docs-refresh skill (references/ablation.md); every active managed repository's residual agent instructions
- **Problem:** The fleet docs refresh (closed 2026-12-04) finished maintenance for all 100 active managed repositories, but blinded ablation evaluation ran for none of the 94 that keep repository-resident agent instructions (6 had none, so evaluation was vacuous). No isolated harness exists that runs fresh solvers with an auditable record of injected instructions and tool access, plus blinded grading. The Buildlib pilot on Threadripper verified only the filesystem control: a git-archive seed mounted read-only in image 334e2a27ea1a, networking off, no capabilities, read-only root, private tmpfs; an unprivileged process could not read the original checkout, global usr tree or Docker socket. Residual agent text stays provisional until evaluated. Per-repository receipts: each repository's refs/notes/docs-refresh, or the deleted inventory via `git show <close commit>^:fleet/docs-refresh-inventory.toml`.
- **Recommendation:** Build the harness in usr: fresh solver inside the pilot container with exposure records, a separate judge model grading anonymized diffs. Preregister the nine-slot A/B/C matrix on Buildlib first, then apply the locked prune rule repository by repository.
- **Fix with:** none
- **Effort:** L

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

### STUF-202 · P3 · No producer binary has been built and run with the PL3 CPU floor flags on every target

- **Area:** Platform floor / producers
- **Where:** python-build #54 (c5a3ee6a), node-build #115 (38886120), cmake-build #160 (f0d758d9), ffmpeg-build #102 (728b3157), ssh-build #38 (f5072d38); docs/roadmap.md Platform floor
- **Problem:** The CPU floor flags merged in eight producers take effect at each producer's next release. python-build release-13761cde (2026-12-06) now carries the x86_64 floor flags in its CFLAGS and Rust target cpu (artifact-x86_64-unknown-linux-musl.json) and its release smoke passed on all three targets; cmake-build release-e1ea9105 (2026-12-06) built all three targets. No Node binary has been built with the flags yet; ssh-build's latest release (2026-11-29) predates #38, ffmpeg-build's latest release (2026-11-29) predates #102, and ssh-build and ffmpeg-build were not built for arm64 Linux. A flag mistake in those producers would first show in a released binary.
- **Recommendation:** At each producer's next release qualification, confirm that the build log carries the floor flags and that the binary runs on each target it ships; record the result here and close when node-build, ssh-build and ffmpeg-build are confirmed.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** external: next releases of node-build ssh-build and ffmpeg-build

### STUF-203 · P3 · usr's sync still requires bctl's image zip, and buildlib accepts older mold .tar.gz names

- **Area:** Release archives / usr
- **Where:** usr tools/sync/sync_archive_tools.xsh (`install_bctl`); buildlib src/buildlib/xsh/tool_lock.xsh and tool_install.xsh
- **Problem:** `install_bctl` installs the `bctl-*-<triple>.tar.xz` archive and still requires the `nanos-hydrogen-<triple>.zip` image. That zip has a consumer: on 2026-12-25 the newest bctl release (`445499b`, also usr's pin) publishes the image in no other format, and bctl's `image pull --archive` reads a zip. usr and Stuff (#297) pin mold-musl-3.0.0-967cac2 tar.xz; buildlib still accepts older mold .tar.gz asset names in tool_lock and tool_install. The same migration for aincrad2 (IGNORE in the catalog) is pushed at [`1260d70f`](https://github.com/joshuarli/aincrad2/commit/1260d70fbbc6859e3ebffb9a609b20f610e0fefb), not yet landed. usr's dated ffmpeg runtime path (.tar.gz) is removed on usr branch `fix/release-archives` (`f1e15935`).
- **Recommendation:** Merge usr `fix/release-archives`. Have bctl publish and read the image as tar.xz, then move `install_bctl` to it. Keep buildlib's mold fallback until a consumer pin audit proves it is unused; include aincrad2 before claiming the fleet no longer uses mold tar.gz.
- **Acceptance:** usr installs a pinned bctl release whose image is a tar.xz, and buildlib refuses a mold .tar.gz name with no consumer pin naming one.
- **Fix with:** none
- **Effort:** M

### STUF-231 · P3 · Native reader CPU after 68e5ae93bcec: confirm the readiness-probe fix on the host

- **Area:** Native host · Telemetry
- **Where:** crates/stuff-worker/native/main.mjs (readiness route); stuff.native.runtime events; joshuarli/stats#113
- **Problem:** After `native-68e5ae93bcec` (2026-12-21 00:41 UTC) the CPU that `stuff.native.runtime` reports rose at the same request rate: reader 8090 from 857 to 1,518 ms a minute at about 550 requests a minute, reader 8092 from 88 to 385 ms at about 120. 8092 is the standby: Caddy's two sites probe each reader once a second (120 a minute), so its requests are readiness probes alone. Local A/B (2026-12-21, Node 26.14.0 musl, interleaved rounds, process CPU from /proc, fake store and sink) found the cause in bd137581 (`gate replica startup and store readiness`, in #481): the readiness answer went from a static JSON reply to a signed store GET of the `MYCRATES` `current` pointer on every probe (SigV4 through the thread pool, a fetch, two timers, a body read). The producer is not the cause: 0.3.0 and 0.2.0 on the a75b7b6b tree cost the same on probes (1,270 against 1,180 ms) and 0.3.0 is cheaper on reads because it sends 1% of request events. The fix caches a successful store read for two seconds (failures, withdrawal and draining are not cached) and has a regression test. It is on `main` but not on the host: all three instances still run `native-68e5ae93bcec`. By 2026-12-24 its `/metrics` showed 8092 at 335 ms a minute since the start, with one store GET for each of 733,950 probes, and 8090 at 1,335 ms.
- **Recommendation:** After the next native release that carries the fix, read `stuff.native.runtime` for both readers over the first 30 minutes. Close when 8092 is back near 100 ms a minute and 8090 is near 857 at the same request rate. If 8090 stays high, compare the guest's Node version against the previous release's and profile one reader in place with `--cpu-prof`; the readiness path is no longer the suspect. Reproduce with: build `git archive bb011147` (own scratch directory, `node scripts/build-native.mjs`) and this tree (`pnpm run build:native`, wasm-opt on PATH), then `node benches/reader-cpu.mjs --mode probes --variant bb=DIR1 --variant now=build/native/app`, and `--mode reads` or `--mode mix` for the read paths.
- **Fix with:** make-it-fast
- **Effort:** M

### STUF-234 · P3 · Refill and publish the mirror with the guest packages of mdevd-rs and tinyland

- **Area:** Artifact mirror / pinned Alpine packages
- **Where:** mirror/manifest.toml; laputa-systems/mdevd-rs guest/packages.sha256; laputa-systems/tinyland tinyland/guest/packages.sha256 and tinyland/guest/libinput-packages.sha256
- **Problem:** `repomod deps apks` can read these three lists once their rows name the Alpine branch, but the published mirror does not hold their archives yet. The lists change on the branch `fix/alpine-roots` of both repositories, and the canonical checkouts still have the old form. A scan with both branches on 2026-12-25 counted 1002 pinned packages instead of 916, lost none, and added 86 entries for the 130 rows (44 rows are in two lists). Until the mirror serves them, an archive that Alpine drops breaks that guest build.
- **Recommendation:** Merge `fix/alpine-roots` in mdevd-rs and tinyland. Then, from the canonical checkout, run `fleet/repomod sync` and `fleet/repomod deps apks --write`, commit `mirror/manifest.toml` and `mirror/alpine.toml`, and run `stuff publish mirror --dry-run` and `stuff publish mirror`. The same refill serves the `iperf` pin of the vpn lab image when its branch is merged first. A dry run of this manifest on 2026-12-25 passed with exit 0, 1601 objects and 3.2 GB; it took 55 minutes because it repacked the Node, Codex and OpenCode archives, which are now in that host's cache.
- **Acceptance:** `fleet/repomod deps apks` counts the rows of all three lists, reports `0 lost` and calls `mirror/manifest.toml` current, and the live mirror catalog lists the 86 added artifacts.
- **Fix with:** none
- **Effort:** S

### STUF-249 · P3 · Owned-tool help coverage still has gaps in a few producers

- **Area:** Fleet policy · owned tools
- **Where:** fleet/policy/owned-tools.toml (the `gap` entries); fleet/catalog.toml (`bun-build = []`); the help of the commands those entries name, and their tests, in their own repositories
- **Problem:** porygon, omlx, xgit and xts print help without the maintainer footer; XTS-25 tracks the last one, and `bun-build` #13 is the open change for bun. The iphone help test compares with the footer constant and never states the link, so the lint reports it. `repomod tools coverage` also reports bun-build as an error: usr installs its Bun, but its catalog entry has no tags, so it is pending rather than managed.
- **Recommendation:** In each producer, end the help with the footer from usr's design-cli standard and check its link in a test, then turn the gap into a `help` entry. Give bun-build its catalog tags; that also enrolls it in sync, lint and fix, so its own policy findings come with it. The xgit campaign owns xgit's help.
- **Acceptance:** `sh fleet/repomod tools coverage` exits 0, and `sh fleet/repomod lint --rule owned-tool-support` reports nothing.
- **Fix with:** single-source-of-truth
- **Effort:** M

### STUF-257 · P3 · Load the public web server's bounded logs on the host

- **Area:** Native host · operations
- **Where:** `render/edge/Caddyfile` in joshuarli/iac; /var/log/stats-edge/caddy.log on Threadripper
- **Problem:** The live Caddy still has no access log for the public sites, and its error log is not rotated: 2.1 GB on 2026-12-25, with request headers in each entry for agentctl's dead upstream on port 18465. Branch `fix/caddy-logs` in iac fixes the configuration, but nothing has loaded it.
- **Recommendation:** Merge the branch, write both Caddyfiles in place and reload Caddy, as step 4 of the ingress runbook in `docs/native-host.md` does. Then empty `caddy.log`, which Caddy no longer writes. The new files are in `/var/lib/stats-edge/data/logs`: `access.log` keeps at most 250 MiB and `error.log` 100 MiB.
- **Acceptance:** A request to each public site leaves one line without headers, and both logs stay under a stated size.
- **Fix with:** none
- **Effort:** S

### STUF-258 · P3 · Memory protection on the host is off until someone restores the mount options

- **Area:** Native host · memory
- **Where:** the experimental cgroup service in joshuarli/usr (`host/alpine`); the cgroup2 mount on Threadripper
- **Problem:** The cgroup2 mount on Threadripper lacks `memory_recursiveprot` and `nsdelegate`, so `memory.min` and `memory.low` of a service protect only processes directly in that group, and the registries can be reclaimed while builds run. The service that creates the experimental tree sets the option and keeps `nsdelegate`. A later cgroup2 mount from the host's cgroup namespace, without options, cleared both for the whole host; which program made it is not known. Branch `fix/cgroup-recursiveprot` in usr makes the provisioner's verify step fail in that state.
- **Recommendation:** Merge the branch and run `mount -o remount,nsdelegate,memory_recursiveprot /sys/fs/cgroup` as root on Threadripper. The provisioner refuses that host's `/etc/conf.d/experimental-cgroup`, which holds limits it does not keep, so it cannot repair the mount there. In ctrs, `mount_cgroup2` and the container mount pass no options, which would clear them for an engine or container in the host's cgroup namespace.
- **Acceptance:** The mount on Threadripper shows `memory_recursiveprot`, also after a boot, and verify fails without it.
- **Fix with:** none
- **Effort:** S

### STUF-259 · P3 · The registry host still runs Node.js 26.13.1

- **Area:** Native host · toolchain
- **Where:** `deploy/native/stuff-native.openrc`; `deploy/native/deploy-worker.sh`; the `node` field in `crates/stuff-worker/scripts/native_runtime.xsh`; `docs/native-host.md`
- **Problem:** The fleet approves the Node.js that `fleet/policy/tools-lock.toml` pins, 26.14.0, and Stuff's packages require it. The serving host runs 26.13.1 from a fixed path, so the version can only change with a rollout.
- **Recommendation:** Install 26.14.0 on the host beside 26.13.1 at the next registry rollout, and change the four places above with it.
- **Acceptance:** `/identity` on each instance names v26.14.0.
- **Fix with:** none
- **Effort:** S

### STUF-261 · P3 · Classify the 20 catalog entries that still have no tags

- **Area:** fleet · catalog
- **Where:** fleet/catalog.toml pending entries; docs/tagging.md
- **Problem:** Twenty repositories are pending, so repomod does not manage them and no lint, policy or documentation check covers them. A tag starts management, so choosing tags is an owner decision. Private: joshuarli/smolrunners-pilot and laputa-systems/fleet-claims-scratch, both disposable test targets. Own source: joshuarli/jstack and laputa-systems/bun-build. The other 16 are upstream forks: apk-tools, cli, crypto, curl, gyp-next, libgit2, libssh2, napi-rs, password-hashes, rolldown, rustup, signatures, ssh2-rs, tiny-skia, wget and ziglint.
- **Recommendation:** Proposed tags: `IGNORE` for the two test targets. jstack `tool`, `python`. bun-build `build`, `xsh`. Of the forks, `library`, `rust`, `fork` for napi-rs, password-hashes, signatures, ssh2-rs and tiny-skia; `tool`, `rust`, `fork` for rolldown and rustup; `library`, `c`, `fork` for curl, libgit2 and libssh2; `tool`, `c`, `fork` for apk-tools and wget; `library`, `zig`, `fork` for crypto; `tool`, `zig`, `fork` for ziglint; `tool`, `go`, `fork` for cli; `tool`, `python`, `fork` for gyp-next. Add `fork-diverged` where the fork carries its own patches.
- **Acceptance:** No catalog entry is pending, and `fleet/repomod lint` runs on each newly managed repository.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** owner: approve tags for the pending catalog entries

### STUF-265 · P3 · todo sync fails in a checkout cloned without blobs

- **Area:** repomod / tickets
- **Where:** `xsh/fleet/todo_issues.xsh`, the `git show REVISION:TODO.md` step
- **Problem:** `~/repos/usr` is a partial clone (`blob:none`). After a fetch, `fleet todo sync --repo joshuarli/usr` failed with `bad object …:TODO.md`, because the file's content had not been downloaded. It worked once another Git command had read that blob (2026-12-25).
- **Recommendation:** Let this one read fetch the missing blob, or read the file through the GitHub connection the command already has.
- **Acceptance:** The sync works right after a fetch in a `blob:none` clone, with a test on such a clone.
- **Fix with:** direct
- **Effort:** S

### STUF-238 · P4 · Set trim-paths in rage, rg and fd when their releases next change

- **Area:** Build repositories / releases
- **Where:** `[profile.release]` in laputa-systems/rage, rg and fd; Kache in fleet/policy/tools-lock.toml; docs/build-repos.md#builder-paths-in-rust-binaries
- **Problem:** The installed `rage`, `rg` and `fd` name `/root/.cargo` and `/root/.rustup` in more than a hundred places each, so the same source built in another directory can give another file. The policy is in docs/build-repos.md and the `rust-release-profiles` fixer keeps the setting. The Kache that tools-lock.toml pins (`d7e00e2c`) is older than [kache #343](https://github.com/joshuarli/kache/pull/343), so it would warn for every crate. `xsh` had no home directory paths.
- **Recommendation:** Do not start a campaign or cut a release for this. When one of these tools is next released for another reason, set `trim-paths = "object"` first, with a Kache that has #343.
- **Acceptance:** A published release of each of the three names no path below `/root`, and its release build gives the same file in two directories.
- **Fix with:** none
- **Effort:** S
