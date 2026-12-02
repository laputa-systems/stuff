#!/bin/sh
set -eu
tar xJf /source.tar --strip-components=1
./configure --prefix=/usr --with-rustls=/usr --enable-ares --with-libidn2 --with-nghttp2 \
    --with-zlib --with-zstd --with-brotli --with-libpsl --disable-ldap --enable-websockets \
    --without-libssh2 --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt --with-ca-path=/etc/ssl/certs
make -j1
make install DESTDIR=/install
test "$(/install/usr/bin/curl-config --ssl-backends)" = Rustls
mkdir -p /out/usr/lib
cp -P /install/usr/lib/libcurl.so.4* /out/usr/lib/
