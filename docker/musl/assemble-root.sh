#!/bin/sh
set -eu

root=/target
repo=$root/usr/share/apk/fleet
keys=$root/etc/apk/keys
signing=$(mktemp -d)
trap 'rm -rf "$signing"' EXIT
mkdir -p "$keys" "$repo"
gen_key type=rsa rsa_keysize=3072 filename="$signing/key" >/dev/null 2>&1
key_app_writer mode=private filename="$signing/key" output_mode=public output_file="$keys/fleet-build.pub" >/dev/null 2>&1

apk_mbedtls() {
    LD_LIBRARY_PATH=/packages/apk/usr/lib PATH="/packages/wget/usr/bin:$PATH" /packages/apk/sbin/apk "$@"
}

arch=$(apk_mbedtls --print-arch)
package() {
    payload=$1
    name=$2
    version=$3
    provides=$4
    depends=$5
    license=$6
    shift 6
    scanelf -RBF '%n#F' "/packages/$payload" > "$signing/needed"
    tr ',' '\n' < "$signing/needed" > "$signing/libraries"
    sort -u "$signing/libraries" -o "$signing/libraries"
    while read -r library; do
        case "$library" in
            '') ;;
            */*|*' '*) echo "unexpected shared library name: $library" >&2; exit 1 ;;
            *)
                case " $provides " in
                    *" so:$library="*) ;;
                    *) depends="$depends so:$library" ;;
                esac
                ;;
        esac
    done < "$signing/libraries"
    archive="$repo/$name-$version.apk"
    apk_mbedtls mkpkg --sign-key "$signing/key" -F "/packages/$payload" \
        -I "name:$name" -I "version:$version" -I "arch:$arch" -I "license:$license" \
        -I "provides:$provides" -I "depends:$depends" "$@" -o "$archive"
    apk_mbedtls --keys-dir "$keys" verify "$archive"
}

package apk laputa-apk-tools 3.0.8-r0 'apk-tools=3.0.8-r0 libapk=3.0.8-r0 so:libapk.so.3.0.0=3.0.0' 'laputa-wget ca-certificates-bundle' GPL-2.0-only
package wget laputa-wget 1.25.0-r3 'wget=1.25.0-r3 cmd:wget=1.25.0-r3' 'ca-certificates-bundle' GPL-3.0-or-later
package libcurl laputa-libcurl 8.23.0-r0 'libcurl=8.23.0-r0 so:libcurl.so.4=4.8.0' 'ca-certificates-bundle' curl
printf '%s\n' '#!/bin/sh' 'exec /bin/busybox --install -s' > "$signing/coreutils.post-deinstall"
package coreutils laputa-coreutils 9.11-r0 'coreutils=9.11-r0 coreutils-sha512sum=9.11-r0' 'coreutils-env=9.11-r0 coreutils-fmt=9.11-r0' GPL-3.0-or-later -s "post-deinstall:$signing/coreutils.post-deinstall"

apk_mbedtls --keys-dir "$keys" mkndx --sign-key "$signing/key" -o "$repo/Packages.adb" "$repo"/*.apk
apk_mbedtls --root "$root" --no-network del apk-tools
mkdir -p "$root/etc/apk/repositories.d"
printf 'ndx %s/Packages.adb\n' "$repo" > "$root/etc/apk/repositories.d/fleet.list"
apk_mbedtls --root "$root" add --no-cache \
    laputa-apk-tools laputa-coreutils laputa-libcurl laputa-wget
printf '%s\n' 'ndx /usr/share/apk/fleet/Packages.adb' > "$root/etc/apk/repositories.d/fleet.list"
