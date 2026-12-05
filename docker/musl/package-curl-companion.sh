#!/bin/sh
set -eu

library=${1:?expected verified libcurl.so.4}
checksum=${2:?expected libcurl SHA-256}
notices=${3:?expected notice inventory directory}
output=${4:?expected output archive}
: "${TMPDIR:?set TMPDIR to a scratch directory}"
scratch=$(mktemp -d "$TMPDIR/curl-companion.XXXXXXXX")
temporary_output=
cleanup() {
    if [ -n "$temporary_output" ]; then rm -f "$temporary_output"; fi
    rm -r "$scratch" || echo "could not remove $scratch" >&2
}
interrupt() { trap - EXIT "$1"; cleanup; kill -s "$1" "$$"; }
trap cleanup EXIT
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM

printf '%s  %s\n' "$checksum" "$library" > "$scratch/checksum"
sha256sum -c "$scratch/checksum"
test -s "$notices/NOTICE"
test -d "$notices/licenses"
mkdir -p "$scratch/curl-companion/lib" "$scratch/curl-companion/share"
install -m755 "$library" "$scratch/curl-companion/lib/libcurl.so.4"
cp -R "$notices" "$scratch/curl-companion/share/notices"
find "$scratch/curl-companion/share/notices" -type d -exec chmod 755 {} +
find "$scratch/curl-companion/share/notices" -type f -exec chmod 644 {} +
tar --sort=name --format=gnu --owner=0 --group=0 --numeric-owner --mtime=@0 \
    -cf "$scratch/companion.tar" -C "$scratch" curl-companion
if [ -d "$output" ]; then echo "curl companion output is a directory" >&2; exit 1; fi
temporary_output=$(mktemp "${output}.tmp.XXXXXXXX")
xz -T1 -3 -c "$scratch/companion.tar" > "$temporary_output"
chmod 644 "$temporary_output"
mv -f "$temporary_output" "$output"
temporary_output=
