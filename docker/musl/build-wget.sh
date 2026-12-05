#!/bin/sh
set -eu

# Apply laputa-systems/wget@aa6a864ab238ad9c1dd54cf7d44083be6140d193,
# generated from GNU Wget v1.25.0 commit abb989138731341e5cfd285d272b24afb60fd1a9.
# The release archive supplies generated configure files; this patch changes
# configure inputs, so regenerate the build system afterward.
sha256sum -c /patches.sha256
tar xzf /source.tar --strip-components=1
patch --batch --forward -p1 -i /wget.patch
autoreconf -fi

# Resolve only the Graviola libcurl installed by the package recipe.
PKG_CONFIG_PATH=/usr/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}
export PKG_CONFIG_PATH
curl_version=$(pkg-config --modversion libcurl)
test "$curl_version" = 8.23.0

./configure --prefix=/usr --sysconfdir=/etc --with-libidn \
    --with-ssl=libcurl --disable-ntlm --disable-nls
make -C lib -j4
make -C src -j4
make -C tests check-ftps-session-reuse check-https-alpn
make -C src install DESTDIR=/install
mkdir -p /out/usr/bin /out/etc
install -m755 /install/usr/bin/wget /out/usr/bin/wget
install -m644 doc/sample.wgetrc /out/etc/wgetrc
/out/usr/bin/wget --version > /out/wget-version
if grep -F '+ntlm' /out/wget-version; then
    echo 'wget retained NTLM support' >&2
    exit 1
fi
grep -F -- '-ntlm' /out/wget-version >/dev/null
ldd /out/usr/bin/wget > /out/wget-runtime-libraries
if grep -E 'lib(nettle|hogweed|ssl|crypto)\.so' /out/wget-runtime-libraries; then
    echo 'wget retains a forbidden cryptographic library dependency' >&2
    exit 1
fi
