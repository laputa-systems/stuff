#!/bin/sh
set -eu

tar -xf /cargo.tar.gz --strip-components=1
ln -s libcurl.so.4 /usr/lib/libcurl.so
target=$(rustc --print host-tuple)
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
export OPENSSL_NO_VENDOR=1 RUSTFLAGS="$RUSTFLAGS -Ctarget-feature=-crt-static"
cargo build -j4 --locked --release --bin cargo --features vendored-libgit2 --target "$target"
install -Dm755 "target/$target/release/cargo" /out/cargo
/out/cargo -Vv > /build/rebuilt-version
awk '/^(cargo |release:|commit-hash:|commit-date:|host:)/' /build/bootstrap-version > /build/expected
awk '/^(cargo |release:|commit-hash:|commit-date:|host:)/' /build/rebuilt-version > /build/actual
diff -u /build/expected /build/actual
awk '/^libcurl:.*rustls-ffi\/0\.15\.7\/rustls\/0\.23\.46\/graviola/ {found=1} END {exit !found}' /build/rebuilt-version
