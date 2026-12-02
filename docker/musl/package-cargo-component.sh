#!/bin/sh
set -eu

archive=${1:?expected distribution component archive}
checksum=${2:?expected distribution archive SHA-256}
candidate=${3:?expected rebuilt Cargo executable}
output=${4:?expected output archive}
: "${TMPDIR:?set TMPDIR to a scratch directory}"
scratch=$(mktemp -d "$TMPDIR/cargo-component.XXXXXXXX")
cleanup() { rm -r "$scratch" || echo "could not remove $scratch" >&2; }
interrupt() { trap - EXIT "$1"; cleanup; kill -s "$1" "$$"; }
trap cleanup EXIT
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM

LC_ALL=C readelf --dynamic --wide "$candidate" > "$scratch/dynamic"
awk '/\(NEEDED\)/ && /\[lib(ssl|crypto)\.so(\.[^]]+)?\]/ {
    print "Cargo links an OpenSSL library: " $NF > "/dev/stderr"
    rejected = 1
} END {exit rejected}' "$scratch/dynamic"

printf '%s  %s\n' "$checksum" "$archive" > "$scratch/checksum"
sha256sum -c "$scratch/checksum"
tar -xJf "$archive" -C "$scratch"
"$candidate" -Vv > "$scratch/version"
host=$(awk '/^host:/ {print $2}' "$scratch/version")
case "$host" in
    x86_64-unknown-linux-musl|aarch64-unknown-linux-musl) ;;
    *) echo "unsupported Cargo host: $host" >&2; exit 1 ;;
esac
component=cargo-nightly-$host
binary="$scratch/$component/cargo/bin/cargo"
"$binary" -Vv > "$scratch/distribution"
fields='/^(cargo |release:|commit-hash:|commit-date:|host:)/'
awk "$fields" "$scratch/version" > "$scratch/rebuilt-id"
awk "$fields" "$scratch/distribution" > "$scratch/distribution-id"
diff -u "$scratch/distribution-id" "$scratch/rebuilt-id"
awk '/^libcurl:.*rustls-ffi\/0\.15\.7\/rustls\/0\.23\.46\/graviola/ {ok=1} END {exit !ok}' "$scratch/version"
install -m755 "$candidate" "$binary"
tar --sort=name --format=gnu --owner=0 --group=0 --numeric-owner --mtime=@0 \
    -cf "$scratch/component.tar" -C "$scratch" "$component"
xz -T1 -3 -c "$scratch/component.tar" > "$scratch/component.tar.xz"
mv "$scratch/component.tar.xz" "$output"
