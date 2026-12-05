#!/bin/sh
set -eu
tar xzf /source.tar --strip-components=1
meson setup /build /apk-src -Dcrypto_backend=graviola -Durl_backend=wget -Dhelp=enabled -Ddocs=disabled -Dlua=disabled -Dpython=disabled -Dtests=disabled -Dc_link_args=-fuse-ld=lld
ninja -C /build
mkdir -p /out/sbin /out/usr/lib
install -m755 /build/src/apk /out/sbin/apk
install -m755 /build/src/libapk.so.3.0.0 /out/usr/lib/libapk.so.3.0.0
