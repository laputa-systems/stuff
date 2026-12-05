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
git_https="$(/usr/bin/git --exec-path)/git-remote-https"
ldd "$git_https" | grep -F '/install/usr/lib/libcurl.so.4'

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
printf '%s\n' '-----BEGIN CERTIFICATE-----' '!!!!' '-----END CERTIFICATE-----' \
    > "$tmp/pem/ffffffff.998"

mkdir "$tmp/www"
repo="$tmp/www/fixture.git"
git init --quiet --bare "$repo"
object=$(printf 'curl TLS qualification\n' | git -C "$repo" hash-object -w --stdin)
git -C "$repo" update-ref refs/tags/fixture "$object"
git -C "$repo" update-server-info

port=18443
"$python" -u /verify-curl-server.py "$tmp/server-ready" "$tmp/www" > "$tmp/server.log" 2>&1 &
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
pin='sha256//ntrxSjQozlz25HV4qpft2ITXNSS0j6A25Y75hX++suU='
wrong_pin='sha256//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA='
"$curl" --silent --show-error --fail --cacert /tls-fixtures/private-root.pem \
    --pinnedpubkey "$pin" "https://localhost:$port/" >/dev/null
status=0
"$curl" --silent --show-error --insecure --pinnedpubkey "$wrong_pin" \
    "https://localhost:$port/rejected-pin" >/dev/null || status=$?
if [ "$status" -ne 90 ]; then
    echo "curl failed to enforce the peer public-key pin (exit $status)" >&2
    exit 1
fi
if grep -F 'GET /rejected-pin' "$tmp/server.log" >/dev/null; then
    echo 'curl sent HTTP to the peer with a mismatched public-key pin' >&2
    exit 1
else
    test "$?" -eq 1
fi
remote="https://localhost:$port/fixture.git"
/usr/bin/git -c http.sslVerify=true -c http.sslCAInfo=/tls-fixtures/private-root.pem \
    -c http.pinnedPubkey="$pin" \
    ls-remote --exit-code "$remote" refs/tags/fixture > "$tmp/refs"
test "$(cat "$tmp/refs")" = "$(printf '%s\trefs/tags/fixture' "$object")"
if /usr/bin/git -c http.sslVerify=true ls-remote --exit-code "$remote" refs/tags/fixture 2>"$tmp/git-error"; then
    echo 'Git accepted a private TLS peer without its CA' >&2
    exit 1
fi
grep -F UnknownIssuer "$tmp/git-error" >/dev/null
cat "$tmp/server.log"
echo PRIVATE_TLS_VERIFY_OK
