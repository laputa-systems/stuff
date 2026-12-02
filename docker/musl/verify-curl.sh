#!/bin/sh
set -eu

curl=/install/usr/bin/curl
"$curl" --version | grep -F 'rustls-ffi/0.15.7/rustls/0.23.46/graviola'
test "$(/install/usr/bin/curl-config --ssl-backends)" = Rustls

protocols=$(/install/usr/bin/curl-config --protocols)
for protocol in DICT FILE FTP FTPS GOPHER GOPHERS HTTP HTTPS IMAP IMAPS MQTT POP3 POP3S RTSP SMB SMBS SMTP SMTPS TELNET TFTP WS WSS; do
    printf '%s\n' "$protocols" | grep -Fx "$protocol" >/dev/null
done
for protocol in LDAP LDAPS SCP SFTP; do
    if printf '%s\n' "$protocols" | grep -Fx "$protocol" >/dev/null; then
        echo "curl unexpectedly enabled $protocol" >&2
        exit 1
    fi
done
features=$(/install/usr/bin/curl-config --features)
for feature in AsynchDNS Brotli HTTP2 SSL WebSockets libpsl zlib zstd; do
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
ldd /usr/bin/git | grep -F '/install/usr/lib/libcurl.so.4'
git ls-remote https://github.com/laputa-systems/graviola.git refs/heads/laputa/main \
    | grep -F bbb6286c5bd312411a79feb165232b0b3a6b19fa >/dev/null
