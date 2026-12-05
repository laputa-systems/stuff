# STUF-148 OpenSSL migration ledger

Audit date: 2026-12-05. Canonical Stuff revision at audit start: `9daf5026e1ab`. The fleet was synchronized with `uv run repomod sync --workers 2` (100 managed repositories). Source scanning used `git grep` over each repository's `origin/HEAD`, not dirty or feature-branch worktrees. `joshuarli/discover`, `joshuarli/usr`, and `laputa-systems/gluon` were non-default or dirty locally, so their clean default refs were scanned instead. Scanner output and machine-readable metadata are retained in `.work/tmp/stuf148-audit/` for this pass; that scratch directory is regenerable and not the durable record.

This ledger covers OpenSSL proper: the `openssl`/`openssl-sys` Rust crates, `native-tls` when it selects OpenSSL, `openssl`, `libssl3` and `libcrypto3` image packages, OpenSSL CLI use, and vendored/static OpenSSL build inputs. `openssl-probe` is not OpenSSL; it only locates certificate files for rustls-native-certs. AWS-LC, LibreSSL, mbedTLS, GnuTLS, BoringSSL and ring are separately tracked substitutions and are called out only where they affect proof. ICU was not audited. `node-build` and Tansu's pinned WebKit r2388 are recorded only as the owner-granted exemptions.

Verdict meanings:

* `clean`: no OpenSSL entrance in the product, build input, shipping/test image, ordinary CI, or executable reference lane; negative checks, comments, fixture text, and `openssl-probe` may remain.
* `openssl-present-with-owner`: OpenSSL is a real product, build-input, image, or leaf-tool input and the named owner must migrate or explicitly exempt it.
* `ci-only`: OpenSSL does not link the product, but ordinary CI or an ordinary test image/lane installs or executes it.
* `reference-only`: OpenSSL is confined to an explicitly named oracle, fixture-generation, benchmark, conformance, or compatibility input that is not ordinary CI; keep it isolated or migrate it after product blockers.
* `exempt`: the owner's STUF-148 exception applies.

## Verified precedent migrations

* python-build main contains prerelease merge `eba18a204a0a33a6470be0469390eb7ff3583eeb`; cmake-build main contains #151 merge `32ba06fc5a481a0efb9197a2dbb5e44c70c0303a`, whose exact PR head was `06cbc11455b24426df83c1f851339db6a4a33b9a`.
* On lisa (x86_64), owned-tools v9 `sha256:17b15658eaa48a259182d74f7b3cef5269a3f706f88a29ac07ce511db32ede1e` was copied into the fleet Alpine base and run networkless. Python reported `3.15.1` and exact provider string `Rustls 0.23.46 — rustls-graviola 0.4.0`; SHA-256 of empty input was correct; `openssl` was absent from PATH.
* The canonical musl image `sha256:38625d7a9d0fdba8721e580bea01247719f06aa121c6d126f449f68ba330b607` was run networkless on lisa. `apk info -e openssl openssl-dev libssl3 libcrypto3` printed no packages; `openssl` was absent. `/usr/lib/libssl.so` and `/usr/lib/libcrypto.so` exist but are owned by Alpine's AWS-LC package. `cargo 1.102.0-nightly (c07ac2c4d 2026-11-06)` reported `libcurl: 8.23.0 (sys:0.4.90+curl-8.21.0 system ssl:mbedTLS/3.6.8)`.
* The same owned-tools probe printed `OpenSSH_10.6p1, without OpenSSL`. The probe binaries are static enough that `readelf -dW` printed no `NEEDED` rows in this scratch image; linkage proof still must be retained in each producer's own gate rather than inferred from this smoke alone.
* The older owned-tools bootstrap interpreter in `docker/owned-tools/bootstrap/python.lock` (`release-6f7c0d46e2eda7f66c705022f1950034045f74d0`, x86_64 hash `9cb15d2b4f1d984063a0102e69e84cec29ee00007e801a4c04e57d144e9e03a2`) was separately downloaded by exact hash and run on lisa. It also printed `3.15.1`, `Rustls 0.23.46 — rustls-graviola 0.4.0`, and the correct empty SHA-256 digest, with dynamic dependencies only on `libpython3.15.so.1.0` and musl libc. It is stale relative to the approved eba18a2 artifacts but is not an OpenSSL input.

