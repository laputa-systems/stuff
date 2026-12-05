#!/bin/sh
set -eu
(
    cd /curl
    sha256sum -c patches.sha256
)
test "$(awk 'NR == 1 { print $2 }' /curl/0001-rustls-capath.patch)" = 467e4801794902a14ffc14bc7ea26710d2022e93
test "$(awk 'NR == 1 { print $2 }' /curl/0002-rustls-capath-parse-errors.patch)" = ab5fbcb30d5124c14279c6fe8a5f49adbc318e84
test "$(awk 'NR == 1 { print $2 }' /curl/0003-rustls-public-key-pins.patch)" = 1cbfbad214d3f11dcd0eec46bc612460639e9c2e
test "$(awk 'NR == 1 { print $2 }' /curl/0004-rustls-session-cache.patch)" = d8238d5ea3cb334aa43180af6532b86957820622
test "$(awk 'NR == 1 { print $2 }' /curl/0005-rustls-graviola-streaming-sha256.patch)" = "$CURL_COMMIT"
tar xJf /source.tar --strip-components=1
for patch_file in /curl/0001-rustls-capath.patch /curl/0002-rustls-capath-parse-errors.patch /curl/0003-rustls-public-key-pins.patch /curl/0004-rustls-session-cache.patch /curl/0005-rustls-graviola-streaming-sha256.patch; do
    patch --batch -p1 -i "$patch_file"
done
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
