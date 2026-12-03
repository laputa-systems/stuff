# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

**Winding down 2026-12-03.** On resumption, run `uv run repomod sync --workers 2` from canonical Stuff main, then [check for existing work](fleet.md#check-for-existing-work). STUF-148 replaces fleet cryptography with the owned Graviola fork. Preserve the node-build and Tansu WebKit r2388 exceptions. No compilation on the rebooted Mac. Keep native Crabc ARM VM builds deferred.
- Last accepted Stuff main was `f255c5d6c29`. The branch-specific checks below passed where stated. The combined integration still has an open x86 linkage gate and awaits native ARM64. The earlier per-repository record is available with `git show f255c5d6c29:docs/roadmap.md`.
- **Fleet Alpine qualification.** The combined APK, libcurl and Wget image built on native x86 with the runtime changes in [the integration branch](https://github.com/laputa-systems/stuff/commit/9a9566259056bf9027c1f8e7ee2c149564669aab). The exact-commit repeat exported the native x86 root and confirmed the four FTPS cases, the package and index signature checks, and the outstanding Nettle dependency. APK now finds staged libcurl when it launches Wget during assembly. [Wget #1](https://github.com/laputa-systems/wget/pull/1) at `aa6a864` keeps libcurl from negotiating HTTP/2 when Wget supplies the application protocol. Its loopback regression failed on the previous binary and passed with the fix. [Curl #5](https://github.com/laputa-systems/curl/pull/5) at `97b0ea35e` passed all four installed-Wget FTPS cases. Installed APK accepted all four fleet packages and their index with the build key and rejected each with an empty trust directory.
- **Open x86 linkage gate.** Installed APK, libapk and libcurl passed the shared-library check. Wget links `libnettle.so.8` for NTLM’s MD4 and DES operations. The installed Nettle package also supplies Hogweed. Resolve the NTLM provider or feature decision before native ARM64, merge or publication.
- **Reproduce the Alpine checks.** On Threadripper use the ctrs socket and one BuildKit worker with 2 GiB RAM, one CPU, no additional swap and `max-parallelism = 1`. Limit Cargo, Make and Ninja to one job in a scratch copy of `docker/musl`. Run `docker buildx build --platform linux/amd64 --target alpine --output type=local,dest=<root> <context>`. In a test stage based on `alpine`, bind-mount `/src` from `build-wget` at `/fixture` and the owned CPython prefix from `graviola-python` at `/opt/laputa/cpython`. With networking disabled, set `WGET=/usr/bin/wget WGET_TEST_SOURCE=/fixture` and run `/opt/laputa/cpython/bin/python3 /fixture/tests/ftps-session-reuse.py` once with defaults and once each with `WGET_FTPS_ROTATE_CA=1`, `WGET_FTPS_MTLS=1` and `WGET_FTPS_MTLS_MISSING=1`. Run installed `apk verify` against each record in `/usr/share/apk/fleet` with default keys, then require `UNTRUSTED signature` with `--keys-dir` pointing to an empty directory. Inspect `ldd` inside the image on Wget, APK and both shared libraries.
- **APK and transport inputs.** `fix/graviola-apk-keygen` (#219) and `feat/graviola-apk-image` (#227, `1c7b4637705`) passed native x86 APK signature checks. The APK-only image still contains mbedTLS. Gluon release `963a77c211ac` passed all three native targets.
- **Stuff FFI branches.** `fix/stuf148-graviola-libcurl` (#220), `feat/graviola-ffi-streaming-sha256` (#222), `feat/graviola-ffi-delegated-verify` (#223) and `feat/graviola-ffi-session-cache` (#226) are inputs to the combined build. `feat/graviola-curl-pin-image` and `feat/stuf148-ffi-verifier` are intermediate revisions. Merge only after exact integrated runtime checks.
- **Fleet Cargo.** The [integration branch](https://github.com/laputa-systems/stuff/commit/983f41056a7af2e197f21869a34324bfed63e2d0) includes #224 and selects native libgit2 by default. The previous x86 release selected external Git whenever it was installed, which prevented default Git HTTPS with the fleet Git distribution. On native x86 musl, Cargo `55bdcbe88351643897670b400fc100de17add2e21d8797afa9c1284280e15cb6` and its matching Graviola libcurl `e76ade4400b61036c0b23d8fba923e2d2f48f9d52f128f01fb93f46b6a0efec6` passed sparse HTTPS, Git HTTPS, Git SSH, rejection of untrusted peers and offline reuse with the setting unset and explicitly false. With `CARGO_NET_GIT_FETCH_WITH_CLI=true`, Git SSH passed, and Git HTTPS produced the owned Git distribution’s expected missing-helper error. The fixture observes whether external Git is invoked. Reproduce with `docker/musl/test-cargo-trust.py` from the integration branch and the November `cargo-artifacts` release plus its matching libcurl. The packager fixture accepted the clean binary and rejected direct dependencies on libssl and libcrypto. In a fresh Rustup home on Lisa, the Graviola Rustup proxy at `c162cc6c7` selected this Cargo via `rustup toolchain link`, used its matching Graviola libcurl, and compiled and ran a dependency-free crate with `cargo run --offline`. This paired runtime check used the installed November compiler and standard library. The native ARM64 result is recorded below.
- **ARM64 Cargo qualification.** On `m1-max`, the native ctrs VM built the [Cargo producer at `12f2d1b1789`](https://github.com/laputa-systems/stuff/commit/12f2d1b1789) with one CPU, 3 GiB and no swap. The ARM64 musl Cargo binary reports `1.102.0-nightly` at `c07ac2c4d`, libgit2 1.9.6 and `rustls-ffi/0.15.7/rustls/0.23.46/graviola`. Its SHA-256 is `675d2d1a11ab1c1198155e2547a03c9990021ac200a9166bc58b191d89fba653`. The matching `libcurl.so.4` SHA-256 is `e69d401b7624da157b339fed0a9be288fdbe9c8a4dea8f990607fb884aaeca6a`. Neither runtime dependency list contains libssl or libcrypto. With networking disabled, `test-cargo-trust.py` passed all eight sparse HTTPS, Git HTTPS and Git SSH cases with default selection and explicit libgit2. The tests include trusted and offline fetches, unknown issuers, hostname mismatch and wrong SSH host keys. Explicit CLI Git SSH passed its trusted and rejected-host-key cases. The ARM64 Rustup candidate `3b630ed953117f2d7debb02606515e21dc14c33f3eca9eb4e1b492c1aab80866` selected this Cargo through a linked toolchain and ran a dependency-free crate offline. The normal component packager produced identical archives twice from the pinned upstream November archive. The result is 10,055,028 bytes with SHA-256 `8c353766be43a2d33a76e2ad6b15a3320d47a88e36e30af55b8db4fd6c2d83eb`. Its unpacked Cargo matched the tested binary, passed the default transport cases and ran through the Rustup proxy. The existing November fleet image requires Cargo and its matching dynamic libcurl. Before using this component in that image, install the archive with its matching libcurl and runtime libraries, verify the installed bytes and repeat the image's runtime checks. This archive is not published. The producer branch and its `cargo-april-artifacts` target are separate from this November result.
- **Rustup installer.** [Stuff #221](https://github.com/laputa-systems/stuff/pull/221) passed native x86 and ARM64 musl installation. On `m1-max`’s native ARM Linux VM, Rustup `c162cc6c7` (binary SHA-256 `3b630ed953117f2d7debb02606515e21dc14c33f3eca9eb4e1b492c1aab80866`) installed `nightly-2026-11-09-aarch64-unknown-linux-musl` with `--profile minimal` into an empty prefix in the owned host-tools image. A second container with networking disabled built a dependency-free crate with `cargo check --offline`. A loopback HTTPS fixture received the trusted request and received no request with an unknown issuer or mismatched hostname. Both containers had one CPU, 2 GiB and zero swap. The installed upstream Cargo reports OpenSSL 3.6.3. The combined fleet image and its replacement Cargo still need separate qualification. The minimal Alpine fixture lacked the `libgcc` runtime required by upstream rustc. On x86 musl, Rustup’s linked-toolchain proxy ran an offline fixture using the replacement Cargo and matching libcurl. The ARM64 Cargo component passed the separate proxy and transport checks below. The integrated fleet image still needs installation qualification.
- **Darwin Cargo.** [Stuff #225](https://github.com/laputa-systems/stuff/pull/225) prepares the pinned September graph. The native ARM64 Rustls FFI archive built on `m1-max` from rustls-ffi 0.15.7 and the four `docker/musl/rustls` patches at `1fb855d1213`, using `MACOSX_DEPLOYMENT_TARGET=11.0` and `cargo +nightly-2026-09-15 build --locked --release --no-default-features --features graviola --target aarch64-apple-darwin -j1`. The active graph selected the two Graviola packages from owned revision `bbb6286c`. Link the repository’s `test-graviola-sha256.c` with the archive, combined headers and rustc’s reported native link flags. This consumer passed on ARM64. Its Mach-O deployment minimum was 11.0 and its dynamic dependencies were Security, CoreFoundation, libiconv and libSystem. The rustls-ffi C client retrieved `/config.json` from `index.crates.io` through the macOS trust store. A loopback peer received the request with its configured CA, and received no request with platform trust or a mismatched hostname. The [Darwin libssh2 candidate](https://github.com/laputa-systems/libssh2/commit/4406eccbfc7d369b10d7e3f5d93a37b8072fb18d) linked and identified its Graviola engine from relocated static pkg-config and CMake consumers. Using both static libraries, libgit2 `2d3712b16` identified its HTTPS and SSH backends as `rustls-graviola` and `libssh2`, respectively, and read the public Graviola repository’s HEAD over HTTPS. The [libgit2 packaging fix](https://github.com/laputa-systems/libgit2/commit/18753e09a32a70178af312eaca79187016279a1f) preserves the selected iconv library during linking and omits the build machine’s Xcode SDK directory from installed pkg-config metadata. Both system and custom iconv configurations passed. A fresh consumer linked from the assembled prefix, reported the same providers and read remote HEAD over HTTPS.
- **Darwin Cargo assembly.** Curl 8.23.0 with the three patches from `1fb855d1213`, nghttp2 1.70.0, zlib 1.3.1, rustls-ffi 0.15.7, libssh2 `4406ecc` and libgit2 `18753e09a` supplied the static archives. Build for ARM64 with `MACOSX_DEPLOYMENT_TARGET=11.0`. Configure curl with `--enable-static --disable-shared --enable-ca-native --without-ca-bundle --without-ca-path`, point `--with-rustls` and `--with-nghttp2` at the provider prefix, enable zlib, and disable OpenSSL. With native CA enabled, curl read the public crates.io config through system trust and negotiated HTTP/2 with a private loopback peer when given its CA. It rejected a different issuer, a hostname mismatch and a wrong public-key pin. Without a CA source or the native default, curl failed to construct a verifier. The runtime reported `rustls-ffi/0.15.7/rustls/0.23.46/graviola`. The [Darwin preflight](https://github.com/laputa-systems/stuff/commit/979e3daa6b3b940fae4e6540b71403545bbff7e4) passed with `NM` set to the September toolchain’s `lib/rustlib/aarch64-apple-darwin/bin/llvm-nm`, which can read its embedded bitcode. Build the prepared Cargo source with the same September toolchain, the prefix’s bin directory first in `PATH`, `PKG_CONFIG_LIBDIR` set to its `lib/pkgconfig`, `PKG_CONFIG_ALL_STATIC=1`, `LIBGIT2_NO_VENDOR=1` and `cargo build --locked --offline --release --bin cargo --target aarch64-apple-darwin -j1`. The release binary SHA-256 is `f1c3e2e8bd6da0f7f6f0532fe0738af79a4725d33728cad782b05a6104fb5be4`. It matched stock September Cargo’s release, commit, date and host. It targets macOS 11.0 and its Mach-O dependencies are Apple system libraries and frameworks. The [transport fixture](https://github.com/laputa-systems/stuff/commit/12f2d1b1789) passed all eight cases with default selection, explicit libgit2 and a byte-identical relocated executable. Sparse and Git HTTPS exercised trusted and rejected certificates, Git SSH exercised trusted and rejected host keys, and accepted fetches succeeded offline. Explicit CLI SSH passed with an isolated agent and with a private key file. `cargo search serde --limit 1` succeeded with empty `HOME` and `CARGO_HOME` and no custom CA. The Darwin component archive is 9,859,856 bytes, SHA-256 `61bfd49efa3e13364c27c47fb40de3a2b9b167f1a0d3281ac6ea3679cffbc9f0`. Two independent packaging runs produced identical bytes. On `m1-max`, CMake release `973009dec` ran `buildsys.rust.install_tools` with the replacement Cargo archive and the release’s locked rustc, rust-std and rust-src. The installed binary matched the qualified SHA-256 and passed all eight default transport cases and the public system-trust search. Stuff published `fleet/cargo:nightly-2026-09-15-aarch64-apple-darwin` in OCI generation `5a74c86d369dbc092054ee74`, with manifest SHA-256 `334ee7b1b61a61849d5b3775260d40de3c76b87336384f4603ffb5a657e5cb87`. Both Linux tags retained their manifest digests. [CMake main](https://github.com/laputa-systems/cmake-build/commit/b46be2ab40eebf89b9e76ffab1a023faaec54f20) now pins the layer URL, size and SHA-256. Its normal loader fetched the verified layer into an empty cache. All 37 portable input checks and eight bootstrap checks passed. This publication also closed STUF-104. At 18:35 UTC the exact layer URL on `oci-blobs.17166969.xyz` returned 404, `no-store` and edge `BYPASS`. At 19:16 UTC a public GET matched the archive digest and a subsequent HEAD returned 200, `public, max-age=31536000, immutable` and `HIT`.
- **CMake TLS.** [CMake #151](https://github.com/laputa-systems/cmake-build/pull/151) at `e2c52d2f` includes the Darwin Cargo pin. Its locked Rustls FFI 0.15.7 graph resolved the two owned Graviola 0.4.5 crates at `bbb6286c` for both Linux musl targets. Native x86-64 completed offline vendoring and all nine toolchain preparation checks. In the loopback-only container, `tests/tls/run.py --in-container` built the 12,704,760-byte Rustls static library and passed the OpenSSL-symbol check. The linked CMake client accepted the trusted TLS 1.2 and 1.3 peers. Repeated tests with the same image and certificates exposed an intermittent curl 35 handshake error on both the previous and candidate clients. In separate runs the candidate returned the expected certificate error 60 for the wrong CA, hostname mismatch and expired certificate. The Python fixture server reported `signing failed: BadSignature` immediately before the observed resets with both clients. The [exact x86-64 client](https://github.com/laputa-systems/cmake-build/commit/34519ce90c6ad8ca92008089564d42eb486b34bf) then passed all nine unchanged assertions against the prior locked image’s Python 3.14.10 / OpenSSL 3.5.10 reference server, including CA directory and file selection and error 77 for a missing file. The [staged x86-64 candidate](https://github.com/laputa-systems/cmake-build/commit/6f9b5343d58ec9d8f2cac0f9997df603f6650225) passed the relocated basic suite and an 11-case network run. Full qualification then passed size, real projects, upstream tests, basic checks and parity before hostname rejection returned curl 35. The candidate was not promoted. The [full x86 suite subsequently passed with repaired Python TLS and hashing modules](https://github.com/laputa-systems/cmake-build/commit/a9baae716a) over the existing CPython base, including all 11 local network cases and internet FetchContent. Repeat full qualification with the packaged, pinned Python runtime before promotion. The [native ARM64 Linux client](https://github.com/laputa-systems/cmake-build/commit/1fa808f3756cf451c1764ca16e2d8f1cc12cce63) passed all nine TLS cases against the same independent Python/OpenSSL reference. Full ARM package qualification remains open.
- **OpenSSH.** Graviola #15 at `56f9baa63` fixes AES-CTR lint. Libssh2 [#2](https://github.com/laputa-systems/libssh2/pull/2) now pins that fix at `1a72678`. On x86 musl all 12 bridge tests passed, and a loopback sshd accepted file and memory keys with the correct passphrase and rejected wrong and missing passphrases. Graviola #16–18 and ssh-build #30–32 preserve GCM, X25519 and Ed25519 parity. Local Graviola `feat/openssh-chachapoly-ffi` (`cb64c2700`) and ssh-build `feat/graviola-openssh-chachapoly` (`bdbf72e1b`) passed packet and encrypted key-file comparisons. Integrate strict Ed25519 `11c719a8a`, retest, finish ML-KEM and build integration, measure ChaCha allocation and run a full sshd peer before replacing Big-pile-of-zig’s LibreSSL peer.
- **Python and kmod.** python-build #41’s local `feat/graviola-cpython-shake` at `2194cfe9c` fixes the network-isolation check. The earlier capped Linux build stopped at SQLite without preserving the underlying error. The retry on Lisa at `2194cfe9c` built all dependencies, including SQLite, and configured CPython 3.15.1. CPython module compilation passed. The production build then failed on Python 3.14 when the license collector loaded a dataclass module before registering it. The [loader fix](https://github.com/laputa-systems/python-build/commit/0748478bc6ba1b5be6fbb5954c0fdd7e0c16674c) passed all 13 affected tests on Python 3.14 and 3.15. Reusing the built prefix, the network-isolated overlay installed license notices for 103 packages and built the locked TLS and hashing providers. The relocated prefix passed its provider and linkage checks. On native x86-64, both `_sha3` and `hashlib` matched the SHAKE vectors, including chunked updates, copies, zero-length and multiblock output, and negative-length rejection. This result used the previously compiled CPython with the license-loader fix applied. A clean build at the exact fix revision still needs qualification. The packaged SHAKE runtime gate remains open. XSH #45 at `df7cf432b` built the full x86 image; installed modinfo and libkmod matched 14 fixtures and 898 OIDs with only musl/zstd/xz/zlib linked. On Threadripper, the normal Linux suite (`cargo dev test linux`) and a one-codegen-unit retry both stopped compiling the XSH library before running any tests. The verification container used one CPU and 4 GiB with no additional swap. The retained compiler output gave exit status 1 without a diagnostic. A sample recorded memory pressure, and neither the available cgroup counts nor Docker events established an OOM kill. The [Kache diagnostic fix](https://github.com/joshuarli/kache/commit/3ee4653867da35844159d9fbdabb14f13b2b5e14) reports a compiler signal and returns its shell status. A SIGTERM fixture returned 143 and the ordinary exit-7 fixture preserved its output. A subsequent normal-profile run with this wrapper reached the 4 GiB limit while compiling XSH and exited before the tests ran. Docker reported `OOMKilled=true`; the container’s final `memory.events` included `oom=2` and `oom_kill=1`. The wrapper still returned status 1 without signal text in this run. The source checkout also advanced during that build, so the OOM applies to the running workload. The detached `df7cf432b2f0` run at 6 GiB passed 301 integration tests before a later filesystem fixture hung. Two child-process fixtures waited for an exact readiness line while Rust’s test harness prefixed the marker with its progress text. The [shared fixture reader](https://github.com/laputa-systems/xsh/commit/f65e7031dbc399ef3a1c4801970e607adfdf5a97) passed both focused parent/child tests. The earlier 4 GiB attempts without cgroup evidence remain undiagnosed. Normal Linux tests, native ARM and repinning remain. tcpdump in that image still loads libcrypto.
- **Laputa.** Mirror #8, `fix/mirror-graviola-provider` at `5fdb5ce3`, passed seven TLS, six WebAuthn and three enrollment tests on x86 musl. The production mirror/Dockerfile built on Lisa with the April 20 nightly. Its exported static PIE (SHA-256 `c1ef8fd6d833e023d1cf9ac29dde667a7d72c6e0f583fb6751e0116534d2162e`) served a local PUT and GET with identical bytes. Run `tests/integration/repo_snapshot_installed.py <exported-binary>` from [the fixture on mirror PR #8](https://github.com/laputa-systems/laputa/commit/0f48fa02e28bc7a686f85b497ab7b0cf3826db6b) on a prepared Linux guest host. The packaged binary passed all five boots, including generation 1 replay before activation of generation 2, tamper rejection and rollback rejection. The compile log confirmed both Graviola crates at `bbb6286c`. On native x86-64 musl, owned Rustup `c162cc6c7` installed a fresh `nightly-2026-04-20` minimal toolchain, then its proxy ran a dependency-free fixture with `cargo +nightly-2026-04-20 run --offline -j1`. The static PIE installer is 13,225,640 bytes with SHA-256 `d46bb3eedfccb24df2923cfaacc31a869dd11c275daf24c5f65aafc7b49541d9`. The installed tools reported rustc `e22c616e4` and Cargo `7ecf0285e`, both 1.97.0-nightly. This upstream Cargo reports OpenSSL 3.5.4. The [Rustup prerelease](https://github.com/laputa-systems/rustup/releases/tag/fleet-c162cc6c7) contains that installer. Its tag resolves to the exact producer commit and the downloaded release asset matched the tested bytes. [Laputa master](https://github.com/laputa-systems/laputa/commit/caabb6706ebb6b4e6646dcb9de126de28f4865ca) and mirror PR #8 now pin the release URL and checksum. A native x86-64 musl BuildKit check using the Dockerfile’s acquisition and install instructions downloaded all six April components and ran the pinned compiler and Cargo through the owned proxy. The [April-matched Cargo and libcurl pair](https://github.com/laputa-systems/stuff/blob/21ede1c0c2b91f0dd5e27473efce1704f117b633/docs/evidence/cargo-april-graviola.md) subsequently rebuilt the same mirror executable and passed its five installed-guest boots. An isolated registry published manifest `b134dcc8e5af5b66346a3ece89e5d7b4e85d76d56a94ae9e2db80b9be4a4aa04`. Fresh downloads of both layers matched their hashes and installed a Cargo that reported the Graviola libcurl provider. The production tag and mirror pin await approval.
- **Registry approval.** The owner approved both crates.io and fleet publication of `laputa-graviola` and `laputa-rustls-graviola` after native qualification. Graviola `build/fleet-registry-packages` at `5a46de67a` preserves the staged manifests and packaging instructions. All 274 source files and both licenses matched the owned source. A fresh registry consumer resolved both staged archives. Smolith integrated the provider switch on main at `9c07f4a7e`. The loopback staging registry served matching h12tiny-core, h12tiny-client and h12tiny-client-sync 0.9.0 from that revision. A fresh consumer resolved both packaged clients with TLS and async HTTP/1 on all three target graphs. The normal and build graphs selected both owned provider packages and excluded upstream Graviola, Ring, AWS-LC and OpenSSL. For reproduction, seed the two provider archives, then stage the core and both clients in that order. Look up missing owned dependencies in both fleet Cargo indexes (`registry` and `crates-io`). Both packaged clients fetched a loopback HTTPS path with the fixture CA and rejected the same peer without that CA on native x86 musl, ARM64 musl and macOS ARM64. On each platform, 245 provider tests passed from the unpacked release archives, including interoperability, Wycheproof and doctests. Reproduce with the packaging manifests at `5a46de67a`. Unpack each archive into its workspace member, patch crates.io’s laputa-graviola to that member, and provide Wycheproof `d17cc89fa5c8f4f4d378b5385ebf75da5d0926c9` and CAVP `0220357e399badc6e9b87e237c428463a00d0992` under the upstream paths in `thirdparty/`. Vendor the locked test dependencies and run `cargo test --locked --offline --workspace -j1 -- --test-threads=1`. The published dependency graphs exclude Ring and AWS-LC. Tests use both as comparators. The November Cargo public dry run reproduced the exact tested archives, with SHA-256 `e320321e47fdaed794ebd7ed1ca373cd8b7cefa8e520833a8308bcd68420cc44` and `d2e36fc42286e3e0e8be26383d8999fee5352db8185a5a0ea0f9800dcb3fc8a6` respectively. Both crates.io uploads succeeded and their sparse records contain these archive hashes. The verified immutable-PUT retry client activated both native fleet packages in generation `64957aea0151a4b0fa2e5f1b`. The native Graviola archive matches its crates.io checksum. The native Rustls provider differs only in the source URL inside its embedded dependency lock ([STUF-152](../TODO.md#stuf-152--p2--keep-transient-registry-urls-out-of-native-cargo-package-locks)). Smolith uses the separate crates.io mirror view. Fleet mirror generation `a0b30559d14c09ed1d14d05d` serves both exact crates.io checksums. Fresh-cache resolution from the unchanged Smolith configuration qualified both clients on all three targets, and targeted lock regeneration preserved every byte. No Smolith package release was performed.
- **Other consumers and foundations.** Hold substitute-provider pins and leave Nanoshop #1 open for baseline repairs. Keep Crabc #14 source-only until native ARM VM work resumes. After the shared producers, resume the [foundation queue](#foundation-work-queue) and preserve the remaining fleet consumer gates in STUF-148 and the previous accepted record.
- **Checkout audit.** Foreign Stuff worktrees `ci-snapshot-regression`, `iac-13-stuff` and `optional-xcode-ci`, and unrelated branches `archive/stuff-2026-11-30` and `feat/ghapi`, belong to other work. They were preserved outside this closeout. The December 2 closeout retired the Stuff campaign worktrees.

## Campaign: Project execution and publication readiness

**STUF-151 completed on 2026-12-03.** The four stages below shipped alongside the Graviola migration. The isolated acceptance run covered both Cargo and PyPI.

| Stage | Owner and deliverable | Acceptance |
| --- | --- | --- |
| 1 | Stuff exposes native read-only publication preflight for Cargo, prepared wheels and PyPI mirroring. It uses the publisher’s credential loader, gateway and coordinator. | Missing or invalid credentials, an unreachable authority or a skipped required check block the operation. Authenticated inspection, proposal validation, writes and client consumption each have distinct evidence. The command runs during independent registry recovery. |
| 2 | Buildlib shares a standard-library scheduler with usr. Readiness respects prerequisite completion, bounded workers, resource exclusion and subprocess deadlines. Usr keeps its existing reconciliation semantics and an offline bootstrap copy with traceable provenance. | Failed prerequisites block descendants and identify the root cause. Independent checks can overlap. A timeout terminates and reaps the subprocess group. Fresh usr checkouts can run plan, doctor and links offline. |
| 3 | Buildlib resolves the working directory, environment and locked tool paths once per invocation. Its check command reports machine-readable results. Its exec command requires a named profile before launching the supplied argument vector. Stuff supplies dev, registry-read and the three publication profiles. | Check and command observe the same context. Empty, unsupported and skipped requirements cannot authorize execution. Reports identify operation, target, evidence level, time, duration and remediation without disclosing secrets. A second invocation rechecks remote state. |
| 4 | Stuff drives normal publication of unique Cargo and prepared-wheel fixtures to an isolated local registry, then verifies the payload through native clients with fresh caches. | Record the target, lease, upload, activation, client retrieval and artifact verification. Dispose of the isolated registry after verification. |

[Buildlib 0.6.0](https://github.com/laputa-systems/buildlib/releases/tag/v0.6.0) supplies the scheduler, project environment and command gate. Its 350 tests and lint passed, followed by 570 selected Python tests across six build repositories importing the exact wheel. Internal PyPI generation `de0e6b45fd3f18bebf248b5d6528b9f0f6dd50924f39ebd032e776a3993ddc7a` serves the 42,151-byte wheel, SHA-256 `4c4ce859bb052b9015820e663b0534c63c7e05da146fc8124a3cffbfabd61aab`. A fresh Python 3.15 environment installed it from the index without a cache and passed all three development checks. Usr integrated the identical bootstrap copy at `69509b29` and retained offline plan, doctor and links.

The [Stuff prerelease](https://github.com/laputa-systems/stuff/releases/tag/release-a2af3b1d017c7069aff42f55152de550432a0891) passed its native macOS ARM64 and Linux musl ARM64 and x86-64 release gates. Each downloaded executable matched its published SHA-256 and GitHub asset digest. On each native target, `stuff preflight publish-pypi-wheel --json` with an empty credential home exited 1, reported `ready: false`, identified failed gateway credentials and left write evidence unverified.

On 2026-12-03, the installed Darwin prerelease and a fresh internal-index installation of Buildlib 0.6.0 passed `dev`, all four production registry reads, and authenticated coordinator and gateway reads for Cargo and prepared-wheel publication. PyPI mirroring reported the same successful authentication but failed its pinned uv and native wheel repair checks. In that project environment, `exec --require publish-pypi-wheel` created a local marker, while `exec --require publish-pypi-mirror` exited 1 before its marker command ran. All production observations were read-only.

The downloaded x86-64 musl prerelease also passed the isolated publication round trip. Both preflights reported authenticated access with write evidence still unverified. The same executable then published one Cargo crate and one prepared wheel through the loopback gateway and coordinator. Cargo ran the installed crate and a fresh Python environment imported the wheel. Both downloaded archives matched their published bytes. To repeat, set `STUFF_BIN` to the downloaded executable and run `node --test crates/stuff-worker/test/publication-roundtrip.test.mjs` with the native application built.

On native x86 musl, a fresh Python 3.15 environment installed Buildlib 0.6.0 from the internal index with `uv pip install --no-cache`. The same acceptance driver passed with both the source-built CLI and the downloaded x86-64 musl prerelease. With a credential-free home and the prepared project environment, `python -m buildlib check dev --json` and `check registry-read --json` passed. The four read probes used loopback servers serving the repository’s catalog fixtures. In the same environment, wheel publication reported an unavailable coordinator and failed gateway credentials. Running `exec --require publish-pypi-wheel -- touch <marker>` exited 1 and left the marker absent. Selecting a missing `UV_PROJECT_ENVIRONMENT` blocked development and left that directory absent. With valid credentials, a Cargo authenticated-read check authorized a harmless command in the project directory.

The [round-trip workflow](development.md#command-reference) verified unique Cargo and wheel publications on native x86 musl. It recorded each successful lease, gateway upload, activation and public generation, ran a fresh Cargo consumer, installed and imported the wheel with a fresh uv cache, and checked both artifact digests before disposing of the isolated registry. Linux tests also verified that probe descendants stop after success, timeout, interrupt, termination or an outer process-group kill. All 11 process-policy tests passed with a supervisor reaping orphaned processes in the container. To repeat, build `stuff` and the native Worker as described in the command reference, then run `node --test crates/stuff-worker/test/publication-roundtrip.test.mjs` with `STUFF_BIN` pointing to the built binary.

Buildlib owns scheduling and process execution. Stuff owns registry protocol and transaction semantics. Usr owns workstation reconciliation. Keep build systems and the existing Stuff publication entrypoint authoritative. The owner selected the isolated local gateway and coordinator as the acceptance target for both ecosystems. Results identify that target explicitly.

## Charter

Read [fleet operations](fleet.md) and [fleet design](fleet-design.md) before fleet work. Sync first and preserve canonical checkouts and user data. Use each repository's current instructions, existing checks and tiered setup. Record local and hosted evidence separately. Do not treat unavailable runners or declarations as passing runtime proof. [TODO.md](../TODO.md) owns deferred tickets.

## Sequence

| ID | Campaign | Owned files | Prerequisites | Acceptance command or evidence |
| --- | --- | --- | --- | --- |
| CI1 | CI optimization | `repomod/ci.py`, `repomod/cmd/ci.py`, `fleet/ci/v1/` | None | `uv run repomod ci rank --json` ranks every catalogued repository from saved data offline. `repomod ci snapshot` writes public-repository aggregates whose `git diff` shows fleet progress |
| CI2 | CI optimization | `~/usr` `optimize-ci` skill | CI1 | The skill names the fleet ranking, the language standards, owned-tools-first and the before/after report, and every command in it runs |
| CI3 | CI optimization | `repomod/rules/` CI rules, `fleet/policy/` | CI2 | `uv run repomod lint --rule <ci rules>` reports Python test suites without pytest-parallel or its network guard, unmarked network tests, test jobs with network access, and caches that are read but never written |
| CI4 | CI optimization | Per-repository workflows, one repository per lane, slowest first | CI1, CI2 | That repository's critical path drops in `repomod ci rank`, every required check still runs and can fail, and the before/after step, job and runner-minute report is in the PR |
| CI5 | CI optimization | `repomod/ci.py`, stuff CI | CI1 | A repository whose critical-path p90 regresses beyond the agreed threshold fails `repomod ci check` |
| OS1 | Owned stack integration | `fleet/upgrades.toml` canaries, consumer workflows | None | Every runtime pair in the upgrade graph has a canary whose consumer CI proves it selected the owned release. First pair: git-build → `stuff#ci`, whose `rust` job runs repomod's suite on git from `.github/tools.lock.json` and fails unless `git` resolves to that release |
| OS2 | Owned stack integration | `laputa-systems/buildlib` `setup`, `repomod/rules/`, `fleet/policy/` | None | buildlib `setup` puts locked tools ahead of runner-preinstalled ones and records the selected path; a repomod rule reports a workflow that runs an owned-producer tool (git, cmake, python, node, clang and the like) without locking it, and the fleet's existing findings are listed or fixed |
| OS3 | Owned stack integration | `laputa-systems/buildlib` CLI and docs | OS2 | One documented buildlib command materializes a repository's `.github/tools.lock.json` locally on macOS and Linux, so `make test` runs on the same tool versions as CI; a consumer's `scripts/setup-dev` uses it |
| OS4 | Owned stack integration | `docker/owned-tools/`, stuff CI | OS1 | Publishing the owned-tools image runs a whole-stack smoke test: a real Rust project builds and tests through kache with owned git, LLVM and mold inside the image, and a failure blocks the image's approval |
| CI6 | CI optimization | `joshuarli/kache` setup action (or buildlib `setup` with `tools: kache`), `repomod/rules/`, consumer workflows through `repomod fix` | CI3 | One reusable action restores and saves a kache store keyed by `Cargo.lock`, `rust-toolchain.toml` and target, and proves it was written; a CI3 rule reports a job that compiles Rust or C/C++ without a persisted compile cache; the fleet's findings (38 of 62 Rust repositories had none on 2026-11-30) reach zero through `fix`, each change measured in `repomod ci rank` |
| CI7 | CI optimization | `repomod/ci.py`, `repomod/cmd/ci.py` | CI1 | `repomod ci rank` separates flaky commits (a failed run that passed on rerun of the same SHA) from real failures and ranks repositories by flake rate as well as speed; CI5's gate uses it so a flaky regression is not reported as a slow one |
| OS5 | Owned stack integration | `docker/owned-tools/`, consumer Linux CI workflows | OS4 | Linux CI jobs that build their own toolchain image start from the owned-tools image pulled by digest; a consumer's image build step shrinks to its own layers, and an image change is qualified by those consumers' CI |
| OS6 | Owned stack integration | `fleet/upgrades.toml` canaries, `docs/stack.md` | OS1 | Every loop in [the stack](stack.md#how-the-loops-close) names its canary and the CI job that closes it; the missing ones are declared or recorded as gaps: kache → Chromium/bctl, zig-build → tf, ffmpeg-build → play, graviola → python-build, and mold's consumers |
| OS7 | Owned stack integration | A non-required job in a container-heavy consumer's CI | None | One consumer's container tests run through ctrs as a non-blocking CI job, and its failures are filed in ctrs, so CI exercises the engine the owner's hosts default to without risking required checks |
| FND1 | Shared in-process foundations | XSH archive/root libraries and release inputs | Inspect current library and first consumer contracts | A versioned, independently consumable library serves ctrs's streaming requirements without the XSH interpreter; native backends, budgets and bootstrap inputs are explicit |
| FND2 | Shared in-process foundations | ctrs archive decoder and its consumer tests | FND1 | Real import/copy paths pass with no bzip2, xz or zstd executable available; process evidence confirms no codec child; the superseded decoder-process machinery is removed |
| FND3 | Shared in-process foundations | Stuff and Kache codec/archive consumers | FND2; preserve each consumer's contracts | Each migrated consumer selects the qualified shared implementation and removes its replaced path; archive/cache compatibility and workload measurements pass |
| FND4 | Shared in-process foundations | Owned ICU4X integration and node-build | Pin the current Node behavior, required APIs and data | A real Node/V8 Intl capability uses the in-process Rust implementation and passes differential qualification; source, data and adapter provenance identify the selected implementation |
| FND5 | Shared in-process foundations | Manganese Intl consumer and shared producer | FND4; Manganese's existing dependency order | The matching H07 capability consumes the qualified producer with its frozen data profile and Rust-only closure; acceptance remains limited to the implemented capability |
| FND6 | Shared in-process foundations | Owned Hickory DNS fork, runtime adapter and fleet onboarding | Inspect upstream and actual XSH/ctrs contracts | Before promotion, the selected library graph passes fork-owned gates and native qualification on all three supported targets under the existing release policy; source, features, Smolith integration, enabled crypto and upstream tracking are recorded |
| FND7 | Shared in-process foundations | XSH and ctrs DNS consumers | FND6 | Both consumers use the shared protocol implementation and remove replaced packet code; container overrides, host/VPN routing, malformed packets and bounded work pass real consumer tests |
| FND8 | Shared in-process foundations | Hickory/Smolith adapter and h12tiny Resolver integration | FND7 | An explicit resolver integration proves cancellation, deadlines and any required TTL/negative caching through a real HTTP consumer, without changing system-resolution policy or creating a bootstrap cycle |
| FND9 | Shared in-process foundations | Owned Rust Expat producer and C API | Pin Python and CMake's required ABI/behavior | One donor is selected and owned; required ABI, static musl linkage and parser behavior pass qualification with source and feature provenance on supported targets |
| FND10 | Shared in-process foundations | python-build XML modules | FND9 | The shipped Python selects Rust Expat and passes its XML consumers, streaming/callback/resource-limit cases and native target execution; the replaced C implementation is absent from the product |
| FND11 | Shared in-process foundations | cmake-build Expat integration | FND10 | CMake, CPack and CTest select the same owned producer through qualified linkage and pass their XML operations; bundled/private symbol behavior and the removed C implementation are verified |
| V1 | Fleet verification | Selected repository's tests, benchmarks, typing and cleanup | Inspect current source and applicable evidence; use its supported runner | Repository's Change test, named benchmark, configured type checker and cleanup probe below |
| F4 | Dependency friction | `repomod/`, `fleet/`, producer and consumer release inputs | Inventory each release hand-off; preserve registry holds | One documented release command reaches consumer lockfiles; `uv run repomod lint --include-private --rule audit-upgrades` |
| STUF-89 | Owned-tool maintenance | `fleet/policy/owned-tools.toml`, affected owned tools and [TODO.md](../TODO.md) | Recheck pending PRs and each source checkout | `uv run repomod tools coverage` has no ordinary gaps; built help tests pass |
| A1 | Release archives | Producer release definitions and consumer installer pins | Consumers accept tar.xz before producers switch; verify held checkouts and current release state | `uv run repomod lint --rule release-archive-format --rule binary-release-standard`; verify downloaded archive and checksums per release |
| NM | Native host | `crates/stuff-worker/native/`, `deploy/native/` | Stats native parity (Stats roadmap NS); independent observer evidence | Per-stage acceptance in the campaign below |
| F5 | Dependency friction | usr sync, affected macOS fixtures | Identify supported pinned tools and fixture dependencies | macOS component slices record coverage and mutation; PLAY-55 closes |
| F6 | Dependency friction | Affected repository workflows | Inspect each job's actual runner needs and hosted access | Verify runner choice per workflow and compare standard-job queue times |
| PL2 | Platform floor | Affected repositories' `pyproject.toml`, `.npmrc` or `pnpm-workspace.yaml`, OCI build platform lists | PL1 | `platform-support` reports no unrestricted resolution or excluded OCI platform; each repository's tests pass |
| PL3 | Platform floor | Workflow and release matrices, `fleet/policy/musl-toolchain.toml`, build repositories' target and CPU-floor flags | PL1 | `platform-support` reports no excluded runner, target or glibc triple; `uv run repomod lint --rule release-archive-format --rule binary-release-standard` stays clean |
| PL4 | Platform floor | Per-repository source trimming, one repository per slice | PL1 | That repository's `platform-support` findings are zero and its CI passes on `ubuntu-26.04`, `ubuntu-26.04-arm` and `xcode-27` |
| PL5 | Platform floor | `crates/mypypi/`, `crates/mynpm/`, `crates/myoci/` acquisition filters | PL1 | Each registry's acquisition rejects excluded wheel tags, npm platform packages and OCI platforms, with a regression test per ecosystem; publication parity holds |
| PL6 | Platform floor | Committed trees fleet-wide | PL1 | `platform-support` reports no committed symlink, case collision, exfat-invalid name or executable-bit-only script invocation |
| PL7 | Platform floor | `laputa-systems/buildlib` bootstrap, consumers' vendored `bootstrap/python.lock`, usr's [installer](https://github.com/joshuarli/usr/blob/main/tools/sync/installer.py) | buildlib release | buildlib's shim runs only python-build's musl CPython. Remove the glibc uv and upstream CPython fallback for hosts without musl 1.2.5 and the `uv` entries in every `python.lock`. Preserve matching vendored shims. |

## Fleet release of 2026-11-28

Use the [fleet-release skill](../.agents/skills/fleet-release/SKILL.md) to resume. Stuff release `c994575c4924` passed all three targets and was installed through `~/usr`. Gluon was qualified in `usr`, Kbvm and Kache. CPython, LLVM and Node are approved in fleet policy after verifying the new archives through buildlib. Stuff and `usr` passed CI with the updated Node pin. The generated owned-tools image built and passed its smoke checks locally on Linux ARM64. [Stuff](https://github.com/laputa-systems/stuff/releases/tag/release-c994575c49248c7d1aaecea830c7d18f1ff8b9f9) · [CPython](https://github.com/laputa-systems/python-build/releases/tag/release-fdb098969e501918275485685ef4298b4c9fb8e3) · [LLVM](https://github.com/laputa-systems/llvm-prebuilt-musl/releases/tag/release-0f53cf4d70cd763315fac18edadff298453c0542) · [Node](https://github.com/laputa-systems/node-build/releases/tag/release-ff57bab5e5c90bf9012c4516b781b07c2d34b790)

- Verified 25 publications across 24 of the 26 selected repositories, including both Pi profiles. Seventeen `~/usr` install tasks completed with smoke checks: Stuff, diff-pretty, e, srv, fastermod, fz, View, Soulseek, Lz, Vault, Ish, Tm, Gluon, CPython, headless Pi, Bylaws and Img.
- Bylaws 0.7.0 is installed through `~/usr` after verifying its published archive. [Bylaws release](https://github.com/joshuarli/swift-bylaws/actions/runs/46227106669)
- Xsh `600f4b1ed563` fixes the signed device-number output found by the macOS release job. The exact high-bit device ID reproduced the bug locally and the fix passed 293 focused tests. Release revision `804bd06c969b` includes the fix, passed CI, and passed its Linux ARM64 release. macOS reported the expected device IDs and failed one test after writes to the shared `/dev/null` changed timestamps between samples. Linux x86-64 failed a timing-sensitive profiler comparison that passed on the prior x86-64 run and in default-branch CI. Both jobs were retried at the same revision. [STUF-135](../TODO.md#stuf-135--p1--qualify-the-macos-package-for-the-xsh-fleet-release) records the outcome. `9fbe430f9b4a` also replaces the shared character device with a private pseudo-terminal. Continuous writes reproduced the macOS fixture failure before the change and the fixed case passed on macOS and pinned Linux ARM64. [Release retry](https://github.com/laputa-systems/xsh/actions/runs/46276492878) · [Device-number fix](https://github.com/laputa-systems/xsh/commit/600f4b1ed56337c6996b39cfe65b4a158f5c78e1) · [Fixture fix](https://github.com/laputa-systems/xsh/commit/9fbe430f9b4a85b7ebb23575e1597fb253ca48a4)
- Img `8bdde4e2ec0f` published after a same-revision retry of the x86-64 release job that hit its timeout during compilation. The revision includes the package fix that reads the buildlib pin from `bootstrap/python.lock`. The published checksums matched the GitHub artifact digests, `sh sync tools img --json` installed the exact macOS binary, and the release verifier passed linkage and lossless image identity checks. [Img release run](https://github.com/joshuarli/img/actions/runs/46266182699) · [Published assets](https://github.com/joshuarli/img/releases/tag/release-8bdde4e2ec0f1665e9abe0406aa77224060c07d5)
- Kache `274cd4812985` passed CI and published for all three targets. The published client and engine archives matched their checksums and reported `2.0.0-rc.2` in a macOS staging directory. The host sync Kache task repairs a missing or invalid installation and has no explicit targeted upgrade operation. [Kache release](https://github.com/joshuarli/kache/releases/tag/release-274cd48129859a47a5fabb5a9d8c23dca4e900ee)
- The new CPython and headless Pi 1.5.0 releases are installed through `~/usr`. The Pi install passed 33 local tests and the host PR checks. The refreshed Node pin serves CI. [CPython and Node host pins](https://github.com/joshuarli/usr/pull/57) · [Pi host pin](https://github.com/joshuarli/usr/pull/58)
- Three CPython consumers still need hosted qualification. Loc's full mutation check exceeds its budget on all three hosted targets. Toolbox's fresh macOS run passed locally and hosted jobs need account billing restored. FFmpeg's native mutation receipts need regeneration under FFB-9. [Loc](https://github.com/joshuarli/loc/pull/40) · [Toolbox](https://github.com/joshuarli/toolbox/pull/33) · [FFmpeg](https://github.com/laputa-systems/ffmpeg-build/pull/91)
- Chromium needs an eligible Apple Silicon runner with at least 80 GiB free after fetching inputs. CHB-38 records the failed preflight and repeat procedure. [Chromium release run](https://github.com/laputa-systems/chromium-build/actions/runs/46216129122)

## Campaign: CI optimization

### Goal and state

Cut fleet time-to-green before the fleet-wide upgrade run, without dropping coverage or required checks, and make progress measurable. The owner opened the campaign on 2026-11-30.

The [CI commands](fleet.md#ci-timings) collect, rank, and snapshot timings. Fleet-wide measurement and rollout remain open.

### Decisions

- **Ranking metric.** Fleet ranking uses default-branch push runs. A commit is green only when every workflow's latest run on it succeeded. Time-to-green covers green commits only and runs from the earliest run creation to the latest completion; the success rate is reported beside it. Pull-request head commits are measured the same way and reported separately, because the upgrade run lands through pull requests. A repository with fewer than 5 commits in the 7-day window falls back to 30 days of already-collected runs and ranks last if still short. The critical path is a default-branch commit's slowest job. Queue time (job creation to start) and runner minutes (job durations across all branches) are reported separately. The snapshot names public repositories and totals private ones anonymously.
- **Durable record.** The committed snapshot holds aggregates for public repositories only. Private names stay in `.work/`.
- **Step timings.** Steps come from the jobs API for the critical-path job only, which costs one call per repository.
- **Python standard.** Python test suites run through pytest-parallel with its network guard. A test that really needs the network carries `@pytest.mark.enable_network` with a reason; everything else uses mocked response fixtures. The guard only intercepts Python's `socket` API, so test jobs also run without network at the OS level where the runner allows it.
- **Owned tools.** Speed never comes from replacing an owned tool with an upstream one.
- **Skill improvements** go into the `~/usr` `optimize-ci` skill as the campaign learns them.

### Acceptance

The CI rows in Sequence. The campaign closes when the ten slowest public repositories each have a merged optimization or a recorded reason none applies, and the regression gate runs in stuff CI.

Carry out Steps 1–4 in order; each names its commands, done condition, and what to record.

### First snapshot dispositions

The ten repositories selected by default-branch time-to-green p90 in the committed first
snapshot all have a change or a hold. Kache's CI was handled separately.
[XSH #29](https://github.com/laputa-systems/xsh/pull/29) fixes the lint findings and uses Kache for
both Linux jobs. A local native container probe recorded a hit across two offline Cargo builds.
Swift-bylaws and img are held on their recorded cold and warm
comparisons. Ghostty, Tansu, and Ish have the merged changes listed in Status. Rawzip,
rust-fontconfig, and View have merged cache changes with job-level evidence.
[Rawzip #10](https://github.com/laputa-systems/rawzip/pull/10)
[Fontconfig #5](https://github.com/laputa-systems/rust-fontconfig/pull/5)
[View #2](https://github.com/joshuarli/view/pull/2)

### Rules for this work

- **Before every commit in this repository, run `git status -sb`.**
  - The canonical checkout is shared with other sessions, and on 2026-11-30 one of them switched it to its branch `stuf-147`.
  - If `HEAD` is not `main`, do not commit there. Create a worktree with `git worktree add .work/wt/<name> -b <branch> origin/main`, commit there, and push with `git push origin HEAD:main`.
  - Never rebase, reset or switch another session's branch.
- **Verification:** run `make repomod-lint` and `make repomod-test` before any repomod commit.
  - Never run a formatter.
  - Ruff's line limit is 120 characters. ty is strict: write `x is not None`, never a truthiness test, on an optional value.
- **Commits:** Conventional Commits, ending with the `Co-Authored-By:` attribution line from your harness's instructions (the previous session used `Claude Opus 5.5 <noreply@anthropic.com>`). Integrate by fast-forward or merge commit, never squash.
- **GitHub API budget:** 5,000 requests per hour, shared by every session on the account. It ran out on 2026-11-30.
  - Check it with `gh api rate_limit -q .resources.core` (this call is free).
  - Poll runs no faster than `--interval 120`.
  - `repomod ci refresh` pauses on its own while 1,500 or fewer requests remain; let it pause.
- **Hands off:**
  - kache's own CI was optimized in another session; do not change kache's workflows.
  - ctrs is being improved by another agent; do not touch it.
- **Delegation:** use native subagents in isolated worktrees. Review each diff, verify its exact head,
  and check the actual hosted run before accepting a CI change.
- **How to measure a CI change:** the before numbers come from `uv run repomod ci rank`.
  1. Push and let the run finish. This is the cold run; it must pass, because `actions/cache` saves only from a green job.
  2. Confirm the cache entry exists at a plausible size: `gh api repos/OWNER/REPO/actions/caches --jq '.actions_caches[]|[.key,.size_in_bytes]'`.
  3. Rerun the same run with `gh run rerun RUN -R OWNER/REPO`. This is the warm run.
  4. Read each attempt's step times from `gh api repos/OWNER/REPO/actions/runs/RUN/attempts/N/jobs`.

  The `optimize-ci` skill in `~/usr` lists the silent cache failures found so far; read it before any cache change.

### Step 1: ghostty warm measurement (CI4)

Completed on `d67649370f01107ff90280cce41ff41a105a4964`. Both push workflows passed on
`xcode-27` in attempts 1 and 2. GitHub stored 755,062,815 bytes for lint and 533,271,335 bytes
for test. The attempt 2 logs show exact-key restores.

| Workflow | Queue, cold → warm | Check step, cold → warm | Job, cold → warm | Queue + job, cold → warm |
| --- | --- | --- | --- | --- |
| [lint 46521751194](https://github.com/joshuarli/ghostty/actions/runs/46521751194) | 38 s → 11 s | 692 s → 443 s | 759 s → 494 s | 797 s → 505 s |
| [test 46521751890](https://github.com/joshuarli/ghostty/actions/runs/46521751890) | 38 s → 11 s | 1,425 s → 1,332 s | 1,483 s → 1,381 s | 1,521 s → 1,392 s |

Runner time across the two jobs was 37.4 minutes cold and 31.3 minutes warm. The test job
remained the critical path. This comparison covers one cold and warm attempt per workflow.
Use `gh api repos/joshuarli/ghostty/actions/runs/RUN/attempts/N/jobs` to reproduce the table.
The prior fleet baseline was 38.2 minutes at p90 for default-branch time-to-green and
27.6 minutes at p90 for the critical test job.

### Step 2: finish CI1 and commit the first snapshot

State:
- `repomod ci refresh` collects 7 days by default.
- The collector also fetches the 30 days before the range, which serves the fallback for quiet repositories.
- A partial dataset may exist under `.work/ci-report/data/`. `.work/` is disposable, so do not rely on it.

Do:
1. Run `uv run repomod ci refresh` from the canonical checkout, in the background. It can pause for close to an hour on the rate limit.
   - Done when it prints `wrote .work/ci-report/data/fleet-SINCE-UNTIL`.
   - If it reports a held lock and `pgrep -fl "cli.mts backfill"` shows nothing, delete the `.backfill.lock` file it names and rerun.
   - If the collector PR is still waiting for hosted CI, use its verified `fix/gh-timeout-retry`
     checkout as `CI_REPORT_REPO`. The retained windows in the current checkpoint predate the
     Ghostty measurement. The exact cold and warm attempts are recorded in Step 1.
2. Run `uv run repomod ci rank --limit 25` and keep the table for the commit body.
3. Run `uv run repomod ci snapshot`. It writes `fleet/ci/v1/index.json` with public repositories and anonymous fleet totals.
4. Check that no private repository name appears: every key under `repositories` must be public in the dataset manifest.
5. Commit `fleet/ci/v1/index.json` alone as `feat(fleet): record the first fleet CI snapshot`. Put the top-10 rank table in the body.
6. In Status, mark CI1 done with that commit and name the five slowest repositories.

### Step 3: CI6, one fleet-wide kache cache (the largest lever)

Why: on 2026-11-30, 38 of 62 Rust repositories with CI persisted no compile cache, and only 3 mentioned kache. img's fix cut its slowest Linux job from 927 s to 212 s warm. The design below is decided; follow it.

Design:
- **Home: buildlib.** It is the fleet's tool provisioning layer, and its action pin is already policed by `buildlib-usage`. Do not put this in the kache repository.
- **Install kache through buildlib.** the release ships separate `kache` and `kache-engine` tar.xz assets for each target. The Linux package names end in `-static.tar.xz`.
  - Lock both assets from the same release in `.github/tools.lock.json`. Selecting `tools: kache` in `buildlib/setup` installs both verified binaries side by side.
- **Two composite actions next to `setup/`:**
  - `kache-restore` sets `RUSTC_WRAPPER=kache` and `KACHE_CACHE_DIR`. It restores with `actions/cache/restore`:
    - key `kache-${{ github.job }}-${{ runner.os }}-${{ runner.arch }}-TARGET-${{ hashFiles('Cargo.lock','rust-toolchain.toml') }}-${{ github.sha }}`;
    - restore-keys: the same key without the SHA, then without the hash.
  - `kache-save` runs `kache daemon stop` as the user that ran the builds, and fails if the store is empty. For a container job, it first runs `sudo chown -R "$(id -u):$(id -g)"` on the store. It then saves with `actions/cache/save`. Consumers call it as the last step.
  - Composite actions have no post step, which is why save is a separate action.
- **Container jobs** mount the store into the container and pass `-e KACHE_CACHE_DIR`. See [img #24](https://github.com/joshuarli/img/pull/24).
- **Buildx image caches** in those jobs use `mode=min` unless intermediate layers are expensive. `mode=max` filled img's 10 GB quota.

Do:
1. In a worktree of `laputa-systems/buildlib`:
   - Add the kache `ToolSpec` with a test that installs it from a lock fixture.
   - Add both actions, a README section, and a test workflow job that builds a small crate twice and asserts the second build's kache hit count is above 0 (`kache stats` or its JSON equivalent; check `kache --help`).
   - Release buildlib per its `docs/` release procedure. Add the new action SHA to `fleet/policy/actions.toml` in stuff.
2. In stuff, add a repomod rule, `compile-cache`, under `repomod/rules/`, registered like the existing rules:
   - It reports a workflow job in a repository with `Cargo.toml` that runs `cargo`, or a `make` target that runs it, without `buildlib/kache-restore` and `buildlib/kache-save`.
   - Reuse the workflow parsing of an existing workflow rule such as the one behind `buildlib-usage`.
   - Add tests with a passing and a failing workflow fixture.
   - Then `uv run repomod lint --rule compile-cache` lists the fleet's findings. Record the count in Status.
3. Add a fixer that inserts the two steps, following [policy development](policy-development.md) for validated file plans.
4. Roll out with `uv run repomod fix --rule compile-cache --repo OWNER/REPO`, five repositories at a time, slowest first by `repomod ci rank`.
   - Skip kache and ctrs.
   - For each pull request, do the cold and warm measurement above, and paste the before and after table into the pull request body.
   - If a repository's warm run is not faster, stop its rollout and diagnose before continuing.
5. Done when `uv run repomod lint --rule compile-cache` has no unexempted findings and Status records the fleet's change in `repomod ci rank`.

### Step 4: the other CI slices

Do these after Step 3's rollout is under way; each is independent.
- **CI3, more lint rules.** Read the CI3 row in Sequence and add one rule at a time, each with fixture tests:
  1. A Python repository runs pytest without pytest-parallel.
  2. A Python test makes a network call without `@pytest.mark.enable_network`. Start with a static check for the marker's absence around `socket`, `urllib`, `requests` and `httpx` imports in tests, and record what it cannot see.
  3. A cache is read (`cache-from`, or `actions/cache/restore` alone) but never written.
- **CI7, flake classification**, in `repomod/ci.py`.
  - A commit is flaky when one workflow on it has a failed attempt and a later attempt on the same SHA that succeeded. The collector's run records carry `attempt`; check that every attempt is kept before relying on it.
  - Count flaky commits per repository, show a flake rate column in `ci rank`, and add `flaky` to the snapshot under `default_branch`. Bump the snapshot schema to 3 with a breaking-change footer.
- **CI5, regression gate.** Add `repomod ci check --baseline fleet/ci/v1/index.json`.
  - It fails when a sufficient repository's default-branch time-to-green p90 rises by more than the larger of 20% or 2 minutes, and it is not explained by flakes (CI7).
  - The owner approved this threshold on 2026-11-30. Wire the gate into Stuff CI after CI7 supplies flake evidence.

## Campaign: Owned stack integration

### Goal and state

Test owned tools in the combinations the fleet actually runs, not only one producer at a time, and make the owned stack the one CI really uses. The owner opened the campaign on 2026-11-30.

State on 2026-11-30:
- Each producer tests only its own artifact. git-build's `test/runtime.sh` checks the version, exec-path and relocation of its git.
- repomod drives git for sync, worktrees, fix branches and rebases, but stuff CI ran it on the runner's preinstalled git, so no test covered owned git in its heaviest consumer. kache does not spawn git: its `"git"` strings are Cargo-home paths, so it is not a git-build pair.
- git-build omits HTTPS by product decision, so owned git is selected after checkout and serves only local operations.
- The `owned-tool-substitution` rule catches upstream installs, but not tools a runner already ships (git, curl, python, cmake). Those silently stand in for owned producers.
- buildlib's `setup` action installs locked tools in CI through `buildlib tools install` and a cache. Whether one documented local command gives the same environment outside Actions is unverified.
- The upgrade planner already supports canary edges and selection-proof evidence (install receipt, provenance or resolved path, never PATH alone); see [upgrade planning](upgrades.md).

### Decisions

- **Canaries are runtime pairs.** A canary links a producer to a consumer that executes it at runtime. A build-time-only consumer is already ordered by the plan and needs no canary.
- **Selection is proven, not assumed.** A tool counts as owned in CI only when the workflow locked it and the run selected the locked binary; a runner's preinstalled copy never counts.
- **One lock, two environments.** Local development and CI read the same `.github/tools.lock.json`; buildlib owns the install in both.
- **The image is the integration environment.** The owned-tools image already packages the owned toolchain, so the whole-stack smoke test runs there.

### Acceptance

The OS rows in Sequence. The campaign closes when every runtime pair in the upgrade graph has a canary or a recorded reason it needs none, the unlocked-tool rule reports no unexempted findings fleet-wide, and the image smoke test gates image approval.

### Plan

Carry out OS1–OS7 in order; each names its commands, done condition, and what to record.

- **OS1, more runtime pairs.** The method that worked for git-build → `stuff#ci` (commit `53bd1e16268`):
  1. Find a consumer whose code or tests execute the producer's command at runtime. grep for `subprocess`, `Command::new` and the like. Strings that only name paths do not count: kache's `"git"` strings are Cargo-home paths, so kache is not a git consumer.
  2. Add the producer's entry to the consumer's `.github/tools.lock.json`. Copy it from `docker/owned-tools/tools.lock.json` or use `buildlib tools lock`. Add the tool to that job's `buildlib/setup` `tools:` list.
  3. Add a step that fails unless `command -v TOOL` resolves under `$RUNNER_TEMP/laputa-tools/` and `TOOL --version` matches the lock. Copy the "prove the tests run on owned git" step in `.github/workflows/ci.yml`.
  4. Add the canary to `fleet/upgrades.toml` with a reason, and run `uv run repomod upgrades validate`.
  5. Prove it on a hosted run, and record the run ID in Status.
  - Candidates come from the OS6 list and from the "How the loops close" section of `docs/stack.md`.
  - git-build has no HTTPS, so owned git can only serve local operations, after checkout.
- **OS2, selection rule.** Add a repomod rule that reports a workflow step running an owned producer's command (git, cmake, python3, node, clang, rg, fd, jaq and the like) when the job did not install it through `buildlib/setup`, because the runner's preinstalled copy then stands in. Take the producer list from `fleet/policy/owned-tools.toml`.
- **OS3:** a documented buildlib command that installs a repository's `.github/tools.lock.json` locally. `buildlib tools install --lock .github/tools.lock.json TOOL...` already prints bin directories; a weaker form is to document that, plus a `scripts/setup-dev` example.
- **OS4:** a smoke test in `docker/owned-tools/` that builds and tests a small real Rust crate through kache with owned git, LLVM and mold inside the image. Run it in the image publication path, so a failure blocks approval in `fleet/policy/owned-tools-image.toml`.
- **OS5, OS6 and OS7:** follow their rows in Sequence. For OS6, the missing canaries found on 2026-11-30 are:
  - kache → chromium-build and bctl;
  - zig-build → tf;
  - ffmpeg-build → play;
  - graviola → python-build;
  - mold → its consumers.

## Campaign: Shared in-process foundations

### Goal and state

Reduce external-process dependencies and duplicated implementations by making existing foundations
serve real fleet consumers. The four producer lanes run alongside STUF-148. Downstream adoption follows each producer’s own qualification.
The durable rule and scope exclusions are in [fleet operations](fleet.md#shared-in-process-foundations).
This campaign covers XSH archive/compression consolidation, shared Unicode/Intl through ICU4X,
an owned Hickory DNS fork and Rust Expat adoption. The owner selected Hickory rather than a
competing DNS producer, and approved Python then CMake as Expat's first consumers.
It does not authorize a Rust Git engine, Cargo/gitoxide migration, fleet SQLite replacement,
Node/Python Turso adoption or crabc work. Turso stays contained within Manganese. Prefer Rust
regex-lite where suitable; leave ripgrep's regex choices alone and exclude PCRE2 replacement.

### Foundation work queue

Start the four producer lanes together. Give the next available sustained build to a candidate
with an executable acceptance check. Finish an in-flight STUF-148 trust or image check first.
Among equally ready foundation candidates, use the order below. A lane waiting for a target,
producer or disk space yields its slot to the next ready lane.

| Priority | Work ready now | Handoff and scheduling dependency |
| --- | --- | --- |
| 1. Archive (FND1) | The [XSH codec candidate](https://github.com/laputa-systems/xsh/commit/b2a6e802c7c395aca73d61378e868624fb2c5916) passed its borrowed-stream, budget and error tests on x86-64 musl. An external Cargo consumer resolved the exact revision from the ctrs checkout. | [ctrs #30](https://github.com/joshuarli/ctrs/pull/30) passed private-engine import, upload and client copy for bzip2, xz and zstd without codec executables. Both revisions returned HTTP 500 for 12 malformed uploads. Eleven cases had the same resulting filesystem contents. With a damaged xz payload, the previous decoder created an empty directory and the candidate created none. For each codec, closing a stalled client connection ended its request thread within eight seconds and the daemon answered its next ping. An open idle connection has no independent deadline. Native x86-64 musl distribution builds at `4e106d04` and `ae9bfd0b` passed the same [private-engine fixtures](https://github.com/joshuarli/ctrs/commit/f70a39ace1d1f0481f4fdf71b023d8508e5922e5). With the pinned November 9 nightly and `cargo build --profile dist --locked --offline -p ctrs -p ctrs-init`, the stripped static PIE for ctrs increased from 10,487,680 to 10,774,424 bytes (+286,744). Both ctrs-init binaries were byte-identical at 1,897,536 bytes. The candidate launched no codec child for any of the three formats. The [native ARM64 Linux run](https://github.com/joshuarli/ctrs/commit/f4d048ac) verified imports and copies for all three formats with a private daemon. Truncated uploads returned HTTP 500, and the daemon served the next request after a client disconnected. None of the codec command stubs ran. The [Darwin fixtures](https://github.com/joshuarli/ctrs/commit/b987a38f) passed native import and guest transfer through a private daemon and separately verified that the Mac client can decode compressed responses for each format. The daemon recovered after an interrupted upload. The partial-extraction difference still needs acceptance. In a [six-pair source-tree copy comparison](https://github.com/joshuarli/ctrs/commit/e5737a20), all 36 client copies reproduced the same 107 files. Median paired CPU ratios were 1.37 for bzip2 and 1.28 for xz on the busy x86-64 musl host. Investigate both before promotion. The zstd measurements did not establish a change. The [Stuff Cargo gzip candidate](https://github.com/laputa-systems/stuff/commit/9c84cfd331e) uses the XSH gzip reader with Stuff’s existing miniz backend. Its 38 Cargo unit tests, four lockfile integration tests and Clippy passed offline on Linux. In [Stuff #228](https://github.com/laputa-systems/stuff/pull/228), 768 native distribution-profile scans of four real crate archives returned the expected checksum and exact manifest. Six interleaved pairs detected no CPU regression in that scanner workload. Kache at `9ffdc636820` already uses the same Rust tar crate in process. Its dSYM cache stores only sorted regular files with mode 0644 and restores through a size-capped staging directory. The XSH archive walk preserves directories, links and modes. Nine native Linux Kache tests passed across deterministic output, restore, materialization and size limits. Retain Kache’s cache format and traversal. On ARM64 macOS the [native dSYM test](https://github.com/joshuarli/kache/blob/9ffdc6368208ac5a874ff83d615e45cf048beb98/src/wrapper/tests.rs#L5306) compiled a debug binary, cached its bundle, restored it in a different directory and confirmed the DWARF UUID matched the executable. |
| 2. DNS (FND6) | The [owned Hickory fork](https://github.com/laputa-systems/hickory-dns) exists. Qualify the isolated protocol graph from its v0.26.3 tag (`bd37caf`) against XSH, ctrs and Smolith. A default-feature-disabled protocol consumer round-tripped a DNS packet on x86-64 musl. With defaults off and only `system-config` enabled, the locked resolver, net and proto graphs select the owned tag on all three fleet targets. None selects Tokio or a TLS or DNSSEC provider. Linux selects resolv-conf and Darwin also selects system-configuration. The [Smolith loopback fixture](https://github.com/laputa-systems/smolith/commit/527650853) passed on native x86-64 musl with the September 15 nightly. The peer observed a direct UDP answer, a truncated answer followed by successful TCP retry, and an unanswered lookup bounded by its 100 ms deadline. The [follow-up runtime fixture](https://github.com/laputa-systems/smolith/commit/e5fce6b7bdd876789dd7a6b71f7eff13a5f6ffa6) also proved explicit TCP source binding and cancellation. The peer observed the selected source address and port, then EOF after cancellation. Runtime-owned tasks drained. All four cases passed on x86-64 musl. The [packaged-input fixture](https://github.com/laputa-systems/smolith/commit/a9d0d56ae) staged 20 Smolith archives. Native x86-64 musl passed all four tests against the staged registry. Native macOS ARM64 passed all four using the unpacked archives after the TCP test peer explicitly selected blocking mode. Each target’s resolved feature graph matched its source baseline. The corrected peer also passed on native x86-64 Linux. The [ARM64 Linux run](https://github.com/laputa-systems/smolith/commit/214bb8d64) matched all 249 entries in the staged and source feature graphs, then passed the same four cases in a native VM. The [fork-owned source tests](https://github.com/laputa-systems/hickory-dns/commit/1bda19b16a6ae9c3a8725a6a82c2322dcd6bf5c2) passed 226 protocol tests on each target. The selected local resolver tests passed 71 cases on each Linux architecture and 66 on Darwin. Production h12tiny integration and qualification of any enabled secure transport remain open. | The [XSH candidate](https://github.com/laputa-systems/xsh/commit/8d99dd3d7dcf5ef89719386749b54150fa3bd0bf) uses Hickory for explicit-server query encoding and answer decoding. The 34 networking library tests and a separate loopback question-matching test passed on native x86-64 musl, Darwin ARM64 and ARM64 musl. Darwin’s asynchronous test listener required an [explicit blocking stream for its synchronous TLS peer](https://github.com/laputa-systems/xsh/commit/c6d484c2ba33b450122c1a529ef7b6189773742c). The ARM musl executables were cross-built with the pinned November toolchain and executed in an isolated native ARM Linux VM with a writable fixture directory. Its lock adds 36 packages, including ICU via IDNA. The [ctrs guest candidate](https://github.com/joshuarli/ctrs/commit/75903c0de1310408b74a8ff2158a584ce9ee1b47) passed all 13 focused DNS tests on x86-64 musl. Shell, private-engine and cross-target qualification remain open. Integrate archive and DNS changes separately. FND8 then proves cancellation and deadlines through the h12tiny resolver seam. |
| 3. XML (FND9) | Compare Rust Expat donors against the actual Python 3.15.1 ABI and CMake’s private symbols. The [pyexpat allocator test](https://github.com/laputa-systems/python-build/pull/39) passed against Expat 2.8.1. Both expat-parity and expat-rs returned a buffer outside the supplied allocator on x86-64 musl. The [pinned expat-rs repair and reproduction](https://github.com/laputa-systems/python-build/blob/e45c59c639432b4dc665dbb8a21f13892f879dc5/docs/expat-allocator-research.md) passed the CPython 3.15.1 PyMem input-buffer canary, including a separate regression for growth, failed reallocation and cleanup. The native donor C ABI suite passed 11 tests with one existing ignore. Other parser allocations still use Rust’s allocator. In the [actual CPython extension comparison](https://github.com/laputa-systems/python-build/commit/99f1e1ec38), the candidate provided 56 of 57 required Expat symbols. Import failed because `XML_SetHashSalt16Bytes` was missing. A diagnostic shim exposed two further differences: input context was absent in a callback, and resumable stop failed (error 37, no resume export). Sample parsing and ElementTree behavior agreed under the shim. The [expat-parity extension comparison](https://github.com/laputa-systems/python-build/commit/b861d8d4e5) found all 57 symbols. The unmodified extension imported and passed the callback, ElementTree, suspension and hash-salt samples on x86-64 musl. The [expat-parity allocator repair](https://github.com/laputa-systems/python-build/commit/da25b677ea604bef7efec364d58a04cad6a2ecf8) subsequently passed the PyMem ownership, allocation failure and cleanup cases. Using the locked Expat 2.8.1 headers, the unmodified CPython 3.15.1 extension imported and passed the parsing, callback, ElementTree, suspension and hash-salt samples. Full Python compatibility, both ARM64 targets and CMake’s private ABI remain open. | FND10 qualifies shipped Python after donor selection. FND11 follows with CMake, CPack and CTest. Keep the Expat change independent of the Python and CMake crypto candidates so either can ship as soon as it qualifies. |
| 4. Intl (FND4) | Establish a usable small-ICU reference at the V8 adapter. An extracted owned Node 26.14.0 binary exited 139 on `new Intl.Segmenter("en").segment("Hello")` in an isolated Linux container. The complete package reproduced the crash. Its embedded ICU break data contains only the resource index. The [corrected data filter](https://github.com/laputa-systems/node-build/commit/4f054903f9922167ba9dca028f229e8d482ec044) applied to the verified Node 26.14.0 archive on Lisa. Node’s pinned headers identify ICU 78.3 and Unicode 17.0. Compare the ICU4X segmentation data against those versions and the reference corpus. The sealed x86-64 release environment passed its toolchain doctor with GCC 15.2.0, Clang 22.1.3 and musl 1.2.6. Run `make build verify TARGET=x86_64-unknown-linux-musl JOBS=1`, then run `LC_ALL=C` with the staged Node binary and `tests/segmenter-contract.cjs`. Capture the qualified corpus before implementing the ICU4X adapter. | Schedule the native Node build once the adapter and corpus are ready. FND5 follows when that capability qualifies and Manganese reaches H07 with its own frozen data profile. |

The shared build constraint applies to sustained compilation. Source work, narrow checks and
independent hosted results can advance together. The rebooted Mac stays off builds. Rustup’s ARM64 emulation checks passed. Its next gate is a complete installation and native
ARM64 execution. Use the existing native platform gates before promoting a foundation or
rolling its pin to consumers.

### Baseline

- XSH already separates `xsh-archive` and `xsh-root` from its interpreter. Both are currently
  unpublished packages. The archive layer has streaming codec adapters, budgets and rooted
  extraction; start from this implementation rather than another archive facade.
- [ctrs's archive decoder](https://github.com/joshuarli/ctrs/blob/main/crates/ctrs/src/archive_decode.rs)
  runs bzip2, xz and zstd from PATH. Gzip is already in process. This shared import/copy decoder
  is the first adoption target; do not infer that every container path uses a subprocess.
- XSH uses zlib-rs for DEFLATE, libbz2-rs-sys for bzip2, lzma-rust2 for XZ encoding, and
  in-process liblzma/zstd bindings for XZ decoding and Zstandard. The owned zstd-rs repository
  supplies ruzstd; it is distinct from the C-backed zstd crate. Qualifying a stronger Rust engine
  is later work behind the shared interface, not a prerequisite for eliminating codec processes.
- Stuff and buildlib have different deterministic tar.xz output profiles. Kache already uses
  in-process zstd/tar. Preserve these consumers' formats and tuning while consolidating mechanics.
- [Manganese H07](https://github.com/laputa-systems/manganese/blob/main/docs/requirements.md)
  already requires ICU4X where it matches the frozen ICU4C behavior and ports for required
  differences. Node-build ships small ICU, and Node/V8 call ICU4C directly. Shared adoption is
  planned; neither an ICU4C ABI replacement nor complete Intl parity is established.
- [XSH's DNS client](https://github.com/laputa-systems/xsh/blob/master/crates/xsh-net/src/lib.rs)
  and ctrs's [guest DNS](https://github.com/joshuarli/ctrs/blob/main/crates/ctrs-init/src/linux/dns.rs)
  and [host relay](https://github.com/joshuarli/ctrs/blob/main/crates/ctrs/src/daemon/dns.rs) maintain
  separate packet logic. These paths are already in process; this work consolidates mechanisms
  and controls outstanding work. [Smolith's Resolver seam](https://github.com/laputa-systems/smolith/blob/main/crates/h12tiny-client/src/connect.rs)
  permits an explicit integration; its platform resolver cannot cancel a lookup already started.
- [Hickory's resolver](https://github.com/hickory-dns/hickory-dns/blob/main/crates/resolver/Cargo.toml)
  defaults to Tokio and exposes crypto-provider features requiring fleet adaptation. Manganese
  already names Hickory conditionally for host DNS; it does not require a guest resolver.
- [Python's source lock](https://github.com/laputa-systems/python-build/blob/main/sources.lock.json)
  includes Expat 2.8.1; [CMake's dependency inventory](https://github.com/laputa-systems/cmake-build/blob/main/docs/dependencies.md)
  records cmexpat 2.7.3 in its tool graph. Rust donor candidates
  [expat-parity](https://github.com/chemicalpeace/expat-parity/blob/main/README.md) and
  [expat-rs](https://github.com/Gordion-Solutions/expat-rs/blob/main/expat-capi/README.md) report
  different compatibility coverage and remaining gaps. Neither is qualified for this fleet.

### Decisions

- **In-process first.** Call shared libraries directly. Do not use an XSH command, helper service
  or another codec CLI as the integration boundary. Keep legitimate process and bootstrap
  boundaries described in fleet operations.
- **One implementation owner.** Keep XSH's reusable archive machinery with its producer. Use
  narrow, versioned interfaces and feature selection; consumers keep their ecosystem policy.
  Improve the owning codec project when a backend gap is demonstrated.
- **Preserve stronger contracts.** Initial in-process C bindings are acceptable where already
  allowed. Manganese retains its Rust-only implementation graph, frozen persona and Linux
  x86-64 scope. Do not require the full XSH dependency graph for a consumer needing one codec.
- **Keep bootstrap viable.** Stuff must build while its own registries are unavailable. Its
  shared dependencies need an independently available pinned source or vendored route, including
  xsh-root's owned Rustix dependency. Keep buildlib standard-library-only; it must not spawn
  XSH or acquire a new native dependency merely to join the campaign.
- **Keep artifact contracts.** Retain the release-archive campaign's tar.xz policy and required
  ecosystem formats. Preserve cache readability and explicit canonicalization profiles.
- **Unicode data is part of behavior.** Share implementation and data-generation ownership,
  with reproducible profiles for each consumer's required Unicode, CLDR and timezone versions.
  Node and frozen Hydrogen need not use the same versions. Embed data where the product requires
  it and retain supported locale/data-loading behavior.
- **Hickory is the DNS producer.** Fork Hickory into Laputa and fix reusable gaps there. Keep
  the protocol core runtime-independent and the Smolith adapter narrow. Consumers own host
  resolver selection, container aliases/overrides, isolation, forwarding and cache policy.
  Preserve platform resolution where required; no libc replacement or mandatory DNS daemon.
  Manganese keeps host resolution through its existing egress boundary and no guest DNS.
- **Fleet compliance precedes promotion.** Hickory's selected graph uses the owned toolchains
  and three supported targets: aarch64-apple-darwin, x86_64-unknown-linux-musl and
  aarch64-unknown-linux-musl. Preserve fork-owned test/lint Actions and required job names,
  pin build inputs, and declare upstream tracking before dependency-ordered upgrades. Use
  Smolith I/O/scheduling without a mandatory Tokio runtime. Any enabled TLS/DNSSEC path must
  use the owned Graviola stack; fix required producer gaps instead of retaining another provider.
  Follow the existing [fork CI standard](fleet.md#quality-standard) and [release policy](fleet.md#release):
  macOS checks may be opt-in before release but must pass on the exact promoted revision.
  Version and qualify library/source packages; do not invent CLI release products. Do not expand
  protocol or server scope solely to cover upstream optional features.
- **One Rust Expat producer.** Select and qualify a donor against the exact consumer API,
  headers and behavior; own the resulting implementation and C adapter. Start evaluation with
  expat-parity and use expat-rs's consumer experience as comparison evidence. Keep one shipped
  implementation, with C Expat available only as an explicit qualification oracle after migration.
  Manganese's existing XML choices are not reopened.
- **Keep regex proportional.** Prefer Rust regex-lite when it meets the application's semantics.
  Leave ripgrep's engine selection, PCRE2 integration and release features alone. There is no
  PCRE2 port, replacement or fleet-wide regex-engine unification in this campaign.
- **Use existing qualification machinery.** Record actual source/feature selection and artifact
  provenance in consumer evidence. Add producer/canary declarations when the integration exists;
  do not turn a planned dependency into an observed edge or pre-approve an unreleased producer.

### Plan

1. **FND1, qualify the XSH library boundary.** Make the existing packages consumable through a
   versioned source/release contract. Resolve ctrs's borrowed-reader needs without buffering the
   entire input. Preserve codec workspace and output limits, stream finalization and error
   propagation. Cancellation must also unblock a stalled transport read where the consumer
   promises that behavior. Run producer tests and the first consumer's integration cases.
2. **FND2, remove ctrs's codec subprocesses.** Migrate the actual shared archive decoder using
   XSH's existing engines. Preserve Docker-facing behavior for truncated/corrupt input,
   concatenated streams, cancellation and cleanup. Run the paths without codec executables,
   observe child creation, and remove the superseded pipe/feeder/reaping implementation.
3. **FND3, consolidate further Rust consumers.** Move Stuff and Kache one consumer at a time,
   preserving package, extraction and cache semantics. Keep output profiles explicit and compare
   operation wall time, stored/output bytes and peak memory. Bring suitable Manganese codec
   fixes through their producer without replacing its accepted specialized adapters or adding
   prohibited native backends. Complete additional Rust codec capabilities only against a named
   consumer need and its existing compatibility/performance baseline.
4. **FND4, prove ICU4X through Node/V8.** Select and record the owned producer and adapter boundary
   from the existing ICU4X project. Capture the exact current Node behavior and data. Begin with
   one demanded capability; Intl.Segmenter is the first candidate because V8's break-iterator
   boundary corresponds to ICU4X's segmenters. Qualify the real Node API, including UTF-16
   indices, locale resolution, iterator behavior and surrogate edge cases, using the relevant
   Node/V8 tests and differential cases. The existing currency/weekday smoke is insufficient for
   implementation replacement. Remove the old path for the qualified capability; full ICU4C
   removal requires all retained capabilities to pass.
5. **FND5, reuse in Manganese.** When its existing roadmap reaches the corresponding Intl work,
   consume the shared producer through native Rust APIs with the frozen Hydrogen data profile.
   Preserve H07's exact observable output and port necessary differences in the producer.
   Keep useful encoding_rs/idna implementations where they meet the contract. Do not reorder
   the browser campaign, reopen accepted unrelated boxes, or equate one capability with complete
   Intl closure.
6. **FND6, fork and qualify Hickory.** Create the owned fork from a pinned upstream revision,
   onboard it under the existing catalog/fork policies, and establish tracking and release inputs.
   Apply the fleet's owned toolchain, platform and Actions requirements to the selected library
   surfaces, with fork-owned test/lint workflow names. Build the Smolith runtime/I/O adapter and
   inspect resolved target, feature, provider and ordinary-test graphs. Execute producer tests
   natively on all three supported targets under the release policy. Record which optional DNS
   capabilities are enabled and prove Graviola selection wherever crypto is used. Qualify the
   packaged library inputs consumed downstream, not only an unpublished checkout.
7. **FND7, adopt through XSH and ctrs.** Replace their duplicated packet handling with the fork's
   core. Preserve each caller's API, explicit-server and per-container settings, names/aliases,
   host/VPN resolver routing and network-change behavior. Qualify compressed-name loops,
   malformed/truncated replies, response matching, timeouts and bounded pending work. Preserve
   unknown-record and EDNS forwarding where consumed; scope any cache to the resolver selection
   and container/host policy. Add TCP fallback only at a required consumer seam. Delete the
   replaced implementations after the real consumer paths pass; client and embedded-server
   policies remain distinct.
8. **FND8, integrate explicitly with Smolith.** Wire the owned resolver through h12tiny's existing
   Resolver seam in a real consumer. Qualify deadlines, cancellation, concurrent lookups and any
   required TTL/negative caching; cancellation must stop the DNS work being claimed, not merely
   stop waiting. Preserve the system-resolver default unless that consumer requires a change.
   Keep adapter dependencies on the needed runtime crates and model actual component edges so
   the integration does not introduce a bootstrap cycle between Hickory and Smolith. Node's
   c-ares boundary is follow-on work requiring its own event-loop, callback, error and API
   qualification; preserve the distinction between dns.lookup and dns.resolve/reverse.
9. **FND9, qualify the Rust Expat producer.** Pin the actual Python/CMake Expat contracts and
   evaluate the donor against them. Establish one owned producer, its required C API and static
   musl integration. Verify symbols, headers, allocation/error handling and callback boundaries;
   no panic may unwind through the C ABI. Run producer and differential tests on supported
   targets. A donor's upstream suite or different CPython version is supporting evidence only.
10. **FND10, prove owned Python.** Select the candidate in the actual python-build product and
    prove its linked implementation. Run unchanged pyexpat, ElementTree, SAX, plist and XML-RPC
    suites plus targeted chunk-boundary, encoding, namespace, reentrant-callback, stop/resume,
    reset, error-position and resource-limit cases. Preserve caller control over external-entity
    I/O. Execute the shipped interpreter on its supported targets, compare workload time and
    peak memory, and remove C Expat from the migrated product.
11. **FND11, reuse through CMake.** Integrate the same producer through CMake's external Expat
    build option, accounting for bundled/private symbols and the exact linked artifacts. Qualify
    actual CMake, CPack and CTest XML operations on supported targets, including streaming and
    error diagnostics. Remove the replaced C implementation and record producer/canary selection
    in the existing upgrade machinery once the integration exists.

### Acceptance

Use the FND rows in [Sequence](#sequence) as the done conditions. Each slice names a real consumer, its selected implementation, the
replaced code or executable, and the evidence that the existing contract still holds. For process
removal, verify behavior without the helper present and observe the relevant execution path.
Static searches identify candidates but do not prove absence of child processes. Record remaining
external helpers with their purpose and migration condition in existing consumer evidence.
FND1–FND3 close the initial archive consolidation scope; FND4–FND5 establish shared Intl adoption
for their declared capabilities. FND6–FND8 qualify the owned Hickory producer and its first DNS
consumers; FND9–FND11 qualify Rust Expat through Python and CMake. Further Intl and Node DNS
capabilities stay explicitly open until qualified. Fork creation, donor test claims and a clean
feature graph alone do not establish consumer adoption. Add catalog, tracking and canary records
as the real repositories and integrations are created; this plan creates no observed dependency.
No new blanket subprocess lint or automatic library migration is claimed by this planning change.

## Campaign: Fleet verification

### Goal and state

Qualify the catalog's test, benchmark, typing and cleanup boundaries. The baseline audit covered 72 managed repositories at `407249c6c`, including private repositories and excluding `zzz`. The catalog may have changed since. Declarations and strict-profile checks do not establish execution or a full type audit. [Audit](evidence/fleet-audit.md) and [recorded results](evidence/fleet-verification-results.md) identify per-repository gaps and revisions.

### Decisions

Use native tools and the [fleet quality standard](fleet.md#quality-standard). Start with small Rust tools, then other toolchains and services. Reuse evidence only when source, configuration, fixtures and runner match. Preserve fork-owned release and platform workflows and required check names. Inspect each workflow against its upstream merge base before changing it.

### Baseline

All 72 audited defaults declared `make test` and `make clean`; 39 had a root benchmark target. The recorded workflow check identified 16 first-party test workflow gaps. Each repo still needs proof that its targets exercise the intended work. The audit and results record the specific outstanding benchmark, typing, browser, VM, service and hosted-runner gaps.

### Acceptance

1. Inspect the current checkout, guidance and applicable evidence; record the exact revision.
2. Run native Change tests, with Full manual. Prove empty selection, required skip and timeout cannot be mistaken for completion. Keep coverage until a stronger test catches the same defect.
3. Check representative benchmark selection, preflight and completion of one named Change workload. Record host and service prerequisites. Qualify timing comparisons separately under the performance rules.
4. Run the configured type checker on audited boundaries. Record a bad program it rejects or an unchecked assertion removed. Retain the existing typing profile.
5. In a disposable checkout, create an owned output, a nested fixture of the same basename, a `.work` sentinel and an external target specified through the build environment. Run `make clean` twice: only the owned output disappears. Replace the output path with a symlink to the external target and verify refusal.
6. Follow default-branch rules before pushing. Record local and hosted checks independently, and continue local work when hosted evidence is blocked.

The baseline policy check is `uv run repomod lint --include-private --rule make-clean-target --rule gha-test-workflow --rule strict-typing-profile`.

### Needs environment

Use each repository's documented runner, fixtures and services. Private hosted jobs can be blocked by billing. VM, browser, Linux and hardware-dependent results require their named environments.

### Execution boundary and non-goals

Do not claim a benchmark from preflight or a dry run, or typing coverage from a declaration. Keep Full workloads manual and avoid changing unrelated repository policy.

### Reference

[Fleet audit](evidence/fleet-audit.md), [verification results](evidence/fleet-verification-results.md), [fleet quality standard](fleet.md#quality-standard).

## Campaign: Fleet dependency friction

### Goal and state

Remove recurring cross-fleet dependency friction. F1 registry failover and F3 buildlib adoption were completed on 2026-11-21. F2 waits on kache#104's release. F4 has one ptytest-to-tm hand-off completed; F5 and F6 were not started in the last campaign record.

### Decisions

- F2: keep kache and clang defaults where installed, but support cargo without them and a verified CPython on glibc. usr#49 merged. Accept when fresh `ubuntu:24.04` with rustup builds under usr's linked config with and without kache, and `sh sync` provides working `python3`.
- F4: automate producer-to-consumer hand-offs in repomod release and mirror flows. Ptytest 0.5.0 reached tm via `uv run repomod sync`, `uv run repomod fix --repo laputa-systems/tm --rule audit-upgrades --no-mirror`, then `uv run repomod merge --repo laputa-systems/tm`; tm#47 merged. The fixer also upgraded unrelated outdated direct dependencies and tm required a separate merge.
- F5: install measurement tools through usr sync and pin or decouple brew-dependent checks. PLAY-55 tracks the fixture hash drift.
- F6: move jobs without larger-runner needs to standard labels; private repository billing belongs to the owner.

### Baseline

F4 still needs a release trigger, own-registry cache invalidation, support for exact and git pins, updates to `sources.lock.json`, vendored copies and derived assets, missing producer bump or tag tooling, and a decision for private consumers. Remaining ptytest consumers include fz, xsh, e and defuddle-rs on 0.4, slsk on 0.3 and lz's git pin. Recheck current versions first.

### Acceptance

A dependency release reaches consumer lockfiles through one documented command. F5 requires Mac coverage and mutation results and closure of PLAY-55. F6 requires justified runner choices and lower standard-job queue time. F2 requires the clean-clone checks above.

### Needs environment

F2 needs a kache release containing kache#104 and a fresh Ubuntu capsule. F5 needs a suitable macOS host. F6 depends on hosted runner and billing availability.

### Execution boundary and non-goals

Respect Cargo publish holds and do not run live fleet fix while changing repomod.

### Reference

[Registry failover](registry-failover.md), [buildlib policy](build-repos.md#shared-build-tooling-across-the-fleet), [backlog](../TODO.md).

## Campaign: Owned-tool maintenance

### Goal and state

Make owned agent-facing tools discoverable and repairable. The owned-tool rule, `repomod tools which|coverage`, policy inventory and usr standing instructions landed. Help footers landed in several tools; remaining producers and controlled agent and release exercises remain open. STUF-89 tracks the help rollout. `uv run repomod tools coverage` is the current inventory; tm is parked on tm#28.

### Decisions

Resolve maintained ownership from catalog, installer and actual executable provenance, not a basename or banner alone. Record nonblocking problems in the owning repository and continue; a genuine blocker permits a focused repair under the standing usr instructions. Release only if a supported local build or existing distribution cannot deliver the verified fix.

Original tools expose a complete top-level reference from existing parser declarations, examples for every command, help on bare invocation when a command is required, and the owned-tool footer. Preserve bare invocations that perform work. Forks and build distributions add the footer through maintained source or patches without changing upstream schemas. Keep protocol versions, JSON, completion and ordinary output compatible. Land source and tests before marking policy coverage; do not release merely for help. Skip checkout-less and parked repositories until their blockers clear.

### Baseline

`fleet/policy/owned-tools.toml` tracks gaps. The STUF-89 backlog records pending repository PRs and the exact remaining rollout. Existing lookup only reports owned with install evidence, and `repomod/which.py` uses the standard library.

### Acceptance

Run `uv run repomod tools coverage` until no ordinary gap remains, and run the affected tools' built-help and behavior checks. Verify aliases, relocation, duplicate basenames, wrong origins, PATH shadowing and missing provenance. A controlled nonblocker exercise files or updates one producer ticket and continues; a blocker exercise tests a fix and retries the original operation. A mocked release exercise verifies revision, artifact, installation and retry, and confirms no release when a supported local path suffices. Check both usr instruction profiles and applicable harness adapters. Use focused `tests/repomod/` cases and `make repomod-lint` for Stuff changes.

### Needs environment

Built help and platform-specific checks require each tool's supported environment. Recheck open PRs and tm#28 before taking action.

### Execution boundary and non-goals

Preserve canonical checkouts, verify ownership and follow each repository's rules. No parser migration, mass release, new shared runtime dependency or general recovery orchestration system. Distinguish metadata coverage from observed built help and source changes from installed releases.

### Reference

[STUF-89](../TODO.md), [owned tools](fleet.md#owned-tools), `fleet/policy/owned-tools.toml`, usr's `dotfiles/base/.agents/instructions/owned-tools.md`.

## Campaign: Dependency ownership

### Goal and state

Report deterministically, from tracked data and without manual review, how much of the fleet's dependency surface is owned, mirrored through stuff, replaceable by an owned producer, or upstream with no owned alternative, and which externally invoked commands the fleet relies on beyond the base userland. The owner approved the four slices and an owned ast-grep fork on 2026-11-25. DO1 landed in 33b6201605 and 85ab3c4db9: `repomod deps ownership [--json]` classifies the tracked inventory. Its first fleet run (unique package names) found 36 owned, 800 mirrored through stuff (npm 770, pypi 30), 26 substitutable (17 apk packages such as git in 22 repositories and python3 in 12; setup-uv in 14, setup-node in 6, setup-python in 5; criterion in 4) and 1,896 upstream (cargo 1,192, npm 231, golang 180, apk 131, pypi 91). DO3 landed: laputa-systems/ast-grep is an owned fork at the fleet fork standard (owned help footer, Makefile, lint and CI workflows, upstream publishing workflows retired), its prerelease `release-ece6c9546dd52b2644d217c66bf107c08b83b87f` ships static-pie Linux musl and macOS builds, it is catalogued as a producer, and laputa-systems/buildlib#37 adds it to the tool table. DO4 landed in 94243980d8: `deps snapshot` parses workflow `run:` steps, Makefile recipes, shell scripts and Dockerfile `RUN` lines with the pinned ast-grep (`REPOMOD_AST_GREP` or PATH; it refuses another version) into a `command` ecosystem, and `deps ownership` reports 37 owned, 9 substitutable, 82 baseline and 1,105 external command names (top external: make 82 repositories, cargo 61, docker 49, curl 46, rustup 44, apk 35, rustc 30, readelf 27, shasum 26, sudo 22, wget 19). A fleet snapshot takes about 17 s. The owned build is now in usr's default target set on every platform the fork publishes, so host sync puts it on `PATH` for `make deps`. DO5 landed (50d08cf15e, 498195a463): the blocking `shell-portability` rule enforces the usr portability standard with path-scoped exemptions (about 370 fleet findings, led by shasum, stat -c, sed -i, echo -n and nproc). DO2 landed (ee78c018b7): system-package installs share one parser with `owned-tool-substitution` and appear in `deps ownership` (21 substitutable, 189 upstream). The campaign's slices are complete; remaining work is consumer remediation of the portability findings.

### Design

- `deps ownership` extends the existing inventory (`fleet/dependencies/v1/`) instead of scanning again. A component is owned when it is first-party or its source is a `joshuarli` or `laputa-systems` repository or fork; mirrored when an upstream package is served from the stuff registries; substitutable when `fleet/policy/owned-substitutes.toml` maps it to an owned producer; upstream otherwise.
- Command use is an inventory adapter, so `deps diff` and the dashboard show its trend. It parses shell with a real Bash grammar through the owned ast-grep build; the baseline userland (POSIX utilities, coreutils, base archivers) is policy data. A command class says only that an owned producer exists; which binary actually runs is install provenance, which `owned-tool-substitution` checks.

### Baseline

A 2026-11-25 prototype (line tokenizer over workflow `run:` steps, Makefile recipes, shell scripts and Dockerfile `RUN` lines of every catalogued checkout) found about 560 command names used in two or more repositories: 84 baseline, 25 with an owned producer (git 52 repositories, python3 51, gh 44, jaq 25, clang 20, node 18, rg 16), 7 upstream with an owned substitute (jq 16, npm 16, python 9, ccache 3) and about 450 external, roughly half of them tokenizer noise from quoted programs. Recurring external commands: make, cargo, curl, rustup, docker, readelf, apt-get, codesign, wget, pnpm, uv, rsync, brew, openssl, qemu-system-x86_64, gcc, pkg-config, otool, unshare, go and xcrun. The inventory then held 3,547 package names (cargo 1,235, npm 1,154, golang 180, apk 148, pypi 122, GitHub Actions 43, Docker images 34), 355 of them first-party.

### Acceptance

The DO1–DO4 rows in Sequence. The finished report runs in under a minute fleet-wide from the tracked inventory and exits 0 with JSON on stdout.

### Execution boundary and non-goals

No execution of managed-repository code, as for the rest of the inventory. Tracking every invocation inside interpreted programs (Python `subprocess`, Rust `Command`) is out of scope until the shell surfaces are complete.

## Campaign: Release archives

### Goal and state

Publish owned release archives and mirror artifacts as `.tar.xz`. The repomod rule and packaging fixer are live, consumers have gained tar.xz support, and most in-scope producers switched. The last handoff left ctrs, fastermod and xsh held and the consumer zip-removal phase unfinished. Recheck merged PRs and current releases before acting.

### Decisions

Consumers accept tar.xz before a producer switches. Archives use sorted entries, fixed mtimes and uid/gid 0; extractors reject symlinks and paths escaping the root. Exempt required external formats: python-build's uv install-only tar.gz, npm-pack tgz and wheels. Registry package formats, raw binaries, DMGs, manifests and checksums are not release archives. `zzz`, ignored mold and ghostty, and third-party archives only consumed are outside scope.

### Baseline

The mirror serves tar.xz and usr supports it for the ish family, img, lz, kache, gluon and Player. Previously held: ctrs had unpushed commits, fastermod had uncommitted work, and xsh's core archive needed its tag, preflight and target rewrites. Stuff#26 and play#13 were in flight in the last handoff; verify their present state before using the old sequence.

### Acceptance

After prerequisites land, sync and use `uv run repomod fix --rule binary-release-standard --rule gha-ubuntu --no-mirror --repo R` for eligible template producers. Review each diff before merge and release. Download a release archive and `SHA256SUMS` and verify them. Update ssh-build's ish pin and extractor, img's kache pins and other affected consumers. Drop zip fallback only after each producer's tar.xz release exists; retain it for excluded or held producers. Run the relevant repomod archive policy checks and consumer tests.

### Needs environment

Release publication and downloads require each repository's current release workflow and access. Preserve dirty or unpushed work and recheck current checkouts before proceeding.

### Execution boundary and non-goals

Do not publish a producer before its consumers can read tar.xz or alter externally required archive formats. Review existing branch state before repomod fix reuses a local fix branch.

### Reference

[Build repository contracts](build-repos.md), [fleet policy](fleet.md), [backlog](../TODO.md).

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

- NM7: finish the post-cutover observation and resume GC. The native Node
  reader is the decision; operations, rollout and recovery are in
  [native host](native-host.md).
- NM8: the guest rename landed in `d1dadbccf53`. The cutover and replica-copy
  receipts are `5edb1a088ab` and `ed3d84ea3c1`. The remaining live checks and
  cleanup are in [STUF-147](../TODO.md#stuf-147--p2--finish-the-live-native-host-naming-cutover).

## Campaign: Platform floor

### Goal and state

Specify the fleet's supported platforms once and enforce them, trimming software for everything outside the set. The owner decided the set on 2026-11-29 and it is written as the `platform` standard in `~/usr` (`dotfiles/base/.agents/standards/platform.md`), which agents apply at the completion gate. No repomod enforcement exists yet; PL1 starts it. Much of the fleet is already Windows-free by convention, which this campaign makes a checked rule.

### Decisions

- Supported hosts: Linux kernel 7.0+ on `x86_64` and `aarch64` with musl (`x86_64-unknown-linux-musl`, `aarch64-unknown-linux-musl`), and macOS 27.0+ on Apple silicon (`aarch64-apple-darwin`, Xcode 27 SDK).
- Nothing links glibc. glibc hosts, such as hosted Ubuntu runners, are supported only for running scripts and static musl binaries.
- CPU floors are x86-64-v3 plus ADX, AES-NI and PCLMULQDQ (Intel Broadwell, AMD Zen 1 and newer; `-march=x86-64-v3 -madx -maes -mpclmul`) and Armv8-A with the crypto extension (`-march=armv8-a+crypto`; `apple-m1` on macOS). The owner raised them on 2026-11-29 to the set python-build's Graviola TLS backend requires (graviola `COMPATIBILITY.md`). CPUs and emulators below it, Haswell and Rosetta included, are excluded. Newer instructions are runtime-selected with the floor path kept and tested. 64-bit little-endian only. 4 KiB, 16 KiB and 64 KiB pages all work.
- Filesystems: ext4, xfs, apfs and exfat, plus tmpfs, overlayfs, virtiofs and 9p. User data and checkouts must work on exfat (no committed symlinks, case-unique and exfat-valid names, scripts run through their interpreter). Build trees and state stores may require ext4, xfs or apfs and must say so. NTFS, FAT32, btrfs, ZFS, NFS and SMB are excluded.
- Compile-only targets: `wasm32` (Workers, browsers) and LLVM's BPF and WebAssembly backends. They are built, never hosts.
- BSD is incidental: shared POSIX and macOS paths keep working, with no BSD-only code, no BSD CI and no BSD artifacts. Everything else is excluded: Windows, WSL as a target, Intel macOS, iOS, Android, 32-bit and big-endian CPUs, RISC-V and glibc-linked Linux builds.
- No fallbacks for hosts below the floor (owner, 2026-11-29). Old Ubuntu releases and old-hardware cloud environments are not supported. The `~/usr` `linux-capsule` skill runs Alpine and `ubuntu:26.04` natively, and PL7 removes buildlib's glibc uv fallback.
- Service managers are OpenRC and launchd; systemd units are excluded. Web UIs target the current stable Safari, Chromium and Firefox. Toolchain and runtime floors are the pins in `fleet/policy/`.
- `fleet/policy/platforms.toml` will be the single machine-readable copy of this set. The repomod rule and any fixer read it; the `~/usr` standard is the prose and must agree with it.

### Enforcement

Cargo resolves every target into `Cargo.lock`, so excluded-platform crates there are not findings; the rule evaluates `cargo tree --target` for each supported triple instead. Python and npm resolution are restricted with uv `[tool.uv] environments` and pnpm `supportedArchitectures`. OCI builds list only `linux/amd64` and `linux/arm64`. Runner labels are `ubuntu-26.04`, `ubuntu-26.04-arm` and `xcode-27`.

### Baseline

Measured 2026-11-29 at stuff `62b7529833` plus the `docs` skip, after `uv run repomod sync`, with `uv run repomod lint --include-private --rule platform-support --json`. 75 of the 99 catalogued repositories are checked (24 undiverged forks are skipped). 58 of them have at least one of the 3,741 findings. No repository uses an excluded hosted runner.

| Where | code | target | tree | dependency | resolution | Total |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| First-party sources | 446 | 336 | 45 | 9 | 31 | 867 |
| First-party tests | 105 | 155 | 69 | 0 | 0 | 329 |
| Upstream code carried in first-party trees | 285 | 138 | 11 | 0 | 0 | 434 |
| Diverged forks | 2,010 | 55 | 1 | 45 | 0 | 2,111 |

"Upstream code carried in first-party trees" is a path heuristic (`overlay/`, `donor/`, `deps/`, `sources/`, `ntpd-rs/`), for example python-build's CPython overlay and pi-build's pi sources. PL4 confirms each path before trimming or exempting it. Of the diverged forks, rustix holds 1,946 findings: a cross-platform crate whose trimming is its own slice. asterinas (95), rust-brotli (27), fd (21) and rust-fontconfig (12) follow.

First-party findings by repository, sources and tests together (the PL4 queue):

| Repository | Findings | Main categories |
| --- | ---: | --- |
| joshuarli/kache | 209 | target 168 (mostly `linux-gnu` triples in cache-key tests), code 38 |
| joshuarli/big-pile-of-zig | 166 | code 106, target 54, resolution 5 |
| laputa-systems/laputa | 139 | target 85, code 41, tree 12 |
| laputa-systems/xsh | 121 | code 79, tree 36 (symlink test fixtures) |
| laputa-systems/smolith | 80 | code 73 (carried async-io crates), dependency 7 |
| joshuarli/tf | 76 | code 72 (`os.tag == .windows`), resolution 4 |
| laputa-systems/stuff | 43 | target 35, code 3, resolution 3, tree 2 |
| joshuarli/shck | 41 | target 17, code 15, tree 8 |
| joshuarli/vpn | 38 | code 33, target 5 |
| joshuarli/ctrs | 32 | target 32 (OCI index platform pairs) |
| 31 more repositories | 251 | 26 or fewer each |

Beyond the rule, python-build's CPU baselines are above the floor: `buildsys/targets.py` builds x86_64 with `-march=broadwell` (AVX2, about x86-64-v3) and arm64 with `-march=armv8-a+crypto`, whose crypto extension Armv8.0-A does not require. Graviola's requirements set the fleet floor, so python-build already meets it: its arm64 flag is the floor, and `-march=broadwell` targets the same CPU generations as the floor's x86_64 feature set. PL3 aligns every producer's CPU flags to the floor's spelling and finds producers built below it that could use run-time selection, or above it without a run-time check.

The PyPI mirror is the inverse of the floor for older entries. `crates/stuff/src/publish/pypi.rs` still mirrors glibc `linux-x86_64` and `linux-aarch64` (manylinux) wheels, which no supported host installs because fleet Python is python-build's musl CPython. Entries published before musllinux support (123814dd31, 2026-11-12) also lack `musllinux_1_2` wheels and still carry retired `macosx_10_12_x86_64` ones. ty 0.0.99 is one: toolbox's lint could not install it on Linux until toolbox moved to the approved ty 0.0.104. The publisher no longer mirrors the glibc platforms (stuff `d813808347`), and no version the fleet pins lacks musllinux wheels; older unpinned entries keep their published files.

`target` findings include deny-list references, such as code that rejects `linux-gnu` binaries or tests that prove an excluded platform is refused. PL4 rewrites those to name the supported set where it can, and keeps the rest with a reasoned catalog exemption.

### Acceptance

Each Sequence item's command above. The campaign closes when `uv run repomod lint --rule platform-support` reports zero findings fleet-wide outside reasoned exemptions, and the registries' acquisition filters are in place.

### Needs environment

Kernel 7.0 floor and 64 KiB-page runs need an arm64 Linux host booted with a 64 KiB-page kernel; hosted runners do not provide one. exfat behavior needs a real exfat volume on Linux and macOS.

### Execution boundary and non-goals

Rules stay read-only and fixers stay validated file plans in their owning modules. Do not remove a platform that a published consumer still documents without first updating that consumer. Third-party forks keep upstream's platform code unless the fork already diverges. The `~/usr` standard and `platforms.toml` change together.

### Reference

[Fleet policy](fleet.md), [policy development](policy-development.md), [build repository contracts](build-repos.md), `~/usr` `platform`, `portability` and `os-boundaries` standards.

## Later

- STUF-91: finish the stable Solid 2.0 consumer upgrade when its registry and VM prerequisites are met; Discover remains excluded during rearchitecture.
- STUF-95: qualify repomod performance comparisons and attribution.
- STUF-105 through STUF-113: component findings and reproduction details are in [TODO.md](../TODO.md) and [reconciliation evidence](evidence/retired-p3-reconciliation-20261121.md).
