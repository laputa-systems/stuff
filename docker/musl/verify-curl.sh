#!/bin/sh
set -eu

curl=/install/usr/bin/curl
"$curl" --version | grep -F 'rustls-ffi/0.15.7/rustls/0.23.46/graviola'
test "$(/install/usr/bin/curl-config --ssl-backends)" = Rustls
(
    cd /tls-fixtures
    sha256sum -c SHA256SUMS
)

protocols=$(/install/usr/bin/curl-config --protocols)
for protocol in DICT FILE FTP FTPS GOPHER GOPHERS HTTP HTTPS IMAP IMAPS IPFS IPNS MQTT MQTTS POP3 POP3S RTSP SMTP SMTPS TELNET TFTP WS WSS; do
    printf '%s\n' "$protocols" | grep -Fx "$protocol" >/dev/null
done
for protocol in LDAP LDAPS SCP SFTP; do
    if printf '%s\n' "$protocols" | grep -Fx "$protocol" >/dev/null; then
        echo "curl unexpectedly enabled $protocol" >&2
        exit 1
    fi
done
features=$(/install/usr/bin/curl-config --features)
for feature in alt-svc AsynchDNS brotli HSTS HTTP2 HTTPS-proxy IDN IPv6 Largefile libz PSL SSL threadsafe UnixSockets zstd; do
    printf '%s\n' "$features" | grep -Fx "$feature" >/dev/null
done

ldd "$curl" | grep -F '/install/usr/lib/libcurl.so.4'
"$curl" --fail --silent --show-error --proto '=https' --tlsv1.2 \
    https://github.com/laputa-systems/graviola >/dev/null
if "$curl" --fail --silent --show-error --proto '=https' --tlsv1.2 \
    https://self-signed.badssl.com/ >/dev/null 2>&1; then
    echo 'Rustls curl accepted a self-signed HTTPS certificate' >&2
    exit 1
fi
git_https="$(git --exec-path)/git-remote-https"
ldd "$git_https" | grep -F '/install/usr/lib/libcurl.so.4'
git ls-remote https://github.com/laputa-systems/graviola.git refs/heads/laputa/main \
    | grep -F bbb6286c5bd312411a79feb165232b0b3a6b19fa >/dev/null

python=/opt/laputa/cpython/bin/python3.15
test "$("$python" -c 'import ssl; print(ssl.OPENSSL_VERSION.split()[0])')" = Rustls

tmp=$(mktemp -d)
server_pid=
cleanup() {
    if [ -n "$server_pid" ]; then
        kill "$server_pid" 2>/dev/null || true
        wait "$server_pid" 2>/dev/null || true
    fi
    rm -rf "$tmp"
}
trap cleanup EXIT INT TERM

mkdir -p "$tmp/pem" "$tmp/der" "$tmp/r-entry" "$tmp/empty" "$tmp/crl-only"
cp /tls-fixtures/private-root.pem "$tmp/pem/private-root.pem"
sed -n '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/{/-----/d;p}' \
    /tls-fixtures/private-root.pem | base64 -d > "$tmp/der/private-root.der"
cp /tls-fixtures/private-root.pem "$tmp/r-entry/ffffffff.r0"
cp /tls-fixtures/revocation.crl "$tmp/crl-only/revocation.crl"
printf 'not a certificate\n' > "$tmp/pem/ffffffff.999"
printf '-----BEGIN CERTIFICATE-----\n!!!!\n-----END CERTIFICATE-----\n' \
    > "$tmp/pem/ffffffff.998"

port=18443
"$python" -u /verify-curl-server.py "$tmp/server-ready" > "$tmp/server.log" 2>&1 &
server_pid=$!
attempt=0
while [ ! -e "$tmp/server-ready" ]; do
    if ! kill -0 "$server_pid" 2>/dev/null; then
        cat "$tmp/server.log" >&2
        exit 1
    fi
    attempt=$((attempt + 1))
    if [ "$attempt" -ge 50 ]; then
        echo 'Graviola TLS peer did not become ready' >&2
        cat "$tmp/server.log" >&2
        exit 1
    fi
    sleep 0.1
done

check_private_ca() {
    for capath in "$tmp/pem" "$tmp/der" "$tmp/r-entry"; do
        LD_LIBRARY_PATH=/install/usr/lib "$curl" --fail --silent --show-error \
            --proto '=https' --tlsv1.2 --resolve "localhost:$port:127.0.0.1" \
            --capath "$capath" "https://localhost:$port/" >/dev/null
    done
    for capath in "$tmp/crl-only" "$tmp/empty"; do
        if LD_LIBRARY_PATH=/install/usr/lib "$curl" --fail --silent --show-error \
            --proto '=https' --tlsv1.2 --resolve "localhost:$port:127.0.0.1" \
            --capath "$capath" "https://localhost:$port/" >/dev/null 2>&1; then
            echo "Rustls curl trusted an untrusted CA path: $capath" >&2
            exit 1
        else
            status=$?
        fi
        test "$status" -eq 60
    done
    if LD_LIBRARY_PATH=/install/usr/lib "$curl" --fail --silent --show-error \
        --proto '=https' --tlsv1.2 --resolve "localhost:$port:127.0.0.1" \
        --capath "$tmp/missing" "https://localhost:$port/" >/dev/null 2>&1; then
        echo 'Rustls curl accepted a missing CA path' >&2
        exit 1
    fi
}

check_private_ca
cat "$tmp/server.log"
echo PRIVATE_TLS_VERIFY_OK
