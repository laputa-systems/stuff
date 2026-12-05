#!/bin/sh
set -eu

archive=${1:?expected distribution component archive}
checksum=${2:?expected distribution archive SHA-256}
candidate=${3:?expected rebuilt Cargo executable}
output=${4:?expected output archive}
: "${TMPDIR:?set TMPDIR to a scratch directory}"
scratch=$(mktemp -d "$TMPDIR/cargo-component.XXXXXXXX")
temporary_output=
cleanup() {
    if [ -n "$temporary_output" ]; then rm -f "$temporary_output"; fi
    rm -r "$scratch" || echo "could not remove $scratch" >&2
}
interrupt() { trap - EXIT "$1"; cleanup; kill -s "$1" "$$"; }
trap cleanup EXIT
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt TERM' TERM

system=$(uname -s)
case "$system" in
    Linux)
        LC_ALL=C readelf --dynamic --wide "$candidate" > "$scratch/dynamic"
        awk '/\(NEEDED\)/ && /\[lib(ssl|crypto)\.so(\.[^]]+)?\]/ {
            print "Cargo links an OpenSSL library: " $NF > "/dev/stderr"
            rejected = 1
        } END {exit rejected}' "$scratch/dynamic"
        printf '%s  %s\n' "$checksum" "$archive" > "$scratch/checksum"
        sha256sum -c "$scratch/checksum"
        tar -xJf "$archive" -C "$scratch"
        ;;
    Darwin)
        printf '%s  %s\n' "$checksum" "$archive" > "$scratch/checksum"
        sha256sum -c "$scratch/checksum" || { echo "Darwin Cargo archive checksum mismatch" >&2; exit 1; }
        provider_prefix=${5:?expected Darwin static provider prefix}
        script_dir=$(CDPATH='' cd -P "$(dirname "$0")" && pwd)
        python3 "$script_dir/../darwin/check-static-providers.py" "$provider_prefix"
        arches=$(lipo -archs "$candidate")
        case " $arches " in *" arm64 "*) ;; *) echo "Cargo does not contain arm64 code" >&2; exit 1 ;; esac
        otool -arch arm64 -l "$candidate" > "$scratch/load-commands"
        awk '
            $1 == "cmd" && $2 == "LC_BUILD_VERSION" { build=1; platform=""; next }
            $1 == "cmd" && $2 == "LC_VERSION_MIN_MACOSX" { build=2; next }
            build == 1 && $1 == "platform" { platform=$2; next }
            build == 1 && $1 == "minos" {
                if (platform != "1" && platform != "MACOS") exit 1
                if ($2 !~ /^[0-9]+\.[0-9]+(\.[0-9]+)?$/) exit 1
                split($2, version, "."); if (version[1] > 11 || (version[1] == 11 && (version[2] > 0 || version[3] > 0))) exit 1
                found=1; build=0
            }
            build == 2 && $1 == "version" {
                if ($2 !~ /^[0-9]+\.[0-9]+(\.[0-9]+)?$/) exit 1
                split($2, version, "."); if (version[1] > 11 || (version[1] == 11 && (version[2] > 0 || version[3] > 0))) exit 1
                found=1; build=0
            }
            END {if (!found) exit 1}
        ' "$scratch/load-commands" || { echo "Cargo does not target macOS 11" >&2; exit 1; }
        otool -arch arm64 -L "$candidate" > "$scratch/dependencies"
        awk '
            NR > 1 {
                dependency=$1
                lower=tolower(dependency)
                if (lower ~ /(^|\/)(lib)?(curl|git2|ssh2|ssl|crypto|tls|rustls|graviola|gnutls|mbedtls|openssl|libressl|boringssl|aws[-_]lc)[.0-9_-]/ ||
                    (dependency !~ /^\/usr\/lib\// && dependency !~ /^\/System\/Library\//)) {
                    print "Cargo has a non-system or provider dependency: " dependency > "/dev/stderr"
                    rejected=1
                }
            }
            END {exit rejected}
        ' "$scratch/dependencies"
        nm -arch arm64 -g "$candidate" > "$scratch/symbols"
        awk '
            $2 ~ /^[TDBS]$/ && $3 ~ /^_(SSL_|OPENSSL_|CRYPTO_|EVP_|mbedtls_|gnutls_|aws_lc_)/ {
                print "Cargo defines an alternate crypto provider symbol: " $3 > "/dev/stderr"
                rejected=1
            }
            END {exit rejected}
        ' "$scratch/symbols"
        if awk '$2 == "T" && $3 != "__mh_execute_header" { found=1 } END { exit !found }' "$scratch/symbols"; then
            for symbol in rustls_graviola_sha256 rustls_graviola_sha256_new \
                libssh2_graviola_backend libssh2_graviola_ed25519_sign; do
                awk -v symbol="_$symbol" '$2 == "T" && $3 == symbol { found=1 } END { exit !found }' \
                    "$scratch/symbols" || { echo "Cargo lacks static provider marker: $symbol" >&2; exit 1; }
            done
        else
            echo "Cargo static markers are stripped; using provider preflight and runtime identity" >&2
        fi
        umask 022
        tar -xf "$archive" -C "$scratch"
        ;;
    *) echo "unsupported packaging system: $system" >&2; exit 1 ;;
esac
"$candidate" -Vv > "$scratch/version"
host=$(awk '/^host:/ {print $2}' "$scratch/version")
case "$host" in
    x86_64-unknown-linux-musl|aarch64-unknown-linux-musl)
        test "$system" = Linux || { echo "Cargo host does not match packaging system" >&2; exit 1; }
        ;;
    aarch64-apple-darwin)
        test "$system" = Darwin || { echo "Cargo host does not match packaging system" >&2; exit 1; }
        ;;
    *) echo "unsupported Cargo host: $host" >&2; exit 1 ;;
esac
component=cargo-nightly-$host
binary="$scratch/$component/cargo/bin/cargo"
"$binary" -Vv > "$scratch/distribution"
fields='/^(cargo |release:|commit-hash:|commit-date:|host:)/'
awk "$fields" "$scratch/version" > "$scratch/rebuilt-id"
awk "$fields" "$scratch/distribution" > "$scratch/distribution-id"
diff -u "$scratch/distribution-id" "$scratch/rebuilt-id"
awk '/^libcurl:.*rustls-ffi\/0\.15\.7\/rustls\/0\.23\.46\/graviola/ {ok=1} END {exit !ok}' "$scratch/version"
if [ "$system" = Darwin ]; then
    awk '/^ssl:/ && tolower($0) ~ /(openssl|libressl|boringssl|aws-lc|gnutls|mbedtls)/ {exit 1}' "$scratch/version" || {
        echo "Cargo reports an alternate crypto provider" >&2
        exit 1
    }
fi
install -m755 "$candidate" "$binary"
if [ "$system" = Darwin ]; then
    python3 "$script_dir/archive-cargo-component.py" "$scratch/$component" "$scratch/component.tar"
    if [ -d "$output" ]; then echo "Cargo component output is a directory" >&2; exit 1; fi
    temporary_output=$(mktemp "${output}.tmp.XXXXXXXX")
    xz -T1 -3 -c "$scratch/component.tar" > "$temporary_output"
    chmod 644 "$temporary_output"
    mv -f "$temporary_output" "$output"
    temporary_output=
else
    tar --sort=name --format=gnu --owner=0 --group=0 --numeric-owner --mtime=@0 \
        -cf "$scratch/component.tar" -C "$scratch" "$component"
    xz -T1 -3 -c "$scratch/component.tar" > "$scratch/component.tar.xz"
    mv "$scratch/component.tar.xz" "$output"
fi
