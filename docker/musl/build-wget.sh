#!/bin/sh
set -eu

# Apply laputa-systems/wget@df64d7af142819150512c4d2eea7608ea292d5bb,
# generated from GNU Wget v1.25.0 commit abb989138731341e5cfd285d272b24afb60fd1a9.
# The release archive supplies generated configure files; this patch changes
# configure inputs, so regenerate the build system afterward.
sha256sum -c /patches.sha256
tar xzf /source.tar --strip-components=1
patch --batch --forward -p1 -i /wget.patch
autoreconf -fi

# Resolve only the Graviola libcurl installed by the package recipe.
PKG_CONFIG_PATH=/usr/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}
export PKG_CONFIG_PATH
curl_version=$(pkg-config --modversion libcurl)
test "$curl_version" = 8.23.0

./configure --prefix=/usr --sysconfdir=/etc --with-libidn \
    --with-ssl=libcurl --disable-nls
make -C lib -j4
make -C src -j4
make -C tests check-ftps-session-reuse
make -C src install DESTDIR=/install
install -Dm755 /install/usr/bin/wget /out/usr/bin/wget
install -Dm644 /install/etc/wgetrc /out/etc/wgetrc
