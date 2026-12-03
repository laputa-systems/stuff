# April Cargo runtime qualification

This candidate supplies the `nightly-2026-04-20` Cargo used by the Laputa mirror
build. It does not change the fleet's default Cargo or the pinned nightly. The
producer's `cargo-april-artifacts` and `curl-notice-artifacts` stages are opt-in.
Nothing in this record authorizes publication.

## Inputs and artifacts

| Input or output | Identity |
| --- | --- |
| Cargo source | `7ecf0285ebb408d596e4a8ac76a0980d8edb7005`; source archive SHA-256 `0bb69e173435a071588e1a8a9ff157459130b2a88993501b1598a6e5c806a524` |
| Stock April Cargo component | SHA-256 `c10348ce288d385aa161cb6736fb907a19bbda9a89652dd5c977c718658e45de` |
| Rebuilt Cargo executable | SHA-256 `87faf4f2d5d07639acbcceb3fab6b00fffc1cdde3ffde5f503b17e71749da489` |
| Cargo component archive | SHA-256 `069bc78d21146e15f5e53c470e1137104c2360e798f7a9817f11cc48c7bedbd4`, 11,382,068 bytes |
| Required libcurl.so.4 | SHA-256 `e76ade4400b61036c0b23d8fba923e2d2f48f9d52f128f01fb93f46b6a0efec6`, 10,971,592 bytes |
| Curl companion archive with notices | SHA-256 `b0da8a2b46db2545a008bdde12a46bd159dd86e6515fc65de8df3e1bd61d0e6e`, 2,588,664 bytes |
| Paired OCI manifest | SHA-256 `b134dcc8e5af5b66346a3ece89e5d7b4e85d76d56a94ae9e2db80b9be4a4aa04`, 753 bytes |

The component packager checks the stock archive and Cargo's version identity,
replaces its executable, and creates a normalized archive. The companion
packager checks the library hash and includes the generated notice inventory.
Both archives were built twice and matched byte for byte. The companion contains
the exact Rustls and SSH bridge normal dependency trees and lockfiles, their
license texts, curl's license, and the libgit2 and libssh2 license texts. The
private, `publish = false` `libssh2-graviola-bridge` package does not declare a
license in its Cargo manifest; the inventory records that fact and includes the
libssh2 source root's `COPYING` rather than assigning an SPDX expression.

The curl input is 8.23.0, source archive SHA-256
`8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5`, with the
three owned patches ending at `1cbfbad214d3f11dcd0eec46bc612460639e9c2e`.
The build uses rustls-ffi 0.15.7, rustls 0.23.46 and Graviola; its normal Rustls
graph records Graviola revision `bbb6286c5bd312411a79feb165232b0b3a6b19fa`.
The SSH bridge graph records Graviola revision
`822589dcd0aeba58a35fc884ce59f47925ceff94`. The opt-in April stage rebuilds
the Rust provider archives with the April compiler to avoid mixing compiler
runtime symbols; the required dynamic curl is the separately verified library.

Create the archive and layout with a scratch `TMPDIR`, the exported notice
directory, the verified library and the packaged Cargo component:

```sh
sh docker/musl/package-curl-companion.sh "$LIBCURL" \
  e76ade4400b61036c0b23d8fba923e2d2f48f9d52f128f01fb93f46b6a0efec6 \
  "$NOTICES" "$CURL_ARCHIVE"
python3 docker/musl/package-cargo-runtime.py "$LAYOUT" "$CARGO_ARCHIVE" \
  "$CURL_ARCHIVE" nightly-2026-04-20-x86_64-unknown-linux-musl-paired-v1
```

## Consumer and isolated publication evidence

Laputa mirror PR #8 head `592f822489c7543cc2b8ff86ca1a28f4414636a6` built its
locked x86_64-musl release in Alpine 3.24.1 using the packaged Cargo, owned
Rustup SHA-256 `d46bb3eedfccb24df2923cfaacc31a869dd11c275daf24c5f65aafc7b49541d9`,
the April toolchain and the matching libcurl. The static PIE mirror result was
SHA-256 `c1ef8fd6d833e023d1cf9ac29dde667a7d72c6e0f583fb6751e0116534d2162e`.
The installed-guest test ran that exact binary and passed five boots:
`accept-1`, `accept-1`, `accept-2`, `reject-tamper`, and `reject-rollback`.
The fixture signer used its cached build; kache handoff warnings fell back to
local compilation successfully.

The matching Cargo passed the repository's local trust suite in default and
explicit libgit2 modes, CLI SSH trust and wrong-host-key checks, and an offline
Rustup-proxy consumer. Those host tests used loopback peers; they were not run
in a network-disabled namespace. Its and libcurl's dynamic dependencies had no
libssl or libcrypto. Alpine installation also requires c-ares, libidn2, libpsl,
nghttp2-libs, zstd-libs, brotli-libs, zlib and libgcc.

The final layout was published to a fresh isolated native gateway, coordinator
and fake S3. Generation `62e1c287003fa6cab4283286` matched the coordinator and
public catalog; begin, upload and activate succeeded. Fresh OCI GETs of the
tagged manifest and both immutable blobs matched the hashes and sizes above.
Extracting those responses reproduced the Cargo and libcurl executable hashes,
and `cargo -Vv` reported the expected April identity and Graviola provider.

## Proposed production consumer pin

The proposed new OCI tag is
`fleet/cargo:nightly-2026-04-20-x86_64-unknown-linux-musl-paired-v1`; existing
component tags remain unchanged. After publication and activation, verify both
public blobs before changing the mirror Dockerfile. Pin the two digest URLs in
one consumer change, download and verify both into staging, then install the
component executable at `rustup which --toolchain nightly-2026-04-20 cargo`
and the companion's `curl-companion/lib/libcurl.so.4` at `/usr/lib/libcurl.so.4`:

- `https://oci.17166969.xyz/v2/fleet/cargo/blobs/sha256:069bc78d21146e15f5e53c470e1137104c2360e798f7a9817f11cc48c7bedbd4`
- `https://oci.17166969.xyz/v2/fleet/cargo/blobs/sha256:b0da8a2b46db2545a008bdde12a46bd159dd86e6515fc65de8df3e1bd61d0e6e`

Neither URL is established by the isolated test. The consumer becomes eligible
only after actual public GETs of both blobs match their recorded sizes and
digests. Publication and consumer pinning remain separate decisions.
