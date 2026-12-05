Prefix: STUF
Next: 193

New tickets use STUF. RPMD tickets were filed in repomod before it moved into stuff; they keep their IDs.

Review priorities are reviewer-assigned; existing owner-assigned priorities are retained.

## On hold

- **Shadowdriver**: `joshuarli/shadowdriver` went public on 2026-11-30, lifting the private-git-dependency hold. bctl's pinned git revs fetch anonymously (`cargo fetch` exit 0), so CI no longer needs a read secret. Remaining: publish the shadowdriver Python package to the mirror, then move toolbox off its sibling-path editable install (override reason updated); the `h12tiny-client-sync` 0.9.0 publish and the laputa-rustix migration on top stay blocked on the Cargo 403 hold below. Shadowdriver itself is now subject to fleet policy and carries a fresh finding backlog (python-standard pins, typescript-stack, platform-support); its `grab` help landed (joshuarli/shadowdriver#13), but `ig` still has no help contract and stays the STUF-89 gap.
- **Cargo publish 403** (`PUT .../crates-io/gi/ml/gimli: HTTP 403: forbidden`): the owner authorized the write path on 2026-12-03. A retry no longer hit the 403. It conflicted on a stale local promoted-generation pointer instead, fixed in 175586bed1b. The mirror backlog (435 crates, 87 npm, 4 pypi as of 2026-11-14) is being published.
- **Mirror pollution**: 2006-era packages remain on the mirror, unactioned.
## Tickets

### STUF-75 · P1 · Add integrity-verified S3 backup copies and isolated restore proof

- **Area:** Native host durability
- **Where:** deploy/native/store.openrc, deploy/replica-sync.sh, docs/native-host.md; the store's data and version directories are one recovery unit
- **Problem:** Fenced backups and known off-host Mac copies are manually made. The native store unit installs log rotation but no recurring backup scheduler. There is no recurring independently verified S3 copy or restore freshness guarantee. Host or disk loss can lose writes after the latest independently verified off-host fence. The owner explicitly defers S3 backup implementation as P1.
- **Recommendation:** Use existing fenced artifacts for protected recurring S3 copies, complete manifests, integrity checks, retention and freshness monitoring. Add a non-production full restore rehearsal measuring RPO/RTO. Keep store data and versions together, distinguish backup storage from the store backend, and resume scheduling and credential work when the owner resumes this P1.
- **Fix with:** durable-state
- **Effort:** M
- **Blocked by:** owner: resume the deferred S3 backup work

### STUF-135 · P1 · Qualify the macOS package for the Xsh fleet release

- **Area:** Fleet release
- **Where:** https://github.com/laputa-systems/xsh/actions/runs/46276492878, https://github.com/laputa-systems/xsh/commit/9fbe430f9b4a85b7ebb23575e1597fb253ca48a4, docs/roadmap.md
- **Problem:** Release 804bd06c969b passed both Linux musl targets by attempt 2. The macOS packaging job still failed, so GitHub skipped prerelease creation. The August release predates this attempt and supplies no evidence for the current revision.
- **Recommendation:** Inspect the remaining macOS packaging failure. When the default-branch tip passes CI with the private device fixture, dispatch uv run repomod release --repo laputa-systems/xsh and verify the published tag, checksums, and macOS products.
- **Fix with:** fleet-release
- **Effort:** M

### STUF-136 · P1 · Give Chromium an eligible macOS release runner with enough disk

- **Area:** Fleet release
- **Where:** https://github.com/laputa-systems/chromium-build/actions/runs/46216129122, https://github.com/laputa-systems/chromium-build/blob/master/TODO.md (CHB-38)
- **Problem:** The Apple Silicon runner had 5.4 GiB free on the work volume after fetching locked inputs. The native macOS release needs at least 80 GiB there and stopped before building or publishing.
- **Recommendation:** Resolve CHB-38 by providing an eligible runner with at least 80 GiB free after input fetch. Once default-branch CI is green, dispatch with uv run repomod release --repo laputa-systems/chromium-build and verify the resulting archive and SHA256SUMS.
- **Fix with:** fleet-release
- **Effort:** M
- **Blocked by:** laputa-systems/chromium-build:CHB-38

### STUF-148 · P1 · Remove OpenSSL from fleet products, images, and ordinary CI

