#!/bin/sh
set -eu
tar xzf /source.tar --strip-components=1
./configure --prefix=/usr --sysconfdir=/etc --with-libidn --with-ssl=gnutls --disable-nls
make -j4
make install DESTDIR=/install
install -Dm755 /install/usr/bin/wget /out/usr/bin/wget
install -Dm644 /install/etc/wgetrc /out/etc/wgetrc
