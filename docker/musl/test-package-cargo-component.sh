#!/bin/sh
set -eu

packager=$(cd "$(dirname "$0")" && pwd)/package-cargo-component.sh
work=$(mktemp -d "${TMPDIR:?}/cargo-package-test.XXXXXXXX")
cleanup() { rm -r "$work"; }
trap cleanup EXIT
interrupt() { trap - EXIT "$1"; cleanup; kill -s "$1" "$$"; }
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM
cd "$work"
host=$(uname -m)-unknown-linux-musl
component=cargo-nightly-$host
mkdir -p "$component/cargo/bin"
cat > cargo.c <<EOF_C
#include <stdio.h>
int main(void) {
    puts("cargo nightly\nhost: $host\nlibcurl: ssl:rustls-ffi/0.15.7/rustls/0.23.46/graviola");
    return 0;
}
EOF_C
clang cargo.c -o "$component/cargo/bin/cargo"
tar -cJf original.tar.xz "$component"
checksum=$(sha256sum original.tar.xz)
checksum=${checksum%% *}
sh "$packager" original.tar.xz "$checksum" "$component/cargo/bin/cargo" packaged.tar.xz
tar -xJOf packaged.tar.xz "$component/cargo/bin/cargo" > packaged
cmp packaged "$component/cargo/bin/cargo"

for name in libssl.so libcrypto.so.3; do
    clang -shared -x c /dev/null -Wl,-soname,"$name" -o "$name"
    clang cargo.c -Wl,--no-as-needed "./$name" -Wl,-rpath,"$work" -o linked-cargo
    if sh "$packager" original.tar.xz "$checksum" ./linked-cargo rejected.tar.xz > rejection 2>&1; then
        echo "packaging accepted direct dependency on $name" >&2
        exit 1
    fi
    test ! -e rejected.tar.xz
    awk -v expected="Cargo links an OpenSSL library: [$name]" '$0 == expected { seen=1 } END {exit !seen}' rejection
done
