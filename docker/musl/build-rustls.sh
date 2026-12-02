#!/bin/sh
set -eu

rustls_source=/build/rustls-ffi
mkdir -p "$rustls_source"
tar -xzf /rustls-ffi.crate -C "$rustls_source" --strip-components=1
test "$(awk -F'"' '/^name = / {print $2; exit}' "$rustls_source/Cargo.toml")" = rustls-ffi
patch --batch -p1 -d "$rustls_source" -i /graviola-provider.patch
cd "$rustls_source"

target=$(rustc --print host-tuple)
test -n "$target"
unset RUSTFLAGS CARGO_ENCODED_RUSTFLAGS CARGO_BUILD_RUSTFLAGS RUSTC_WRAPPER
cargo tree --locked --no-default-features --features graviola --target "$target" \
    -e normal --prefix none --format '{p}' > /build/rustls-tree
for package in graviola rustls-graviola; do
    grep -A4 "^name = \"$package\"$" "$rustls_source/Cargo.lock" \
        | grep -F 'source = "git+https://github.com/laputa-systems/graviola?rev=bbb6286c5bd312411a79feb165232b0b3a6b19fa#bbb6286c5bd312411a79feb165232b0b3a6b19fa"' >/dev/null
done
if grep -E '(^|[[:space:]])(aws-lc-rs|aws-lc-sys|ring|openssl|openssl-sys|native-tls)(@|[[:space:]]|$)' /build/rustls-tree; then
    echo 'Rustls dependency graph includes a forbidden crypto provider' >&2
    exit 1
fi
cargo build --locked --release --no-default-features --features graviola --target "$target" -j1

archive="$rustls_source/target/$target/release/librustls_ffi.a"
test -s "$archive"
mkdir -p /out/include /out/lib/pkgconfig
install -m644 "$rustls_source/src/rustls.h" /out/include/rustls.h
install -m644 "$archive" /out/lib/librustls.a
cat > /out/lib/pkgconfig/rustls.pc <<'EOF'
prefix=/usr
exec_prefix=${prefix}
libdir=${exec_prefix}/lib
includedir=${prefix}/include

Name: rustls
Description: rustls-ffi built with laputa-systems/graviola
Version: 0.15.7
Libs: -L${libdir} -lrustls -lgcc_s -lutil -lrt -lpthread -lm -ldl -lc
Cflags: -I${includedir}
EOF
