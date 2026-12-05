#!/bin/sh
set -eu

tar -xf /cargo.tar.gz --strip-components=1
mkdir -p cargo-patches/git2-curl cargo-patches/libgit2-sys cargo-patches/ssh2-rs
tar -xf /cargo-source/git2-curl.crate -C cargo-patches/git2-curl --strip-components=1
tar -xf /cargo-source/libgit2-sys.crate -C cargo-patches/libgit2-sys --strip-components=1
tar -xf /cargo-source/ssh2-rs.tar.gz -C cargo-patches/ssh2-rs --strip-components=1
patch --batch --forward -p1 -d cargo-patches/git2-curl < /cargo-manifest-patches/git2-curl.toml.patch
patch --batch --forward -p1 -d cargo-patches/libgit2-sys < /cargo-manifest-patches/libgit2-sys.toml.patch
patch --batch --forward -p1 < /cargo-manifest-patches/0001-native-graviola-backends.patch
ln -sfn libcurl.so.4 /usr/lib/libcurl.so
test "$(curl-config --ssl-backends)" = Rustls
test -s /usr/lib/libcurl.so.4
ldd /usr/lib/libcurl.so.4 > /build/libcurl-runtime-libraries
if grep -E 'lib(ssl|crypto)\.so' /build/libcurl-runtime-libraries; then
    echo "system libcurl retains a dynamic OpenSSL-compatible dependency" >&2
    exit 1
fi
target=$(rustc --print host-tuple)
export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:/usr/lib/pkgconfig"
pkg-config --exists libcurl
pkg-config --static --libs libcurl > /build/libcurl-link-flags
grep -F -- '-lcurl' /build/libcurl-link-flags >/dev/null
grep -F -- '-lrustls' /build/libcurl-link-flags >/dev/null
pkg-config --exists libgit2
pkg-config --atleast-version=1.9.6 libgit2
libgit2_libdir=$(pkg-config --variable=libdir libgit2)
test -f "$libgit2_libdir/libgit2.a"
pkg-config --static --libs libgit2 > /build/libgit2-link-flags
pkg-config --static --exists libssh2
pkg-config --static --libs libssh2 > /build/libssh2-link-flags
export LIBGIT2_NO_VENDOR=1 LIBGIT2_STATIC=1 LIBSSH2_SYS_USE_PKG_CONFIG=1 LIBSSH2_STATIC=1
export CARGO_BUILD_JOBS=1
cargo -Vv > /build/bootstrap-version
revision=$(awk '/^commit-hash:/ {print $2}' /build/bootstrap-version)
test "$revision" = "$CARGO_COMMIT"
CFG_RELEASE=$(awk '/^release:/ {print $2}' /build/bootstrap-version)
case "$CFG_RELEASE" in
    *-nightly) CFG_RELEASE_CHANNEL=nightly ;;
    *) echo "expected pinned nightly Cargo, got $CFG_RELEASE" >&2; exit 1 ;;
esac
export CFG_RELEASE CFG_RELEASE_CHANNEL
awk '/^commit-hash:/ {print $2; print substr($2,1,9)} /^commit-date:/ {print $2}' /build/bootstrap-version > git-commit-info
export RUSTFLAGS="$RUSTFLAGS -Ctarget-feature=-crt-static"
cargo tree --locked --target "$target" -p cargo -e normal > /build/dependency-tree
if grep -E ' (openssl|openssl-sys|openssl-src|openssl-probe|aws-lc-rs|aws-lc-sys) v' /build/dependency-tree; then
    echo "Cargo dependency graph contains a forbidden TLS provider" >&2
    exit 1
fi
cargo build --locked --release --bin cargo --target "$target"
mkdir -p /out
install -m755 "target/$target/release/cargo" /out/cargo
ldd /out/cargo > /build/cargo-runtime-libraries
if grep -E 'lib(ssl|crypto)\.so' /build/cargo-runtime-libraries; then
    echo "Cargo executable retains a dynamic OpenSSL-compatible dependency" >&2
    exit 1
fi
/out/cargo -Vv > /build/rebuilt-version
awk '/^(cargo |release:|commit-hash:|commit-date:|host:)/' /build/bootstrap-version > /build/expected
awk '/^(cargo |release:|commit-hash:|commit-date:|host:)/' /build/rebuilt-version > /build/actual
diff -u /build/expected /build/actual
awk '/^libcurl:.*rustls-ffi\/0\.15\.7\/rustls\/0\.23\.46\/graviola/ {found=1} END {exit !found}' /build/rebuilt-version
install -m644 /build/rebuilt-version /out/rebuilt-version
install -m644 /build/cargo-runtime-libraries /out/cargo-runtime-libraries
