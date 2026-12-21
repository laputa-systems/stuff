Prefix: STUF
Next: 233

New tickets use STUF. RPMD tickets were filed in repomod before it moved into stuff; they keep their IDs.

Review priorities are reviewer-assigned; existing owner-assigned priorities are retained.

## On hold

- **Cargo publish 403** (`PUT .../crates-io/gi/ml/gimli: HTTP 403: forbidden`): the owner authorized the write path on 2026-12-03. A retry no longer hit the 403. It conflicted on a stale local promoted-generation pointer instead, fixed in 175586bed1b. The mirror backlog (435 crates, 87 npm, 4 pypi as of 2026-11-14) is being published.
- **Mirror pollution**: 2006-era packages remain on the mirror, unactioned.
## Tickets

### STUF-228 · P1 · Nothing alerts when public registry reads fail

- **Area:** Native host · observability
- **Where:** stuff-failover Worker, guest stuff-store and readers; joshuarli/stats
- **Problem:** On 2026-12-19 every public hostname answered 500 (Cloudflare 1101) from 20:16 to 00:10 UTC after stuff-store lost a boot race with dockerd (fixed in #480). Reader readiness stayed 200 with the store down, and no probe or alert fired for 3 h 54 min.
- **Recommendation:** Add an external probe that fetches one object per public hostname (stuff root, crates/npm/pypi current/catalog.json, oci /v2/, one mirror object) and alerts through Stats after a short failure window. Prove it by stopping a reader in a test guest and observing the alert; keep it independent of the failover Worker it watches. Make reader readiness fail when the store is unreachable (failover-1101 lane).
- **Fix with:** none
- **Effort:** M

### STUF-225 · P0 · Bring every repository's bottleneck CI job to about 8 minutes at p90

- **Area:** CI optimization
- **Where:** docs/roadmap.md#campaign-ci-optimization; fleet/repomod ci refresh, ci rank, ci snapshot; usr tools/ci-campaign; usr optimize-ci skill
- **Problem:** Owner priority 2026-12-18: fast CI comes before everything else. The 2026-12-12 to 12-19 snapshot (`fleet/ci/v1/index.json`) has 19 sufficient repositories whose critical job exceeds 8 minutes at p90: big-pile-of-zig 49.4 (before its #65 shard landed), forge 34.7 (macOS), play 32.7, fx 32.0, ghostty 27.6 (macOS), laputa 26.7, img 23.4, xsh 23.2, kache 20.8, oxish 18.9 (macOS), hickory-dns 18.2, swift-bylaws 17.9 (macOS), gluon 17.2 (macOS), slsk 17.0, expat-parity 13.8, tansu 13.8, zzz 12.8, crabtables 12.2, ctrs 8.7. Queueing now outweighs job time: 16 repositories wait over 30 minutes at p90 for a runner (fx 194, stuff 160, xsh 81, hickory-dns 67, kache 46), and the fleet's weekly runner minutes rose from 94,590 to 231,502, 92,345 of them xsh's. The median default-branch time to green at p90 rose from 350 to 964 seconds.
- **Recommendation:** Cut runner minutes first, since they set the shared queue: work that runs without need (xsh above all), then the list slowest first, one repository per lane, each with a P0 ticket in its own backlog and before/after evidence from ci-campaign. Cut per-shard serial setup to about 90 s warm before sharding; measured warm setup is mostly the per-job container image and cache restore (img x86_64: image 34 s and store 12 s of 63 s; kache builds the same Linux image in each of its 20 Linux jobs), while buildlib's per-invocation decisions take milliseconds (`tools cache-key` 11.8 ms), so remove repeated image builds before tuning orchestration; balance shards by recorded duration; Python shards through pytest-parallel, never pytest-xdist. Keep every required check and its failure path. Close when every sufficient repository's critical job is at or under about 8 minutes at p90 and CI5's regression gate holds it there.
- **Fix with:** optimize-ci
- **Effort:** L

### STUF-226 · P0 · Skip CI work that a change's paths cannot affect

- **Area:** CI optimization
- **Where:** .github/workflows/ in kache, xsh, forge, play, img, ctrs and the other repositories in fleet/repomod ci rank; usr optimize-ci references (github-actions.md#path-filtering, usr #231)
- **Problem:** Docs, TODO.md and roadmap edits run each repository's full build and test matrix. kache #319 changed only TODO.md and ran every build, test, e2e and cc-oracle job, about 130 runner-minutes. Ticket and roadmap commits are frequent across the fleet, so this is a large share of runner minutes and queue, which the CI campaign found to dominate.
- **Recommendation:** Per repository, in fleet/repomod ci rank order: keep the trigger unrestricted, add a changes job that maps changed paths to job groups from one checked-in table, gate expensive jobs on it, and make each required check an always() aggregator that passes on filter skips and fails on failure or cancellation. Workflow, filter-map and shared build-input edits run everything. A default-branch push runs everything, reuses a passing pull request run of the identical tree, or filters its own diff only when its first parent is the event's `before` commit and that commit's push run of the same workflow completed with success; anything else, including a failed, running or missing run or a failed lookup, runs everything, so a filtered push cannot turn a red main green (kache #321 is the reference: a fake-`gh` test covers each refusal, and the first filtered push on Actions is its evidence). Keep doc lint and link checks on docs changes. Prove each repository with three changed-file scenarios (docs-only, source, filter edit) and report runner minutes before and after. Decided 2026-12-18: repositories on repomod's gha-test-workflow shape (one `make test` job, which that rule keeps free of trigger path filters and `if`) stay unfiltered; their runs are small. Filter only multi-job pipelines, in ci rank order. Done 2026-12-19: kache (#321), forge (#46, with a release preflight that stops when a filtered CI run built no archives), play (#98, which also filters macOS and ctrs and always runs a tag push in full), xsh (#842, composed with its tree-reuse job; #846 skips a release when only prose changed since the last published release), big-pile-of-zig (#66) and stuff (#467, an XSH filter in xsh/ci/path_filter.xsh). Filtered main pushes passed on Actions in big-pile-of-zig (f3880a5a) and kache (a032ec1e), skipping every build job. ghostty needs nothing: its workflows run only on dispatch or call, and graviola is a single-job matrix. Next: hickory-dns and the remaining multi-job pipelines in ci rank.
- **Fix with:** optimize-ci
- **Effort:** M

### STUF-75 · P1 · Add integrity-verified S3 backup copies and isolated restore proof

- **Area:** Native host durability
- **Where:** deploy/native/store.openrc, deploy/replica-sync.sh, docs/native-host.md; the store's data and version directories are one recovery unit
- **Problem:** Fenced backups and known off-host Mac copies are manually made. The native store unit installs log rotation but no recurring backup scheduler. There is no recurring independently verified S3 copy or restore freshness guarantee. Host or disk loss can lose writes after the latest independently verified off-host fence. The owner defers it: no S3 bucket is available (2026-12-18). It needs a bucket, a write-only credential and approval to install the scheduler on the native host.
- **Recommendation:** Use existing fenced artifacts for protected recurring S3 copies, complete manifests, integrity checks, retention and freshness monitoring. Add a non-production full restore rehearsal measuring RPO/RTO. Keep store data and versions together, distinguish backup storage from the store backend, and resume when the owner can provide a bucket.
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

### STUF-134 · P2 · Give each native reader its own Lisa tunnel

- **Area:** Operations · Ingress
- **Where:** deploy/native/reader-tunnel.openrc (renamed from oo-stuff-native-tunnel.openrc in 5640ef92); Lisa's `recovery-routes.json` (`stuff` upstream 18493, standby 18494)
- **Problem:** One SSH process carries both reader forwards, so if it dies both upstreams fail together and the health-checked standby cannot help: detection takes up to 45 s (ServerAlive 15 s x 3) plus the 3 s respawn, and public requests get 502s.
- **Recommendation:** Run one tunnel instance per reader. Moving a forward means restarting the current tunnel or reloading Caddy onto new ports, and either closes live connections, so stage it: start a second tunnel on new local ports, add them as further standby upstreams in one planned reload window, then drop the shared tunnel.
- **Fix with:** none
- **Effort:** S

### STUF-147 · P2 · Finish the live native host naming cutover

- **Area:** Native host · naming
- **Where:** Threadripper guest stuff-primary and Lisa; deploy/native/, deploy/test-native-units.sh, docs/native-host.md
- **Problem:** The guest rename landed in d1dadbccf53. The cutover record 5edb1a088ab verifies the renamed store, data, IAM, and native services. The canary publication and R2 replica copy passed in ed3d84ea3c1. The Lisa unit and header rollout, guest reboot, observation window, and cleanup still need live confirmation.
- **Recommendation:** Inventory active units, old paths, containers and listeners on both hosts. Verify Lisa uses the checked-in edge units and ingress header with the deployed native artifact before disabling old units. After a clean 24-hour window and an authorized reboot, confirm stuff-store starts ahead of both readers and the publisher. Check public reads, tailnet publishing and R2 replica sync. Keep rollback units, old data paths and the Engine depot archive until acceptance. Retire only confirmed obsolete paths and units, and get an explicit decision on the archive. The original cutover and rollback plan is in TODO.md at 92d7845b240.
- **Progress (2026-12-21):** the edge now runs on Threadripper (Lisa is offline), so the [refreshed B1](docs/evidence/native-host-observation-20261205.md#refresh-2026-12-21-procedure-b1-on-the-threadripper-edge) replaced the Lisa plan. The ingress rename is done: iac `2f836954` sent both names (installed 00:16:35 UTC), Stuff `a75b7b6b` deployed as `native-68e5ae93bcec` at 00:41:45 UTC reads only `X-Stuff-Ingress`, and iac `66911497` stopped sending `X-OO-Ingress` to the Stuff sites (00:43:53). `accept-scope edge` shows no drift; public reads saw no errors during the deploy, and `stuff-publish` returned 503 twice while readers rolled. Remaining: the peer-header rename (identity `:3`), removing `X-OO-Ingress` from non-Stuff sites once Nanoshop accepts the new name, the 24-hour window plus authorized reboot check, and retiring old paths and units.
- **Fix with:** none
- **Effort:** L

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
- **Blocked by:** external: bctl builds and guest qualification are outside the cloud environment's scope.

### STUF-224 · P2 · Qualify the XSH fleet and repomod launchers on native macOS arm64

- **Area:** repomod · fleet / XSH migration
- **Where:** fleet/fleet, fleet/repomod, fleet/xsh-runtime.toml, xsh/fleet/, xsh/repomod/
- **Problem:** The XSH cutover (STUF-223, `252c6555`) passed Linux x86-64 and arm64 CI, but `fleet` and `repomod` have not run on native macOS arm64, which the pinned runtime lists as a supported host.
- **Recommendation:** On the owner's macOS laptop, run the cold bootstrap and the warm offline path of `fleet/fleet` and `fleet/repomod`, then `sh fleet/xsht test xsh/fleet xsh/repomod`. Check CLI and JSON parity, exit codes and fix refusals against Linux. Fix defects in XSH or the launchers; do not add a Python fallback.
- **Fix with:** repomod
- **Effort:** S
- **Blocked by:** hardware: native macOS arm64 host (owner's laptop)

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

### STUF-230 · P0 · Buildlib 0.16.1 propagation: finish the tier 1 wave and the rule defects it exposed

- **Problem:** The tier 2/3 burndown closed on 2026-12-20. Fixable findings fell from 807 to 34, and each remaining one has an owner in [the compliance snapshot](docs/evidence/2026-12-20-tier23-compliance.json). Left open:
  - Tier 1 consumers still pin older buildlib releases. crabc, python-build and xsh use v0.15.0. node-build has the 0.10.0 wheel and commit pins. kache, ish, big-pile-of-zig and gluon use `release-<sha>` refs for `ci-filter` and `release-gate`. Lint marks all of these fixable. The burndown left them alone because it covered tiers 2 and 3 only.
  - `gha-syntax` scanned git-ignored directories for local actions, such as python-build's `rust-cpython/.cargo-home` and `work/` copies of other projects' actions. `registry-sources` had the same defect, fixed in #496. Both now share `workspace.ignored_directories`.
  - mdtool times out after 60 s on aincrad2, niceforge, pi-build, sc4, shadowdriver, shck and stats. Promisor objects are not the cause (measured on shck, a `blob:none` partial clone, 2026-12-21): `mdtool pointers` takes 94 of the 95 s and runs no Git command after its file listing; the history walk for deleted paths takes 0.05 s. The cost is the interpreted character-by-character comment lexer in `usr/tools/mdtool/source_comments.xsh`, linear at about 7.7 µs per byte (134 KB, 267 KB and 534 KB of one Rust file took 1.1, 2.1 and 4.1 s) over every eligible source file: 13 MB in shck, 5.8 to 43 MB in five of the others (stats has no checkout here). It belongs to mdtool in usr, so the repair is a faster lexer there; raising the 60 s limit would only hide it.
  - turso's `bindings/javascript/perf/package.json` repeats the `type` key, so `no-formatters` cannot inspect it.
- **Resolved on 2026-12-20:** the capture limit (#492); actions.lock key binding (`791503d8`); the exact-head merge gate (#487); ignored npm pins in upgrades (#495); lockfiles in ignored directories (#496); workspace-inherited rustix (#498). In other repositories: cmake-build's musl source and ty rename (cmake-build #176, #177); ffmpeg-build's relock and stale mutation receipts (ffmpeg-build #118); the smolith link (smolith #92). niceforge's and play's stale entrypoints are gone. An apply baseline already commits a fix when unrelated violations predate it.
- **Tier 2/3 owners:** aincrad2, xmcp, porygon and big-pile-of-xsh belong to active sessions. aeneas has no fixable findings since Actions came back and aeneas #6 and #7 merged; its cachix actions still need approved pins. pi-build waits for the stuff npm registry to carry Pi 1.10.0's dependencies. tf's comparator lockfiles cannot relock, because a local tarball is missing. omlx's `requires-python < 3.14` conflicts with the 3.15 standard. The libc 0.2.192 drift in img and vault appeared after their repairs and is routine maintenance.
- **Security triage:** turso's libsqlite3-sys 0.35 (RUSTSEC-2026-0459) reaches only the test and benchmark oracle, and moving to 0.41 broke 9 tests. turso's rkyv 0.7.46 (RUSTSEC-2026-0235) is an optional dependency of rust_decimal that is never compiled. Both are accepted until the upstream fork moves. rawzip's ctutils 0.4.2 (RUSTSEC-2026-0385) is a dev-only dependency through sha1. The Rust 1.85 floor keeps the resolver on 0.4.2 in CI, and raising the floor is rawzip's decision.
- **Why P0:** the owner ranks finishing Buildlib 0.16.1 propagation first (roadmap Status, 2026-12-20).
- **Fix:** Run `fleet/repomod fix --rule buildlib-usage --rule gha-syntax` on the tier 1 repositories above under their coordinator. Make mdtool's pointer lexer linear in bytes at a rate the limit can carry, in usr.

### STUF-229 · P1 · Stuff's Worker routes exhaust the free Workers quota, and R2 is disabled on the account

- **Problem:** The Cloudflare account's only subscription is "Teams Free Base". R2 calls fail with `[10042] Please enable R2`, so the failover replica cannot be read or redeployed. All eight Stuff hostnames route through the `stuff-failover` Worker. On 2026-12-20 at about 04:08 UTC they used up the free plan's 100,000 daily requests, and every registry returned error 1027 (HTTP 429). usr CI then failed to fetch node and the mirrored installers.
- **Done:** Set `request_limit_fail_open` on all eight routes at 04:24 UTC. All registries returned 200 again. Recorded in [registry failover](docs/registry-failover.md).
- **Owner decision:** Restore Workers Paid and R2, which brings failover back. Or remove the routes and the Worker as described in [Remove](docs/registry-failover.md#remove), since R2 is unreadable either way. Until then, failover covers only the first 100,000 requests each day, and the replica cannot serve them anyway.
- **Progress (2026-12-21):** Most of the quota went on the fleet's own installs: threadripper, sentry and m1-max resolved the registry names to Cloudflare because the tailnet has no split DNS for `17166969.xyz`. Threadripper now reads over the tailnet edge through `/etc/hosts` (IPv4 and IPv4-mapped IPv6; see [fleet hosts read over the tailnet](docs/registry-failover.md#fleet-hosts-read-over-the-tailnet)). The owner is adding the Tailscale split DNS route (nameserver `100.98.145.91`, domain `17166969.xyz`) for the other hosts. The owner will not pay, so restoring Workers Paid and R2 is out; removing the routes and the Worker loses nothing, because R2 is unreadable. Removal stays the owner's deploy step.
- **Replica sync (2026-12-21):** `stuff-replica-sync` on Threadripper still runs every 5 minutes. Each run lists the store and then fails every bucket with R2 `403 NotEntitled` (6,700 log lines since about 2026-12-20 02:00 UTC). `iac accept-scope stuff` reports the same 403s. Removing the routes and the Worker should also stop and remove that service, its `/etc/stuff-native/replica-sync.env`, and iac's replica bucket checks.

### STUF-231 · P3 · Native reader CPU after 68e5ae93bcec: confirm the readiness-probe fix on the host

- **Area:** Native host · Telemetry
- **Where:** crates/stuff-worker/native/main.mjs (readiness route); stuff.native.runtime events; joshuarli/stats#113
- **Problem:** After `native-68e5ae93bcec` (2026-12-21 00:41 UTC) the CPU that `stuff.native.runtime` reports rose at the same request rate: reader 8090 from 857 to 1,518 ms a minute at about 550 requests a minute, reader 8092 from 88 to 385 ms at about 120. 8092 is the standby: Caddy's two sites probe each reader once a second (120 a minute), so its requests are readiness probes alone. Local A/B (2026-12-21, Node 26.14.0 musl, interleaved rounds, process CPU from /proc, fake store and sink) found the cause in bd137581 (`gate replica startup and store readiness`, in #481): the readiness answer went from a static JSON reply to a signed store GET of the `MYCRATES` `current` pointer on every probe (SigV4 through the thread pool, a fetch, two timers, a body read). The producer is not the cause: 0.3.0 and 0.2.0 on the a75b7b6b tree cost the same on probes (1,270 against 1,180 ms) and 0.3.0 is cheaper on reads because it sends 1% of request events. The fix caches a successful store read for two seconds (failures, withdrawal and draining are not cached) and lands with a regression test; the table is the busy-host paired evidence.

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
- **Recommendation:** After the next native release that carries the fix, read `stuff.native.runtime` for both readers over the first 30 minutes. Close when 8092 is back near 100 ms a minute and 8090 is near 857 at the same request rate. If 8090 stays high, compare the guest's Node version against the previous release's and profile one reader in place with `--cpu-prof`; the readiness path is no longer the suspect. Reproduce with: build `git archive bb011147` (own scratch directory, `node scripts/build-native.mjs`) and this tree (`pnpm run build:native`, wasm-opt on PATH), then `node benches/reader-cpu.mjs --mode probes --variant bb=DIR1 --variant now=build/native/app`, and `--mode reads` or `--mode mix` for the read paths.
- **Fix with:** make-it-fast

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

### STUF-205 · P4 · The macOS smoke's npm installer is new Python automation

- **Area:** CI / XSH migration
- **Where:** .github/workflows/scripts/setup-npm.py, .github/workflows/ci.yml (ecosystem-smoke-macos)
- **Problem:** Stuff #328 moved the macOS ecosystem smoke onto owned Node 26.14.0 and added setup-npm.py, in Python, to install the pinned npm, because the owned Node package ships no npm and the macOS job had no XSH. Owned automation is XSH-first, so this adds to the Python surface the migration has to retire.
- **Recommendation:** Port setup-npm.py and its test to XSH once the macOS job acquires the pinned XSH through buildlib setup, and delete the Python script in the same change.
- **Fix with:** none
- **Effort:** S

