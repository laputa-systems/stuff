#!/bin/sh
set -eu
tar xJf /source.tar --strip-components=1
patch -p1 -i /renameat2-fakeroot.patch
patch -p1 -i /coreutils-9.10-dash-tests.patch
FORCE_UNSAFE_CONFIGURE=1 fu_cv_sys_stat_statvfs=n CFLAGS="-O2 -I/usr/include/utmps" \
    LIBS="-lutmps -lskarnet" CONFIG_SHELL=/bin/bash ./configure --prefix=/usr --bindir=/bin \
    --sysconfdir=/etc --disable-nls --enable-no-install-program=hostname,su,kill,uptime \
    --enable-single-binary=symlinks --enable-single-binary-exceptions=env,fmt,sha512sum --without-openssl
make -j4
make install DESTDIR=/install
apk info -qL coreutils > /src/package-files
mkdir /out
cd /
while IFS= read -r file; do
    if [ -n "$file" ]; then
        cp -a --parents "$file" /out
    fi
done < /src/package-files
install -m755 /install/bin/coreutils /out/bin/coreutils
mkdir -p /out/usr/bin
install -m755 /install/bin/sha512sum /out/usr/bin/sha512sum
install -m755 /install/usr/libexec/coreutils/libstdbuf.so /out/usr/libexec/coreutils/libstdbuf.so
