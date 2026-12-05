# STUF-148 crypto-library audit, 2026-12-05

This is the fresh fleet audit that the [roadmap](../roadmap.md#status) lists under Next for STUF-148. It looks for every remaining use of OpenSSL, LibreSSL, AWS-LC, BoringSSL, mbedTLS, GnuTLS, wolfSSL and the system libcrypto/libssl in first-party products, owned images, Dockerfiles, apk and apt package sets, lockfiles, build scripts and CI. It reads only the default branch of each repository and changes none of them. It extends the [OpenSSL migration ledger](stuf148-openssl-ledger.md), which covered OpenSSL proper, to the other providers and to what Alpine package closures bring in.

Each finding has one class:

* **First-party residual**: an owned product, owned image, build input or ordinary test lane still carries or runs one of these libraries, and an owned replacement exists or is the stated goal.
* **Third-party interop peer**: a reference peer that the code under test talks to keeps its own crypto library; the owner decision of 2026-12-05 covers the named peers.
* **Upstream-owned**: the use belongs to an upstream-tracking fork's own code or CI, or to a vendored upstream tree, and the fleet consumes a different branch, feature set or patch.
* **Test oracle**: an explicit reference, comparison, fixture-generation or compatibility input outside the product.
* **Negative check**: code that asserts the library is absent.

## Result

119 catalogued repositories were audited (the catalog minus the `IGNORE` tag). 25 have first-party residuals; none of them links a listed library into a released binary that this audit inspected. The residuals fall into five groups, each now ticketed:

| Ticket | Residual | Repositories |
| --- | --- | --- |
| STUF-180 | Owned build, test and guest images start from stock Alpine roots. Stock `alpine:3.24.2` ships `libssl3` and `libcrypto3` because its apk-tools links them; the fleet Alpine root does not. | 37 first-party Dockerfiles in 24 repositories; `fleet/policy/musl-toolchain.toml` still names stock `alpine:3.24.2` as the stable channel |
| STUF-181 | Alpine packages added on top of a root pull OpenSSL, GnuTLS or mbedTLS: `python3`, `nodejs`, `cargo`, `ca-certificates`, `iperf3`, `ffmpeg-dev`, `weston` and others. Owned Python, Node and Cargo exist. | chromium-build, manganese, vpn, play, stats, python-build, img, fz, ffmpeg-build, llvm-prebuilt-musl |
| STUF-182 | bctl's shipped Hydrogen guest rootfs carries GnuTLS, mbedTLS, libssl3 and libcrypto3, recorded as a `gap` in its own `guest/audit/attribution.toml`. | bctl |
| STUF-183 | Test certificates and fixture data are made with the OpenSSL, LibreSSL or GnuTLS command-line tools outside the lanes the ledger already lists. | ctrs, bctl, laputa, asterinas |
| STUF-184 | `fleet/policy/musl-toolchain.toml` approves `openssl`, `gnutls-dev`, `mbedtls3-dev` and `mbedtls3-utils`, which no catalogued repository installs. | stuff |

Ledger items that are now resolved at `origin/HEAD`:

* Asterinas #6 (`193f77006`, 2026-12-05) builds cargo, rustup and cargo-udeps with Graviola; the osdk image no longer builds LibreSSL. The fleet dependency inventory still lists `libressl-4.2.3.tar.gz` for Asterinas until it is regenerated.
* bctl no longer imports smolvm's `libssl-dev` or `openssl/sha.h` inputs; `scripts/test_update_smolvm.py` asserts their absence.
* play's ffmpeg-fetch fixture and usr's cookie exporter no longer use OpenSSL.
* big-pile-of-zig no longer has `.github/workflows/scripts/select-openssl.sh` or `tests/gates/linux/container-inner.sh`, which STUF-148's `where` field still named.
* Tansu has no OpenSSL entrance left in its tree. The only WebKit runtime is the Microsoft Playwright image in `docker/linux-e2e-baselines.Dockerfile`, a third-party browser peer.

What the ledger already tracks and this audit confirms unchanged: the smolith nginx `aws-lc-dev` comparison box, hickory-dns's BIND and unbound peers, big-pile-of-zig's LibreSSL OpenSSH peer, node-build's bundled OpenSSL, and the reference-only lanes of ledger item 10.

One provider has no recorded decision. Bun statically bundles BoringSSL (`oven-sh/boringssl` in bun-build's `sources.lock.json`), as Chromium does for chromium-build and the manganese oracle. node-build's bundled OpenSSL is exempt by owner decision; the BoringSSL products have no matching decision.

## Reproduce the audit

From a clean canonical Stuff checkout at `8f17548e`, fetch every catalogued checkout and grep its default branch. The seven catalogued repositories without a local checkout (jstack, cli, crypto, libkrun, open-orange, rivet, ziglint) were cloned bare with `--depth 1` into scratch.

```sh
pattern='openssl|libressl|aws-lc|aws_lc|awslc|boringssl|mbedtls|mbed-tls|gnutls|wolfssl|libssl|libcrypto|native-tls|native_tls|tls-native|libtls'
git -C "$checkout" fetch origin
git -C "$checkout" grep -I -i -n -E "$pattern" origin/HEAD
```

Lines that match only `openssl-probe` are dropped. Each Dockerfile's `FROM` images and `apk add` packages were then resolved against the Alpine v3.24 `main` and `community` x86_64 indexes, following `D:` dependencies through their providers, to find packages whose closure contains `libcrypto3`, `libssl3`, `openssl`, `gnutls`, `mbedtls3`, `aws-lc` or `nettle`.

The base-image claims come from containers run on Threadripper:

```sh
docker run --rm --network none alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6 \
  sh -c 'apk info -e openssl libssl3 libcrypto3; ldd /sbin/apk'
# libssl3, libcrypto3; /sbin/apk NEEDED libssl.so.3 and libcrypto.so.3
docker run --rm oci.17166969.xyz/fleet/alpine@sha256:2d75a80170d9754876d0afe00242df944d95f78d69098c39b1651fcb5aa789c4 \
  sh -c 'apk update -q; for p in curl git python3 ca-certificates iperf3 openssh-server; do apk add --simulate $p; done'
```

On the fleet Alpine root and on the canonical musl image `sha256:5f6f992e…`, no crypto package is installed. `curl`, `git`, `coreutils`, `llvm` and `elfutils-dev` resolve without one, because both roots provide the Graviola libcurl. `python3` adds `libcrypto3` and `libssl3`; `ca-certificates`, `iperf3` and `openssh-server` add `libcrypto3`.

## Released artifacts

The latest release of twelve binary producers was downloaded and inspected: srv, tm, rg, loc, ish, ctrs, kache, ssh-build (ssh and oxish), git-build, cmake-build, python-build and bctl. Their x86_64 Linux musl and aarch64 macOS archives contain 192 executables and shared objects (96 ELF, 96 Mach-O).

* ELF, with `readelf -dW` and `llvm-nm` on Threadripper: no `NEEDED` entry for libssl, libcrypto, LibreSSL, GnuTLS, mbedTLS, wolfSSL or AWS-LC, and no defined or dynamic `SSL_`, `OPENSSL_`, `EVP_`, `mbedtls_`, `gnutls_`, `wolfSSL_` or `aws_lc_` symbol (`elf_checked=96 bad=0`). Most of these binaries are stripped, so the symbol check is supporting evidence there.
* Mach-O, with `otool -L`, `nm -gU` and `nm -u`: no linked crypto library and no defined or imported symbol of those families.
* Strings: the only provider names are in kache-engine, whose cache-key heuristics quote `aws-lc-sys` and `boringssl_prefix_symbols`, and in rustls-ffi's provider-selection error text in git and cmake.

cmake-build's latest release, `release-973009dec3f6` (2026-11-25), predates cmake-build #151. Its `cmake` reports `rustls-ffi/0.15.7/rustls/0.23.46/aws-lc-rs` as its TLS version, because the unpatched rustls-ffi `build.rs` names any non-ring build `aws-lc-rs`. The macOS `cmake` has 761 `graviola` symbols and no `aws_lc` symbol, so the provider is Graviola and only the label is wrong. The current patch labels it `graviola`, as git-build's `git-remote-http` already reports. The next cmake-build release corrects the string.

## First-party residuals in detail

**Stock Alpine roots (STUF-180).** These first-party Dockerfiles start from a stock Alpine or `*-alpine` image and so ship `libssl3` and `libcrypto3`, even when nothing uses them. Test fixtures that are never built, and third-party workload images that ctrs runs as test subjects, are excluded.

* Build or test images: lz, loc, img, srv, tm, vault, e, diff-pretty, fastermod, rustybench, doas-rs, fz, llvm-prebuilt-musl (build, validate), ffmpeg-build, python-build (root `Dockerfile`, `benchmarks/Dockerfile`), ssh-build (`Dockerfile`, `Dockerfile.oxish`, `test/linux-e2e.Dockerfile`, `test/qualify-elf.Dockerfile`), ctrs (`Dockerfile` on `rust:*-alpine`), stats (`agent/build` on `alpine:3.23`, `deploy/node` on `node:*-alpine`), big-pile-of-zig (`support/zig-docker`, dropbear peers), laputa (`mirror`, `seed/Dockerfile.host-tools`), xsh (`dev/verify/aeneas/extract.Dockerfile`), manganese (`agent-browser` client, `raster-2d` repro), and Stuff's own owned-tools build stage.
* Release qualification: python-build's `release.yml` smoke-runs the released interpreter in stock `alpine@sha256:d56c381f…` and `alpine@sha256:260479a1…`. A hidden dependency on libssl or libcrypto would pass there and fail on the fleet root.
* Guest images: bctl's Hydrogen rootfs (`ROOTFS_BASE=alpine@sha256:e7a1a92a…`) and its reference images on stock `alpine:3.22`.
* Policy: `fleet/policy/musl-toolchain.toml` approves stock `alpine:3.24.2` as the stable channel, so the `linux-musl-toolchain` rule accepts these bases.

**Package closures (STUF-181).** On any root, these Alpine packages bring OpenSSL or another listed provider:

* chromium-build's builder worlds (`config/packages.*.lock`, `config/helium.packages.*.lock`) add `curl`, `python3`, `nodejs`, `cargo`, `rustfmt`, `ca-certificates`, `mesa-dev` and `ffmpeg-dev`, and resolve `libssl3`, `libcrypto3` and `mbedtls3`. `ffmpeg-dev` brings mbedTLS. manganese's `oracle/build` locks inherit the same worlds.
* vpn's `docker/lab.Dockerfile` adds `python3` and `iperf3` to the fleet root. play's Linux test image adds `weston`, which brings GnuTLS and Nettle. python-build, img, fz, llvm-prebuilt-musl and ffmpeg-build add Alpine `python3`; stats adds `ca-certificates`.

**Shipped guest (STUF-182).** bctl's `guest/audit/attribution.toml` lists `gnutls`, `mbedtls`, `libcrypto3`, `libssl3`, `nettle` and `p11-kit` in its `tls-and-crypto-libs` gap rule, pulled in by ffmpeg, cups and avahi. The `nanos-hydrogen-*` assets of bctl `release-445499b0` ship that rootfs. The 200–290 MB archives were not downloaded; this finding rests on bctl's own audit file.

**Fixture tooling (STUF-183).**

* ctrs: `tests/client/testca.py`, `login_fallback.py` and `proxy.py` mint registry and proxy certificates with GnuTLS `certtool`. `tests/release/qualify_release.py` installs Alpine `openssl` in the release qualification guest's tool set.
* bctl: `tests/interop/webmcp/prepare-certificates.sh` uses GnuTLS `certtool`.
* laputa: `tests/pm/fixtures/repo-snapshot/generate-fixtures.sh` signs with `openssl genpkey`. The trust-update generator is already ledger item 10.
* asterinas: the fork changed upstream's boot-latency padding generator in `test/initramfs/nix/benchmark/default.nix` from nixpkgs OpenSSL to LibreSSL `openssl enc -aes-256-ctr`.

None of these is referenced from a workflow or root Makefile at `origin/HEAD`. They run in manual or local lanes.

**Stale approvals (STUF-184).** No catalogued `origin/HEAD` installs `openssl`, `gnutls-dev`, `mbedtls3-dev` or `mbedtls3-utils`, but `fleet/policy/musl-toolchain.toml` still approves them on both architectures. `aws-lc` and `aws-lc-dev` remain in use by smolith's comparison box. `mirror/alpine.toml` keeps its entries for these packages: it is append-only by design.

## Interop peers, upstream code and oracles

* **Interop peers.** hickory-dns BIND and unbound (`libssl-dev`), big-pile-of-zig's OpenSSH 10.2p1 over LibreSSL 4.2.3, and smolith's nginx over `aws-lc-dev` are as recorded. Alpine `openssh-server` fixtures in ssh-build (`client/fixture`, `test/interactive.Dockerfile`), xsh (`crates/oxish-client/fixture`) and laputa (`xinfra/fixtures/alpine`) link `libcrypto3`; they are the SSH servers the owned clients are tested against. The owner decision names only the hickory and big-pile peers, so these fixtures need the same decision recorded or an owned server.
* **Upstream-owned.** Upstream-tracking forks keep their own multi-backend TLS code and CI: curl, wget, libssh2, libgit2, apk-tools, rustup, ssh2-rs, rustls, webpki, turso, rivet, napi-rs, rolldown, cli, crypto, open-orange, libkrun, gyp-next, ghostty, mold, syncthing and oxish. The fleet consumes owned branches of curl, wget (patch), libssh2 (`feat/graviola`), libgit2, apk-tools (`stuf148/graviola`), rustup (`fix/graviola-*`) and ssh2-rs (`a28a6363`) through the canonical image, whose Cargo, curl, wget and apk were verified when Stuff #235 and #236 were published. hickory-dns `release/laputa-0.26` keeps upstream's optional `*-aws-lc-rs` features and rcgen's `aws_lc_rs` in its CI; fleet consumers do not enable them. turso's lock carries aws-lc-rs through upstream's rustls defaults, and its `build-sqlancer.yml` image installs `libssl-dev`, `libssl3` and `openssl`.
* **Vendored upstream in first-party repositories.** laputa's `ntpd-rs` (shipped with `--features graviola,rustcrypto`), python-build's `backend/vendor/rtls` (patched to Graviola by `rtls-graviola.patch`), smolith's h2 CI and fastwebsockets bench, big-pile-of-zig's baskingspot `libs/*` backends and CI, and Asterinas's edk2 OVMF OpenSSL submodule.
* **Test oracles.** graviola's aws-lc-rs dev-dependency (cross-checks, fuzz baselines, benches), big-pile-of-zig's `openssl-reference.yml` and its `tools/qualification/graviola` lock, python-build's manual `reference-qualification.yml`, manganese's `openssl-reference` targets, crabc's Alpine compatibility corpus and core-evidence image, kache's third-party build corpora, shck's shell corpora, bt's interop lane, and xsh's one-time AWS-LC OID table.

## Per-repository results

| Repository | Audited revision | Classes | Evidence |
| --- | --- | --- | --- |
| `joshuarli/defuddle-rs` | `6f65a7ecbe87` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/discover` | `039fd4634a57` | inert text | operations doc suggests `openssl rand` for a token |
| `joshuarli/gh` | `5d5f2d02130d` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/ish` | `96bad1adeb5f` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/mactop` | `c209a29e3d03` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/pytest-parallel` | `be6c1ebfb3ba` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/shadowdriver` | `e48b2bb7509c` | negative check | grab test asserts no OpenSSL, ring or AWS-LC in the graph; comments only |
| `joshuarli/tansu` | `32014fdd5f0d` | third-party interop peer | no source entrance remains; the e2e baseline image is Microsoft Playwright (bundled WebKit) — the owner-exempt WebKit peer |
| `joshuarli/toolbox` | `be0f5ada1314` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/ghostty` | `6aa191cc23cc` | upstream-owned | upstream valgrind suppressions name GnuTLS |
| `joshuarli/kache` | `c11c0105e5a8` | test oracle | third-party build corpora (aws-lc-sys, eza vendored OpenSSL, `openssl-libs-static` in `campaigns/mbx/run-pull-lane.sh`) are compile-cache workloads, not linked; engine strings are cache-key heuristics |
| `joshuarli/play` | `c061af0d703b` | first-party residual, negative check | scripts only assert absence of libssl/libcrypto; the Linux test image adds Alpine `weston`, which pulls GnuTLS and Nettle (STUF-181) |
| `joshuarli/slsk` | `0888bf18288d` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/stats` | `21a73206a154` | first-party residual | agent build image is stock `alpine:3.23` plus Alpine `ca-certificates` and `curl`; deploy image is `node:*-alpine` (STUF-180, STUF-181) |
| `joshuarli/swift-bylaws` | `947d498f9632` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/syncthing` | `20058534b9e3` | upstream-owned | man page and Android comments |
| `joshuarli/view` | `04c1f7563f44` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/crabc` | `64173c9aa82c` | test oracle, negative check | `compat/corpus` and the core-evidence image pin Alpine OpenSSL packages as libc compatibility subjects (catalog override); `crt` and allocator Dockerfiles reject OpenSSL, AWS-LC and non-Graviola Cargo |
| `joshuarli/extensions` | `1dff3aca65a8` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/github-actions-report` | `44b364bf67bb` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/mold` | `967cac2ec049` | upstream-owned | test comments name BoringSSL; `libtls.dylib` is a test name |
| `joshuarli/usr` | `524de2c0d5ac` | clean | usr #64 removed the OpenSSL cookie decryption; fixtures and docs only |
| `joshuarli/shck` | `3b93c6deaec4` | test oracle | shell corpora (nvm, pyenv, ruby-build) and formatter cases quote `openssl` commands; never executed |
| `joshuarli/bctl` | `1e474abb9314` | first-party residual, negative check | shipped Hydrogen guest rootfs carries GnuTLS, mbedTLS, libssl3 and libcrypto3 (its own attribution `gap`, STUF-182); Hydrogen and reference images start from stock Alpine 3.22 (STUF-180); webmcp interop mints certificates with GnuTLS `certtool` (STUF-183); smolvm patch and `test_update_smolvm.py` reject OpenSSL/AWS-LC inputs |
| `joshuarli/bt` | `3777942cea6c` | test oracle | `dev/interop/run.py` runs `/usr/bin/openssl` for a manual interop lane (ledger item 10) |
| `joshuarli/bleep` | `bbe89430a48c` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/lz` | `0a5ca1765236` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `joshuarli/pi-build` | `cfe43d9a43a5` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/img` | `7397d9bef09c` | first-party residual, upstream-owned | `Dockerfile` is stock Alpine with Alpine `python3` (STUF-180, STUF-181); vendored libavif CI text |
| `joshuarli/ctrs` | `292c86b3eabe` | first-party residual, test oracle | client tests mint certificates with GnuTLS `certtool` and release qualification installs Alpine `openssl` in its guest tool set (STUF-183); `Dockerfile` is `rust:*-alpine`; bench, example and conformance images are third-party workload subjects; w12 fixture sets `--openssl-legacy-provider` for upstream Node |
| `joshuarli/loc` | `8ae6e3476206` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `joshuarli/obscura` | `6e6d5d7383d6` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/iac` | `726fceac67f5` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/tf` | `be594a02dd6d` | inert text | error message suggests `openssl rand` |
| `joshuarli/vpn` | `0d7523d107dc` | first-party residual | lab image adds Alpine `python3` and `iperf3` on the fleet root, which pull libssl3/libcrypto3 (STUF-181) |
| `joshuarli/big-pile-of-zig` | `198588ed99f4` | third-party interop peer, test oracle, upstream-owned | LibreSSL OpenSSH peer (owner-exempt); `openssl-reference.yml` is manual; vendored baskingspot `libs/*` keep optional OpenSSL/AWS-LC/BoringSSL backends and their own CI; `tools/qualification/graviola` lock carries aws-lc-sys (oracle); dropbear peer and `support/zig-docker` use stock Alpine (STUF-180) |
| `joshuarli/iphone` | `4780800fe0ea` | clean | no crypto-library reference at `origin/HEAD` |
| `joshuarli/jstack` | `dd870364ce0a` | inert text | portability standard text |
| `laputa-systems/ast-grep` | `5e04547a2f34` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/bbtree` | `9e075bb39035` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/chromium-build` | `fe9fb3c92b04` | first-party residual, upstream-owned | builder worlds (`curl`, `python3`, `nodejs`, `cargo`, `rustfmt`, `ffmpeg-dev`, `mesa-dev`, `ca-certificates`) resolve libssl3, libcrypto3 and mbedtls3 (STUF-181); Chromium itself uses BoringSSL and NSS (`libssl3.so` in the preflight schema is NSS) |
| `laputa-systems/deser` | `a634e2495408` | inert text | INI/TOML parser fixtures |
| `laputa-systems/diff-pretty` | `c4a2b0094e4a` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/e` | `1abbc353fd08` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/fastermod` | `574d17467255` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/fd` | `f95f0245558a` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/fz` | `83cb523f9b92` | first-party residual | test image is stock Alpine with Alpine `python3` (STUF-180, STUF-181) |
| `laputa-systems/git-build` | `b0ea108af321` | negative check | `NO_OPENSSL`, graph and symbol rejections; curl patch text |
| `laputa-systems/gluon` | `6ec319d9f553` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/hi-lite` | `f5f6d93c57c9` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/jaq` | `0c183158f65f` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/node-build` | `7cf5d2affb44` | owner exemption | bundled Node OpenSSL (owner exemption) |
| `laputa-systems/ptytest` | `8c9ffe8c4f1a` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/python-build` | `412bfba18134` | first-party residual, test oracle, negative check | product is Rustls/Graviola; the OpenSSL reference interpreter, `backend/Dockerfile.linux` and differential corpus run only in manual `reference-qualification.yml`; `release.yml` smoke-runs the product on stock `alpine@sha256:d56c…`/`260479…`, and the root `Dockerfile` and `benchmarks/Dockerfile` use stock Alpine with Alpine `python3` (STUF-180, STUF-181); `rust-cpython` locks name `openssl-dev`/`libssl-dev` for the separate experimental lane |
| `laputa-systems/rawzip` | `d90e9b6411dc` | inert text | doc mention |
| `laputa-systems/rg` | `5b8f89bb321c` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/rust-brotli` | `8a6ab9231553` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/rustybench` | `e34e8bd47855` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/srv` | `044f372d415c` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/tm` | `8cfb2ecd389f` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/vault` | `fa5afe2c2578` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/zzz` | `c822aade49e3` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/doas-rs` | `fbd3fd1bd853` | first-party residual | test/build image starts from stock `alpine:3.24.2`, whose apk-tools carries libssl3 and libcrypto3 (STUF-180) |
| `laputa-systems/lexopt` | `7c64c7aa62c3` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/mdevd-rs` | `f36fc63c4291` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/rage` | `aef355a848ec` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/rustls` | `9a85acc918ec` | upstream-owned | upstream aws-lc-rs default provider and openssl-tests; the fleet patches in the Graviola provider |
| `laputa-systems/smolith` | `a03c6831b76f` | third-party interop peer, upstream-owned, negative check | nginx HTTP/3 comparison box builds against `aws-lc-dev` (kept peer); vendored h2 CI and fastwebsockets bench Makefile are upstream; feature checks reject native-tls, ring, AWS-LC and OpenSSL |
| `laputa-systems/ssh-build` | `b6afa6c95d5f` | third-party interop peer, negative check | OpenSSH built `--without-openssl`; qualification rejects provider names and libcrypto symbols; Alpine `openssh-server` fixture peers link libcrypto3; images use stock Alpine (STUF-180) |
| `laputa-systems/webpki` | `503a57f8a519` | upstream-owned | upstream aws-lc-rs dev provider and certificate generator scripts |
| `laputa-systems/zlib-rs` | `99d63630b36f` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/laputa` | `9e6c965b241a` | test oracle, upstream-owned, first-party residual | vendored ntpd-rs keeps upstream aws-lc/OpenSSL features (shipped build selects `graviola,rustcrypto`); trust-update and repo-snapshot fixture generators call `openssl` (STUF-183 for repo-snapshot); several images use stock Alpine (STUF-180) |
| `laputa-systems/llvm-prebuilt-musl` | `29b3fc47a436` | first-party residual | build and validate images use stock Alpine with Alpine `python3` (STUF-180, STUF-181) |
| `laputa-systems/miniserde` | `09cef1450605` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/xsh` | `8c368fae0fb3` | negative check, test oracle | `check-ssh-crypto.sh` and the HTTP TLS fixture assert Rustls; `support/kmod/oid-table.inc` was generated once from AWS-LC; oxish fixture peer is Alpine `openssh-server` |
| `laputa-systems/ffmpeg-build` | `d4ff3a29b2b8` | first-party residual | builder stages use stock Alpine with Alpine `python3` and `libva-dev` (STUF-180, STUF-181) |
| `laputa-systems/harfrust` | `643a95296986` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/hickory-dns` | `487b85dbcd13` | third-party interop peer, upstream-owned | BIND and unbound peers build with `libssl-dev` (owner-exempt); `main` and `release/laputa-0.26` keep upstream optional aws-lc-rs features and rcgen `aws_lc_rs` in their own CI |
| `laputa-systems/kbvm` | `5a6fc3f2bf2e` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/oxish` | `391ae9abadd6` | upstream-owned | README and license allowlist |
| `laputa-systems/rust-fontconfig` | `38e8cb489ebf` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/laputa-ui-dashboard` | `5d5d3650a50a` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/cmake-build` | `58e26b947dae` | negative check | builder rejects OpenSSL packages; ELF/Mach-O audits reject OpenSSL symbols; latest release predates #151 (see released artifacts) |
| `laputa-systems/rustix` | `ed0622957388` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/buildlib` | `b20023dc37ed` | inert text | benchmark provenance strings name the OpenSSL-free Python |
| `laputa-systems/crabtables` | `5e0727a333a9` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/stuff` | `8f17548eee21` | first-party residual, negative check | `musl-toolchain.toml` approves `openssl`, `gnutls-dev`, `mbedtls3-dev` and `mbedtls3-utils` with no consumer (STUF-184) and pins stock `alpine:3.24.2` as the stable channel (STUF-180); owned-tools build stage uses stock Alpine; canonical image scripts reject OpenSSL |
| `laputa-systems/tinyland` | `d18fb918fa92` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/asterinas` | `193f770060e7` | first-party residual, upstream-owned, negative check | #6 (`193f77006`) replaced LibreSSL with Graviola in cargo, rustup and cargo-udeps; the fork changed the boot-latency padding generator from OpenSSL to LibreSSL `openssl enc` (STUF-183); edk2 OVMF keeps its OpenSSL submodule (upstream firmware) |
| `laputa-systems/aeneas` | `e8023ec569e5` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/graviola` | `c173ab298803` | test oracle | aws-lc-rs dev-dependency for cross-checks, fuzz baselines and benches; OpenSSL comparator is behind `__bench_openssl` |
| `laputa-systems/voxl` | `6fc9409313ee` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/cargo-mutants` | `3b085c0e885f` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/ccache` | `46a00ca46092` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/leveldb-rs` | `44ab4844cf0f` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/manganese` | `6ff90a367b01` | test oracle, first-party residual | `openssl-reference` targets and Dockerfile are explicit references; the harness links Chromium BoringSSL; inherited builder locks resolve libssl3, libcrypto3 and mbedtls3 (STUF-181) |
| `laputa-systems/millipede` | `7ee763068ad9` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/turso` | `fe97452d65cb` | upstream-owned | upstream rustls default (aws-lc-rs) in the lock; sqlancer image installs `libssl-dev`, `libssl3`, `openssl` (upstream `build-sqlancer.yml`); Debian `ca-certificates` keeps openssl in the fuzz and simulator images |
| `laputa-systems/zig-build` | `6b6bb7ceecc4` | inert text | evidence text |
| `laputa-systems/zstd-rs` | `c0c93bb9ccdd` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/expat-parity` | `d73244d40dc8` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/apk-tools` | `84f46aecf410` | upstream-owned | upstream OpenSSL/mbedTLS backends and GitLab CI; the fleet builds `stuf148/graviola` |
| `laputa-systems/bun-build` | `5da06e46c952` | upstream-owned | Bun statically bundles BoringSSL (`oven-sh/boringssl`); no exemption is recorded |
| `laputa-systems/cli` | `2ca2ee70dcb3` | upstream-owned | Docker CLI upstream images and e2e certificate scripts |
| `laputa-systems/crypto` | `47f47b3ffe00` | upstream-owned | baskingspot Zig crypto with optional OpenSSL/AWS-LC/BoringSSL backends |
| `laputa-systems/curl` | `f2f00771e0b5` | upstream-owned | upstream multi-backend TLS and CI; the fleet builds its Rustls patches |
| `laputa-systems/gyp-next` | `fa17b5a778fa` | upstream-owned | Xcode emulation comment |
| `laputa-systems/libgit2` | `5d85532b28db` | upstream-owned | upstream OpenSSL/mbedTLS backends and CI |
| `laputa-systems/libkrun` | `e09efbd909d0` | upstream-owned | upstream README and a dnf test image |
| `laputa-systems/libssh2` | `44cd1c28741e` | upstream-owned | upstream crypto backends and CI; the fleet builds `feat/graviola` |
| `laputa-systems/napi-rs` | `c4a1a2aeac40` | upstream-owned | upstream Debian images install `openssl` |
| `laputa-systems/open-orange` | `2bd1ab515371` | upstream-owned | upstream outbound test runs `openssl`; the fork is two docs commits ahead |
| `laputa-systems/password-hashes` | `b26f94fc39af` | clean | no crypto-library reference at `origin/HEAD` |
| `laputa-systems/rivet` | `de28d208dcee` | upstream-owned | upstream musl builders build static OpenSSL; aws-lc-rs via jsonwebtoken and rustls |
| `laputa-systems/rolldown` | `9f9ec524729e` | upstream-owned | upstream perf-kit replay spawns `openssl` |
| `laputa-systems/rustup` | `60d3ffea27f0` | upstream-owned | upstream images and TLS backends; the fleet builds `fix/graviola-*` |
| `laputa-systems/ssh2-rs` | `48f4487ad2ae` | upstream-owned | upstream `openssl-sys` on Unix; the fleet pins `feat/graviola` `a28a6363` |
| `laputa-systems/wget` | `8775506f632f` | upstream-owned | upstream GnuTLS/OpenSSL backends; the fleet applies its libcurl transport patch |
| `laputa-systems/ziglint` | `5d40c6fb29a2` | clean | no crypto-library reference at `origin/HEAD` |

## Limits

* The scan reads text at `origin/HEAD`. A library that enters only through an unpinned base image or a package installed by name in a script, not a Dockerfile, is found only if the script names a listed provider.
* Package closures were resolved from the x86_64 indexes. aarch64 closures were not resolved separately.
* Only stripped symbols and strings were available for most ELF release binaries, and the bctl guest archives were not inspected.
* Hosted runner images (`ubuntu-26.04`, macOS) carry their own OpenSSL and GnuTLS. Workflows that only run on them, without installing or invoking a listed library, are not counted.
