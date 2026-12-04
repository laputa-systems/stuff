Prefix: STUF
Next: 157

New tickets use STUF. RPMD tickets were filed in repomod before it moved into stuff; they keep their IDs.

Review priorities are reviewer-assigned; existing owner-assigned priorities are retained.

## On hold

- **Shadowdriver**: `joshuarli/shadowdriver` went public on 2026-11-30, lifting the private-git-dependency hold. bctl's pinned git revs fetch anonymously (`cargo fetch` exit 0), so CI no longer needs a read secret. Remaining: publish the shadowdriver Python package to the mirror, then move toolbox off its sibling-path editable install (override reason updated); the `h12tiny-client-sync` 0.9.0 publish and the laputa-rustix migration on top stay blocked on the Cargo 403 hold below. Shadowdriver itself is now subject to fleet policy and carries a fresh finding backlog (python-standard pins, typescript-stack, platform-support); its `grab`/`ig` help footers stay STUF-89 gaps.
- **Cargo publish 403** (`PUT .../crates-io/gi/ml/gimli: HTTP 403: forbidden`): the owner authorized the write path on 2026-12-03. A retry no longer hit the 403. It conflicted on a stale local promoted-generation pointer instead, fixed in 175586bed1b. The mirror backlog (435 crates, 87 npm, 4 pypi as of 2026-11-14) is being published.
- **Mirror pollution**: 2006-era packages remain on the mirror, unactioned.
- **npm mirror 500s**: recurring HTTP 500s (outages ~16:26-01:00 UTC and ~02:14 UTC on 2026-11-14); mirror packages (pnpm 12.20/12.21, playwright-core 1.65.1, vitest 5.0.3, ws 8.23.0, vite 8.3.6) still absent. Snapshots of deps/loc must wait for merges and a healthy mirror.
## Tickets

### STUF-75 · P1 · Add integrity-verified S3 backup copies and isolated restore proof

- **Area:** Native host durability
- **Where:** deploy/native/store.openrc, deploy/replica-sync.sh, docs/native-host.md; the store's data and version directories are one recovery unit
- **Problem:** Fenced backups and known off-host Mac copies are manually made. The native store unit installs log rotation but no recurring backup scheduler. There is no recurring independently verified S3 copy or restore freshness guarantee. Host or disk loss can lose writes after the latest independently verified off-host fence. The owner explicitly defers S3 backup implementation as P1.
- **Recommendation:** Use existing fenced artifacts for protected recurring S3 copies, complete manifests, integrity checks, retention and freshness monitoring. Add a non-production full restore rehearsal measuring RPO/RTO. Keep store data and versions together, distinguish backup storage from the store backend, and resume scheduling and credential work when the owner resumes this P1.
- **Fix with:** durable-state
- **Effort:** M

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

### STUF-148 · P1 · Remove OpenSSL from fleet products, images, and ordinary CI

- **Area:** Fleet dependencies / TLS
- **Where:** docker/musl/Dockerfile; fleet/dependency-roles.toml; fleet/dependencies/; big-pile-of-zig .github/workflows/scripts/select-openssl.sh and tests/gates/linux/container-inner.sh; python-build product targets; cmake-build qualification
- **Problem:** The shared musl image and ordinary qualification still install OpenSSL, and Alpine has already retired pinned OpenSSL packages and broken fleet builds (STUF-119). The owner has queued this migration for immediate work.
- **Recommendation:** In Big-pile-of-zig, replace the ordinary OpenSSL CLI peers with an independent rustls peer and preserve TLS 1.2, mutual TLS, ALPN, and alert assertions before removing the installs. Then audit actual target and feature graphs, image package closure, and shipped binaries for dynamic and static OpenSSL, and migrate shared producers before their consumers using python-build and CMake-build as precedents. Keep OpenSSL comparisons isolated in explicit reference workflows. Temporarily exempt node-build and the OpenSSL bundled in its Node artifact. Tansu’s pinned WebKit r2388 and the OpenSSL it requires are also exempt. Finish when in-scope releases, owned images and ordinary CI use the owner’s `laputa-systems/graviola` fork and retain their interoperability coverage. Verify the resolved fork revision and the provider used at runtime for TLS, SSH, signing, hashing and other cryptographic operations. LibreSSL, AWS-LC, mbedTLS and GnuTLS substitutions remain open work.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-91 · P2 · Upgrade all Solid consumers to stable 2.0 using the changelog