- **Area:** Fleet dependencies / TLS
- **Where:** docs/evidence/stuf148-crypto-audit-20261205.md; docs/evidence/stuf148-openssl-ledger.md; fleet/policy/musl-toolchain.toml; the repositories named in STUF-180 to STUF-184
- **Problem:** The fleet's products, owned images and ordinary CI must use the owner's `laputa-systems/graviola` fork rather than OpenSSL. As of 2026-12-05, the graviola musl toolchain image is merged (Stuff #235) and qualified on both architectures, and the ordinary-CI migrations listed in [the ledger](docs/evidence/stuf148-openssl-ledger.md#progress-after-the-audit) are merged. Stuff #236 published that image (`sha256:5f6f992e…`); its srv and tm canaries passed on both architectures, and all twelve consumer digest PRs are merged. Stuff #237 republished the fleet Alpine root (`[alpine_image]` `sha256:2d75a801…`) with Rustls/Graviola libcurl and wget and without mbedTLS or GnuTLS, and its ten consumers are repinned.
- **Recommendation:** Remaining after the 2026-12-05 fresh audit (docs/evidence/stuf148-crypto-audit-20261205.md): no inspected release binary links OpenSSL, LibreSSL, AWS-LC, BoringSSL, mbedTLS, GnuTLS or wolfSSL, and the first-party residuals are STUF-180 (stock Alpine roots ship libssl3 and libcrypto3), STUF-181 (Alpine python3, nodejs, cargo, ca-certificates and similar packages pull OpenSSL, GnuTLS or mbedTLS into builder and test images), STUF-182 (bctl's shipped Hydrogen guest carries GnuTLS, mbedTLS and OpenSSL libraries), STUF-183 (fixture certificates and data made with the OpenSSL, LibreSSL or GnuTLS command-line tools) and STUF-184 (unused openssl, gnutls-dev and mbedtls3 approvals); Asterinas #6 removed LibreSSL. Keep the owner-exempt interop peers (hickory-dns BIND and unbound, big-pile-of-zig's LibreSSL OpenSSH, smolith's aws-lc nginx box and its aws-lc approval) and node-build's bundled OpenSSL; the owner still has to decide on the Alpine openssh-server fixture peers and on the BoringSSL that Bun and Chromium bundle (bun-build, chromium-build, manganese). Keep the reference lanes of ledger item 10 out of ordinary CI, cut a cmake-build release from main so its rustls-ffi version string reports graviola, and finish when STUF-180 to STUF-184 close.
- **Fix with:** upgrade-the-world
- **Effort:** L
- **Blocked by:** STUF-180, STUF-181, STUF-182, STUF-183, STUF-184

### STUF-91 · P2 · Upgrade all Solid consumers to stable 2.0 using the changelog

- **Area:** Fleet · frontend dependencies
- **Where:** fleet/catalog.toml; affected Solid consumer manifests and lockfiles
- **Problem:** The owner reports Solid 2.0 left RC on 2026-11-17 and explicitly requests upgrading every consumer on campaign resumption. Existing consumers and migration requirements have not yet been inventoried. P2 assumed for the requested fleet upgrade; no production defect is claimed.
- **Recommendation:** Remaining: bctl's VM acceptance, which needs a smolvm runtime and a Hydrogen image built with a Chromium archive (bctl#10 moved its web UI to Solid 2.0.4 with typecheck, build and browser specs passing). Done on 2026-12-04: laputa-ui-dashboard 0.12.0 (#22), smolrunners (#2), stats (#55) and bctl (#10) are on solid-js 2.0.4. discover stays on 2.0.0-rc.20 during the owner's rearchitecture; stonks, niceforge and agentctl are IGNORE in the catalog. Stable dev builds throw PRIMITIVE_IN_EFFECT_CALLBACK when an effect is created in a ref callback.
- **Fix with:** upgrade-the-world
- **Effort:** L
- **Blocked by:** external: a smolvm runtime and a Hydrogen image built with a Chromium archive for bctl's VM acceptance

### STUF-128 · P2 · The owned-tools image lacks a pip/venv cpython, other Python minors and an sshd

- **Area:** producers · owned-tools image
- **Where:** stuff `docker/owned-tools/Dockerfile`, `fleet/policy/owned-tools-image.toml`, the python-build and ssh-build exemptions in `fleet/policy/owned-substitutes.toml`
- **Problem:** The published image (v8) ships cmake, cpython, fd, ffmpeg-runtime, git with HTTPS, gluon, jaq, kache and kache-engine, llvm, mold, oxish, rg and ssh on linux/amd64 and linux/arm64, and apk git, ccache and sccache now map to it. Still missing: (1) a pip/venv-capable cpython, which python-build excludes by product decision (its docs/product-targets.md); (2) any Python minor besides 3.15.1, which python-build does not release; (3) sshd: oxish-server is a pre-production server, not an OpenSSH sshd replacement, so xsh's interop fixture and asterinas's kernel-dev image keep openssh-server.
- **Recommendation:** Track pip/venv cpython and other Python minors in python-build and drop the python-build exemptions only when it releases them. Drop the ssh-build exemptions (xsh, asterinas) only when an owned OpenSSH sshd exists.
- **Fix with:** none
- **Effort:** M
- **Blocked by:** external: python-build releases a pip/venv cpython and other Python minors, external: an owned OpenSSH sshd exists

### STUF-134 · P2 · Give each native reader its own Lisa tunnel

- **Area:** Operations · Ingress
- **Where:** deploy/native/oo-stuff-native-tunnel.openrc; Lisa's `recovery-routes.json` (`stuff` upstream 18493, standby 18494)
- **Problem:** One SSH process carries both reader forwards, so if it dies both upstreams fail together and the health-checked standby cannot help: detection takes up to 45 s (ServerAlive 15 s x 3) plus the 3 s respawn, and public requests get 502s.
- **Recommendation:** Run one tunnel instance per reader. Moving a forward means restarting the current tunnel or reloading Caddy onto new ports, and either closes live connections, so stage it: start a second tunnel on new local ports, add them as further standby upstreams in one planned reload window, then drop the shared tunnel.
- **Fix with:** none
- **Effort:** S

### STUF-147 · P2 · Finish the live native host naming cutover

- **Area:** Native host · naming
- **Where:** Threadripper guest stuff-primary and Lisa; deploy/native/, deploy/test-native-units.sh, docs/native-host.md
- **Problem:** The guest rename landed in d1dadbccf53. The cutover record 5edb1a088ab verifies the renamed store, data, IAM, and native services. The canary publication and R2 replica copy passed in ed3d84ea3c1. The Lisa unit and header rollout, guest reboot, observation window, and cleanup still need live confirmation.
- **Recommendation:** Inventory active units, old paths, containers and listeners on both hosts. Verify Lisa uses the checked-in edge units and ingress header with the deployed native artifact before disabling old units. After a clean 24-hour window and an authorized reboot, confirm stuff-store starts ahead of both readers and the publisher. Check public reads, tailnet publishing and R2 replica sync. Keep rollback units, old data paths and the Engine depot archive until acceptance. Retire only confirmed obsolete paths and units, and get an explicit decision on the archive. The original cutover and rollback plan is in TODO.md at 92d7845b240.
- **Fix with:** none
- **Effort:** L

### STUF-150 · P2 · Decide catalog policy for remaining fork workflow actions

- **Area:** Fleet policy / GitHub Actions
- **Where:** fleet/policy/actions.toml; laputa-systems/hickory-dns, leveldb-rs, rg, buildlib
- **Problem:** The deterministic workflow-pin sweep cannot finish several fork repositories because their workflows use actions with no approved catalog entry or require cross-major replacements: hickory-dns uses baptiste0928/cargo-install and codecov/codecov-action; leveldb-rs uses deprecated actions-rs/toolchain and actions-rs/cargo with actions/checkout v2; rg uses azure/login, azure/trusted-signing-action, actions/attest-build-provenance, and older artifact action majors; buildlib uses cachix, nix, and Slack actions. Repomod correctly refuses to invent pins or perform unapproved major migrations, and coexistence of those manual findings currently prevents a partial pin PR.
- **Recommendation:** Decide each action's owner-approved disposition: approve exact pins, replace the action with an already approved owned/approved alternative, or record an exemption. After the policy exists, rerun the deterministic fixer; consider separately whether repomod should publish partial pin fixes when only manual unpinned actions remain.
- **Fix with:** gardening
- **Effort:** M
- **Blocked by:** owner: approve a disposition for each remaining fork workflow action

### STUF-165 · P2 · Fleet fixer batches fan out before their policy PR merges and have no concurrency cap

- **Area:** repomod · fix
- **Where:** repomod/cmd/fix.py (_fix, push_fix); docs/fleet.md
- **Problem:** On 2026-12-05, 66 buildlib 0.10.0 consumer fixer PRs were opened while the policy PR that approves the wheel (stuff #239) was still waiting for CI. Their CI runs starved hosted runners for about two hours and were cancelled at 16:04 UTC to unblock ctrs. Nothing stops a fix run from publishing PRs that depend on unmerged policy or limits how many PRs it opens at once.
- **Recommendation:** Make `repomod fix` refuse to publish when the policy it applies is not on the default branch, and add a batch limit (default 8) that opens the next batch only after the previous batch's CI finishes.
- **Fix with:** none
- **Effort:** M

### STUF-168 · P2 · buildlib setup fails inside container jobs, so container CI cannot persist a compile cache

- **Area:** Fleet CI / buildlib
- **Where:** laputa-systems/buildlib setup/action.yml; fleet/policy/compile-cache.toml (laputa-systems/asterinas firecracker and laputa-systems/crabtables ci exemptions); closed PRs laputa-systems/crabtables#8 and laputa-systems/asterinas#5
- **Problem:** In a job that runs in a container, the setup action's path resolves to the host path /home/runner/work/_actions, which the container does not mount, so the step exits 127. The CI6 compile-cache branches for crabtables and asterinas were parked as closed PRs for this reason, and both repositories carry compile-cache exemptions that depend on it.
- **Recommendation:** Make buildlib setup run inside container jobs (for example by resolving the action path through the container's mounted workspace), prove it in a container job, then reopen the crabtables and asterinas compile-cache branches and delete their two exemptions.
- **Fix with:** none
- **Effort:** M

### STUF-169 · P2 · The musl toolchain image links libgcc_s.so only for its default nightly, so proc macros fail to link on a repo-pinned nightly

- **Area:** Fleet images / musl toolchain
- **Where:** docker/musl/Dockerfile (bootstrap-rust stage: the libgcc_s.so and libc.so links into `rustc --print target-libdir`); docker/musl/rust-toolchain.toml (nightly-2026-11-09); laputa-systems/smolith rust-toolchain.toml (nightly-2026-09-15)
- **Problem:** The image creates the libgcc_s.so link only in the target-libdir of its default nightly-2026-11-09. A repository that pins another nightly, such as smolith on nightly-2026-09-15, gets a toolchain without that link and its proc macros fail to link.
- **Recommendation:** Install the libgcc_s.so and libc.so links for every toolchain rustup installs in the image (or into a path every toolchain searches), and prove it by building smolith's proc macros on nightly-2026-09-15 in the image on both architectures.
- **Fix with:** none
- **Effort:** S

### STUF-170 · P2 · llvm-prebuilt-musl pins xz=5.8.4-r0, which Alpine no longer serves, so zig-build Build jobs fail

- **Area:** Fleet builds / llvm-prebuilt-musl
- **Where:** laputa-systems/llvm-prebuilt-musl docker/build.Dockerfile and docker/validate.Dockerfile (`xz=5.8.4-r0`); laputa-systems/zig-build build workflow run 47536475999
- **Problem:** Alpine now serves xz-5.8.5-r0, so `apk add ... xz=5.8.4-r0` fails with "unable to select packages: xz-5.8.5-r0 breaks: world[xz=5.8.4-r0]". zig-build's Build (x86_64-unknown-linux-musl) job runs that image build and fails on master and on fix branches as of 2026-12-05.
- **Recommendation:** Bump the xz pin in both Dockerfiles to the served version, rebuild, and rerun zig-build's Build jobs.
- **Fix with:** none
- **Effort:** S

### STUF-180 · P2 · Move owned build, test and guest images off stock Alpine roots that ship OpenSSL

- **Area:** Fleet images / TLS
- **Where:** fleet/policy/musl-toolchain.toml [channels.stable]; the 37 Dockerfiles listed in docs/evidence/stuf148-crypto-audit-20261205.md#first-party-residuals-in-detail; python-build .github/workflows/release.yml runtime_image
- **Problem:** Stock alpine:3.24.2 ships libssl3 and libcrypto3 because its apk-tools links them (probe 2026-12-05: apk info -e and ldd /sbin/apk), while the fleet Alpine root ships neither. 37 first-party Dockerfiles in 24 repositories still start from stock alpine or *-alpine images, including bctl's Hydrogen guest rootfs base and python-build's release smoke image, where a hidden libssl or libcrypto dependency would pass. The musl-toolchain lock still approves stock alpine:3.24.2 as the stable channel, so linux-musl-toolchain accepts these bases.
- **Recommendation:** Repin each listed Dockerfile to oci.17166969.xyz/fleet/alpine (or the canonical musl image for toolchain stages), starting with shipped and release-qualification images (bctl Hydrogen, python-build release smoke), then teach linux-musl-toolchain to report stock Alpine bases outside named exemptions; propose any exemption to the owner rather than adding it.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-181 · P2 · Replace Alpine packages that pull OpenSSL, GnuTLS or mbedTLS into owned images with owned producers

- **Area:** Fleet images / TLS
- **Where:** chromium-build config/packages*.lock and config/helium.packages*.lock worlds; manganese oracle/build/config locks; vpn docker/lab.Dockerfile; play docker/linux/Dockerfile; stats agent/build/Dockerfile; python-build, img, fz, llvm-prebuilt-musl and ffmpeg-build Dockerfiles that apk add python3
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

### STUF-185 · P2 · repomod's gha runner fixer moves an x86_64 release build onto an arm runner

- **Area:** repomod · fix
- **Where:** repomod/rules/runners.py; joshuarli/shck#52 (fcad5f2e), which restored the x86 runner by hand
- **Problem:** The runner update fixer replaced the runner of shck's x86_64 musl release job with an arm runner, so the release build failed to link. A fixer that changes a job's architecture breaks releases silently until the next release run.
- **Recommendation:** Make the runner fixer keep each job's architecture (map x86 labels only to x86 labels and arm to arm), and add a test with an x86_64 musl release job that the fixer must leave on an x86 runner.
- **Fix with:** none
- **Effort:** S

### STUF-191 · P2 · Threadripper's earlyoom can kill the Stuff guest

- **Area:** Native host
- **Where:** threadripper earlyoom configuration; docs/evidence/native-host-observation-20261205.md (proposal C)
- **Problem:** earlyoom killed the Stuff guest's qemu at 01:23 UTC on 2026-12-04, a 41 s origin outage, and the restart started stuff-store before the publisher and readers. Any memory pressure on Threadripper can repeat it.
- **Recommendation:** Add qemu to earlyoom's avoid list on Threadripper (proposal C), an owner-gated host change.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** owner: approve the earlyoom avoid change on Threadripper

### STUF-89 · P3 · shadowdriver's ig lacks the design-cli help reference, examples, and footer

- **Area:** Owned-tool help
- **Where:** `fleet/policy/owned-tools.toml` (`joshuarli/shadowdriver` declares only `grab`), shadowdriver's `ig/` project (the `ig` command, `~/.local/bin/ig`), usr `dotfiles/base/.agents/skills/design-cli/SKILL.md`
- **Problem:** Every other owned command now has the contract: `uv run repomod tools coverage` reports no gap, tm (laputa-systems/tm#62) and shck (joshuarli/shck#49) landed theirs, and shadowdriver's `grab` has it. `ig` is not declared in the policy, so coverage cannot flag it; it prints no reference, examples or footer, and from a shell `ig --help` currently fails with uv's "recursively invoked 101 times" error (likely because the wrapper's `uv run --project .../ig ig` resolves `ig` back to the wrapper on PATH).
- **Recommendation:** Repair the wrapper recursion, give `ig` the design-cli contract the way `grab` has it (`grab/src/grab/help.py`, `grab/tests/test_help.py`), declare it under `joshuarli/shadowdriver` in `fleet/policy/owned-tools.toml`, and close this ticket. Shadowdriver is on hold (see On hold), so take it with that work.
- **Fix with:** design-cli
- **Effort:** S
- **Blocked by:** external: Shadowdriver leaves On hold

### STUF-95 · P3 · Qualify repomod performance comparisons and attribution

- **Area:** repomod · benchmarks
- **Where:** bench/deps_perf.py, bench/suite.py
- **Problem:** The isolated preview workload verifies content and reports single-process resources, but has no reference comparison, regression gate, process-tree attribution, or isolated coverage of sync, snapshot and live status. Existing live workloads can access canonical checkouts and external services.
- **Recommendation:** Add isolated representative workloads and process-tree attribution, then qualify interleaved comparisons and a regression gate on an appropriate host. Keep Full manual-only.
- **Fix with:** bench-pyramid
- **Effort:** M

### STUF-96 · P3 · Qualify and retain a small hosted publication mutation check

- **Area:** repomod · publication
- **Where:** repomod/fix.py (push_fix_branch); tests/repomod/test_fix_push.py; tests/repomod/test_fix_safety.py
- **Problem:** The hosted publication mutation check was once called required but no job, selection or retention was ever qualified, so it is advisory. Publication is protected only by the ordinary suite; six of 127 push_fix_branch mutants survive as recorded equivalence dispositions.
- **Recommendation:** Only if wanted: choose an explicit list of publication functions and a critical regex naming them (push_fix_branch and its refusal checks), never a whole file or the whole inventory. Accept when (1) a hosted job runs the shared gate with that declared scope and fails on a missed mutant, (2) negative controls fail it: delete a refusal test and weaken one refusal branch, (3) the 3x timeout replay selects exactly one mutant, (4) runner cost and wall time are recorded and within a stated budget, and (5) the job is retained by registering the repository in fleet/policy/retention.toml [mutation-lane]. Run it first as advisory, then block only after those controls pass.
- **Fix with:** test-audit
- **Effort:** M
- **Blocked by:** owner: decide whether a hosted publication mutation check is wanted

### STUF-115 · P3 · Verify repomod mutation scope beyond the eight protected decisions

- **Area:** Fleet tests
- **Where:** tests/repomod/mutation_gate.py; .github/workflows/repomod-mutation-trial.yml; docs/repomod-mutation.md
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

### STUF-139 · P3 · Confirm bctl's terminal version entry point and footer

- **Area:** Owned-tool CLI
- **Where:** [bctl help source](https://github.com/joshuarli/bctl/blob/main/crates/bctl/src/help.rs), [help tests](https://github.com/joshuarli/bctl/blob/main/crates/bctl/tests/help.rs), and BCTL-44 in [bctl's backlog](https://github.com/joshuarli/bctl/blob/main/TODO.md)
- **Problem:** The provenance-verified macOS installation exited 2 for bctl --version in a pseudoterminal and under capture. The producer's backlog tool rejects the existing Status field in BCTL-44, so this finding is recorded here.
- **Recommendation:** Implement both `--version` and the `version` subcommand. Show the same maintainer footer once in both terminal responses. Preserve the existing redirected and structured version formats. Keep `-v` as an alias only where it already means version, and preserve verbose or other meanings elsewhere. Test both required forms on a PTY and under capture. Move the record to the producer backlog when it validates.
- **Fix with:** none
- **Effort:** S

### STUF-142 · P3 · Aincrad2 lock is unverified after inventory extraction fixes

- **Area:** dependency inventory
- **Where:** fleet/dependencies/v1/; joshuarli/aincrad2
- **Problem:** The extraction errors for big-pile-of-zig (pip hash options), the rg fork and Asterinas (fuzz and template lock mismatches), and Turso (package-lock links, omitted optional dependencies, uv workspace members) are fixed and those four repositories are now partial, so upgrade ordering no longer skips them. The catalog excludes Aincrad2, so its stale failed inventory entry (npm package-lock parse errors at an old tip) is unverified.
- **Recommendation:** Recheck Aincrad2's package-lock and its inventory entry before returning it to the managed fleet, then close this ticket.
- **Fix with:** root-cause
- **Effort:** S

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

### STUF-162 · P3 · Graviola-stack librustls.a cannot link into a fat-LTO Rust binary

- **Area:** Fleet dependencies / TLS
- **Where:** laputa-systems/asterinas osdk/tools/docker/build-rust-producers.sh (cargo-udeps built with CARGO_PROFILE_RELEASE_LTO=false); the laputa-systems rustls-ffi fork that produces librustls.a
- **Problem:** librustls.a from the Graviola stack bundles its own copy of the Rust standard library, so a Rust binary built with fat LTO that links it fails to link. asterinas's cargo-udeps (curl and libgit2 over rustls-ffi) therefore builds with LTO off, and any other Rust consumer of the Graviola C stack hits the same limit.
- **Recommendation:** Ship a rustls-ffi build that a Rust binary can link under fat LTO, such as an rlib or a staticlib without the bundled std for Rust consumers, then restore LTO for asterinas's cargo-udeps.
- **Fix with:** none
- **Effort:** M

### STUF-163 · P3 · bubblewrap is missing from the musl toolchain image, so mypypi musl publish suites need an apk add per run

- **Area:** registries · pypi · tests
- **Where:** docker/musl/Dockerfile; fleet/policy/musl-toolchain.toml; crates/stuff/tests/pypi_publish.rs and pypi_first_party.rs
- **Problem:** pypi_publish and pypi_first_party need bubblewrap. They passed on x86_64 musl (threadripper) on 2026-12-05 only after `apk add bubblewrap` in the musl-toolchain image, because neither the image nor its package policy includes it. No hosted musl job runs these suites, so the musl path stays unchecked unless someone repeats that setup.
- **Recommendation:** Add a pinned bubblewrap package to fleet/policy/musl-toolchain.toml and the musl image, then run both suites in a musl CI job when the Stuff CI jobs move to musl.
- **Fix with:** none
- **Effort:** S

### STUF-166 · P3 · asterinas osdk-final klint pin d2a4d60 does not build on nightly-2026-11-16

- **Area:** Fleet builds / asterinas
- **Where:** laputa-systems/asterinas osdk/tools/docker/Dockerfile (osdk-final stage, `cargo install klint --rev d2a4d60`)
- **Problem:** The osdk-final stage installs klint at d2a4d60, which does not build on the nightly-2026-11-16 toolchain the image uses, so the final osdk image cannot be built. The failure predates the Graviola work; upstream Asterinas pins klint 3b092315.
- **Recommendation:** Move the klint pin to 3b092315 as upstream does and build osdk-final on x86_64 and arm64.
- **Fix with:** none
- **Effort:** S

### STUF-167 · P3 · Retire the glibc manylinux image still used by the myoci writer

- **Area:** registries · OCI writer · platform floor
- **Where:** deploy/mypypi-linux.Dockerfile, deploy/myoci-writer-container.sh, deploy/manylinux_2_28-amd64, deploy/manylinux_2_28-arm64, deploy/mypypi-linux-python-version, deploy/check-uv-pin.sh
- **Problem:** PL5 moved every mypypi and mynpm check to the musl Linux image (deploy/musl-linux.Dockerfile), but `deploy/myoci-writer-container.sh` still builds the OCI writer on the glibc manylinux_2_28 base through deploy/mypypi-linux.Dockerfile. That is the last glibc userland the registries ship, and check-uv-pin.sh still guards its uv install.
- **Recommendation:** Build the writer image from the musl toolchain image, delete mypypi-linux.Dockerfile, the manylinux_2_28 digests and mypypi-linux-python-version, and drop the glibc branch from check-uv-pin.sh. Acceptance: no file under deploy/ names manylinux, and the writer container passes its existing smoke.
- **Fix with:** none
- **Effort:** S

### STUF-172 · P3 · owned-command-selection fixer is not rolled out

- **Area:** repomod · fix
- **Where:** repomod/rules/owned_command_selection.py; docs/policy-development.md
- **Problem:** The fixer plans 10 of the 97 findings (9 repositories: crabc, defuddle-rs, play, slsk, stats, kbvm, python-build, smolith, zig-build); 13 cpython findings wait on stale locks the tools-lock fixer repairs, 45 (gh 44, shellcheck 1) have no buildlib tool, and 23 sit in workflows that do not run on pull_request.
- **Recommendation:** Run `repomod fix --rule owned-command-selection --repo OWNER/REPO --no-auto-merge` in batches of at most 8 repositories, merge each green PR, then run the tools-lock fixer on the 13 stale-lock repositories and rerun this fixer there.
- **Fix with:** none
- **Effort:** M

### STUF-174 · P3 · buildlib releases 0.10.0 and 0.12.0 have no tags

- **Area:** Fleet release / buildlib
- **Where:** laputa-systems/buildlib release commits 2da717c9 (0.10.0) and 8c8b0c6c (0.12.0); fleet/policy/buildlib.toml
- **Problem:** v0.11.0 is tagged on 9ddabfab, but the 0.10.0 commit that Stuff policy approves and the 0.12.0 commit pushed to main have no tags, so a consumer cannot resolve either release by tag. 0.12.0 was pushed without PR CI.
- **Recommendation:** Tag 2da717c9 as v0.10.0 and, after 0.12.0 passes CI, tag 8c8b0c6c as v0.12.0.
- **Fix with:** none
- **Effort:** S

### STUF-176 · P3 · The musl image lacks cmake and its clang config sets --unwindlib=none

- **Area:** Fleet images / musl toolchain
- **Where:** docker/musl/Dockerfile (native-toolchain stage: the clang config line with `--rtlib=compiler-rt --unwindlib=none`; no cmake in the final image); fleet/policy/musl-toolchain.toml
- **Problem:** The V1 test-workflow lane found that repositories building C or C++ through CMake in the musl image need cmake, which the image does not install, and that the --unwindlib=none setting in its clang config breaks their builds.
- **Recommendation:** Install the pinned cmake in the final image and give clang an unwinder for C++ code, then build one CMake consumer in the image on both architectures.
- **Fix with:** none
- **Effort:** M

### STUF-183 · P3 · Mint test certificates and fixture data without the OpenSSL, LibreSSL or GnuTLS command-line tools

- **Area:** Fleet tests / TLS
- **Where:** joshuarli/ctrs tests/client/testca.py, login_fallback.py, proxy.py and tests/release/qualify_release.py TOOLS; joshuarli/bctl tests/interop/webmcp/prepare-certificates.sh; laputa-systems/laputa tests/pm/fixtures/repo-snapshot/generate-fixtures.sh; laputa-systems/asterinas test/initramfs/nix/benchmark/default.nix
- **Problem:** These first-party fixtures make certificates, signatures or padding with GnuTLS certtool, openssl genpkey, LibreSSL openssl enc, or install Alpine openssl in ctrs's release qualification guest. None runs in a workflow or root Makefile at origin/HEAD, but they are not named reference lanes either, and the ledger's item 10 does not list them. The Asterinas fork changed upstream's OpenSSL padding generator to LibreSSL rather than removing it.
- **Recommendation:** Generate the certificates and keys with the owned Rustls Python or pure-Python PKI as play #45 and manganese #6 did, produce the Asterinas padding with a deterministic owned generator, and drop openssl from ctrs's qualification tool set; keep any remaining CLI use only behind an explicitly named reference target.
- **Fix with:** none
- **Effort:** M

### STUF-184 · P3 · Remove unused crypto package approvals from the musl toolchain lock

- **Area:** Fleet policy / TLS
- **Where:** fleet/policy/musl-toolchain.toml [channels.stable.packages.x86_64] and [channels.stable.packages.aarch64]
- **Problem:** The lock approves openssl 3.5.10-r0, gnutls-dev 3.8.14-r0, mbedtls3-dev 3.6.8-r0 and mbedtls3-utils 3.6.8-r0 on both architectures, but no catalogued repository installs them at origin/HEAD (STUF-148 audit 2026-12-05); the canonical image no longer builds wget against GnuTLS or apk and curl against mbedTLS, and Tansu no longer installs openssl. aws-lc and aws-lc-dev stay approved for smolith's nginx comparison box.
- **Recommendation:** Delete the four approvals, run uv run repomod lint --rule linux-musl-toolchain on the fleet to prove no consumer breaks, and leave mirror/alpine.toml entries in place because the repository is append-only.
- **Fix with:** gardening
- **Effort:** S

### STUF-186 · P3 · discover's glibc lint CI fails because its pnpm config sets libc: [musl]

- **Area:** Platform floor / discover
- **Where:** joshuarli/discover pnpm-workspace.yaml (supportedArchitectures libc); its lint workflow on the glibc runner
- **Problem:** discover sets pnpm libc: [musl] per the usr standard, so pnpm on the glibc lint runner installs no usable native binding and the lint job fails; the Actions billing block hides the failure. The other 10 pnpm projects keep the host default, as Stuff #240 does.
- **Recommendation:** Coordinator decision 2026-12-05 (owner may overrule): drop libc: [musl] from discover to match the other 10 pnpm projects, when discover resumes after its rearchitecture.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** external: discover resumes after its rearchitecture

### STUF-187 · P3 · repomod ci check has no explicit explanation for queue-driven regressions

- **Area:** repomod · ci
- **Where:** repomod/ci.py; parked branch feat/ci-snapshot-2 (5f2a403c, fleet/ci/v1/index.json)
- **Problem:** CI snapshot 2 reported 42 regressions that hosted-runner queueing caused during the campaign's PR volume (Stuff queue p90 0.6 to 139 min, fleet default-branch TTG p90 350 to 1643 s), so ci check exited 1 and the snapshot is no valid before and after for the kache rollout.
- **Recommendation:** Add an explicit queue-skew explanation to ci check that names the queue change beside each affected regression and stays visible, never a pass; then retake snapshot 2 when hosted queues are normal.
- **Fix with:** optimize-ci
- **Effort:** M

### STUF-188 · P3 · github-actions-report's collector cannot finish a full refresh

- **Area:** Fleet CI / github-actions-report
- **Where:** joshuarli/github-actions-report collector (listJobs per_page, repository window resume); reference patch in .work/tmp/ci-collector-502-fix of the canonical Stuff checkout
- **Problem:** listJobs hard-codes per_page=100, and GitHub returns a persistent 502 for ffmpeg-build run 47350961358 attempt 2 at that page size while per_page=30 works. A failed repository window restarts from its beginning, and a full refresh needs more than the shared hourly API budget, so a refresh cannot complete.
- **Recommendation:** Retry a 502 page with a smaller per_page, resume a failed repository window from its last completed page, and spread a full refresh across hourly budgets; fix it in github-actions-report.
- **Fix with:** none
- **Effort:** M

### STUF-190 · P3 · Release workflows in five forks embed static-ELF verifiers with the old glibc markers

- **Area:** Fleet release / static ELF
- **Where:** release workflows of ast-grep, fd, rg, gh and syncthing; repomod/rules/static_elf.py and docker/musl/verify-static-elf (TRACE_FORBIDDEN)
- **Problem:** Stuff #265 reduced TRACE_FORBIDDEN to the single -linux-gnu/ marker in the rule and docker/musl/verify-static-elf, but the verifier copies embedded in these release workflows still use the old markers, so their checks disagree with the fleet's.
- **Recommendation:** Update each embedded verifier to the -linux-gnu/ marker, or have the workflows call the image's verify-static-elf instead of a copy.
- **Fix with:** none
- **Effort:** S

### STUF-179 · P4 · A container-created mkdir -m 0300 directory on a ctrs virtiofs bind fails its next lookup with EACCES

- **Area:** ctrs · virtiofs
- **Where:** joshuarli/ctrs guest kernel patch 0022 (root access to owner-only files)
- **Problem:** A directory a container creates with mkdir -m 0300 on a virtiofs bind mount fails its next lookup with EACCES. Patch 0022 fixed the same root-access case for files only (CTRS-224).
- **Recommendation:** Extend patch 0022's root override to directories, and add an e2e case that fails on the current kernel and passes with the patch.
- **Fix with:** none
- **Effort:** S

### STUF-189 · P4 · smolith's hickory-loopback fixture still pins upstream-named Hickory bd37caf

- **Area:** Fleet dependencies / DNS
- **Where:** laputa-systems/smolith tests/hickory-loopback (git pin bd37caf)
- **Problem:** smolith #58 moved smolith to laputa-hickory-* 0.26.3 from the Stuff Cargo registry, but the hickory-loopback test fixture still pins the upstream-named Hickory crates by git revision and raises 3 registry-sources warnings.
- **Recommendation:** Retire the fixture if the registry-backed tests cover it, otherwise repoint it to laputa-hickory-* =0.26.3 from the registry.
- **Fix with:** none
- **Effort:** S

### STUF-192 · P4 · kache-e2e sources and comments still carry Windows text

- **Area:** Platform floor / kache
- **Where:** joshuarli/kache kache-e2e sources and comments
- **Problem:** kache #224 removed the clang-cl dialect (STUF-177), but the kache-e2e sources and comments still mention Windows targets the platform floor excludes, which misleads readers about supported platforms.
- **Recommendation:** Remove the Windows text from kache-e2e.
- **Fix with:** none
- **Effort:** S

