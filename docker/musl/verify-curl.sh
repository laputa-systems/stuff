#!/bin/sh
set -eu

curl=/install/usr/bin/curl
"$curl" --version | grep -F 'rustls-ffi/0.15.7/rustls/0.23.46/graviola'
test "$(/install/usr/bin/curl-config --ssl-backends)" = Rustls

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

mkdir -p "$tmp/pem" "$tmp/der" "$tmp/r-entry" "$tmp/empty" "$tmp/crl-only/newcerts"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/ca.key" \
    -out "$tmp/ca.pem" -days 1 -subj '/CN=Laputa private test CA' \
    -addext 'basicConstraints=critical,CA:TRUE' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign'
openssl req -newkey rsa:2048 -nodes -keyout "$tmp/server.key" \
    -out "$tmp/server.csr" -subj '/CN=localhost'
cat > "$tmp/server.ext" <<'EOF'
subjectAltName=DNS:localhost,IP:127.0.0.1
extendedKeyUsage=serverAuth
basicConstraints=CA:FALSE
keyUsage=digitalSignature,keyEncipherment
EOF
openssl x509 -req -in "$tmp/server.csr" -CA "$tmp/ca.pem" \
    -CAkey "$tmp/ca.key" -CAcreateserial -out "$tmp/server.pem" \
    -days 1 -extfile "$tmp/server.ext"
cp "$tmp/ca.pem" "$tmp/pem/private-ca.pem"
openssl x509 -in "$tmp/ca.pem" -outform DER -out "$tmp/der/private-ca.der"
cp "$tmp/ca.pem" "$tmp/r-entry/ffffffff.r0"
printf 'not a certificate\n' > "$tmp/pem/ffffffff.999"
printf '-----BEGIN CERTIFICATE-----\n!!!!\n-----END CERTIFICATE-----\n' \
    > "$tmp/pem/ffffffff.998"
cat > "$tmp/ca.cnf" <<EOF
[ ca ]
default_ca = test_ca
[ test_ca ]
database = $tmp/index.txt
new_certs_dir = $tmp/crl-only/newcerts
certificate = $tmp/ca.pem
private_key = $tmp/ca.key
serial = $tmp/serial
crlnumber = $tmp/crlnumber
default_md = sha256
default_crl_days = 1
policy = policy
[ policy ]
commonName = supplied
EOF
: > "$tmp/index.txt"
printf '1000\n' > "$tmp/serial"
printf '1000\n' > "$tmp/crlnumber"
openssl ca -config "$tmp/ca.cnf" -gencrl -out "$tmp/crl-only/revocation-list.crl"

port=18443
openssl s_server -quiet -www -accept "127.0.0.1:$port" \
    -cert "$tmp/server.pem" -key "$tmp/server.key" > "$tmp/server.log" 2>&1 &
server_pid=$!
sleep 1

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
