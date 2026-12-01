#!/bin/sh
set -eu

apk verify /usr/share/apk/fleet/laputa-coreutils-*.apk
keys=$(mktemp -d)
if apk --keys-dir "$keys" verify /usr/share/apk/fleet/laputa-coreutils-*.apk; then
    echo 'apk trusted a package without its signing key' >&2
    exit 1
fi
rmdir "$keys"

rm /usr/bin/sha512sum
apk --no-network fix laputa-coreutils
digest=$(sha512sum /dev/null)
test "$digest" = 'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e  /dev/null'
