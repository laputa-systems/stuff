#!/bin/sh
set -eu

rustls_source=/build/rustls-ffi
mkdir -p "$rustls_source"
tar -xzf /rustls-ffi.crate -C "$rustls_source" --strip-components=1
test "$(awk -F'"' '/^name = / {print $2; exit}' "$rustls_source/Cargo.toml")" = rustls-ffi
patch --batch -p1 -d "$rustls_source" -i /graviola-provider.patch
patch --batch -p1 -d "$rustls_source" -i /delegated-verifier.patch
patch --batch -p1 -d "$rustls_source" -i /client-config-clone.patch
patch --batch -p1 -d "$rustls_source" -i /streaming-sha256.patch
cd "$rustls_source"

target=$(rustc --print host-tuple)
test -n "$target"
cargo tree --locked --no-default-features --features graviola --target "$target" \
    -e normal --prefix none --format '{p}' > /build/rustls-tree
tree_source='https://github.com/laputa-systems/graviola?rev=bbb6286c5bd312411a79feb165232b0b3a6b19fa#bbb6286c'
lock_source='source = "git+https://github.com/laputa-systems/graviola?rev=bbb6286c5bd312411a79feb165232b0b3a6b19fa#bbb6286c5bd312411a79feb165232b0b3a6b19fa"'
for package_version in 'graviola 0.4.5' 'rustls-graviola 0.4.0'; do
    package=${package_version%% *}
    version=${package_version#* }
    expected_row="$package v$version ($tree_source)"
    if ! awk -v package="$package" -v expected="$expected_row" '
        $1 == package {
            rows++
            if ($0 != expected && $0 != expected " (*)") {
                print "unexpected active dependency row: " $0 > "/dev/stderr"
                invalid = 1
            }
        }
        END { exit !(rows > 0 && !invalid) }
    ' /build/rustls-tree; then
        echo "Cargo tree has a missing or non-owned $package $version row" >&2
        exit 1
    fi
    if ! awk -v package="$package" -v version="$version" -v source="$lock_source" '
        function finish() {
            if (in_package && name == package) {
                rows++
                if (pkg_version != version || pkg_source != source)
                    invalid = 1
            }
        }
        /^\[\[package\]\]$/ {
            finish()
            in_package = 1
            name = pkg_version = pkg_source = ""
        }
        in_package && /^name = / { name = substr($0, 9, length($0) - 9) }
        in_package && /^version = / { pkg_version = substr($0, 12, length($0) - 12) }
        in_package && /^source = / { pkg_source = $0 }
        END { finish(); exit !(rows > 0 && !invalid) }
    ' "$rustls_source/Cargo.lock"; then
        echo "Cargo.lock has a missing or non-owned $package $version row" >&2
        exit 1
    fi
done
if awk '$1 == "aws-lc-rs" || $1 == "aws-lc-sys" || $1 == "ring" || $1 == "openssl" || $1 == "openssl-sys" || $1 == "native-tls" { print; found = 1 } END { exit !found }' /build/rustls-tree; then
    echo 'Rustls dependency graph includes a forbidden crypto provider' >&2
    exit 1
fi
export CARGO_BUILD_JOBS=1
export RUSTFLAGS="${RUSTFLAGS:+$RUSTFLAGS }--print native-static-libs"
if ! cargo build --locked --release --no-default-features --features graviola --target "$target" -j1 > /build/rustls-build.log 2>&1; then
    cat /build/rustls-build.log >&2
    exit 1
fi
cat /build/rustls-build.log
native_libs=$(awk '/native-static-libs:/ { sub(/^.*native-static-libs: /, ""); libs = $0 } END { print libs }' /build/rustls-build.log)
if [ -z "$native_libs" ]; then
    echo 'rustc did not report native static link libraries for rustls-ffi' >&2
    exit 1
fi

archive="$rustls_source/target/$target/release/librustls_ffi.a"
test -s "$archive"
mkdir -p /out/include /out/lib/pkgconfig
cat "$rustls_source/src/rustls.h" "$rustls_source/src/rustls_graviola.h" > /out/include/rustls.h
chmod 644 /out/include/rustls.h
install -m644 "$archive" /out/lib/librustls.a
cat > /out/lib/pkgconfig/rustls.pc <<'EOF'
prefix=/usr
exec_prefix=${prefix}
libdir=${exec_prefix}/lib
includedir=${prefix}/include

Name: rustls
Description: rustls-ffi built with laputa-systems/graviola
Version: 0.15.7
Cflags: -I${includedir}
EOF
printf 'Libs: -L%s -lrustls %s\n' "\${libdir}" "$native_libs" >> /out/lib/pkgconfig/rustls.pc
