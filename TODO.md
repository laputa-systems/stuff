Prefix: STUF
Next: 222

New tickets use STUF. RPMD tickets were filed in repomod before it moved into stuff; they keep their IDs.

Review priorities are reviewer-assigned; existing owner-assigned priorities are retained.

## On hold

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

### STUF-148 · P1 · Remove OpenSSL from fleet products, images, and ordinary CI

- **Area:** Fleet dependencies / TLS
- **Where:** docs/evidence/stuf148-crypto-audit-20261205.md; docs/evidence/stuf148-openssl-ledger.md; fleet/policy/musl-toolchain.toml; the repositories named in STUF-180 to STUF-183
- **Problem:** The fleet's products, owned images and ordinary CI must use the owner's `laputa-systems/graviola` fork rather than OpenSSL. As of 2026-12-05, the graviola musl toolchain image is merged (Stuff #235) and qualified on both architectures, and the ordinary-CI migrations listed in [the ledger](docs/evidence/stuf148-openssl-ledger.md#progress-after-the-audit) are merged. Stuff #236 published that image (`sha256:5f6f992e…`); its srv and tm canaries passed on both architectures, and all twelve consumer digest PRs are merged. Stuff #237 republished the fleet Alpine root (`[alpine_image]` `sha256:2d75a801…`) with Rustls/Graviola libcurl and wget and without mbedTLS or GnuTLS, and its ten consumers are repinned.
- **Recommendation:** Remaining after the 2026-12-05 fresh audit (docs/evidence/stuf148-crypto-audit-20261205.md): no inspected release binary links OpenSSL, LibreSSL, AWS-LC, BoringSSL, mbedTLS, GnuTLS or wolfSSL, and the first-party residuals are STUF-180 (stock Alpine roots ship libssl3 and libcrypto3), STUF-181 (Alpine python3, nodejs, cargo, ca-certificates and similar packages pull OpenSSL, GnuTLS or mbedTLS into builder and test images), STUF-182 (bctl's shipped Hydrogen guest carries GnuTLS, mbedTLS and OpenSSL libraries), STUF-183 (fixture certificates and data made with the OpenSSL, LibreSSL or GnuTLS command-line tools); STUF-184 removed the unused openssl, gnutls-dev and mbedtls3 approvals, Asterinas #6 removed LibreSSL, and Asterinas #8 replaced the osdk image's apt curl, git and wget with the Graviola curl and owned git; by coordinator decision of 2026-12-05 (owner may overrule) that image keeps its Ubuntu base's libssl3t64 (coreutils, python3 and gdb) and libgnutls30t64 (apt, and gdb's libdebuginfod) as a distribution-base residual. Keep the owner-exempt interop peers (hickory-dns BIND and unbound, big-pile-of-zig's LibreSSL OpenSSH, smolith's aws-lc nginx box and its aws-lc approval) and node-build's bundled OpenSSL. By coordinator decision of 2026-12-05 (owner may overrule, recorded in the ledger) the Alpine openssh-server fixture peers in ssh-build, xsh and laputa are interop peers, and the BoringSSL that Bun and Chromium bundle (bun-build, chromium-build, manganese) is upstream-owned bundled code like node-build's OpenSSL. Keep the reference lanes of ledger item 10 out of ordinary CI (laputa #19 moved the trust-update signatures to the Graviola fixture signer; its test X.509 PKI is STUF-200), and finish when STUF-180 to STUF-183 close.
- **Fix with:** upgrade-the-world
- **Effort:** L
- **Blocked by:** STUF-180, STUF-181, STUF-182, STUF-183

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

### STUF-168 · P2 · Container CI cannot persist a compile cache until the kache actions are proved in containers

- **Area:** Fleet CI / buildlib
- **Where:** laputa-systems/buildlib setup/action.yml; fleet/policy/compile-cache.toml (laputa-systems/asterinas firecracker and laputa-systems/crabtables ci exemptions); closed PRs laputa-systems/crabtables#8 and laputa-systems/asterinas#5
- **Problem:** buildlib #91 (43403a7b, in 0.13.0) fixed the setup action inside container jobs. The kache actions are still unproven in a container. The CI6 compile-cache branches for crabtables and asterinas were parked as closed PRs for the setup failure, and both repositories still carry compile-cache exemptions in fleet/policy/compile-cache.toml that cite it.
- **Recommendation:** Prove kache-restore and kache-save in a container job, then reopen the crabtables and asterinas compile-cache branches and delete their two exemptions.
- **Fix with:** none
- **Effort:** M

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

### STUF-194 · P2 · Threadripper's earlyoom can kill the Stuff guest

- **Area:** Native host
- **Where:** threadripper earlyoom configuration; docs/evidence/native-host-observation-20261205.md (proposal C)
- **Problem:** earlyoom killed the Stuff guest's qemu at 01:23 UTC on 2026-12-04, a 41 s origin outage, and the restart started stuff-store before the publisher and readers. Any memory pressure on Threadripper can repeat it.
- **Recommendation:** Add qemu to earlyoom's avoid list on Threadripper (proposal C), an owner-gated host change.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** owner: approve the earlyoom avoid change on Threadripper

### STUF-199 · P2 · laputa's trust-update fixture releases expire on 2027-03-01 UTC

- **Area:** laputa / tests
- **Where:** laputa tests/pm/fixtures/trust-update/generate-fixtures.sh (NOW=${TRUST_FIXTURE_NOW:-$(date -u +%s)}), tests/pm/fixtures/trust-update/*/metadata (expires-at 1803918678; release-boundary 1804782678), the trust_update suites that read those fixtures
- **Problem:** laputa #21 (a9a0d8c0) regenerated the trust-update fixtures on 2026-12-11, and their metadata expires at Unix time 1803918678 (2027-03-01 16:31 UTC); release-boundary expires at 1804782678 (2027-03-11 16:31 UTC). The trust tests compare that expiry against the wall clock, so from that date they fail with no change in laputa. Unproven: the failure itself was not run with a clock past the expiry.
- **Recommendation:** Make the trust tests pin a clock relative to the fixture generation time, or rerun generate-fixtures.sh without TRUST_FIXTURE_NOW before the expiry and add a test that fails while the fixtures expire within 30 days.
- **Fix with:** none
- **Effort:** S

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
- **Where:** [bctl help source](https://github.com/joshuarli/bctl/blob/main/crates/bctl/src/help.rs), [help tests](https://github.com/joshuarli/bctl/blob/main/crates/bctl/tests/help.rs), and `crates/bctl/src/main.rs`; bctl's backlog has no matching entry (BCTL-44 is now an unrelated Hypeman/Neko ticket)
- **Problem:** The provenance-verified macOS installation exited 2 for bctl --version in a pseudoterminal and under capture. bctl's main.rs has no `--version` or `version` subcommand handler, and its original producer record (BCTL-44) now names an unrelated ticket, so this finding is recorded here.
- **Recommendation:** Implement both `--version` and the `version` subcommand. Show the same maintainer footer once in both terminal responses. Preserve the existing redirected and structured version formats. Keep `-v` as an alias only where it already means version, and preserve verbose or other meanings elsewhere. Test both required forms on a PTY and under capture. Move the record to the producer backlog when it validates.
- **Fix with:** none
- **Effort:** S

### STUF-142 · P3 · Aincrad2 lock is unverified after inventory extraction fixes

- **Area:** dependency inventory
- **Where:** fleet/dependencies/v1/; joshuarli/aincrad2
- **Problem:** The extraction errors for big-pile-of-zig (pip hash options), the rg fork and Asterinas (fuzz and template lock mismatches), and Turso (package-lock links, omitted optional dependencies, uv workspace members) are fixed and those four repositories are now partial, so upgrade ordering no longer skips them. The catalog still tags Aincrad2 IGNORE, and the f3e31876 inventory refresh dropped IGNORE-tagged repositories, so its earlier failed inventory entry (npm package-lock parse errors at an old tip) is gone; whether Aincrad2's package-lock parses now is unverified.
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

### STUF-172 · P3 · owned-command-selection fixer is not rolled out

- **Area:** repomod · fix
- **Where:** repomod/rules/owned_command_selection.py; docs/policy-development.md
- **Problem:** The fixer plans 10 of the 97 findings (9 repositories: crabc, defuddle-rs, play, slsk, stats, kbvm, python-build, smolith, zig-build); 13 cpython findings wait on stale locks the tools-lock fixer repairs, 45 (gh 44, shellcheck 1) have no buildlib tool, and 23 sit in workflows that do not run on pull_request.
- **Recommendation:** Run `repomod fix --rule owned-command-selection --repo OWNER/REPO --no-auto-merge` in batches of at most 8 repositories, merge each green PR, then run the tools-lock fixer on the 13 stale-lock repositories and rerun this fixer there.
- **Fix with:** none
- **Effort:** M

### STUF-183 · P3 · Mint test certificates and fixture data without the OpenSSL, LibreSSL or GnuTLS command-line tools

- **Area:** Fleet tests / TLS
- **Where:** joshuarli/bctl tests/interop/webmcp/prepare-certificates.sh
- **Problem:** bctl's WebMCP interop fixture script makes its CA and server certificates with GnuTLS certtool. The other STUF-183 cases are done: ctrs #61 (20257f3c) mints its client-harness certificates in pure Python and drops Alpine openssl from the qualification devbox, laputa #18 (847be50a) signs the repo-snapshot fixtures with the Graviola fixture signer, asterinas #7 (c7f79f51) generates the boot pad with an owned SplitMix64 generator instead of LibreSSL, and hickory-dns #8 (61ccb42f, release/laputa-0.26) generates its test certificates with rcgen and a notAfter of 4096-01-01. bctl is still open; as a private repository it merges on local verification (docs/fleet.md#private-repositories-merge-without-hosted-ci).
- **Recommendation:** Replace certtool in prepare-certificates.sh with a pure-Python generator modeled on ctrs tests/client/testca.py (P-256 CA and an IP-SAN server leaf, two-day validity), run the WebMCP interop lane once against it, and close STUF-183. Out of scope here and tracked as STUF-148 ledger item 10 or vendored upstream code: laputa ntpd-rs/ntp-proto/test-keys/gen-cert.sh (vendored upstream) and laputa tests/pm/fixtures/trust-update/generate-tls-pki.sh (STUF-200); laputa #19 moved generate-fixtures.sh to the Graviola fixture signer.
- **Fix with:** none
- **Effort:** S
- **Blocked by:** external: bctl's WebMCP interop qualification needs a native host; it is outside the cloud environment's scope.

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

### STUF-191 · P3 · github-actions-report's collector cannot finish a full refresh

- **Area:** Fleet CI / github-actions-report
- **Where:** joshuarli/github-actions-report collector (listJobs per_page, repository window resume); reference patch in .work/tmp/ci-collector-502-fix of the canonical Stuff checkout
- **Problem:** listJobs hard-codes per_page=100, and GitHub returns a persistent 502 for ffmpeg-build run 47350961358 attempt 2 at that page size while per_page=30 works. A failed repository window restarts from its beginning, and a full refresh needs more than the shared hourly API budget, so a refresh cannot complete.
- **Recommendation:** Retry a 502 page with a smaller per_page, resume a failed repository window from its last completed page, and spread a full refresh across hourly budgets; fix it in github-actions-report.
- **Fix with:** none
- **Effort:** M

### STUF-196 · P3 · Stuff's musl container CI jobs compile Rust without the kache store

- **Area:** CI · compile cache
- **Where:** .github/workflows/ci.yml (ecosystem-smoke, mypypi-linux-native, pipeline-independence); deploy/test-linux.sh; repomod/rules/compile_cache.py
- **Problem:** These jobs run cargo inside the musl Linux image through deploy/test-linux.sh with a fresh CARGO_HOME and target directory under .work/linux, so every run compiles the registries cold. The compile-cache rule cannot see compilation inside deploy/test-linux.sh containers, so it reports none of them; it flagged pipeline-independence only through a Makefile help-comment misparse, fixed on 2026-12-05.
- **Recommendation:** Install kache on the runner with buildlib setup, restore the store with kache-restore, mount the musl-static kache binary and the store into the container in deploy/test-linux.sh with RUSTC_WRAPPER set, and save it with kache-save; then teach compile-cache to follow deploy/test-linux.sh or record why it cannot.
- **Fix with:** none
- **Effort:** M

### STUF-197 · P3 · deploy/test-linux.sh has no offline mode for container tests

- **Area:** CI · network isolation
- **Where:** deploy/test-linux.sh; deploy/musl-linux-image.sh; Makefile test-oci-publish-linux, pipecheck-linux; .github/workflows/ci.yml pipeline-independence
- **Problem:** test-network-isolation reports Stuff's pipeline-independence job (and ecosystem-smoke and mypypi-linux-native) because deploy/test-linux.sh builds the musl image and runs cargo, which fetches crates, inside the test step with no network denial. test-oci-publish's test phase talks only to a fake S3 on 127.0.0.1 and could run offline; pipecheck needs the network because mypypi add downloads six from pypi.org, which is what it proves.
- **Recommendation:** Give deploy/test-linux.sh an offline mode: a networked step that builds the image and runs cargo fetch and the builds, then a test step whose docker run carries a literal --network none; move test-oci-publish-linux onto it. For pipecheck, add a per-step test-network-isolation exemption (coordinator approved one on 2026-12-05; the rule supports only whole-rule catalog overrides today) or give it a local index fixture.
- **Fix with:** none
- **Effort:** M

### STUF-198 · P3 · joshuarli/e's image links proc macros only for a nightly rust-toolchain.toml no longer selects

- **Area:** Fleet images
- **Where:** joshuarli/e Dockerfile (rustup toolchain install nightly-2026-09-15 and the libgcc_s.so links into that toolchain's target-libdir), rust-toolchain.toml (channel nightly-2026-11-09), Makefile test-ci
- **Problem:** The image installs nightly-2026-09-15 and links libgcc_s.so, libgcc_s.so.1 and libc.so only into that toolchain's target-libdir, while rust-toolchain.toml selects nightly-2026-11-09, so make test-ci inside the image fails with mold: fatal: library not found: gcc_s. CI runs make test on hosted runners, not in that image, so nothing catches it and the image cannot run the repository's own tests.
- **Recommendation:** Install the channel rust-toolchain.toml names instead of a separate pin, and make libgcc_s.so visible to every toolchain the way the Stuff musl image does with /usr/lib/libgcc_s.so; prove it with make test-ci inside the rebuilt image.
- **Fix with:** none
- **Effort:** S

### STUF-200 · P3 · laputa's test X.509 PKI is still made with OpenSSL in generate-tls-pki.sh

- **Area:** Fleet tests / TLS
- **Where:** laputa tests/pm/fixtures/trust-update/generate-tls-pki.sh, mirror/tests/tls.rs (FixtureKey implements rcgen::SigningKey), mirror/fixture-signing; docs/evidence/stuf148-openssl-ledger.md item 10
- **Problem:** laputa #19 moved the trust-update signatures to the Graviola fixture signer, but that signer issues no X.509 certificates, so the test TLS PKI stays in an OpenSSL reference script. No make target, test or CI job runs it, so it is reference-only, but it keeps an OpenSSL entrance in STUF-148 ledger item 10.
- **Recommendation:** Issue the test TLS PKI with rcgen over a Graviola P-256 key, reusing the FixtureKey that mirror/tests/tls.rs already implements, delete generate-tls-pki.sh and update the ledger row.
- **Fix with:** none
- **Effort:** S

### STUF-201 · P3 · workflow-script-checkout has no validated fixer

- **Area:** repomod · rules
- **Where:** repomod/rules/workflow_checkout.py, docs/policy-development.md, Stuff #290 (3df32ed7)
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

### STUF-206 · P3 · Mirrored npm packuments carry stale or empty dist-tags

- **Area:** npm registry
- **Where:** crates/mynpm (packument generation for mirrored packages); https://npm.17166969.xyz/current/@cloudflare%2fvite-plugin
- **Problem:** A mirrored packument's `dist-tags` describe only the versions the mirror acquired, not upstream's channels. On 2026-12-12 `@cloudflare/vite-plugin` had empty dist-tags and 2 versions (upstream: `latest` 2.0.3, 937 versions); `@cloudflare/vitest-plugin` served `latest` 1.10.3 (upstream 1.11.3); `cf` served `latest` 1.0.0-rc.7 (upstream 1.1.0). A consumer that asks the mirror for a channel silently gets an older version, and a group resolved partly from the mirror and partly upstream splits its Miniflare graph; joshuarli/stats #71 worked around this by resolving the whole candidate group from one registry.
- **Recommendation:** Decide the mirror's channel contract: either omit dist-tags for mirrored packages so channel queries fail and fall back upstream explicitly, or record the upstream tag value at acquisition time and serve a tag only when its target version is mirrored. Document the choice in crates/mynpm/README.md and test both a stale and an absent tag.
- **Fix with:** mynpm
- **Effort:** S

### STUF-207 · P3 · owned-tool-substitution misses `FROM owned-tools@<digest> AS name` pins

- **Area:** fleet rules
- **Where:** repomod `owned-tool-substitution` rule; examples: Stuff `docker/musl/Dockerfile`, cmake-build's builder Dockerfile, xsh `Dockerfile.test` and `dev/verify/aeneas/extract.Dockerfile`, ffmpeg-build
- **Problem:** The rule reports owned-tools image digests copied into Dockerfiles, but not the named-stage form `FROM oci.17166969.xyz/owned-tools@sha256:… AS x`. On 2026-12-12, after owned-tools v10 (`sha256:cd325e1e…`, Stuff #331), those files still pinned v9 or older without a finding, so `repomod fix` cannot roll them forward.
- **Recommendation:** Match `FROM <image>@<digest>` with an optional `AS <name>` (and `--platform`) in the rule's Dockerfile parser, with a test for each form. Moving Stuff's own musl Dockerfile also means republishing the musl toolchain image.
- **Fix with:** repomod
- **Effort:** S

### STUF-210 · P3 · Port the GitHub Actions policy rule and fixer to XSH

- **Area:** Fleet rules / XSH migration
- **Where:** `repomod/rules/actions.py`, `xsh/repomod/lint.xsh`, `tests/repomod/test_actions_release.py`
- **Problem:** The native lint path covers repository integrity and templates. GitHub Actions approval and its validated fix plan still run through Python.
- **Recommendation:** Port the whole `gha-syntax` rule when native repomod can apply validated fix plans. Prove parity for inline and locked pins, the workflow-lint profiles, and scratch-worktree cleanup when lock resolution disagrees with the catalog. Retire the Python rule after the native path passes those checks.
- **Fix with:** repomod
- **Effort:** M

### STUF-212 · P3 · fleet api apply writes a new campaign pause as a trailing table the Python catalog reader rejects

- **Area:** fleet
- **Where:** xsh/fleet/api.xsh (apply writer), repomod/catalog.py (parse_catalog)
- **Problem:** Applying a campaign change that adds a pause (laputa-systems/stuff#364) wrote it as a [campaigns.xsh-sx.pause] table at the end of fleet/catalog.toml, after [archived]. fleet validate accepted it, but tests/repomod/test_repomod_xsh.py::test_archive_record_matches_python_on_the_fleet_catalog failed in CI with "campaigns.xsh-sx.pause must be an object". The inline form every other pause uses passes.
- **Recommendation:** Make the apply writer emit a new nested table inline (or within its parent table), as existing records are written, and add a test that applies a campaign pause and then runs the Python catalog reader on the result.
- **Fix with:** Reproduce by applying the xsh-sx pause from #364 against the pre-merge catalog, then run the archive-record parity test.
- **Effort:** S

### STUF-213 · P3 · fleet claim migrate can outrank a newer v2 claim or shorten a renewed one

- **Area:** Fleet claims
- **Where:** xsh/fleet/claims.xsh, migrate edit path (rewrite of a v1-marked comment) and its rerun path
- **Problem:** When migrate rewrites an old v1 comment into a v2 claim, it re-checks only the top claim afterward. A v1 comment has a low id, so the rewritten claim outranks a v2 claim posted between migrate's first read and its edit. That v2 claimant believes it acquired the claim but loses to the migrated one. Separately, a rerun that finds a live v2 comment from the same claimant returns without updating it, then deletes the ref. If the ref was renewed after the comment was written, the claim ends at the older expiry.
- **Recommendation:** After the edit, fail if the re-read shows any other claimant's live claim. On a rerun, copy the ref's later expiry into the existing v2 comment before deleting the ref.
- **Fix with:** durable-state
- **Effort:** S

### STUF-215 · P3 · fleet todo sync gaps found in review and the first backfill

- **Area:** Fleet TODO issue mirrors
- **Where:** xsh/fleet/todo_issues.xsh, xsh/fleet/claims_fake_github.xsh, xsh/fleet/claims_test.xsh
- **Problem:** The GitHub issue list lags behind a create: right after the laputa backfill applied LAP-98 as #58, an immediate dry run planned to create LAP-98 again, and a second run 20 s later saw it. A rerun started straight after an apply (for example after a secondary rate-limit stop) can therefore open a duplicate mirror. The apply lock is per host, so two hosts can race the same way. `resolve` matches mirror markers outside the backlog's Prefix. The fake GitHub attaches labels with the requested case instead of the existing label's case, and no test covers a lowercase-labelled out-of-Prefix issue. Repositories without a local checkout (about 30 of 158 in the 2026-12-15 run) are reported as failed rather than skipped.
- **Recommendation:** Before each create, re-query the marker with the issue search API, or keep a per-run record of created IDs and refuse to create one twice within a lag window. Limit `resolve` to the backlog Prefix. Make the fake return the existing label's case, and add the out-of-Prefix lowercase test. Report a missing checkout as skipped with its reason.
- **Fix with:** durable-state
- **Effort:** S

### STUF-218 · P3 · Use Rustix for Stats owner-only config and token reads

- **Area:** Fleet libc audit / Stats
- **Where:** joshuarli/stats agent/src/config.rs::owner_file, its tests, agent/Cargo.toml and lock
- **Problem:** The agent directory's shared owner-only config and token reader uses raw libc flags, errno and effective UID even though Rustix has typed equivalents.
- **Recommendation:** Use typed Rustix for the open and effective UID, with the existing owned descriptor as the single source of metadata. Preserve nonblocking FIFO refusal, no-follow behavior, permissions and owner checks, byte bounds, error text and the existing Linux fixtures. Require native Linux config tests; do not change deployment.
- **Fix with:** none
- **Effort:** S

### STUF-219 · P3 · Two repomod XSH parity tests fail when TMPDIR is inside a Git work tree

- **Area:** repomod · XSH parity
- **Where:** tests/repomod/test_repomod_xsh.py::test_explicit_checkout, ::test_fix_and_release_synchronize_named_checkouts[ahead-…]
- **Problem:** With TMPDIR under a worktree's .work/tmp, `repomod status --checkout <plain dir>` reports `checkout origin does not match` in XSH but `checkout is not a Git work tree` in Python, because XSH resolves the enclosing repository. The `ahead` sync twin also ends at a different head. Both pass with TMPDIR outside any repository (macOS arm64, m1-max, Stuff c9c85f84, XSH a9b1734f).
- **Recommendation:** Decide whether `--checkout` must name a work tree root. If it must, make XSH refuse a subdirectory of an enclosing work tree as Python does. Isolate the test fixtures from an enclosing repository (GIT_CEILING_DIRECTORIES) so the suite does not depend on where TMPDIR lives.
- **Fix with:** root-cause
- **Effort:** S

### STUF-220 · P3 · repomod gc tests fail in a Linux arm64 Alpine container

- **Area:** repomod · tests
- **Where:** tests/repomod/test_gc.py (seven tests), clone_into
- **Problem:** In an Alpine 3.23 arm64 container on m1-max (Stuff c9c85f84, the owned CPython 3.15.1, XSH a9b1734f), every test_gc test fails because `git config --global --add url.file://<bare>.insteadOf <origin>` exits 128. This happens as root and as an unprivileged user, while the same command with the same GIT_CONFIG_GLOBAL setup succeeds by hand in the same image. The other 3,184 tests pass, and the gc tests pass on macOS arm64 and Linux x86-64.
- **Recommendation:** Capture git's stderr in the test helper, reproduce on native Linux arm64, and fix the fixture or the cause. Then record the arm64 suite result in the roadmap.
- **Fix with:** root-cause
- **Effort:** S

### STUF-221 · P3 · Publish preflight's authenticated-read test flakes on a loaded runner

- **Area:** Publishing · tests
- **Where:** crates/stuff/src/publish/preflight.rs::tests::authenticated_reads_do_not_claim_publication_evidence
- **Problem:** On PR #434 (docs only), the hosted rust job failed `assertion failed: json.contains("\"authenticated_read\":\"pass\"")` and passed on rerun. The fake server's 1 s read timeout and polling accept loop can lose to a busy runner.
- **Recommendation:** Make the fake server deterministic (blocking accept with a bounded overall deadline, no 1 s per-read timeout on the happy path) and keep the assertions.
- **Fix with:** root-cause
- **Effort:** S

### STUF-204 · P4 · shadowdriver's verified_descendant_kill_terminates_matching_process may race spawn and exec

- **Area:** shadowdriver / tests
- **Where:** shadowdriver src/process.rs (verified_descendant_kill_terminates_matching_process, line 1012 on master)
- **Problem:** The test failed once during the shadowdriver 0.1.0 work and passed on rerun. The likely cause is that it checks the descendant before the child has replaced its image with exec, so the process does not yet match.
- **Recommendation:** Have the test wait until the child reports its exec (for example by reading a readiness byte or polling /proc/PID/exe) before it kills, and loop the test 200 times to confirm.
- **Fix with:** root-cause
- **Effort:** S

### STUF-205 · P4 · The macOS smoke's npm installer is new Python automation

- **Area:** CI / XSH migration
- **Where:** .github/workflows/scripts/setup-npm.py, .github/workflows/ci.yml (ecosystem-smoke-macos)
- **Problem:** Stuff #328 moved the macOS ecosystem smoke onto owned Node 26.14.0 and added setup-npm.py, in Python, to install the pinned npm, because the owned Node package ships no npm and the macOS job had no XSH. Owned automation is XSH-first, so this adds to the Python surface the migration has to retire.
- **Recommendation:** Port setup-npm.py and its test to XSH once the macOS job acquires the pinned XSH through buildlib setup, and delete the Python script in the same change.
- **Fix with:** none
- **Effort:** S

### STUF-211 · P4 · Keep language detection out of ignored build inputs

- **Area:** Fleet rules
- **Where:** `repomod/rules/languages.py` (`_source_present`, `_rust_manifests`)
- **Problem:** Detection walks the working tree, including gitignored directories. git-build fetches upstream Git into an ignored `src/`, whose Cargo manifest makes the rule report Rust source and, since a managed manifest then exists, no shell source. The finding depends on whether a build has run in the checkout.
- **Recommendation:** Read candidates from `git ls-files` (or skip paths `git check-ignore` reports) so only tracked files count. Add a test with an ignored nested Cargo manifest.
- **Fix with:** repomod
- **Effort:** S

### STUF-214 · P4 · Claim lease cap trusts the client-written renewed_at

- **Area:** Fleet claims
- **Where:** xsh/fleet/claims.xsh, trusted-claim expiry bound
- **Problem:** The 24-hour lease cap counts from `renewed_at`, which the client writes. A machine whose clock runs far ahead can write a claim that stays live, and `gc` never collects it.
- **Recommendation:** Cap the expiry against the comment's server-side `updated_at` instead.
- **Fix with:** durable-state
- **Effort:** S