## Progress after the audit

Status on 2026-12-05, after the audit pass above. The per-repository table below still shows audit-time verdicts. This section supersedes them for the repositories it names.

* **Graviola toolchain image (Stuff #235, merged).** The canonical musl image builds curl, wget, apk-tools and Cargo against Rustls with the Graviola provider and installs no `openssl`, `libssl3` or `libcrypto3`. In the image, Cargo reports `ssl:rustls-ffi/0.15.7/rustls/0.23.46/graviola`, rustup is the owned static Graviola build `fleet-c162cc6c7`, and wget is `-ntlm +ssl/libcurl`. That replaces mbedTLS in apk-tools/libcurl and GnuTLS in wget. NTLM is dropped because it needs an MD4/DES backend.
  * Both architectures passed the same full acceptance: forbidden-linkage scan, `apk verify` of every package plus an empty-keyring UNTRUSTED rejection, FTPS resume, rotation rejection, mutual TLS, and the four Cargo trust cases (default and libgit2 git backends × sparse and git-HTTPS transports).
  * Cargo git-over-SSH was not rerun in the image because no owned `sshd` exists (STUF-128). Cargo's libssh2 is static and byte-identical to the previously qualified binary.
* **Ordinary CI migrations merged:**
  * big-pile-of-zig #11: Rustls peers in ordinary interop, with OpenSSL only in the manual `openssl-reference.yml`.
  * chromium-build #50: stale `openssl` world pins removed.
  * hickory-dns #1: OpenSSL removed from the conformance image, and rcgen generates the zone keys.
  * bctl #14: the OpenSSL-only smolvm build inputs are no longer imported.
  * play #45: the TLS fixture certificate is minted in pure Python.
  * turso #2: the test and fuzz images drop `libssl-dev`, `libssl3` and `openssl`.
  * python-build #51: the OpenSSL reference interpreter moves to a manual reference workflow.
  * laputa #8: the mirror uses the owned Graviola provider, with a Graviola Cargo runtime for the April nightly.
  * usr #64: the cookie exporter decrypts AES-CBC with CommonCrypto instead of OpenSSL.
* **manganese #6 (merged).** The ordinary harnesses use the owned Rustls Python peer and pure-Python fixture PKI. Static-RSA suites and the `s_server` comparison move to explicit `openssl-reference` targets. On x86-64 Linux, with no `openssl` installed, `cdp_delivery` passed 55 tests and `tls_suites` passed 2.
* **Graviola image rollout (Stuff #236).** The image is published as `ghcr.io/joshuarli/musl-toolchain:nightly-2026-11-09-f02f511c` (index `sha256:5f6f992eb3c6…`). The published amd64 wget, apk, libapk, libcurl and Cargo hashes match the qualified candidate. The srv and tm release canaries passed `verify-release`, `verify-static-elf` and `--version` on both architectures. These consumer digest PRs are merged: bctl #15, big-pile-of-zig #12, ctrs #40, ish #68, kache #216, git-build #24, rg #23, smolith #50, tinyland #26, play #46, tansu #60 and xsh #66.
  * xsh #66 also removes AWS-LC from the xsh test image. tcpdump now builds `--without-crypto`, and the published test image (tag `test-musl-011a4794`) has no `libcrypto` or `openssl`.
  * Mirror generation `7bb4c854…` serves the image's whole pinned Alpine closure on both architectures. The previous generation lacked 30 closure packages per architecture.
* **Fleet Alpine root (Stuff #237).** `oci.17166969.xyz/fleet/alpine:3.24.2-f47c67b7` (index `sha256:2d75a80170d9…`, OCI generation `13793622285dfc62c6488d0b`) replaces `sha256:18e8d8ba…`. libcurl and wget use Rustls with the Graviola provider, and the root drops `mbedtls3`, `gnutls`, `gmp`, `libffi`, `libtasn1`, `nettle` and `p11-kit`.
  * Checks on both architectures, of the local build and of the image pulled by digest: signed `apk update`, `apk audit --system` and `apk add` succeed; an empty keyring rejects the indexes; `wget` fetches over HTTPS and rejects an expired certificate.
  * Ten consumers are repinned: crabc #19, pytest-parallel #55, vpn #5, ish #69, big-pile-of-zig #13, kache #217, play #47, cmake-build #153 (with its `bootstrap.lock.json`), tansu #61 and smolith #51.
* **AWS-LC runtime removal.** The Graviola Cargo links libcurl and a static libssh2, and no libcrypto. ish #70, tansu #62 and kache #218 dropped `aws-lc` from their images; tansu now installs `libgcc` directly, since `aws-lc` had pulled it in. Each image was rebuilt on lisa: `cargo -Vv` reports the Graviola provider, and `/usr/lib` has no libssl or libcrypto. crabc #21 repinned its two Dockerfiles to the Graviola image, cmake-build #155 (with Stuff #250) dropped the runtime from `bootstrap.lock.json` after pinning a Graviola Cargo for its nightly, and play #51 dropped it from the Linux test image; crabc's Dockerfiles now only check that the package is absent. The one first-party installation left is smolith's `benchmarks/twelve-dollar/linux/Dockerfile.box`, which builds and runs nginx with `--with-http_v3_module` against `aws-lc-dev` as a third-party comparison peer. Its approval in `fleet/policy/musl-toolchain.toml` stays: without it `uv run repomod lint --rule linux-musl-toolchain --repo laputa-systems/smolith` reports `package aws-lc is not in musl-toolchain.toml`.
* **Small explicit references (item 10).** On `origin/HEAD`, none of laputa, rustls, graviola, smolith, webpki, bt, crabc, kache or ctrs installs or runs OpenSSL in a `.github/workflows` file or its Makefile. They stay `reference-only`.

## What remains, in dependency order

1. **Keep the completed producer line fixed**: graviola/rustls, python-build, cmake-build, git-build, ssh-build, the owned-tools image, the canonical musl image, xsh, smolith/h12tiny, and laputa's packaged ntpd-rs are the migration substrate. Do not regress their feature gates. Update owned-tools' bootstrap python lock to the approved eba18a2 release when convenient; the verified older artifact is already OpenSSL-free.
2. **chromium-build** — prove whether the direct `openssl` world package in both helium/wayland builder locks is still needed. Remove it if stale; otherwise replace certificate/signing/hash generation with the owned Rustls Python/Graviola path. This precedes Manganese because Manganese copied the oracle/build toolchain pattern.
3. **manganese** — remove the inherited builder pins and migrate active harness OpenSSL use (`pki.py`, HTTPS sidecar, TLS suite/resumption/cdp tests, setup-dev, shadowdriver workload) to the owned TLS peer or an explicitly isolated reference lane. Keep BoringSSL/OpenSSL-compatibility comparisons deliberate.
4. **hickory-dns** — exempt as a third-party interop peer (owner decision, 2026-12-05). The BIND (`ede-dot-com`) and unbound conformance servers keep building against `libssl-dev` in ordinary PR CI: they are reference servers whose own builds need OpenSSL, and the hickory code under test links none. Moving them to a manual workflow would lose per-PR interop coverage.
5. **python-build reference isolation** — product migration is complete, but the release workflow builds the OpenSSL reference interpreter as a normal step. Move reference-interpreter construction and differential corpus generation into a named reference workflow before using python-build as the clean precedent for strict ordinary-CI removal.
6. **bctl/smolvm** — audit shipped libkrun/libkrunfw bytes for OpenSSL symbols/linkage and replace `libssl-dev` plus the `openssl/sha.h` measurement use, or document it as a nonshipping explicit reference input.
7. **turso** — remove or isolate inherited Antithesis/fuzzer/simulator/sqlancer/sqlright image dependencies on `libssl-dev`, `libssl3`, and `openssl`.
8. **play** — make the ffmpeg fetch TLS certificate fixture use the owned Python/Graviola provider or move the opportunistic OpenSSL case to a named reference lane.
9. **big-pile-of-zig ordinary-CI evidence** — current main already uses the owned Rustls Python peer in ordinary M3 qualification and does not run OpenSSL conformance/aux lanes in the active workflows. Close the remaining audit question by retaining evidence that TLS 1.2, mutual TLS, ALPN, and alert assertions are covered there; keep the aux/OpenSSL conformance/benchmark lanes explicitly reference-only and resync the vendored Graviola oracle to the feature-gated upstream copy.
10. **Small explicit references** — laputa's trust-update generator, rustls openssl-tests, graviola's optional comparator, smolith's benchmark peer, webpki fixture scripts, bt's interop certificates, crabc's compatibility openssl binary corpus, kache's stress lane, and ctrs's indirect Node fixture are not product entrances. Migrate or formally exempt them after the blocking work. They must not be installed by ordinary CI.
11. **Leaf host utility** — usr's Chromium-cookie exporter invokes OpenSSL AES-CBC. Replace it when an owned AEAD/AES boundary is available, or consciously retire/exception-document that leaf utility.
12. **Non-OpenSSL providers** — AWS-LC in smolith's nginx comparison peer, and LibreSSL in the Asterinas tooling are outside OpenSSL removal but remain open substitution work under the ticket. The Graviola image replaced mbedTLS in apk/libcurl and GnuTLS in wget, Stuff #237 replaced mbedTLS and GnuTLS in the fleet Alpine root. xsh #66, ish #70, tansu #62, kache #218, crabc #21, cmake-build #155 and play #51 removed AWS-LC; no image or lock that runs first-party code carries it. Do not conflate their presence with OpenSSL success or failure. The big-pile OpenSSH peer keeps LibreSSL under the third-party interop-peer exemption: it is the only independent peer that negotiates AES-GCM with the big-pile SSH client, and OpenSSH built `--without-openssl` offers only chacha20-poly1305 and AES-CTR. cmake-build's locked `fleet/cargo:nightly-2026-09-15` Linux Cargo linked libssl and libcrypto (`EVP_aes_128_gcm` failed to relocate without `aws-lc`) until #155 pinned a Graviola Cargo for that nightly.

## Per-repository ledger

Verdict counts: `ci-only` 4, `clean` 80, `exempt` 2, `openssl-present-with-owner` 4, `reference-only` 10.

| Repository | Audited revision | Verdict | Migration owner | Evidence and required action |
| --- | --- | --- | --- | --- |
| `joshuarli/bctl` | `2678fdd6dece` | openssl-present-with-owner | bctl/smolvm | vendored smolvm Linux producer script installs Debian libssl-dev, and libkrunfw/utils/krunfw_measurement.c includes openssl/sha.h. Whether the shipped libkrun/libkrunfw binaries carry that code was not proven; audit the exact artifacts, then replace the measurement hash use or isolate it as an explicit reference input |
| `joshuarli/big-pile-of-zig` | `f37ac42f0836` | reference-only | big-pile-of-zig | ordinary Linux/macOS qualification currently uses the owned Rustls Python peer for M3 and does not invoke the TLS aux or OpenSSL conformance lanes. Remaining OpenSSL is explicit reference/development surface: scripts/aux-check.sh tls-* requires OpenSSL, libs/tls conformance and benchmark backends build against libcrypto, tests/consumer/build.zig selects openssl for a consumer fixture, pyOpenSSL 19.1.0 is pinned in the websocket Autobahn environment, and the vendored graviola-bench snapshot still has unconditional unix openssl/openssl-sys dev-dependencies. Keep these out of ordinary CI and resync the feature-gated Graviola oracle |
| `joshuarli/bleep` | `8028f9d6cf24` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/bt` | `a2e0b8315486` | reference-only | bt | dev/interop/run.py invokes /usr/bin/openssl to generate certificates for a development interop lane; no product linkage or ordinary CI entrance found |
| `joshuarli/crabc` | `d20ef9519fb7` | reference-only | crabc | compat/corpus intentionally pins Alpine openssl/libssl3/libcrypto3 and runs openssl version/digest as a dynamic-loader compatibility oracle. crt and allocator Dockerfiles contain negative OpenSSL checks. Keep or retire as a deliberate reference oracle; it is not a shipped crabc product |
| `joshuarli/ctrs` | `c8f8fe9faabe` | reference-only | ctrs | Cargo has only openssl-probe. bench/native/fixtures/w12 uses an upstream Node 22 image with NODE_OPTIONS=--openssl-legacy-provider for Kutt webpack; this is indirect bundled-OpenSSL benchmark fixture use, not engine linkage. Decide whether the node-build exemption covers this fixture or replace the fixture runtime |
| `joshuarli/defuddle-rs` | `6540f8f323ec` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/discover` | `79f9b6c4f45b` | clean | — | only an operations-doc openssl rand example for generating an operator token; no product, package, image, CI, or test dependency |
| `joshuarli/extensions` | `12570cbd3a66` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/gh` | `5d5f2d02130d` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/ghostty` | `6aa191cc23cc` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/github-actions-report` | `60d424cb590b` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/iac` | `ca4f8004725a` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/img` | `f58afb73a700` | clean | — | vendored upstream libavif CI setup mention only; not consumer CI or shipped code |
| `joshuarli/iphone` | `592015813d5d` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/ish` | `271abbced5c7` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/kache` | `26bc07cb70c1` | reference-only | kache | compiler-cache logic handles openssl-shaped dependency inputs, while campaigns/mbx/run-pull-lane.sh downloads openssl-libs-static for a stress/compatibility lane and bench-contention can include eza vendored OpenSSL. Not part of released kache; keep stress/reference use isolated |
| `joshuarli/loc` | `71bed3d1b463` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/lz` | `fe0d477400b3` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/mactop` | `1eae9b43b921` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/mold` | `1fcc79d57fd5` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/nanoshop` | `f48970fbd212` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/obscura` | `6341c961cb37` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/pi-build` | `8db13c1f71cb` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/play` | `9062acdbb55d` | ci-only | play | tests/test_ffmpeg_fetch.py opportunistically uses an openssl executable to generate a test certificate and skips when absent. Make the fixture provider explicit and owned, or move that case to a reference lane; audit scripts otherwise use libssl/libcrypto only as negative linkage evidence |
| `joshuarli/pytest-parallel` | `ae5e6dcb1058` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/shadowdriver` | `54686a8aa1b7` | clean | — | Python TLS comments/tests use ssl/OpenSSL_VERSION compatibility naming and negative dependency-graph assertions only |
| `joshuarli/shck` | `de0a4f8cdb28` | clean | — | OpenSSL occurs in embedded shell scripts and parser/formatter benchmark fixtures, not in an executed product path |
| `joshuarli/slsk` | `b5efbb8b2863` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/stats` | `07fa8f34f80b` | clean | — | only openssl-probe through rustls-native-certs/h12tiny; no OpenSSL entrance |
| `joshuarli/swift-bylaws` | `947d498f9632` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/syncthing` | `20058534b9e3` | clean | — | documentation/PKCS parser compatibility mentions only |
| `joshuarli/tansu` | `34e7e6532770` | exempt | tansu | owner-granted temporary exemption for pinned WebKit r2388 and the OpenSSL it requires |
| `joshuarli/tf` | `0ed3b02c9042` | clean | — | error text suggests openssl rand as one way for a user to create a key file; no executed dependency |
| `joshuarli/toolbox` | `ce603fb3cb19` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/usr` | `038aaba4ea04` | openssl-present-with-owner | usr | dotfiles/darwin/.local/bin/export-cookies.py invokes openssl enc -aes-128-cbc -d to decrypt Chromium cookies. Leaf host utility rather than a fleet image or CI input; migrate after an owned AES-CBC boundary exists or explicitly retire the utility path |
| `joshuarli/view` | `b84a7b001db5` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `joshuarli/vpn` | `8f6623ad0a65` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/aeneas` | `1fd07f32ed28` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/ast-grep` | `9a935c5c591a` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/asterinas` | `c74ac0110bc6` | clean | — | osdk builds LibreSSL for cargo-udeps compatibility and build-rust-producers.sh rejects libssl/libcrypto runtime dependencies; no OpenSSL entrance. LibreSSL substitution remains separate work |
| `laputa-systems/bbtree` | `0990d677dcc7` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/buildlib` | `ca6fc1364d84` | clean | — | references are positive OpenSSL-free python-build provenance strings in benchmark evidence |
| `laputa-systems/cargo-mutants` | `8eaf1c7c5211` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/ccache` | `e0f13fd89521` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/chromium-build` | `8f8a0c2eac36` | openssl-present-with-owner | chromium-build | helium and wayland builder locks still name openssl, libssl3 and libcrypto3 3.5.10-r0 in their direct world and archives for both musl architectures. No current live openssl command invocation was found outside acceptance documentation and fixture tests, so first prove whether this is a stale package input; remove it or replace certificate generation with the owned provider. Chromium product crypto remains BoringSSL, not OpenSSL |
| `laputa-systems/cmake-build` | `32ba06fc5a48` | clean | cmake-build | migrated precedent: current sources.lock.json has rustls-ffi but no openssl artifact; builder Dockerfile fails if openssl/openssl-dev/libssl3/libcrypto3 are installed; CMAKE_USE_OPENSSL=OFF and the Rustls/Graviola graph is checked. The stale fleet inventory row is superseded by origin/HEAD |
| `laputa-systems/crabtables` | `17c8c1d26aea` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/deser` | `7c6a478d9e65` | clean | — | OpenSSL strings are INI/TOML parser fixture data only |
| `laputa-systems/diff-pretty` | `d0586a43ec27` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/doas-rs` | `12a7152d6659` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/e` | `0979b4e4db6c` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/fastermod` | `11f92d8a12be` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/fd` | `00a9233ea07d` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/ffmpeg-build` | `15c152ec1109` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/fz` | `d3a962e9c930` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/git-build` | `3f4700d2092b` | clean | git-build | migrated: git-remote-http(s) static libcurl uses rustls-ffi plus pinned laputa-systems/graviola; Git is built NO_OPENSSL=YesPlease and graph checks reject OpenSSL bindings. Curl patch test metadata mentions OpenSSL only as upstream test requirements |
| `laputa-systems/gluon` | `0ba0940cd258` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/graviola` | `b2f46133ceea` | reference-only | graviola | OpenSSL comparison is optional behind __bench_openssl with optional openssl/openssl-sys dependencies; ordinary cargo test --workspace does not enable it. Keep only as a named comparator lane |
| `laputa-systems/harfrust` | `4a70fc862b69` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/hi-lite` | `b787ebcb3c53` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/hickory-dns` | `6a39fbd49a05` | ci-only | hickory-dns | ordinary conformance.yml runs on push/pull/merge_group. Its Docker conformance harness installs openssl/libssl-dev and name_server.rs runs openssl genpkey/pkey inside containers; tests/test-data DNSSEC gen-keys.sh and legacy docker_ftest/install_openssl_deb paths also use OpenSSL. The library no longer has an OpenSSL TLS/DNSSEC provider feature; migrate fixture/key generation after the owned DNSSEC provider decision |
| `laputa-systems/jaq` | `4706c172d050` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/kbvm` | `a778aa79a25a` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/laputa` | `48b559caabf2` | reference-only | laputa | the shipped ntpd package builds ntpd with --no-default-features --features graviola,rustcrypto, so optional upstream openssl/openssl-vendored/rustls-openssl lock entries are not product linkage. tests/pm/fixtures/trust-update/generate-fixtures.sh is an explicit OpenSSL fixture-generation script; migrate it to an owned signer or keep it isolated as reference input |
| `laputa-systems/laputa-ui-dashboard` | `a51f023ab79d` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/leveldb-rs` | `c9ec2532db27` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/lexopt` | `247b7008d44c` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/llvm-prebuilt-musl` | `f574fefe0b5b` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/manganese` | `8ec370f7477e` | openssl-present-with-owner | manganese | oracle/build inherited direct openssl/libssl3/libcrypto3 3.5.9-r1 toolchain pins. Active harnesses still execute openssl: cert-verify/pki.py generates keys/signatures, https/sidecar.py and asm-headless-fetch TLS suite tests run s_server, tls-resumption-evidence/native.py creates certificates, cdp_delivery.rs starts s_server, setup-dev requires openssl, and the shadowdriver workload installs openssl-dev. Browser product crypto is BoringSSL; this is oracle/build/test input |
| `laputa-systems/mdevd-rs` | `d08a7625b0a7` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/millipede` | `967e9ac23502` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/miniserde` | `7c9a8aceec34` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/node-build` | `4b9fbb02382c` | exempt | node-build | owner-granted temporary exemption for OpenSSL bundled in the Node artifact; not audited further |
| `laputa-systems/oxish` | `9cbce3fd532f` | clean | — | license allow-list string only |
| `laputa-systems/ptytest` | `b8ca9250d7ce` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/python-build` | `790244f640f6` | ci-only | python-build | product artifacts are OpenSSL-free, but the release workflow builds the locked OpenSSL 3.5.7 reference interpreter as a normal release step, and backend/differential_tls.py uses the openssl CLI for corpus generation. Move the reference build/corpus generation into a named reference workflow or lane; do not treat this as a product regression |
| `laputa-systems/rage` | `db111f64e6e5` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/rawzip` | `32d17791a15b` | clean | — | documentation mention only |
| `laputa-systems/rg` | `b4b84360eba7` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/rust-brotli` | `8a6ab9231553` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/rust-fontconfig` | `38e8cb489ebf` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/rustix` | `ed0622957388` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/rustls` | `9a85acc918ec` | reference-only | rustls | openssl-tests is a workspace member requiring OpenSSL but is deliberately absent from default-members; ordinary make test is cargo test --locked over default members. Keep it as a named reference lane only |
| `laputa-systems/rustybench` | `f27e18bf2f50` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/smolith` | `b2f326ab7448` | reference-only | smolith | product TLS is rustls/h12tiny; openssl-probe only locates trust roots. The uSockets/twelve-dollar benchmark image installs openssl and benchmark Makefile/reference peers compile against OpenSSL; inactive vendored h2 workflow text mentions libssl-dev. Keep benchmark reference use isolated |
| `laputa-systems/srv` | `87f90ef36f30` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/ssh-build` | `99cbd51373db` | clean | ssh-build | migrated: OpenSSH reports “without OpenSSL”; qualification rejects OpenSSL/libcrypto names and symbols, and the oxish crypto graph is pinned vendored Graviola |
| `laputa-systems/stuff` | `9daf5026e1ab` | clean | stuff | canonical musl image is OpenSSL-package-free on x86_64: no openssl/openssl-dev/libssl3/libcrypto3 apk or openssl command. AWS-LC owns libssl.so/libcrypto.so and cargo reports system ssl:mbedTLS/3.6.8. musl-toolchain.toml still approves openssl 3.5.10-r0 because the package table includes exempt/direct consumer inputs such as Tansu; it is not evidence that the canonical image installs it. owned-tools bootstrap python.lock still points at python-build release-6f7c0d46e2eda7f66c705022f1950034045f74d0, but the exact x86_64 artifact was runtime-verified on lisa as Rustls 0.23.46 — rustls-graviola 0.4.0 with correct SHA-256 and no OpenSSL linkage; update it to the approved eba18a2 release as hygiene, not as an OpenSSL blocker |
| `laputa-systems/tinyland` | `49b4d36629f7` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/tm` | `092570f31705` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/turso` | `02fa3a9c7918` | ci-only | turso | Antithesis/fuzzer/simulator/sqlancer/sqlright test images inherit Debian libssl-dev, libssl3 or openssl. Antithesis is manually/schedule invoked rather than product code, but these are ordinary test images; remove the inherited dependency or isolate the lanes. Product Rust graph only has openssl-probe |
| `laputa-systems/vault` | `bb9e5317ea4c` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/voxl` | `86aaacae3ee7` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/webpki` | `503a57f8a519` | reference-only | webpki | OpenSSL appears in certificate fixture-generation scripts such as tests/amazon/download_demo_certs.sh and Chromium fixture generators, not as library linkage |
| `laputa-systems/xsh` | `2b90834fdceb` | clean | xsh | migrated: Dockerfile.test uses aws-lc-dev and kmod -Dopenssl=disabled, fixtures assert Rustls Python, and scripts/check-ssh-crypto.sh rejects openssl/openssl-sys/native-tls in oxish-client. support/kmod/generate-oid-table.py loads libcrypto.so but explicitly documents AWS-LC 5.0.0-r3 as the provider |
| `laputa-systems/zig-build` | `731e93639f3d` | clean | — | historical evidence text only |
| `laputa-systems/zlib-rs` | `99d63630b36f` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/zstd-rs` | `155abf0bd534` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |
| `laputa-systems/zzz` | `dba3c5212bed` | clean | — | no Cargo openssl/openssl-sys/native-tls dependency, image package, CI OpenSSL command, or vendored/static OpenSSL build input found in the origin/HEAD scan |

## Runtime verification commands required for each migration

Use the producer's own gate first, then these boundary-specific proofs on the exact released artifact or image. Linux x86_64 inspection belongs on lisa; do not use threadripper.

```sh
# Cargo feature and target graph: no openssl, openssl-sys, openssl-src, or native-tls.
cargo tree --locked --target all -e normal,build --prefix none \
  --no-default-features --features '<shipped-features>' | \
  rg '^(openssl|openssl-sys|openssl-src|native-tls)( |$)' && exit 1

# Image closure and command absence.
docker run --rm --network none IMAGE sh -c \
  'apk info -e openssl openssl-dev libssl3 libcrypto3; command -v openssl || true; \
   apk info -W /usr/lib/libssl.so /usr/lib/libcrypto.so 2>/dev/null || true'

# Dynamic linkage on Linux. A product must neither NEEDED libssl/libcrypto nor define OpenSSL symbols.
readelf -dW BINARY | rg 'NEEDED.*lib(ssl|crypto)' && exit 1
llvm-nm -g --defined-only BINARY | rg ' (SSL_|OPENSSL_|EVP_|TLS_)' && exit 1

# macOS linkage.
otool -L BINARY | rg 'lib(ssl|crypto|ressl)' && exit 1
nm -gU BINARY | rg '_(SSL_|OPENSSL_|EVP_|TLS_)' && exit 1

# Static/OpenSSL-identifiable residue. This is supporting evidence only; symbols may be stripped.
strings BINARY | rg 'OpenSSL [0-9]|OPENSSL_version|SSLeay|part of OpenSSL' && exit 1
```

Provider-specific runtime evidence:

* Python TLS and hashing: `python3 -c 'import ssl,hashlib; print(ssl.OPENSSL_VERSION); print(hashlib.sha256(b"").hexdigest())'` must print `Rustls ... — rustls-graviola ...` and the correct digest.
* CMake: buildsys must pass its existing `check_tree` closure (`rustls-ffi`, `rustls-graviola`, `graviola`; no ring/aws-lc/openssl/native-tls), `llvm-nm` evidence must reject `SSL_`/`OPENSSL_`, and `CMAKE_USE_OPENSSL=OFF`/`CURL_USE_RUSTLS=ON` must remain in the exact build logs. Exercise `file(DOWNLOAD)` against a controlled TLS endpoint when changing the backend.
* Git HTTPS: `git-remote-https` must pass git-build's `check-rustls-graph.sh`, link the static rustls-ffi/Graviola libcurl, and perform an HTTPS clone/fetch fixture with `NO_OPENSSL=YesPlease` in effect.
* SSH: `ssh -V` must report `without OpenSSL`; oxish/xsh must pass `check-ssh-crypto.sh` and prove key generation, host-key verification, ciphers, KEX, and signatures against the pinned peer.
* Signing and package verification: the musl image must pass `apk verify` with its mbedTLS apk and print the signing backend/key identity; `cargo -Vv` must report `system ssl:mbedTLS/...` until the AWS-LC/mbedTLS substitution campaign replaces it.
* Hashing: use known-answer SHA-256/SHA-512/HMAC tests through the product boundary, not only `strings`; python-build and xsh already have examples of this style.
* big-pile TLS: the gate evidence must name the peer implementation. It must be the owned Rustls Python peer for ordinary CI, and TLS 1.2, mutual TLS, ALPN and alert assertions must appear in the retained results. OpenSSL peers are acceptable only in an explicitly named reference workflow.
* Chromium/Manganese: inspect the shipped browser/harness ELF for BoringSSL rather than OpenSSL, then prove the exact test peer's provider. Successful rendering or fetching alone is not provider evidence.

## Limits of this audit

The scan is source-based. It did not rebuild every release artifact. Existing migrated producers were smoke-verified on lisa as recorded above. For unreleased or uninspected binaries, the ledger names the exact `readelf`/`nm`/`strings` and product runtime checks the migration must retain. The fleet dependency inventory in `fleet/dependencies/v1` was useful for discovery but is stale in several places (for example cmake-build and xsh no longer carry the OpenSSL inputs it records); the `origin/HEAD` scan is authoritative for this ledger.
