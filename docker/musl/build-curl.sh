#!/bin/sh
set -eu
test "$(cat /curl-source/.git/HEAD)" = "$CURL_COMMIT"
cd /curl-source
autoreconf -fi
if ! ./configure --prefix=/usr --with-rustls=/usr --enable-ares --with-libidn2 --with-nghttp2 \
    --with-zlib --with-zstd --with-brotli --with-libpsl --disable-ldap --enable-websockets \
    --without-libssh2 --with-ca-bundle=/etc/ssl/certs/ca-certificates.crt --with-ca-path=/etc/ssl/certs; then
    grep -A30 -B8 'rustls_supported_hpke' config.log >&2 || tail -n 100 config.log >&2
    exit 1
fi
make -j1
make install DESTDIR=/install
test "$(/install/usr/bin/curl-config --ssl-backends)" = Rustls
mkdir -p /out/usr/lib
cp -P /install/usr/lib/libcurl.so.4* /out/usr/lib/
