#!/bin/sh
set -eu
tar xJf /source.tar --strip-components=1
./configure --prefix=/usr --with-mbedtls --enable-ares --with-libidn2 --with-nghttp2 \
    --with-zlib --with-zstd --with-brotli --with-libpsl --disable-ldap --enable-websockets \
    --without-libssh2 --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt --with-ca-path=/etc/ssl/certs
make -j4
make install DESTDIR=/install
mkdir -p /out/usr/lib
cp -P /install/usr/lib/libcurl.so.4* /out/usr/lib/
