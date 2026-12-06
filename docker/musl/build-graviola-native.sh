#!/bin/sh
set -eu

target=$(rustc --print host-tuple)
test -n "$target"

mkdir -p /build/libssh2 /build/libgit2
mkdir /build/libssh2-source /build/libgit2-source
tar -xf /libssh2.tar.gz -C /build/libssh2-source --strip-components=1
tar -xf /libgit2.tar.gz -C /build/libgit2-source --strip-components=1

export CARGO_BUILD_JOBS=1
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }--print native-static-libs -Zstaticlib-rename-internal-symbols"
if ! cargo build --locked --release --target "$target" -j1 \
    --manifest-path /build/libssh2-source/graviola-bridge/Cargo.toml \
    --target-dir /build/libssh2-target \
    > /build/libssh2-bridge-build.log 2>&1; then
    cat /build/libssh2-bridge-build.log >&2
    exit 1
fi
cat /build/libssh2-bridge-build.log
bridge="/build/libssh2-target/$target/release/libgraviola_ssh2_bridge.a"
test -s "$bridge"

cmake -S /build/libssh2-source -B /build/libssh2 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr/local \
    -DCRYPTO_BACKEND=Graviola \
    -DGRAVIOLA_BRIDGE_LIBRARY="$bridge" \
    -DBUILD_STATIC_LIBS=ON \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_TESTING=OFF
cmake --build /build/libssh2 --parallel 1
cmake --install /build/libssh2
DESTDIR=/out cmake --install /build/libssh2

export PKG_CONFIG_PATH=/usr/local/lib/pkgconfig:/usr/lib/pkgconfig
pkg-config --exists libssh2
pkg-config --static --libs libssh2 > /build/libssh2-link-flags
grep -F -- '-lssh2' /build/libssh2-link-flags >/dev/null
grep -F -- '-lgraviola_ssh2_bridge' /build/libssh2-link-flags >/dev/null
target_libdir=$(rustc --print target-libdir)
unwind_archive=$(clang -print-file-name=libunwind.a)
test -s "$unwind_archive"
unwind_libdir=${unwind_archive%/*}

cmake -S /build/libgit2-source -B /build/libgit2 \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX=/usr \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DCMAKE_LIBRARY_PATH="$target_libdir;$unwind_libdir;/opt/llvm-musl/lib" \
    -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_TESTS=OFF \
    -DBUILD_CLI=OFF \
    -DBUILD_EXAMPLES=OFF \
    -DUSE_HTTPS=Rustls-Graviola \
    -DUSE_SHA256=Rustls-Graviola \
    -DUSE_SSH=libssh2 \
    -DUSE_NTLMCLIENT=OFF \
    -DUSE_BUNDLED_ZLIB=OFF \
    -DEXPERIMENTAL_SHA256=OFF
if ! awk -F= '$1 ~ /^HAVE_LIBSSH2_MEMORY_CREDENTIALS:/ && $2 == "1" { found = 1 } END { exit !found }' \
    /build/libgit2/CMakeCache.txt; then
    echo 'libgit2 did not enable libssh2 in-memory key authentication' >&2
    exit 1
fi
cmake --build /build/libgit2 --parallel 1
DESTDIR=/out cmake --install /build/libgit2

export PKG_CONFIG_PATH=/out/usr/lib/pkgconfig:/out/usr/local/lib/pkgconfig:/usr/lib/pkgconfig
pkg-config --exists libgit2
pkg-config --atleast-version=1.9.6 libgit2
test -s /out/usr/lib/libgit2.a
pkg-config --static --libs libgit2 > /build/libgit2-link-flags
grep -F -- '-lrustls' /build/libgit2-link-flags >/dev/null
grep -F -- '-lssh2' /build/libgit2-link-flags >/dev/null
if grep -E '(^|[[:space:]])-l(ssl|crypto)([[:space:]]|$)|openssl' \
    /build/libssh2-link-flags /build/libgit2-link-flags; then
    echo 'native Graviola dependency closure includes OpenSSL' >&2
    exit 1
fi
