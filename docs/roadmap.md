# Roadmap

This is the single plan for this repository: all current and future work, and the handoff for resuming it. Campaigns are sections below, and their items interleave in **Sequence**. "Resume the roadmap" means continue from **Status**.

## Status

Winding down on 2026-12-02. Hold new work and publication.

- Active since 2026-12-01 on [STUF-148](../TODO.md#stuf-148--p1--remove-openssl-from-fleet-products-images-and-ordinary-ci). Use the owner’s `laputa-systems/graviola` fork for cryptography in fleet products, images and ordinary CI. Start with the shared libcurl producer and verify its resolved Graviola source, TLS behavior and downstream Git and Cargo consumers before publishing. The migration entries below record historical changes. LibreSSL, AWS-LC, mbedTLS, GnuTLS and Rustls builds using other crypto providers still require migration. Reopen the Asterinas GNU tools, published fleet Alpine and Cargo images and their consumers, plus APK signing, Wget, OpenSSH, nginx and kmod. Hold new substitute-provider image pins. Pin the library from the owned [laputa/main branch](https://github.com/laputa-systems/graviola/tree/bbb6286c5bd312411a79feb165232b0b3a6b19fa). It carries the SSH AEAD and register-wiping fixes. The default branch omits those library changes. For APK’s legacy package identities, the [SHA-1 producer branch](https://github.com/laputa-systems/graviola/commit/ebd83354a) passed upstream digest vectors and incremental inputs from zero through 1,023 bytes on native x86-64 musl. [Graviola #7](https://github.com/laputa-systems/graviola/pull/7) adds RSA verification for existing v2 APKs. Native x86-64 musl verified the original Alpine v3.12 alpine-keys package signature and rejected a changed digest. The APK backend integration remains open. [Rustup #1](https://github.com/laputa-systems/rustup/pull/1) selects the owned fork on both musl target graphs. The x86-64 candidate fetched and parsed a checksummed HTTPS manifest and rejected an unrelated CA and a wrong hostname. The static ARM64 candidate under QEMU reported the pinned source revision, accepted the fixture CA, rejected an unknown issuer and a wrong hostname, and verified the original nightly manifest. The complete installation subsequently passed under QEMU on ARM64. Native ARM64 and builder rollout remain open. The temporary `node-build` exception covers its bundled OpenSSL. Tansu’s pinned WebKit r2388 and its OpenSSL dependency are also exempt. Explicit reference comparisons may retain OpenSSL.
- **Foundation queue, 2026-12-02.** [Shared in-process foundations](#campaign-shared-in-process-foundations), FND1–FND11. Rust archive/compression converges on XSH's existing libraries, starting by removing ctrs's external codec processes; shared ICU4X work serves Node/V8 and Manganese. Add an owned, fleet-compliant Hickory DNS fork for XSH, ctrs and explicit Smolith integration, plus Rust Expat through owned Python and CMake. Prefer Rust regex-lite where suitable and leave ripgrep's regex choices alone; no PCRE2 replacement campaign. Rust Git engines and Cargo/gitoxide migration are out of scope. Turso stays contained within Manganese; fleet SQLite replacement is out of scope for now. Crabc remains separate. Run the four independent producer lanes alongside STUF-148. The [execution order](#foundation-work-queue) sets the next consumer for each and the order for shared qualification capacity.
- **Linux consumer qualification.** The November musl Cargo fetched a checksummed crate from a sparse HTTPS registry and a Git dependency through both its CLI and configured libgit2 transports with the signed Graviola libcurl from the combined Alpine image. All three worked offline afterward and rejected an unrelated issuer and wrong hostname before HTTP. With the HTTP settings removed, Cargo’s built-in libgit2 HTTPS transport called libssl’s SSL_connect on both the successful Git fetch and the two certificate rejections. The [owned libgit2 stream](https://github.com/laputa-systems/libgit2/pull/1) and [certificate verifier](https://github.com/laputa-systems/stuff/pull/223) fetched an exact ref from a private Git peer on x86-64 musl. Its callback received the expected hostname and exact DER leaf. Unknown issuers, hostname mismatches and an explicit rejection of a trusted certificate stopped before HTTP. An explicit callback override of the hostname mismatch fetched the same ref. The shipped November x86-64 musl Cargo embeds libgit2 1.9.6. Its `git_libgit2_features()` returns `0x63f`, with HTTPS and SSH enabled and both NTLM and Negotiate disabled. Match that binary when selecting the replacement’s features. Its default HTTPS configuration also selects the SHA-256 implementation for Git objects. The [libgit2 hash adapter](https://github.com/laputa-systems/libgit2/pull/2) and [streaming Graviola producer](https://github.com/laputa-systems/stuff/pull/222) matched Git’s SHA-256 object ID for a 262,160-byte blob hashed in chunks after resetting the context. The combined x86-64 musl library selected Graviola for HTTPS and SHA-256, preserved collision-detecting SHA-1, and matched Git’s object ID through the public `git_odb_hashfile` API. It also rejected an interrupted ref advertisement. This object API test used the experimental ABI. Build Cargo with the standard ABI. The September Rustls archive and November SSH archive failed to link together because both supplied different Rust unwind runtimes. A C client and a Rust client both linked the two November archives and initialized both Graviola providers. With all four Rustls patches, a November Rust executable also streamed the known SHA-256 digest for `abc` and initialized both providers. Its only direct ELF dependencies were musl and libgcc_s. Install the Graviola hash declarations alongside the Rustls header as in [Stuff #222](https://github.com/laputa-systems/stuff/pull/222). The [component packaging check](https://github.com/laputa-systems/stuff/pull/224) rejects the previous Cargo, which reports Graviola libcurl while directly linking libssl and libcrypto. The standard-ABI x86-64 musl build passed the Git HTTPS certificate checks and fetched over SSH using encrypted and unencrypted Ed25519 keys from files and memory. Wrong keys and invalid passphrases failed. Run the same transports through the release Cargo before repinning consumers. The Asterinas GNU Cargo LibreSSL baseline fetched over SSH with a pinned Ed25519 host key and agent authentication, negotiated Curve25519 and ChaCha20-Poly1305, and rejected both a changed host key and an unauthorized client key. Use the [owned libssh2 fork](https://github.com/laputa-systems/libssh2) to qualify the same transport before repinning Cargo. The musl Rustup 1.29.1 candidate installed a complete minimal nightly on native x86-64; the installed compiler and Cargo checked an offline crate. On ARM64 under QEMU, the candidate also installed rustc, Cargo and rust-std and checked an offline crate with an explicitly emulated compiler. The downloaded stock Cargo still reports OpenSSL. The separate GNU Rustup 1.29.3 candidate preserved Asterinas’s toolchain state and rejected wrong issuers, hostnames and manifest checksums. Its bootstrap and explicitly selected curl and native-TLS modes remain open. GNU Wget 1.25.0 built with the Graviola libcurl and passed private-CA and positive and negative public-key pin tests on native x86-64. The [Wget candidate](https://github.com/laputa-systems/wget/pull/1) accepted the private CA directory and rejected the wrong issuer and hostname. On x86-64 Linux the updated candidate resumed the FTPS control session on the data connection and transferred the payload. Replacing the CA file between connections stopped the transfer with certificate exit code 5. A server requiring client authentication accepted the configured certificate and rejected a client without one. Package the coordinated Wget and curl changes before replacing the image package.
- On native x86-64 the [Graviola APK binary](https://github.com/laputa-systems/apk-tools/pull/2) verified fleet-signed RSA, P-256 and P-384 packages plus Alpine’s original v3.12 RSA/SHA-1 fixture. Fleet and stock APK each verified Graviola signatures for all three key types. With the [Graviola key generator](https://github.com/laputa-systems/stuff/pull/219), the released September x86-64 builder signed a package and index, installed the package offline into an empty root and read back its contents. The ARM64 key generator and the November builder’s ARM64 APK also passed the signed package and index installation under QEMU, including payload readback and rejection with an empty trust directory. The [Graviola APK candidate](https://github.com/laputa-systems/apk-tools/pull/2) and released ARM64 APK each signed RSA, P-256 and P-384 packages and indexes under emulation. Each implementation installed all three packages signed by the other and rejected an unrelated key. The combined key-generator and libcurl changes also produced a complete local x86-64 Alpine image. Its four APKs and signed index verified with the generated key and failed with an empty keyring. The installed libcurl reported Graviola. The ARM64 image and native ARM64 execution remain open. The existing APK accepts P-521 signatures. The [Graviola P-521 scalar implementation](https://github.com/laputa-systems/graviola/pull/13) passed five cases on native x86-64 and emulated ARM64, including the RFC 6979 nonce vector. Point arithmetic derived the real APK fixture’s SPKI on native x86-64 and emulated ARM64. The deterministic P-521/SHA-512 signer matched the RFC 6979 signature and its APK-fixture signature passed independent verification. The public P-521 signing and verification API passed the stock APK signature, wrong-key and tampering tests and RFC 6979 SHA-256 and SHA-512 vectors on native x86-64 and emulated ARM64. The final scalar encoding guard passed on x86-64. The [Gluon Meson fix](https://github.com/laputa-systems/gluon/pull/80) links archives produced by custom targets and tracks them as Ninja prerequisites. The Gluon-built x86-64 APK passed all 27 unit tests, signed a P-521 package and index, installed the payload offline, and rejected wrong keys and unsigned input. The upstream-Meson ARM64 cross-build exchanged signed packages and indexes with x86-64 under QEMU. Stock OpenSSL APK accepts a compressed P-521 public point when the signing key uses the same serialization. The Graviola candidate rejects that pair. Preserve its APK key identifier and verify the compressed pair before rollout. For Cargo SSH, the shipped September x86-64 binary embeds libssh2 1.11.1_DEV with Curve25519, ECDSA including P-521, Ed25519 and RSA. The [Rust SSH bindings candidate](https://github.com/laputa-systems/ssh2-rs/commit/a28a636341453f76fec15439a3fd4af887998899) negotiated Curve25519 and Graviola ChaCha20-Poly1305 on GNU Linux, authenticated through an agent, checked a hashed host entry and executed a command. Changed host and unauthorized agent keys failed. Qualify the other shipped algorithms, file credentials and Cargo’s own Git fetch before replacing its backend. [CMake #151](https://github.com/laputa-systems/cmake-build/pull/151) and [Python-build #35](https://github.com/laputa-systems/python-build/pull/35) pin the owned fork. The Python RTLS change pins its provider and passed the notice checks. The separate production hashing extension still used RustCrypto. [Python-build #36](https://github.com/laputa-systems/python-build/pull/36) routes SHA-1 and SHA-256/384/512 digests through Graviola, including SHA-2 HMAC and PBKDF2-HMAC. On x86-64 musl the candidate passed 72 SHA-2 digest cases and 90 SHA-2 PBKDF2 cases. Installed in the shipped CPython 3.15.1 interpreter, it passed the upstream hashlib and hmac suites (240 tests, 13 skips) and three create/destroy cycles with two concurrent subinterpreters. The combined notice collector lists both RTLS and hashing under the pinned Graviola revision. [Graviola #9](https://github.com/laputa-systems/graviola/pull/9) and [Python #37](https://github.com/laputa-systems/python-build/pull/37) extend digest coverage to SHA-224, SHA-512/224 and SHA-512/256. The installed x86-64 candidate matched 36 reference cases and passed the same two Python suites. The follow-up on #37 also routes SHA-1 and every exposed SHA-2 HMAC and PBKDF2 variant through the fork. On x86-64 musl, 42 keyed inputs and 504 derivations matched the shipped implementation. Scrypt retains a transitive RustCrypto SHA-2 dependency. [Graviola #11](https://github.com/laputa-systems/graviola/pull/11) supplies four fixed-output SHA-3 contexts and their HMACs. [Python #38](https://github.com/laputa-systems/python-build/pull/38) uses them for HMAC and PBKDF2. All 96 HMAC and 216 PBKDF2 cases matched the shipped x86-64 interpreter. The cross-built ARM64 extension matched the locked ARM interpreter under QEMU, including independent HMAC copies. [Python #40](https://github.com/laputa-systems/python-build/pull/40) routes the four native fixed-output `_sha3` types through Graviola. Native x86-64 passed the hashlib and hmac suites. With release linkage its provider depended only on musl libc and the relocated module loaded it via `$ORIGIN`. ARM64 under QEMU also loaded its relocated sibling and matched the released interpreter. Full packaging and native ARM64 and macOS qualification remain open. [Graviola #14](https://github.com/laputa-systems/graviola/pull/14) adds incremental SHAKE readers for the next Python change; the SHAKE128 and SHAKE256 clone and multi-block vectors passed on x86-64 musl. [Python #41](https://github.com/laputa-systems/python-build/pull/41) moves both native SHAKE types to that fork. The relocated interpreter matched the released SHAKE outputs on x86-64 and ARM64 under QEMU, and the module and provider contained no HACL SHA-3 implementation symbols. Full packaging remains open. The RTLS extension in #35 accepted the renewed legacy RSA/SHA-1 root by file and hashed CA directory, rejected its corrupted signature, and rejected a SHA-1-signed leaf. Its expired original fixture reached expiration validation. Shared curl [Stuff #220](https://github.com/laputa-systems/stuff/pull/220) verified private CA directory behavior against a Graviola TLS peer. Rustup [Stuff #221](https://github.com/laputa-systems/stuff/pull/221) selected the verified x86-64 fork revision. Native ARM64, full packaging and assembled image qualification remain open. The released x86-64 curl 8.23.0 accepts private CA directories containing PEM or DER with arbitrary filenames, including a valid certificate named like a hashed CRL. A malformed PEM alongside a valid root was tolerated. An empty directory failed verification with curl error 60. Native x86-64 curl and Git HTTPS with the Graviola candidate passed the public and private trust checks, including rejection of an untrusted peer and a CRL-only trust directory. The producer scripts subsequently rebuilt the pinned rustls-ffi archive and relinked curl on x86-64 musl. That binary fetched a trusted HTTPS response and rejected an unknown issuer and a hostname mismatch. The offline verification script passed with curl and Git loading the newly linked library. On x86-64 the complete Alpine target exported locally. APK verified the signed package in the assembled image, the installed libcurl matched the producer byte for byte, and Git and curl passed the private and public TLS checks. Under QEMU, cross-built ARM64 curl fetched the signed fixture and the packaged ARM64 Git HTTPS helper fetched its exact Git ref using the same Graviola libcurl. Both rejected an unknown issuer and a wrong hostname. The released mbedTLS curl rejected a mismatched public-key pin with exit 90. The candidate Rustls curl accepted that peer, including on a second transfer after the pin changed. [Owned curl #3](https://github.com/laputa-systems/curl/pull/3) restored hash and file pins and separate origin and proxy checks through Graviola. In the rebuilt native x86-64 Alpine root the packaged curl and Git accepted the matching pin and rejected the mismatch. ARM64 curl and packaged Git enforced those pins under QEMU using the newly linked ARM64 library. The combined key-generator and repaired curl image also rebuilt on x86-64 and verified all four signed APKs and their index. Native ARM64 image qualification remains open.
- **Big-pile-of-zig.** [PR #2](https://github.com/joshuarli/big-pile-of-zig/pull/2) replaced the ordinary OpenSSL CLI peer with Rustls and passed TLS 1.2 qualification. [PR #3](https://github.com/joshuarli/big-pile-of-zig/pull/3) merged at `1fd7f52e` after both native Linux suites passed with owned Rustls Python. [PR #4](https://github.com/joshuarli/big-pile-of-zig/pull/4) switched the OpenSSH peer to LibreSSL and merged after both native Linux checks passed. [PR #5](https://github.com/joshuarli/big-pile-of-zig/pull/5) removed OpenSSL from the standalone peer image layers and merged at `427c1219` after both native Linux suites passed. [PR #6](https://github.com/joshuarli/big-pile-of-zig/pull/6) switches ordinary Linux qualification to the fleet Alpine base and owned SSH client with the same LibreSSL server. Native x86-64 generated and loaded an Ed25519 host key. Both hosted native suites and lint passed. PR #6 merged at `2d10245a`. The [Graviola AES-GCM adapter](https://github.com/laputa-systems/graviola/pull/16) and [OpenSSH consumer patch](https://github.com/laputa-systems/ssh-build/pull/30) matched OpenSSH 10.2p1 on both AES key sizes, packet AAD and IV continuation. Both implementations read each other’s encrypted Ed25519 key files. The remaining crypto paths and a complete SSH connection still need qualification.
- **Tansu.** [PR #52](https://github.com/joshuarli/tansu/pull/52) at `36aea0bc3` verifies SQLite archives with owned Python and uses a committed loopback certificate in the Chromium auth test. Local checks passed for valid and invalid archives, the auth and note-switching browser cases, and TypeScript. Hosted lint and the full check, including Chromium and WebKit, passed on that head. The PR merged at `2efb5484`.
- **XSH.** [PR #31](https://github.com/laputa-systems/xsh/pull/31) merged at `acf4b02a` after hosted lint and privileged Linux tests passed with the Rustls curl and wget peer. The replacement test image uses the [Gluon release](https://github.com/laputa-systems/gluon/actions/runs/46758940268) to build kmod 34.2 and uses AWS-LC for kmod and tcpdump 4.99.6. The final image decoded a packet, listed modules, read a signed module’s signer and hash, and loaded owned Rustls Python on native x86-64 and emulated ARM64. Across 732 and 735 distinct ELF files respectively, Git’s compile options held the only OpenSSL banner. The registry now serves the verified two-platform index `6b40cda9e3fe`. [PR #37](https://github.com/laputa-systems/xsh/pull/37) pins that index and the matching Dockerfile. The hosted run passed 15,500 tests and failed six. Five require util-linux 2.42.4. The sixth exposed an executable-name mismatch in the `nohup df --help` comparison. The fix at `8fbcbb92` passed that comparison and a focused PATH regression on native Linux. All five version tests passed on x86-64 against the five util-linux 2.42.4 tools built from the upstream source release. The registry now serves the replacement at `xsh/test:test-10a040d540f9`, index `8adf5e3ff2ff`. The public tag, digest and both platform manifests and configurations matched. PR #37 merged at `4f2e72b1` after hosted lint and the full privileged Linux suite passed. The suite reported 15,507 passes, zero failures and 229 skips.
- **XSH kmod provider.** Replace AWS-LC in the kmod 34.2 signature metadata reader. Preserve its five `modinfo` fields for legacy and PKCS#7 signatures. Its released reader accepts an indefinite-length BER outer sequence and trailing bytes, selects the first signer, uses the last issuer attribute if there is no common name, and prints unknown digest OIDs in dotted form. Truncated PKCS#7 omits the signature fields. On x86-64, [XSH #45](https://github.com/laputa-systems/xsh/pull/45) matched the released modinfo and shared library on 14 fixtures and all 898 OID display names. Its transitive runtime dependencies are musl, zstd, xz and zlib. Qualify the full image and native ARM64 before rolling it out.
- **Graviola.** [PR #6](https://github.com/laputa-systems/graviola/pull/6) makes OpenSSL a dependency of the explicit benchmark comparison feature. The default graph omits it on macOS and both musl targets. Workspace tests, lint and compilation of the opt-in benchmarks passed locally. Hosted lint and both Linux test jobs passed. The PR merged at `f026b945`.
- **Musl image.** [Stuff PR #208](https://github.com/laputa-systems/stuff/pull/208) removes the explicit OpenSSL CLI and replaces Alpine Python with owned Rustls CPython. Its package layer passed verified HTTPS and ELF-verifier startup on native ARM64 and x86-64. The PR merged at `d5da3139`.
- **Alpine packages.** [Stuff PR #209](https://github.com/laputa-systems/stuff/pull/209) merged at `bd4e7c4a`. The image uses the [apk-tools signing fix](https://github.com/laputa-systems/apk-tools/issues/1), mbedTLS libcurl, GnuTLS Wget and GNU coreutils' digest implementations. Native x86-64 and ARM64 each rejected an untrusted key, restored the deleted SHA-512 utility offline, installed a signed Alpine package over HTTPS, and fetched Git over HTTPS. Both full builders compiled, verified and ran a static `srv` from `04543c177d63`.
- **Shared Alpine base.** The registry serves `oci.17166969.xyz/fleet/alpine:3.24.2-be2c6347` at index `sha256:18e8d8bac0133eb0e38c6c29bf0ec278fab454b3af55de7326ef5b7afbddb793`. Both platform layers came from the released musl builder’s Alpine stage. Native x86-64 and emulated ARM64 installed signed packages and fetched Git over HTTPS with mbedTLS curl and no OpenSSL packages. The public index, manifests and configurations match the qualified layout.
- **Rustup.** [Stuff PR #210](https://github.com/laputa-systems/stuff/pull/210) merged at `200c1d38`. Rustup 1.29.1 now uses Rustls, installs all proxies from the rebuilt binary, and disables self-update. Native x86-64 and ARM64 each downloaded a fresh target and compiled for it.
- **Cargo and builder publication.** [Stuff PR #211](https://github.com/laputa-systems/stuff/pull/211) merged at `c4cb74cd`. Both architectures passed registry and Git HTTPS, TLS trust and SSH host-key checks, and built, verified and ran `srv`, `tm` and `fdu`. The rebuilt Cargo uses mbedTLS libcurl and AWS-LC. An ELF scan found one OpenSSL version literal in Git's compile-time build options. Git loaded PCRE2, zlib and musl; its HTTP helper loaded mbedTLS libcurl. GHCR's `nightly-2026-11-09` now resolves to the index in [the policy lock](../fleet/policy/musl-toolchain.toml). The registry served the qualified x86-64 manifest `e4ae0b7e` and ARM64 manifest `4be28bca` under both the versioned candidate tag and the shared tag. The previous index is `sha256:8a372c6a873b7613987fecc1102f68fb16f4fc4e607432adad924dc1506eae54`. The pin-refresh check reports Alpine 3.24.4 for both the previous and updated lock. The qualified image uses 3.24.2.
- [Tansu #53](https://github.com/joshuarli/tansu/pull/53) migrated both Linux Rust builders. The check image compiled SQLite and a Rust proc macro, verified crate registry HTTPS and ran fleet jaq. Hosted check and lint passed, and the PR merged at `434851fa`. Its separate Playwright image includes Ubuntu’s OpenSSL 3.0.13 runtime. Both MiniBrowser executables and both WebKit engine libraries directly require libcrypto.so.3. The WPE engine includes the OpenSSL RSA-OAEP implementation. The [public r2388 roll](https://github.com/microsoft/playwright/pull/43866) points to browser-build commit `7dbb25ce`, inaccessible with the available credentials. The public WebKit source pin predicts different GTK and WPE library versions. The owner approved retaining this pinned WebKit build. Chromium’s inspected executable does not list either OpenSSL shared library. [Tansu #54](https://github.com/joshuarli/tansu/pull/54) merged at `0853a4b2`. The owned musl Node uses a Rolldown loader that checks the running process before consulting Noble’s ldd. A private musl libgcc supplies the LightningCSS addon. A frozen pnpm install and full Vite build passed. Hosted lint and all Chromium, WebKit and Loupe checks passed on the merged head. The [NAPI generator fix](https://github.com/laputa-systems/napi-rs/issues/1) and [Rolldown binding change](https://github.com/laputa-systems/rolldown/issues/1) are recorded in the owned forks.
- [Nanoshop #1](https://github.com/joshuarli/nanoshop/pull/1) rebuilt the native storefront with fleet Alpine and the deployment’s existing owned Node 26.14.0. With an isolated fixture database the normal read-only container served its health endpoint and storefront. Hosted browser tests passed, but Stats and integration gates are red. The default branch already fails the Stats checkout and portability checks. One Linux PR run and the default branch had the identical set of 81 failing tests. The duplicate added one Cloudflare test that also failed on the default branch’s macOS job. Keep the PR open for baseline repairs.
- **Existing builder consumers.** All eight direct users found across 99 checkouts now pin the published index. [Git-build #19](https://github.com/laputa-systems/git-build/pull/19) also removed its stock Rustup and Cargo bootstrap. Native x86-64 built and verified the static Git archive and cloned a repository. The [Git release gate](https://github.com/laputa-systems/git-build/actions/runs/46756565496) passed physical copy-on-write checks on both native Linux targets and macOS. All seven release workflow pin updates merged after their hosted checks passed. The digest was verified on each default branch. [slsk #15](https://github.com/joshuarli/slsk/pull/15) · [ast-grep #6](https://github.com/laputa-systems/ast-grep/pull/6) · [fd #29](https://github.com/laputa-systems/fd/pull/29) · [Gluon #77](https://github.com/laputa-systems/gluon/pull/77) · [jaq #22](https://github.com/laputa-systems/jaq/pull/22) · [rage #14](https://github.com/laputa-systems/rage/pull/14) · [rg #20](https://github.com/laputa-systems/rg/pull/20).
- **Owned tools image.** The registry serves `owned-tools:v7` at the [fleet image digest](../fleet/policy/owned-tools-image.toml). The tag, index, and both Linux platform manifests and configurations were fetched and verified. The publication preserved the prior 12 repositories, 38 tags and 100,474 blobs. It adds the Git and Gluon releases that passed all three native release jobs.
- **Laputa.** [PR #7](https://github.com/laputa-systems/laputa/pull/7) uses PyNaCl to sign offline updates and supplies the installed mirror’s ETag on replacement. On native x86-64 the five-boot installed-image test accepted generations 1 and 2, accepted a repeated generation, and rejected both tampering and rollback.
- **Discover.** [PR #53](https://github.com/joshuarli/discover/pull/53) uses Python to generate and hash local profiling credentials. Local positive and failure checks passed. The workflow now takes pnpm 12.20.0 from the package manifest. Hosted lint passed and the PR merged at `8f7b29df`.
- **Bctl.** [PR #8](https://github.com/joshuarli/bctl/pull/8) replaced the WebMCP fixture’s certificate generator with GnuTLS certtool. The owned Rustls Python server accepted the fixture CA for both IP addresses and rejected a different CA. The default Linux guest build still installs OpenSSL development headers. A candidate built the guest kernel without those headers. The argp library failed to compile because Gluon left literal Meson directives in its header. [Gluon #79](https://github.com/laputa-systems/gluon/pull/79) fixes the generator. The original argp built and installed with the candidate. The full rootfs and krun-init then passed the Linux purity check (12 entries plus krun-init). Gluon released the fix at `release-c1e2f8a9a2ddee776e41b3e2e308a8b1b61f54c0`. [Bctl #9](https://github.com/joshuarli/bctl/pull/9) merged at `4ae4d9e1`. The normal x86-64 guest build produced both compressed ext4 images, and each passed zstd verification. The builder tools also ran on emulated ARM64. Guest boot and a full ARM64 guest build remain unverified.
- **CTrs.** [PR #27](https://github.com/joshuarli/ctrs/pull/27) merged after the GnuTLS certificate fixtures matched Docker CLI 29.10.0 across 26 client TLS cases. The replacement kernel builder compiled Linux 7.3.7 on x86-64 with LLVM and no OpenSSL packages. The kernel booted under KVM with 4 KiB pages and exposed its BTF data. Both ARM64 kernels booted under QEMU, reported their configured page sizes (4 KiB and 16 KiB), and exposed BTF. [PR #29](https://github.com/joshuarli/ctrs/pull/29) merged at `bb3291c1` after all ten hosted checks passed.
- **CMake-build.** [PR #147](https://github.com/laputa-systems/cmake-build/pull/147) removes two OpenSSL CLI archives from sealed qualification. The released CMake passed all 11 loopback HTTPS cases on native x86-64 and emulated ARM64. The separate sealed x86-64 run rebuilt Rustls and the cmcurl client and passed all nine TLS cases. Hosted controller and lint passed, and the PR merged at `a0952ad1`. [PR #148](https://github.com/laputa-systems/cmake-build/pull/148) reduces the bootstrap lock from 32 APKs to eight on each Linux architecture. Its native sealed run passed all nine TLS cases with fleet CMake and Rustls Python. The copied Python and Make ran on the Debian reference image, and emulated ARM64 configured a CMake project offline. The sealed controller passed all 363 cases at `23bdb816`. Hosted controller and lint passed, and PR #148 merged at `1db80160`. Both Linux hosts now consume the fleet Cargo components. The remaining Darwin distribution Cargo reports OpenSSL 3.6.3 alongside system libcurl.
- **Smolith.** [PR #40](https://github.com/laputa-systems/smolith/pull/40) removed the obsolete OpenSSL CLI pin from the HTTP benchmark and restored nginx startup. An uncached Alpine install served a proxied loopback request on native x86-64. All hosted checks passed. [PR #41](https://github.com/laputa-systems/smolith/pull/41) merged with all ten checks green. Its AWS-LC nginx preserved the worker account and served the challenge proxy on native Linux. [PR #42](https://github.com/laputa-systems/smolith/pull/42) uses fleet Alpine and Rustls Rustup. The native x86-64 box retained all six requested components and passed the proxy test. All ten hosted checks passed and PR #42 merged at `7a251502`. [PR #43](https://github.com/laputa-systems/smolith/pull/43) consumes the published September builder. Native x86-64 and emulated ARM64 retained all six Rust components, fetched registry and Git dependencies, ran the consumer offline and proxied the challenge request. All ten hosted checks passed. PR #43 merged at `fd8ef5e1`. Its nginx build enables HTTPS, HTTP/2, HTTP/3 and secure links. Preserve these capabilities when replacing AWS-LC. Smolith’s two published HTTP clients take rustls-graviola from crates.io. The fleet registry mirrors that package and Graviola but has no native entry for either. Smolith publishes the same clients to both registries. Qualify the owned provider in a packaged external consumer before updating those clients. The upstream [Rustls libssl adapter](https://github.com/rustls/rustls-openssl-compat/blob/08199df5514cacbc5e4281029ed9832e8dd65b08/README.md) still requires libcrypto, so swapping the TLS library alone leaves the image migration incomplete.
- **September Cargo.** The dated musl builder rebuilt Cargo at the distribution commit `7941be6fb` with mbedTLS curl and AWS-LC. Native x86-64 fetched a registry crate and a Git HTTPS dependency, then compiled and ran the consumer offline. [Stuff #214](https://github.com/laputa-systems/stuff/pull/214) keeps the default nightly unchanged. An x86-64 Cargo component with a private runtime installed through the Rust component installer and passed CMake’s Graviola dependency check against its vendored sources with the network disabled. [Stuff #217](https://github.com/laputa-systems/stuff/pull/217) merged at `a75cf430`. Its packager produced byte-identical archives in two native x86-64 runs and rejected a mismatched Cargo revision. With the new 10,502,644-byte component, CMake vendored Rustls and passed the host dependency checks for both Linux target graphs. All 39 selected input and native TLS tests passed. [Stuff #218](https://github.com/laputa-systems/stuff/pull/218) merged at `ff152692` and permits AWS-LC APKs in an explicitly declared stable community repository. The public x86-64 component at `fleet/cargo:nightly-2026-09-15-x86_64-unknown-linux-musl` matched the tested archive byte for byte. [CMake-build #149](https://github.com/laputa-systems/cmake-build/pull/149) merged at `3b7fe99b` after all 364 controller cases and lint passed. Emulated ARM64 also fetched both dependencies and built and ran the consumer offline. Stuff #214 merged at `a05166b6`. The public September musl-toolchain index is `sha256:722f95f1b66c1edaf97e7213ef14fb9049cdd31db0cbe1714efcf7de2e1f3d9f`. The public ARM64 component matched the qualified 9,535,392-byte archive. [CMake-build #150](https://github.com/laputa-systems/cmake-build/pull/150) merged at `d433f92a` after all 364 controller cases and lint passed. The installed ARM64 Cargo passed the controller’s offline Graviola check in the sealed builder under emulation. Run the capped Threadripper BuildKit jobs serially. Overlapping builds exceeded the 4 GiB cgroup limit.
- **Additional Linux builders.** [Ish #62](https://github.com/joshuarli/ish/pull/62) merged at `777ac4a4` with both native musl jobs, macOS, lint and the Lean verification green. It uses owned Rustls Python, Cargo and Rustup. [Kache #201](https://github.com/joshuarli/kache/pull/201) replaces its stock Cargo and Rustup. Its native x86-64 image retained GCC, libclang, Ninja, Meson and both musl targets. Kache merged at `82902c08` after 17 hosted checks passed. [Pytest-parallel #51](https://github.com/joshuarli/pytest-parallel/pull/51) merged at `e978e892`. All 212 tests passed separately in serial, forkserver and spawn modes with owned Python. [Play #33](https://github.com/joshuarli/play/pull/33) compiled and ran a nonroot HarfBuzz and VA-API consumer with the replacement image on native x86-64. Both Linux jobs, both Mac jobs and lint passed. It merged at `36953e0a`.
- **Fleet policy.** [Stuff #215](https://github.com/laputa-systems/stuff/pull/215) preserves the fleet Alpine repository when repairing a stale pin. It also removes the rule requiring the retired CMake OpenSSL archives. Both regression cases failed on the prior policy. All 65 musl policy tests passed with the change, and the rule reported no findings on merged CMake #148. Stuff #215 merged at `45f9bf74`. [Stuff #216](https://github.com/laputa-systems/stuff/pull/216) recognizes a complete Rustup copy from the exact locked fleet image. It cleared the false rust-src finding on Ish and Kache and retained it on partial copies. It merged at `668d549d` after 52 focused tests and all eight applicable hosted checks passed.
- [Crabc #13](https://github.com/joshuarli/crabc/pull/13) migrates the separate x86-64 CRT and allocator builder images. Both hosted checks passed. Three CRT cases and six allocator CMake evidence cases passed locally. The allocator runtime fixture exceeded the 1 GiB cap, then passed on the 4 GiB worker. PR #13 merged at `ef115e08`. The ordinary x86-64 core image has its own source lock and assembly path. [Crabc #14](https://github.com/joshuarli/crabc/pull/14) prepares the three ARM64 builder recipes. Their pinned owned-tools Python reports Rustls 0.23.46 with rustls-graviola 0.4.0. On the published fleet Alpine loader under QEMU it completed a TLS 1.3 exchange, rejected a mismatched hostname and matched the SHA-256 digest for `abc`. The pinned ARM64 Cargo directly links libssl and libcrypto supplied by AWS-LC. Rustup embeds AWS-LC separately. Both tools and the base image still need qualified Graviola replacements. The owner deferred native Crabc VM builds.
- [Tinyland #21](https://github.com/laputa-systems/tinyland/pull/21) passed the hosted test and all 280 runnable native Linux workspace tests. Strict offline Clippy and three headless WLCS cases passed on x86-64. The same three cases passed with the release adapter on emulated ARM64. PR #21 merged at `3515ad84`. The full WLCS suite was not run.
- [Asterinas #1](https://github.com/laputa-systems/asterinas/pull/1) removes OpenSSL from the boot padding generator and pjdfstest filename helpers. The AES-CTR output matched byte for byte at zero, one and 1,048,576 bytes and both pinned filename generators passed. PR #1 merged at `9ebc7b1b` without a full guest boot. In [PR #2](https://github.com/laputa-systems/asterinas/pull/2), GNU x86-64 cargo-udeps passed registry, Git HTTPS and authenticated SSH checks with static LibreSSL, including rejection of an invalid CA and a mismatched SSH host key. The tool rebuilt with the Ubuntu OpenSSL headers removed. PR #2 merged at `2a21efdc`. [PR #3](https://github.com/laputa-systems/asterinas/pull/3) merged at `ffd3bd43`. On native GNU x86-64, the rebuilt nightly Cargo fetched registry and Git dependencies over HTTPS, accepted authenticated Git SSH and rejected the wrong SSH host key. All three rustup transports rejected an untrusted certificate. The toolchain, versions, components and targets matched the originals. An explicit rustup self-update can reinstall the upstream binary. The full OSDK image, ARM64 and externally pinned CI image still need qualification. Both Docker and Nix build edk2-stable202508 firmware. The regular OVMF hash driver and Microvm iSCSI authentication select OpenSSL-backed hashing in the pinned source. A replacement must preserve both, including the Nix network configuration. The edk2 mbedTLS PEI and DXE libraries still call OpenSSL for SM3, and the PEI variant lacks the original ParallelHash implementation. Qualify the narrower Hash2 driver change first for SHA-256, SHA-384 and SHA-512. The image’s Ubuntu curl also loads OpenSSL. Its GnuTLS flavor still reaches OpenSSL through SSH and through LDAP’s Cyrus SASL dependency. Qualify a dpkg-owned SASL replacement with the installed plugins before switching curl.
- The pre-existing Stuff archive branch `archive/stuff-2026-11-30` is outside this migration. Earlier roadmap status is available at `12f195cfd15`.

## Charter

Read [fleet operations](fleet.md) and [fleet design](fleet-design.md) before fleet work. Sync first and preserve canonical checkouts and user data. Use each repository's current instructions, existing checks and tiered setup. Record local and hosted evidence separately. Do not treat unavailable runners or declarations as passing runtime proof. [TODO.md](../TODO.md) owns deferred tickets.

## Sequence

| ID | Campaign | Owned files | Prerequisites | Acceptance command or evidence |
| --- | --- | --- | --- | --- |
| CI1 | CI optimization | `repomod/ci.py`, `repomod/cmd/ci.py`, `tools/ci_report.py`, `fleet/ci/v1/` | None | `uv run repomod ci rank --json` ranks every catalogued repository from saved data offline. `repomod ci snapshot` writes public-repository aggregates whose `git diff` shows fleet progress |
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
| UP1 | Upgrade planning | `fleet/upgrades.toml`, `repomod/upgrades/manifest.py`, `repomod/cmd/upgrades.py` | None | `uv run repomod upgrades validate` exits 0 on the seed and rejects each malformed-manifest fixture with a located diagnostic |
| UP2 | Upgrade planning | `repomod/dependencies/adapters/`, `repomod/dependencies/snapshot.py`, `fleet/dependencies/` | None (parallel with UP1) | `make repomod-test`; a fresh `uv run repomod deps snapshot` records owned-lock provider edges and lists each catalog repository without inventory as a coverage gap |
| UP3 | Upgrade planning | `repomod/upgrades/graph.py`, `repomod/upgrades/plan.py` | UP1, UP2 | `upgrades graph --json` and `upgrades plan --json` produce byte-identical output on repeated offline runs; the chain, diamond, cycle and condition fixtures pass |
| UP4 | Upgrade planning | `repomod/upgrades/baseline.py`, `.agents/skills/fleet-green/SKILL.md` | UP3 | `upgrades plan --baseline` marks a pending, missing or current-tip-failed prerequisite as blocked and leaves independent actions eligible |
| UP5 | Upgrade planning | `repomod/upgrades/evidence.py`, `repomod/github.py`, `repomod/cmd/fix.py` | UP3 | `upgrades check` rejects stale, wrong-artifact and PATH-only evidence; `fix --no-auto-merge` opens a PR with auto-merge off |
| UP6 | Upgrade planning | `.agents/skills/upgrade-the-world/SKILL.md`, `docs/upgrades.md`, `docs/fleet.md`, `AGENTS.md` topic map | UP4, UP5 | Every command in the skill and doc runs as written from the repository root |
| UP7 | Upgrade planning | `fleet/upgrades.toml` seed, read-only plan run | UP1–UP6 | Every in-scope catalog entry is covered, held or unresolved; the real plan's waves, cycles and blockers are recorded in the closing commit body and in `docs/upgrades.md` |
| V1 | Fleet verification | Selected repository's tests, benchmarks, typing and cleanup | Inspect current source and applicable evidence; use its supported runner | Repository's Change test, named benchmark, configured type checker and cleanup probe below |
| F4 | Dependency friction | `repomod/`, `fleet/`, producer and consumer release inputs | Inventory each release hand-off; preserve registry holds | One documented release command reaches consumer lockfiles; `uv run repomod lint --include-private --rule audit-upgrades` |
| STUF-89 | Owned-tool maintenance | `fleet/policy/owned-tools.toml`, affected owned tools and [TODO.md](../TODO.md) | Recheck pending PRs and each source checkout | `uv run repomod tools coverage` has no ordinary gaps; built help tests pass |
| A1 | Release archives | Producer release definitions and consumer installer pins | Consumers accept tar.xz before producers switch; verify held checkouts and current release state | `uv run repomod lint --rule release-archive-format --rule binary-release-standard`; verify downloaded archive and checksums per release |
| NM | Native host | `crates/stuff-worker/native/`, `deploy/native/` | Stats native parity (Stats roadmap NS); independent observer evidence | Per-stage acceptance in the campaign below |
| STUF-104 | Stuff primary | `deploy/native/`, `crates/stuff-worker/` | Native host serving | Complete the live acceptance in [TODO.md](../TODO.md) |
| F5 | Dependency friction | usr sync, affected macOS fixtures | Identify supported pinned tools and fixture dependencies | macOS component slices record coverage and mutation; PLAY-55 closes |
| F6 | Dependency friction | Affected repository workflows | Inspect each job's actual runner needs and hosted access | Verify runner choice per workflow and compare standard-job queue times |
| PL2 | Platform floor | Affected repositories' `pyproject.toml`, `.npmrc` or `pnpm-workspace.yaml`, OCI build platform lists | PL1 | `platform-support` reports no unrestricted resolution or excluded OCI platform; each repository's tests pass |
| PL3 | Platform floor | Workflow and release matrices, `fleet/policy/musl-toolchain.toml`, build repositories' target and CPU-floor flags | PL1 | `platform-support` reports no excluded runner, target or glibc triple; `uv run repomod lint --rule release-archive-format --rule binary-release-standard` stays clean |
| PL4 | Platform floor | Per-repository source trimming, one repository per slice | PL1 | That repository's `platform-support` findings are zero and its CI passes on `ubuntu-26.04`, `ubuntu-26.04-arm` and `xcode-27` |
| PL5 | Platform floor | `crates/mypypi/`, `crates/mynpm/`, `crates/myoci/` acquisition filters | PL1 | Each registry's acquisition rejects excluded wheel tags, npm platform packages and OCI platforms, with a regression test per ecosystem; publication parity holds |
| PL6 | Platform floor | Committed trees fleet-wide | PL1 | `platform-support` reports no committed symlink, case collision, exfat-invalid name or executable-bit-only script invocation |
| PL7 | Platform floor | `laputa-systems/buildlib` `bootstrap/`, each consumer's vendored `bootstrap/python.lock`, `~/usr` `tools/sync/installer.py` | buildlib release | buildlib's shim runs only python-build's musl CPython: the glibc uv and upstream CPython fallback for hosts without musl 1.2.5 and the `uv` entries in every `python.lock` are gone, and the fleet's vendored shims match buildlib's release |

## Fleet release of 2026-11-28

Use the [fleet-release skill](../.agents/skills/fleet-release/SKILL.md) to resume. Stuff release `c994575c4924` passed all three targets and was installed through `~/usr`. Gluon was qualified in `usr`, Kbvm and Kache. CPython, LLVM and Node are approved in fleet policy after verifying the new archives through buildlib. Stuff and `usr` passed CI with the updated Node pin. The generated owned-tools image built and passed its smoke checks locally on Linux ARM64. [Stuff](https://github.com/laputa-systems/stuff/releases/tag/release-c994575c49248c7d1aaecea830c7d18f1ff8b9f9) · [CPython](https://github.com/laputa-systems/python-build/releases/tag/release-fdb098969e501918275485685ef4298b4c9fb8e3) · [LLVM](https://github.com/laputa-systems/llvm-prebuilt-musl/releases/tag/release-0f53cf4d70cd763315fac18edadff298453c0542) · [Node](https://github.com/laputa-systems/node-build/releases/tag/release-ff57bab5e5c90bf9012c4516b781b07c2d34b790)

- Verified 25 publications across 24 of the 26 selected repositories, including both Pi profiles. Seventeen `~/usr` install tasks completed with smoke checks: Stuff, diff-pretty, e, srv, fastermod, fz, View, Soulseek, Lz, Vault, Ish, Tm, Gluon, CPython, headless Pi, Bylaws and Img.
- Bylaws 0.7.0 is installed through `~/usr` after verifying its published archive. [Bylaws release](https://github.com/joshuarli/swift-bylaws/actions/runs/46227106669)
- Xsh `600f4b1ed563` fixes the signed device-number output found by the macOS release job. The exact high-bit device ID reproduced the bug locally and the fix passed 293 focused tests. Release revision `804bd06c969b` includes the fix, passed CI, and passed its Linux ARM64 release. macOS reported the expected device IDs and failed one test after writes to the shared `/dev/null` changed timestamps between samples. Linux x86-64 failed a timing-sensitive profiler comparison that passed on the prior x86-64 run and in default-branch CI. Both jobs are retrying at the same revision. `9fbe430f9b4a` also replaces the shared character device with a private pseudo-terminal. Continuous writes reproduced the macOS fixture failure before the change and the fixed case passed on macOS and pinned Linux ARM64. [Release retry](https://github.com/laputa-systems/xsh/actions/runs/46276492878) · [Device-number fix](https://github.com/laputa-systems/xsh/commit/600f4b1ed56337c6996b39cfe65b4a158f5c78e1) · [Fixture fix](https://github.com/laputa-systems/xsh/commit/9fbe430f9b4a85b7ebb23575e1597fb253ca48a4)
- Img `8bdde4e2ec0f` published after a same-revision retry of the x86-64 release job that hit its timeout during compilation. The revision includes the package fix that reads the buildlib pin from `bootstrap/python.lock`. The published checksums matched the GitHub artifact digests, `sh sync tools img --json` installed the exact macOS binary, and the release verifier passed linkage and lossless image identity checks. [Img release run](https://github.com/joshuarli/img/actions/runs/46266182699) · [Published assets](https://github.com/joshuarli/img/releases/tag/release-8bdde4e2ec0f1665e9abe0406aa77224060c07d5)
- Kache `274cd4812985` passed CI and published for all three targets. The published client and engine archives matched their checksums and reported `2.0.0-rc.2` in a macOS staging directory. The host sync Kache task repairs a missing or invalid installation and has no explicit targeted upgrade operation. [Kache release](https://github.com/joshuarli/kache/releases/tag/release-274cd48129859a47a5fabb5a9d8c23dca4e900ee)
- The new CPython and headless Pi 1.5.0 releases are installed through `~/usr`. The Pi install passed 33 local tests and the host PR checks. The refreshed Node pin serves CI. [CPython and Node host pins](https://github.com/joshuarli/usr/pull/57) · [Pi host pin](https://github.com/joshuarli/usr/pull/58)
- Three CPython consumers still need hosted qualification. Loc's full mutation check exceeds its budget on all three hosted targets. Toolbox's fresh macOS run passed locally and hosted jobs need account billing restored. FFmpeg's native mutation receipts need regeneration under FFB-9. [Loc](https://github.com/joshuarli/loc/pull/40) · [Toolbox](https://github.com/joshuarli/toolbox/pull/33) · [FFmpeg](https://github.com/laputa-systems/ffmpeg-build/pull/91)
- Chromium needs an eligible Apple Silicon runner with at least 80 GiB free after fetching inputs. CHB-38 records the failed preflight and repeat procedure. [Chromium release run](https://github.com/laputa-systems/chromium-build/actions/runs/46216129122)

## Campaign: CI optimization

### Goal and state

Cut fleet time-to-green before the fleet-wide upgrade run, without dropping coverage or required checks, and make progress measurable. The owner opened the campaign on 2026-11-30.

State before CI1:
- `make ci-report` (`tools/ci_report.py`) drives the owned github-actions-report collector through `node` from `~/repos/github-actions-report`. It writes an offline HTML report to `.work/ci-report`.
- There is no machine-readable ranking and no durable record. Later runs resume the saved date range and never add newer days; the saved data ends on 2026-11-23.
- Job records carry timestamps and runner labels but no steps.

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
- **Container jobs** mount the store into the container and pass `-e KACHE_CACHE_DIR`. See img's `.github/workflows/ci.yml` and `scripts/ci-check` after joshuarli/img#24.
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
| 1. Archive (FND1) | The [XSH codec candidate](https://github.com/laputa-systems/xsh/commit/b2a6e802c7c395aca73d61378e868624fb2c5916) passed its borrowed-stream, budget and error tests on x86-64 musl. An external Cargo consumer resolved the exact revision from the ctrs checkout. | [ctrs #30](https://github.com/joshuarli/ctrs/pull/30) passed private-engine import, upload and client copy for bzip2, xz and zstd without codec executables. Close release-size, platform and remaining error/cancellation checks. Then schedule Stuff and Kache separately under FND3, preserving each format and bootstrap contract. |
| 2. DNS (FND6) | The [owned Hickory fork](https://github.com/laputa-systems/hickory-dns) exists. Qualify the isolated protocol graph from its v0.26.3 tag (`bd37caf`) against XSH, ctrs and Smolith. A default-feature-disabled protocol consumer round-tripped a DNS packet on x86-64 musl. With defaults off and only `system-config` enabled, the locked resolver, net and proto graphs select the owned tag on all three fleet targets. None selects Tokio or a TLS or DNSSEC provider. Linux selects resolv-conf and Darwin also selects system-configuration. Next, run a loopback lookup through Smolith’s adapter, including UDP-to-TCP fallback. Native qualification and any enabled secure transport remain open. | FND7 can start on XSH and ctrs once the producer qualifies. Integrate their archive and DNS changes separately so a regression has one candidate cause. FND8 then proves cancellation and deadlines through the h12tiny resolver seam. |
| 3. XML (FND9) | Compare Rust Expat donors against the actual Python 3.15.1 ABI and CMake’s private symbols. The [pyexpat allocator test](https://github.com/laputa-systems/python-build/pull/39) passed against Expat 2.8.1. Both expat-parity and expat-rs returned a buffer outside the supplied allocator on x86-64 musl. Repair the allocator lifetime across `XML_GetBuffer`, `XML_ParseBuffer` and parser destruction before selecting a donor for Python. | FND10 qualifies shipped Python after donor selection. FND11 follows with CMake, CPack and CTest. Keep the Expat change independent of the Python and CMake crypto candidates so either can ship as soon as it qualifies. |
| 4. Intl (FND4) | Establish a usable small-ICU reference at the V8 adapter. An extracted owned Node 26.14.0 binary exited 139 on `new Intl.Segmenter("en").segment("Hello")` in an isolated Linux container. The complete package reproduced the crash. Its embedded ICU break data contains only the resource index. Qualify the corrected data filter with the rebuilt binary and freeze the resulting corpus before implementing the ICU4X adapter. | Schedule the native Node build once the adapter and corpus are ready. FND5 follows when that capability qualifies and Manganese reaches H07 with its own frozen data profile. |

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

## Campaign: Upgrade planning

### Goal and state

Upgrade the fleet in dependency order: foundations first, then their consumers, using our own outputs at every step. repomod should be able to explain and enforce why a particular consumer is ready to use a particular new foundation, based on identifiable source and artifact evidence. A hierarchy that looks plausible but lacks this evidence does not meet the goal. Maintained forks and upstream source refreshes are in scope.

**Result (2026-11-30).** All seven slices landed, and the commit messages carry the verification. The real plan ran from synced checkouts, a fresh inventory and a fresh `repomod status --refresh` baseline, and produced byte-identical output on repeated runs.

The inventory and graph:
- **Graph:** 146 nodes and 215 edges, of which 186 are observed, 1 is declared (zig-build's run-time LLVM revision) and 28 are canaries.
- **Substitution and upstream:** 98 substitution opportunities are kept apart from consumption, and 96 upstream source inputs are recorded.
- **Coverage:** 39 complete and 55 partial repositories; 42 excluded by the catalog IGNORE tag; 5 failed (STUF-142). slsk and oxish were forks without a recorded upstream, since tracked as merges onto michel/soulseek-rs and djc/oxish.
- **Cycles:** two, both explained as bootstraps:
  - **python:** buildlib's bootstrap and CI run python-build's CPython, and python-build builds with the buildlib wheel.
  - **llvm-image:** llvm-prebuilt-musl's `docker/build.Dockerfile` builds inside the owned-tools image, which packages LLVM and cmake. cmake-build's Linux builds use the owned clang, and llvm-prebuilt-musl's macOS build uses the owned cmake. Per target, the llvm and cmake edge disappears, but the image edge remains on Linux.

The plan:
- **Targets:** 37, of which 14 are producers ahead of their consumers' pins and 23 are upstream refreshes.
- **Actions:** 72, of which 16 are eligible, 1 is waiting and 55 are blocked.
- **Eligible now:** 12 fork refreshes (gh, ghostty, syncthing, ast-grep, bbtree, harfrust, jaq, rage, rawzip, rust-brotli, rust-fontconfig and zlib-rs), the crabtables, graviola and ptytest upgrades, and buildlib's bootstrap stage.
- **Blocker causes:**
  - stuff's red CI, since repaired. It blocked the canaries at `stuff#ci` and `stuff#owned-tools-image`, and through them the fd, git-build, ffmpeg-build and python-build actions.
  - Missing default-branch CI on 13 forks, including rustls and webpki (STUF-143), which blocks python-build's bootstrap.
  - Conflicting PRs in mdevd-rs, pytest-parallel, stats and toolbox.
  - The five failed inventories.
  - stats' CI exemption, which has no declared alternative validation.
- Big-pile-of-zig was a candidate-lock canary at the time of this inventory. It now vendors the
  qualified Zig-build release through its offline launcher. See the hosted qualification in Status.

State at `9a32d69136`, before the campaign (verified 2026-11-30):

- **The inventory misses owned-artifact locks.** It has 14 adapters (`repomod/dependencies/adapters/__init__.py`, `PARSER_VERSION = 9`), and none of them reads `tools.lock.json`, `sources.lock.json`, `bootstrap/python.lock` or `scripts/setup-dev.lock`. Readers for these files exist only in rules: `repomod/rules/tools_lock.py` (the lock paths `tools.lock.json`, `.github/tools.lock.json` and `tools/sync/tools.lock.json`, plus approved entries), `repomod/buildlib_pins.py`, `repomod/owned_tools_image.py` and `repomod/rules/build_repos.py`.
- **`fix` cannot open a PR without auto-merge.** It always calls `github.ensure_fix_pull_request`, which enables auto-merge (`repomod/cmd/fix.py:189-204`).
- **The current skill runs in the wrong order and is out of date.** `upgrade-the-world` refreshes and approves shared pins before running fixers, fans out one lane per repository, excludes the `fork` tag, and says to run from `repomod/` against a `catalog.toml` that now lives at `fleet/catalog.toml`. `fleet-green` also hard-codes `cd /Users/josh/...`.
- **Forks are only partly visible.** The catalog tags 28 entries `fork`. Build repositories that track upstream releases through source locks and patches do not carry the tag.

### Decisions

- **Placement.** All of this lives in repomod under `repomod/upgrades/`, with lazy imports in the CLI. There is no daemon, database, workflow framework or dashboard. Fix, release, green and orchestration keep execution; the planner only computes and checks.
- **Authority.** Each kind of information has one owner:
  - The catalog owns identity and scope.
  - Manifests, locks and the inventory own observed dependencies and artifact identities.
  - `owned-tools.toml`, `tools-lock.toml`, `buildlib.toml` and `owned-tools-image.toml` own producers and approvals.
  - `fleet/upgrades.toml` owns only what those files cannot supply: upstream tracking strategy, components, supplemental edges with evidence, qualification requirements, bootstrap seeds, platform applicability, holds and promotion strategy. It references catalog and policy keys and never copies versions, hashes or producer mappings.
  - The plan is generated. Run evidence records results.
- **Conflicts.** Source evidence outranks the manifest. An annotation that contradicts observed evidence is an error unless it is an override with a reason, an exact scope (consumer, component, input path, provider) and a staleness condition that the validator evaluates, such as an input blob digest or a policy key. A stale override fails validation.
- **Edge direction.** Edges point from provider to consumer, and a plan wave places a provider before every consumer that needs its new output. Edge kinds: `build`, `runtime`, `test`, `distribution`, `bootstrap`, `canary`, `upstream`. `build`, `runtime`, `test`, `distribution` and `bootstrap` constrain ordering, because even a test-only consumer can re-pin only after its provider publishes. A `canary` edge is a qualification requirement, so it cannot create a cycle. An `upstream` edge records provenance and never creates an execution lane for an external repository.
- **Consumption vs. substitution.** A relationship is `observed` (backed by a lock or manifest blob), `declared` (backed by a manifest entry and its evidence) or `unresolved`. Two things are not observed consumption:
  - A match from the owned command name or `owned-substitutes.toml`. These are recorded separately as substitution opportunities.
  - A package mirrored in stuff, which is distribution availability, not source ownership.
- **Nodes.** A node is a repository unless the manifest defines components by path, such as stuff's registries, the owned-tools image and repomod. A component edge within one repository is not a self-cycle.
- **Cycles.** The planner detects strongly connected components and reports the edges that form each one. A cycle the manifest names as bootstrap runs as staged steps:
  1. Retain the seed.
  2. Build the candidate with the seed.
  3. Self-host or qualify consumers with the candidate.
  4. Replace the seed only after qualification passes.

  Any other cycle blocks the plan for its affected nodes. The planner never breaks a cycle alphabetically or by dropping an edge.
- **Targets.** Each run resolves targets to concrete versions or SHAs and records them. The planner never chases "latest" during a run.
- **Planning is offline.** Planning reads captured inputs (the inventory, policy, catalog and baseline JSON). It never fetches, executes managed code, publishes, merges or touches checkouts. Its fingerprint covers graph, policy and input digests and excludes volatile run metadata.
- **Where evidence lives.** The working contract makes `.work/` disposable. Run evidence therefore lives in `.work/tmp/upgrades/` as a cache only. GitHub runs, commits, releases, artifact digests and approved policy are the record. On resume, the skill reconciles the cache against those facts before it publishes or merges anything, and keeps durable conclusions in PR bodies and commit messages.
- **Pin restrictions.** Existing pin restrictions such as the Rust nightly stay in force unless a manifest entry explicitly releases them. Holds appear in the plan output.

### Slices

- **UP1: manifest and `upgrades validate`.**
  - Define a versioned schema with strict validation. Reject unknown fields, unsupported versions, unknown catalog or policy references, ambiguous producers, malformed holds and stale overrides. Each diagnostic names the file, the key path and a fix.
  - Holds carry a rationale and a reassessment condition.
  - Fork strategy is one of: fast-forward, merge, patch-stack rebase, vendored or release-source refresh, or hold/diverge. A permitted history rewrite requires a recovery ref and an expected-old-SHA lease.
- **UP2: extraction gaps.**
  - Audit inventory coverage for each input format named in the request: package manifests and lockfiles, Git dependencies, submodules, vendored and patch sources, every `tools.lock.json`, `sources.lock.json`, `bootstrap/python.lock`, `scripts/setup-dev.lock`, buildlib wheel and bootstrap acquisition, owned-tool release downloads, OCI and builder images, and usr installer inputs.
  - Add semantic adapters for the missing owned-lock formats. Reuse the existing rule readers rather than writing second parsers.
  - Each edge records consumer and component, provider product, declaring path and blob, resolved revision or artifact, conditions (build/host/target/feature) and status.
  - Extraction stays static, preserves redaction and fixture exclusion, and records dynamic inputs as coverage gaps.
  - Bump `PARSER_VERSION` and regenerate `fleet/dependencies/` in the same commit.
  - Report the difference between catalog coverage and inventory coverage.
- **UP3: graph and plan.**
  - Build the edge model, component projection, condition handling (unknown conditions are kept conservatively, and the plan explains them), SCC detection with bootstrap staging, deterministic topological waves, and direct and transitive impact.
  - Commands:
    - `upgrades graph [--json]`
    - `upgrades plan [--repo R] [--target T] [--baseline PATH] [--json]`
    - `upgrades explain --producer --consumer`
  - Exit codes: 0 means a plan was produced, 1 means blocked or invalid inputs, 2 means a usage error.
  - A prerequisite already satisfied by an approved release does not become an action.
  - The plan keeps source/build order separate from service rollout order. A compatibility-specific rollout sequence is an explicit manifest requirement.
- **UP4: the baseline is a prerequisite.**
  - `fleet-green` stays report-only. It adds a structured handoff (`.work/tmp/fleet-green/baseline.json`) that records, for each repository:
    - the observed default-branch SHA
    - required checks, with one of the states: current-tip failure, superseded failure, pending, missing/unavailable, PR conflict, or exempt with its alternative validation
  - Pending, missing and unavailable count as not green.
  - The plan blocks only actions whose prerequisites or required consumers lack a qualified baseline, and reports unrelated failures separately.
  - Inventory freshness is checked against dependency-input fingerprints, and CI freshness against current heads, independently. The two recorded SHAs may differ.
  - Before any consequential action, the skill revalidates the heads.
- **UP5: qualification evidence and gates.**
  - Define the evidence schema for the nine milestones: target researched, source prepared, candidate built, producer validated, canaries passed, landed and default-branch green, published artifacts verified, pins promoted, consumers verified.
  - Each record carries the producer revision and input identities, the artifact digest and target, the consumer revision and temporary pin, the selected executable and the proof of selection (resolved path plus hash, an install receipt or provenance; PATH alone is rejected), the command, the execution mode, the result, and the run URL.
  - `upgrades check --plan --evidence` invalidates evidence when heads, upstream refs, policy, pins, digests or graph inputs change. It also rejects published bytes that differ from the qualified candidate.
  - Upgrade assessments for foundational changes and upstream refreshes have a validated structure: identities, a source list, and a disposition for each change (migrated, adopted, already covered, not applicable with a reason, or deferred with a blocker). The coding agent judges the content.
  - Add `fix --no-auto-merge` through `github.ensure_fix_pull_request`. A test proves a qualification PR cannot auto-merge.
  - Candidate qualification uses isolated consumer worktrees and a temporary candidate lock or a scoped policy overlay. Normal enforcement outside that context does not change.
- **UP6: rewrite the skill and docs.**
  - `upgrade-the-world` runs these steps in order:
    1. Require `fleet-green` and its baseline.
    2. Plan.
    3. Research the foundations.
    4. Sync forks on isolated branches, compare the patch series with `git range-diff`, and account for each patch.
    5. Qualify candidates against canaries.
    6. Release through `fleet-release`.
    7. Verify publication: assets, checksums, manifests, target coverage and visibility.
    8. Promote pins.
    9. Propagate to consumers.
  - Lanes come from the plan's eligible set, with configured concurrency (default 1). A failed foundation blocks only its descendants. Blocked, skipped, held and completed outcomes stay distinct.
  - The skill keeps exact PR-head validation, default-branch CI after landing, previous pins and artifacts for rollback, and the TODO conventions.
  - Remove the blanket fork exclusion. Correct the paths in both skills to use repository-root commands and `fleet/catalog.toml`, with no home directories.
  - New topic doc `docs/upgrades.md` and a row in the AGENTS.md topic map.
- **UP7: seed and demonstrate.**
  - Seed the manifest from current evidence across the catalog.
  - Demonstrate:
    - the Python and Node producers in stuff's `.github/tools.lock.json`
    - the producers feeding `docker/owned-tools/tools.lock.json`
    - buildlib wheel and bootstrap consumers
    - one maintained fork's sync and qualification policy
    - a real bootstrap or cross-target case, or an explicit unresolved blocker
  - Investigate LLVM → Zig → big-pile-of-zig from actual pins only. If BPOZ still bundles official Zig archives and its launcher ignores PATH, record an adoption gap or a proposed canary rather than consumption.
  - Run the real read-only plan and record its waves, explanations, cycles, coverage gaps and baseline blockers, and the next eligible actions.

### Tests

Use synthetic or public fixtures with the existing fake Git and GitHub helpers. Cover:

- Ordering:
  - chain and diamond ordering is deterministic
  - multiple components in one repository do not form a self-cycle
  - conditions prevent false edges
  - an explained bootstrap cycle is staged and an unexplained one is rejected
- Extraction and inputs:
  - owned-lock provider and product edges
  - a lock change invalidates its fingerprint
  - substitution is kept separate from consumption
  - missing repositories, malformed locks, ambiguous providers and unknown inputs stay visible
- Baseline:
  - a historical failure is distinguished from a current-tip failure
  - pending or unavailable checks block readiness
- Qualification:
  - a producer can pass while its canary fails
  - a consumer that used the previous tool or the system tool is caught
  - published bytes that differ from the candidate are rejected
  - moved heads, upstream refs or policy invalidate evidence
- Execution:
  - a failed provider blocks its descendants while an independent action stays eligible
  - an interrupted run resumes without duplicate publication or a stale merge
  - a qualification PR cannot auto-merge
  - planning leaves checkouts unchanged and executes no repository code

### Acceptance

- `make repomod-test` and `make repomod-lint` pass.
- The UP rows in Sequence pass.
- A real read-only fleet plan runs from current checkouts and a fresh `fleet-green` baseline, and accounts for every in-scope catalog entry.
- The closing report covers:
  - files and CLI
  - manifest authority and maintenance rules
  - the computed waves and representative explanations
  - gaps, cycles and blockers
  - how fork sync and qualification work
  - verification performed and what remains unverified
  - the next eligible actions

### Execution boundary and non-goals

- This campaign does not upgrade the fleet, publish, merge consumer PRs or promote pins.
- Do not run `fix` against the live catalog while repomod rules are changing.
- Do not add an LLM call inside repomod.
- Do not add an upstream fallback to turn a consumer green. Owned-tool failures are repaired in their producer.
- Do not apply fleet formatting or dependency rewrites to upstream code in forks.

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
- NM8: source rename is committed on the local `stuf-147` branch as
  `482b2999c1c`; the guest cutover ran on 2026-11-30 19:57 UTC. The store now
  uses `/var/lib/stuff-native`, `stuff-store`, `stuff-native`/`stuff0` and
  `stuff.slice`; data (247,536 files), IAM and publisher state were verified
  unchanged, and readers, publisher and replica sync are healthy. The
  installed reader/publisher unit now depends on `stuff-store` instead of
  `oo-store`. The canary `stuf147-canary:canary` published at 20:51:38 UTC as
  generation `6ca93ff7dbb4aa6731e85f97` (manifest `sha256:82bf5f49…`); the
  replica copy moved its pointer to that generation and copied 2 blobs.
  Publishing took 26m36s for 29 objects/6.8 MB because the local state
  rebuild fsyncs all 89k objects; record it as a performance defect, not a
  migration blocker. Remaining: the 24-hour window, guest reboot, the
  header/identity rename, and removal of the rollback set and old state.
  The cutover and rollback checklist is STUF-147.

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
- STUF-104: the OCI edge live acceptance is in [TODO.md](../TODO.md).
- STUF-105 through STUF-113: component findings and reproduction details are in [TODO.md](../TODO.md) and [reconciliation evidence](evidence/retired-p3-reconciliation-20261121.md).