- **Area:** Fleet · frontend dependencies
- **Where:** fleet/catalog.toml; affected Solid consumer manifests and lockfiles
- **Problem:** The owner reports Solid 2.0 left RC on 2026-11-17 and explicitly requests upgrading every consumer on campaign resumption. Existing consumers and migration requirements have not yet been inventoried. P2 assumed for the requested fleet upgrade; no production defect is claimed.
- **Recommendation:** Remaining: merge laputa-systems/laputa-ui-dashboard#22 (solid-js and @solidjs/web 2.0.4, @solidjs/vite-plugin 3.0.1, stable served by Stuff; CI green, repo disallows auto-merge) and close bctl's VM acceptance. Other consumers have not been inventoried: list every repository whose manifests pin solid-js, @solidjs/web or @solidjs/vite-plugin, and move each with lint, type checks, build and integration tests. Discover stays excluded during the owner's rearchitecture. Note that stable dev builds throw PRIMITIVE_IN_EFFECT_CALLBACK when an effect is created in a ref callback; check consumers for that pattern.
- **Fix with:** upgrade-the-world
- **Effort:** L

### STUF-119 · P2 · Alpine retiring pinned APK revisions breaks fleet builds

- **Area:** fleet · build inputs
- **Where:** consumer bootstrap.lock.json, sources.lock.json and Dockerfile apk pins (cmake-build, play, others); deploy/mirror (stuff publish mirror)
- **Problem:** Alpine v3.24 main keeps only the newest revision of a package. On 2026-11-24 it replaced openssl, libssl3 and libcrypto3 3.5.9-r0 with r1 and python3 3.14.10-r1 with r2, and the old files were deleted. cmake-build's controller job (exact-byte pins from dl-cdn) and play's Linux and lint jobs (versioned `apk add`) failed until they were repinned by hand (laputa-systems/cmake-build#136, joshuarli/play#22). Every repository that pins Alpine APKs by URL or version is exposed the same way.
- **Recommendation:** The exact-byte pins are covered: on 2026-12-04 all 805 pinned Alpine APKs across 100 checkouts are live at `https://mirror.17166969.xyz/current/sha256-<hex>.apk` (generation c9f08815) and `repomod deps apks` reports 0 lost. `repomod deps apks --write` regenerates the verbatim mirror entries from the first source still serving each pin; consumers reach the mirror through buildlib 0.9.0's `buildlib.locks.fetch_input` fallback. Remaining: versioned `apk add pkg=ver` pins in Dockerfiles and scripts (for example chromium-build `scripts/build-pure-runtime.sh` `make=4.4.1-r4`) need an APK repository rather than per-file mirror entries.
- **Fix with:** none
- **Effort:** M

### STUF-126 · P2 · Move apt/glibc stages that keep a distribution compiler to musl

- **Area:** fleet · musl migration
- **Where:** fleet/policy/owned-substitutes.toml llvm-prebuilt-musl and mold exemptions; joshuarli/ctrs and joshuarli/img scripts/setup-dev; laputa-systems/xsh dev/verify/aeneas/extract.Dockerfile
- **Problem:** The owned clang and mold target musl. Debian and Ubuntu stages that kept gcc/build-essential because of it (ld.lld cannot find -lgcc_s for glibc Rust host build scripts; glibc headers give undefined __isoc23_* symbols, joshuarli/tm#49) hold owned-tool-substitution exemptions. The owner's direction is to eliminate glibc toolchains, not to publish a glibc-targeted clang. Done: joshuarli/vpn lab image moved to Alpine (vpn#1) and stuff scripts/setup-dev builds with a musl-hosted Rust toolchain and the owned clang; both exemptions are dropped. Remaining: ctrs, img (llvm and mold) and xsh PRs in flight. Exemptions that cite STUF-126 for other reasons (crabc mold, ghostty, play, ffmpeg-build, laputa, node-build) are not glibc stages and need their reassess text pointed at their real blockers.
- **Recommendation:** Move each remaining apt stage to musl: an Alpine base with the owned toolchain for Dockerfiles; on Debian/Ubuntu dev hosts, a musl-hosted rustup toolchain, Debian's musl loader, musl headers from the pinned musl release, cc wrappers over the owned clang and a libgcc_s.so.1 linked from the owned libunwind (stuff scripts/setup-dev is the reference). Drop each exemption when its PR merges. LLVM-3 tracks shipping musl headers in the producer so the header and libgcc_s workarounds can go.
- **Fix with:** none
- **Effort:** M

### STUF-127 · P2 · owned-tools image carries git without HTTPS, so apk git stays unmapped

- **Area:** producers · git-build
- **Where:** fleet/policy/owned-tools-image.toml (digest, [packages.apk]); docker/owned-tools/
- **Problem:** git-build release-3211f58 ships HTTPS on curl and rustls-ffi without OpenSSL; its release smoke test cloned https://github.com/laputa-systems/git-build.git on all three targets (run 47364584696), and fleet policy approves it. The git-build exemptions are gone, so consumers now report manual owned-tool-substitution findings for distribution git. The published owned-tools image (be78618c) still carries git release-de7a318, which has no HTTPS, so `git` stays out of [packages.apk] and the fixer cannot move apk git onto the image.
- **Recommendation:** Rebuild and publish the owned-tools image from docker/owned-tools/tools.lock.json, repin its digest in fleet/policy/owned-tools-image.toml, map apk `git` to the image's git, and run the owned-tool-substitution fixer.
- **Fix with:** none
- **Effort:** S

### STUF-128 · P2 · The owned-tools image does not provide every substituted command

- **Area:** producers · owned-tools image
- **Where:** stuff `docker/owned-tools/Dockerfile`, `fleet/policy/owned-tools-image.toml`
- **Problem:** The image now ships cmake, cpython, fd, ffmpeg-runtime, git, gluon, jaq, llvm, mold, oxish, rg and ssh. ssh (client suite) and oxish (oxish-server, oxish-session and friends) were added with smoke checks and built on arm64, but the published digest in fleet/policy/owned-tools-image.toml predates them, so they reach consumers only after an amd64 rebuild, `stuff publish oci` and a digest repin. Still missing: (1) kache and kache-engine, which joshuarli/kache releases for musl and tools-lock.toml approves, but the approved buildlib wheel 0.3.2 has no kache tool spec (buildlib 0.8.0 does), so the image cannot install them until fleet/policy/buildlib.toml approves a newer wheel and the bootstrap copies move; (2) ccache, which has no owned release (laputa-systems/ccache is an unmodified upstream fork) and which kache replaces; (3) a pip/venv-capable cpython, which python-build excludes by product decision (its docs/product-targets.md); (4) any Python minor besides 3.15.1, which python-build does not release; (5) sshd: oxish-server is a pre-production server, not an OpenSSH sshd replacement, so xsh's interop fixture and asterinas's kernel-dev image keep openssh-server.
- **Recommendation:** After the next buildlib wheel approval, add kache and kache-engine to the image and map sccache and ccache to kache, then drop the laputa-systems/llvm-prebuilt-musl kache exemption. Republish the image and repin its digest to deliver ssh and oxish. Track pip/venv cpython and other Python minors in python-build and drop the python-build exemptions only when it releases them. Drop the ssh-build exemptions (xsh, asterinas) only when an owned OpenSSH sshd exists.
- **Fix with:** none
- **Effort:** M

### STUF-129 · P2 · Owned cmake and gluon assets are not wired into every runner stage

- **Area:** producers · cmake-build, gluon
- **Where:** Wired and merged in joshuarli/kache (#208), joshuarli/img (#33, #36), joshuarli/crabc (#15, #16), laputa-systems/asterinas (#4) and joshuarli/ghostty main (every Linux job, including `dist/linux/install-build-deps.sh`). Open: laputa-systems/ffmpeg-build#96.
- **Problem:** Only laputa-systems/ffmpeg-build still acquires cmake and gluon from the distribution under its two exemptions in `fleet/policy/owned-substitutes.toml`. PR #96 moves its Linux build stage and macOS release job to the owned releases and passes lint, test, plan and 69 of 72 mutation checks; its three macOS `xcode-27` mutation jobs waited about two hours for a runner, were cancelled and were re-run.
- **Recommendation:** Merge laputa-systems/ffmpeg-build#96 once the re-run `native (*, xcode-27)` mutation jobs pass, delete the two `laputa-systems/ffmpeg-build` cmake-build and gluon exemptions, run `repomod lint --rule owned-tool-substitution --repo laputa-systems/ffmpeg-build`, then close this ticket. The release workflow is dispatch-only, so its first run after the merge is the end-to-end test.
- **Fix with:** none
- **Effort:** M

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

### STUF-153 · P2 · PyPI mirror cannot serve packages without musl or cp315 wheels

- **Area:** registries · pypi
- **Where:** crates/stuff/src/publish/pypi.rs (SUPPORTED_PLATFORMS, --allow-sdist); repomod/mirror.py
- **Problem:** `stuff publish pypi` requires a prebuilt wheel for every supported target (linux-musl-x86_64, linux-musl-aarch64, macos-arm64) unless --allow-sdist is passed, so `repomod deps mirror` fails on every locked version upstream ships only as glibc or cp<315 wheels. As of 2026-12-04 these remain unmirrored: cohere-melody 0.15.3, llguidance 1.9.1, matplotlib 3.11.2, numpy 2.3.5, opencv-python 5.1.0.95, onnxruntime 1.32.0, magika 1.0.3, markitdown 0.1.9, sentencepiece 0.2.3 and pydantic-core 2.46.5 (with pydantic 2.13.5). Each failure costs the mirror a full per-package publish attempt on every run. None of them is platform-specific by design (their upstream wheels exist for Linux and macOS; musl is the gap), so a platform restriction does not apply.
- **Recommendation:** Build musl wheels from source for these packages (--allow-sdist, or a python-build wheel lane) and rerun `repomod deps mirror`; confirm `pypi: N missing` drops to zero. Packages that are platform-specific by design go in PLATFORM_RESTRICTIONS in crates/stuff/src/publish/pypi.rs with a reason (landed for mlx, mlx-metal, mlx-audio).
- **Fix with:** none
- **Effort:** M

### STUF-154 · P2 · Native Cargo publishes leak the loopback index through registry dependencies

- **Area:** registries · cargo
- **Where:** crates/stuff/src/publish/cargo/run.rs, server.rs, lock.rs
- **Problem:** A dependency declared with `registry = "<the registry being published to>"` packs `registry-index = "sparse+http://127.0.0.1:<port>/index/"` into the packaged Cargo.toml and the same URL into Cargo.lock, so the archive checksum varies per run and the crate names a server that no longer exists. Reproduced with the `a_native_crate_depending_on_a_published_native_crate` setup after STUF-152 fixed the crates.io patch case.
- **Recommendation:** Serve the registry being published to under its own distinguishable index path, rewrite that source in the packaged Cargo.toml and Cargo.lock to the public registry URL (as STUF-152 did for crates.io patches in lock.rs), and extend the two-server byte-identity regression to a registry dependency.
- **Fix with:** none
- **Effort:** M

### STUF-89 · P3 · Owned tools lack the design-cli help reference, examples, and footer

- **Area:** Owned-tool help
- **Where:** `fleet/policy/owned-tools.toml` (every `gap` entry outside joshuarli/usr), `docs/roadmap.md` (owned-tool maintenance), usr `dotfiles/base/.agents/skills/design-cli/SKILL.md`
- **Problem:** Agents learn an owned tool from its -h, but most fleet tools print no examples, many omit subcommand details from top-level help, some error on bare invocation, and about 40 commands still lack the owned-tool footer (`uv run repomod tools coverage` lists them). Sampled: fastermod, loc, xsh, vault print no or one example and no footer.
- **Recommendation:** Remaining: `repomod tools coverage` lists two gaps. tm's footer branch `feat/owned-help` is parked until tm main builds again (laputa-systems/tm#28); land it and flip tm's entry from `gap` to `help` with its test. shck (ShellCheck) is ignored in the catalog with no checkout; decide whether to migrate its help or mark it not-applicable. Forks and build distributions get only the footer through their maintained patch path; original tools get the full design-cli contract.
- **Fix with:** design-cli, orchestrate
- **Effort:** L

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

### STUF-98 · P3 · Decide fate of unwired deploy/ scripts

- **Area:** Needs owner · deploy
- **Where:** deploy/ maintenance scripts, store helpers and smoke checks
- **Problem:** The R2, store-copy and fake S3 helpers were deslopped (shared loader, typed fixtures, pinned helper tests); three scripts still have no caller in the Makefile, docs or CI and need an owner decision: deploy/test-oci-import.sh, deploy/test-oci-stuff.sh, and deploy/ingest-npm-fleet.sh with deploy/npm-fleet.txt (superseded by fleet-ingest.sh --npm?).
- **Recommendation:** Wire each into a make target or delete it; confirm with the owner first. make test-r2-live and make smoke-deployed remain opt-in and unrun.
- **Fix with:** deslop
- **Effort:** S

### STUF-115 · P3 · Verify repomod mutation scope beyond the eight protected decisions

- **Area:** Fleet tests
- **Where:** tests/repomod/mutation_gate.py; .github/workflows/repomod-mutation-trial.yml; docs/repomod-mutation.md
- **Problem:** The mutation check protects checkout refusal, upstream fetch, workflow matrix, snapshot entry, fixer publication, checkout path, catalog loading and policy selection decisions (each of the last three added with negative controls); the snapshot beyond entries, the catalog writers, the ignored-rule filtering in lint and fix, and whole-file scope are unverified, so the hosted workflow runs only on its trial branch, its two new shards have not run on a hosted runner, and it is not registered for retention.
- **Recommendation:** Choose the next bounded decision set (the snapshot beyond entries, the catalog writers, or the ignored-rule filtering in `lint_repositories` and fix), add its witness tests and shard, prove it with a negative control, run the shards on the hosted runners, and only then decide whether to register the workflow in fleet/policy/retention.toml.
- **Fix with:** test-audit
- **Effort:** M

### STUF-123 · P3 · Decide whether python-build should publish CPython 3.11-3.14 now that no fleet consumer pins an older minor

- **Area:** producers · python-build
- **Where:** laputa-systems/python-build release matrix (release.yml, backend/build-no-openssl.py, backend/docker-linux.py, buildsys/product.py)
- **Problem:** The ticket's consumer is gone: joshuarli/tf removed every workflow that needed 3.11-3.14 (54f107ec7 "rm github", 2026-11-28), and repomod lint flagged its python-build and node-build exemptions as stale, so both were dropped. The other python-build exemptions that cite this ticket (crabc, img, ish, loc, play, vpn, asterinas, cmake-build, crabtables, ffmpeg-build) are distro python3 or pip/venv installs, not a pinned older minor. Publishing 3.11-3.14 would mean porting the 3.15-only OpenSSL-free pipeline to four CPython lines: the 3.15 CPython patch set (lazy-import replay is 3.15-only), bundled mimalloc (absent before 3.13), the RTLS ssl and Graviola _hashlib facades, and a per-minor regression policy for the ~50k-test qualification on three targets.
- **Recommendation:** Owner decision: close this unless a consumer needs an older minor. If one does, generalize buildsys/product.py and the backend drivers over a list of cpython source pins and add the minors one at a time, starting with the one that consumer needs, each with its own patch set and regression policy.
- **Fix with:** none
- **Effort:** L

### STUF-133 · P3 · Return the Stuff guest's idle memory to the host

- **Area:** Operations · Host
- **Where:** threadripper's Stuff VM unit (`qemu-system-x86_64 ... -m 8192 -drive file=os.qcow2 ...`)
- **Problem:** QEMU keeps every page the guest has touched, so the host holds about 8.2 GiB for the guest regardless of its use; the Stats guest showed the same pattern (4.1 GiB held, under 300 MiB used) until it got a balloon with free page reporting on 2026-11-26 (Stats `e41da366`).
- **Recommendation:** Add `-device virtio-balloon-pci,free-page-reporting=on` and size `-m` to measured need. The change needs a VM restart, which interrupts public reads; do it only with a second serving guest or in an announced window.
- **Fix with:** none
- **Effort:** S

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

