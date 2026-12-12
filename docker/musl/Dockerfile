ARG BASE_IMAGE=alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6
ARG MUSL_TOOLCHAIN_IMAGE=ghcr.io/joshuarli/musl-toolchain@sha256:38625d7a9d0fdba8721e580bea01247719f06aa121c6d126f449f68ba330b607
FROM oci.17166969.xyz/owned-tools@sha256:17b15658eaa48a259182d74f7b3cef5269a3f706f88a29ac07ce511db32ede1e AS tools
FROM ${BASE_IMAGE} AS upstream
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub
FROM upstream AS package-build
COPY --from=tools /opt/laputa /opt/laputa
ENV PATH="/opt/laputa/bin:$PATH" CC=clang LD=/opt/laputa/bin/ld.lld AR=llvm-ar RANLIB=llvm-ranlib NM=llvm-nm LDFLAGS=-fuse-ld=lld
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    acl-dev=2.3.2-r1 \
    attr-dev=2.5.2-r2 \
    bash=5.3.9-r1 \
    brotli-dev=1.2.1-r0 \
    c-ares-dev=1.34.9-r0 \
    coreutils=9.11-r0 \
    libidn2-dev=2.3.8-r0 \
    libgcc=15.2.0-r5 \
    libpsl-dev=0.21.5-r3 \
    linux-headers=7.0.0-r1 \
    lua5.3=5.3.6-r6 \
    make=4.4.1-r4 \
    musl-dev=1.2.6-r3 \
    nghttp2-dev=1.70.0-r0 \
    patch=2.8.1-r0 \
    pcre2-dev=10.49-r0 \
    perl=5.42.3-r0 \
    pkgconf=2.5.1-r0 \
    utmps-dev=0.1.3.3-r0 \
    xz=5.8.5-r0 \
    zlib-dev=1.4-r0 \
    zstd-dev=1.6.0-r1
RUN ln -s libgcc_s.so.1 /usr/lib/libgcc_s.so \
    && llvm-ar rcs /usr/lib/libutil.a
WORKDIR /src

FROM ghcr.io/joshuarli/musl-toolchain@sha256:38625d7a9d0fdba8721e580bea01247719f06aa121c6d126f449f68ba330b607 AS build-keygen
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub
ADD --checksum=sha256:934d9de71c6935eecfded7ea68ee7d37d5f60f60ca127a984b0bf5972abbb3f7 https://codeload.github.com/laputa-systems/buildlib/tar.gz/e17359d523dcc5eaa2639e675b98c40b3a17294d /buildlib.tar.gz
ADD --checksum=sha256:99fbfd556e2f7be427587d9968a26d6379923599984810dc2173f04506976705 https://raw.githubusercontent.com/laputa-systems/stuff/d5da313964cb7e9fa3b1039837f7313438b1a297/.github/tools.lock.json /tools.lock.json
ADD --checksum=sha256:793342e8239a26e62447728fbc47e1abdf6e2d94818a576c21a2f8267a67a20e https://codeload.github.com/laputa-systems/apk-tools/tar.gz/7b0d38a411f50a88bfbda76811760f70bfabd462 /apk-tools.tar.gz
WORKDIR /src
RUN mkdir /buildlib \
    && tar -xf /buildlib.tar.gz -C /buildlib --strip-components=1 \
    && tar -xf /apk-tools.tar.gz --strip-components=1 \
    && target="$(rustc --print host-tuple)" \
    && bindir="$(PYTHONPATH=/buildlib/src python3 -m buildlib tools install kache --lock /tools.lock.json --cache /tools --target "$target")" \
    && ln -s "$bindir" /opt/kache \
    && cd graviola-bridge \
    && RUSTC_WRAPPER=/opt/kache/kache RUSTFLAGS="-Clink-arg=--ld-path=/opt/mold/bin/mold" cargo build --locked --release --target "$target" --bin apk-graviola-keygen -j1 \
    && install -m755 "target/$target/release/apk-graviola-keygen" /apk-graviola-keygen

FROM build-keygen AS build-apk
ARG TARGETARCH
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    linux-headers=7.0.0-r1 lua5.3=5.3.6-r6 pkgconf=2.5.1-r0 zlib-dev=1.4-r0 zstd-dev=1.6.0-r1
RUN case "$TARGETARCH" in \
        amd64) target=x86_64-unknown-linux-musl; sum=b6e6dd2d31f360d5776211a1fe78fc8ca8b3ca1d720d438d7b2cbd14a39b539f ;; \
        arm64) target=aarch64-unknown-linux-musl; sum=62b14031f6c4be4a03535cb9d01c6727b31407ba0c3a5697b043ea965f90dba4 ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /gluon.tar.xz "https://github.com/laputa-systems/gluon/releases/download/release-963a77c211ac118fb8ba75ba58fc66db94153b27/gluon-$target.tar.xz" \
    && echo "$sum  /gluon.tar.xz" | sha256sum -c - \
    && tar -xJf /gluon.tar.xz -C /usr/local/bin meson ninja \
    && rm /gluon.tar.xz
ENV PATH="/usr/local/bin:$PATH" RUSTC_WRAPPER=/opt/kache/kache RUSTFLAGS="-Clink-arg=--ld-path=/opt/mold/bin/mold"
WORKDIR /apk-src
COPY --from=build-keygen /apk-tools.tar.gz /source.tar
COPY build-apk.sh /build.sh
RUN sh /build.sh

FROM ${MUSL_TOOLCHAIN_IMAGE} AS build-rustls
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    patch=2.8.1-r0
ADD --checksum=sha256:934d9de71c6935eecfded7ea68ee7d37d5f60f60ca127a984b0bf5972abbb3f7 https://codeload.github.com/laputa-systems/buildlib/tar.gz/e17359d523dcc5eaa2639e675b98c40b3a17294d /buildlib.tar.gz
ADD --checksum=sha256:99fbfd556e2f7be427587d9968a26d6379923599984810dc2173f04506976705 https://raw.githubusercontent.com/laputa-systems/stuff/d5da313964cb7e9fa3b1039837f7313438b1a297/.github/tools.lock.json /tools.lock.json
RUN mkdir /buildlib \
    && tar -xf /buildlib.tar.gz -C /buildlib --strip-components=1 \
    && target="$(rustc --print host-tuple)" \
    && bindir="$(PYTHONPATH=/buildlib/src python3 -m buildlib tools install kache --lock /tools.lock.json --cache /tools --target "$target")" \
    && ln -s "$bindir" /opt/kache
ENV RUSTC_WRAPPER=/opt/kache/kache RUSTFLAGS="-Clink-arg=--ld-path=/opt/mold/bin/mold" CARGO_BUILD_JOBS=1
ADD --checksum=sha256:5caaf00113ba0819fba5a07cb6d68dee02c836f55a99789500939239c9953e5d https://static.crates.io/crates/rustls-ffi/rustls-ffi-0.15.7.crate /rustls-ffi.crate
COPY rustls/ /rustls-patches/
COPY build-rustls.sh /build-rustls.sh
RUN sh /build-rustls.sh

FROM package-build AS build-curl
COPY --from=build-rustls /out /usr
COPY rustls/test-graviola-sha256.c /test-graviola-sha256.c
RUN pkg-config --libs rustls > /rustls-link-flags \
    && xargs clang /test-graviola-sha256.c -o /test-graviola-sha256 < /rustls-link-flags \
    && /test-graviola-sha256
ARG CURL_COMMIT=97b0ea35e8c5b88702a62d343b3569a30193f350
ADD --checksum=sha256:8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5 https://curl.se/download/curl-8.23.0.tar.xz /source.tar
COPY curl/patches.sha256 /curl/patches.sha256
COPY curl/0001-rustls-capath.patch /curl/0001-rustls-capath.patch
COPY curl/0002-rustls-capath-parse-errors.patch /curl/0002-rustls-capath-parse-errors.patch
COPY curl/0003-rustls-public-key-pins.patch /curl/0003-rustls-public-key-pins.patch
COPY curl/0004-rustls-session-cache.patch /curl/0004-rustls-session-cache.patch
COPY curl/0005-rustls-graviola-streaming-sha256.patch /curl/0005-rustls-graviola-streaming-sha256.patch
ENV CURL_COMMIT=${CURL_COMMIT}
COPY build-curl.sh /build.sh
RUN sh /build.sh

FROM oci.17166969.xyz/owned-tools@sha256:17b15658eaa48a259182d74f7b3cef5269a3f706f88a29ac07ce511db32ede1e AS graviola-python

FROM build-curl AS verify-curl-private
COPY --from=graviola-python /opt/laputa/cpython /opt/laputa/cpython
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    ca-certificates-bundle=20261020-r0 git=2.54.1-r0
ENV LD_LIBRARY_PATH=/install/usr/lib
COPY verify-curl.sh /verify-curl.sh
COPY verify-curl-server.py /verify-curl-server.py
COPY tls-fixtures/ /tls-fixtures/
RUN --network=none sh /verify-curl.sh

FROM verify-curl-private AS verify-curl-tls
RUN /install/usr/bin/curl --fail --silent --show-error --proto '=https' --tlsv1.2 https://github.com/laputa-systems/graviola >/dev/null \
    && /usr/bin/git ls-remote --exit-code https://github.com/laputa-systems/graviola.git refs/heads/laputa/main >/dev/null \
    && { status=0; /install/usr/bin/curl --silent --show-error https://self-signed.badssl.com/ >/dev/null || status=$?; test "$status" -eq 60; }

FROM package-build AS build-coreutils
ADD --checksum=sha256:394024eda0a5955217ceda9cd1201e65dc8fa3aa29c2951135a49521d57c3cc3 https://ftp.gnu.org/gnu/coreutils/coreutils-9.11.tar.xz /source.tar
ADD --checksum=sha256:234e616a26d549978b93a3b1f52b265cb2361181d889572445ad3ae7d99ee9fd https://raw.githubusercontent.com/alpinelinux/aports/cfb6d6707229d0229667025f983ba271d3c02bec/main/coreutils/renameat2-fakeroot.patch /renameat2-fakeroot.patch
ADD --checksum=sha256:acfc2734f78c29b614bbb462ba5f0a2cd84c5cb4e3d65ff680a24aec0b0af0ae https://raw.githubusercontent.com/alpinelinux/aports/cfb6d6707229d0229667025f983ba271d3c02bec/main/coreutils/coreutils-9.10-dash-tests.patch /coreutils-9.10-dash-tests.patch
COPY build-coreutils.sh /build.sh
RUN sh /build.sh

FROM package-build AS build-wget
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    autoconf=2.73-r0 autoconf-archive=2024.10.16-r1 automake=1.18.1-r1 gettext-dev=1.0-r0 gpgme-dev=2.3.1-r0
COPY --from=build-rustls /out /usr
COPY --from=build-curl /install/usr /usr
COPY --from=graviola-python /opt/laputa/cpython /opt/laputa/cpython
ENV PATH="/opt/laputa/cpython/bin:$PATH"
ADD --checksum=sha256:766e48423e79359ea31e41db9e5c289675947a7fcf2efdcedb726ac9d0da3784 https://ftp.gnu.org/gnu/wget/wget-1.25.0.tar.gz /source.tar
COPY wget/0001-graviola-transport.patch /wget.patch
COPY wget/patches.sha256 /patches.sha256
COPY build-wget.sh /build.sh
RUN --network=none sh /build.sh

FROM package-build AS assemble
COPY --from=build-keygen /apk-graviola-keygen /usr/local/bin/apk-graviola-keygen
COPY --from=upstream / /target/
COPY --from=build-apk /out /packages/apk
COPY --from=verify-curl-private /out /packages/libcurl
COPY --from=build-coreutils /out /packages/coreutils
COPY --from=build-wget /out /packages/wget
COPY assemble-root.sh /assemble-root.sh
RUN sh /assemble-root.sh

FROM scratch AS alpine
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub
COPY --from=assemble /target/ /
CMD ["/bin/sh"]

FROM alpine AS native-toolchain

ARG TARGETARCH
ARG MUSL_VERSION=1.2.6
ARG MUSL_SHA256=d585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a
ARG LLVM_VERSION=23.1.5
ARG LLVM_RELEASE_SHA=4c2254e
ARG LLVM_X86_64_SHA256=9f599abd0caf81df64fdf70442ef2c39cb701d346030643193b39a743ad43ce0
ARG LLVM_AARCH64_SHA256=187e71574399adaedd6077ffb5e4b20900aa29f32c3f131db2f4440273b75444
ARG MOLD_VERSION=3.0.0
ARG MOLD_RELEASE_SHA=967cac2
ARG MOLD_X86_64_SHA256=906086a5a1ee4243685a06d8f3a74eeda870e05eb5e4b0b527e4accd58dfaf57
ARG MOLD_AARCH64_SHA256=aa5f79f53724025e158e500f01bdabe08b7ecbf61672a7fb34aa8d43f42c80b9
ARG RUSTUP_VERSION=1.29.1
ARG RUSTUP_X86_64_SHA256=331228566cc931f32cd684f9bebc5956a5e5d7394c8d5de595f196a658ab98e6
ARG RUSTUP_AARCH64_SHA256=1ddf36182ac5d1782dbeefcb9bea7f5f9412d88f4a0d5047b1564a223624e8c6

RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    bash=5.3.9-r1 \
    binutils=2.45.1-r1 \
    bubblewrap=0.12.0-r0 \
    ca-certificates-bundle=20261020-r0 \
    cmake=4.2.3-r0 \
    curl=8.23.0-r0 \
    file=5.47-r2 \
    git=2.54.1-r0 \
    libgcc=15.2.0-r5 \
    make=4.4.1-r4 \
    musl-dev=1.2.6-r3 \
    pax-utils=1.3.9-r1 \
    tar=1.35-r5 \
    tzdata=2026f-r0 \
    xz=5.8.5-r0 \
    zlib=1.4-r0

COPY --from=tools /opt/laputa/cpython /opt/laputa/cpython
RUN ln -s /opt/laputa/cpython/bin/python3 /usr/bin/python3

RUN ar rcs /usr/lib/libutil.a \
    && ln -s libgcc_s.so.1 /usr/lib/libgcc_s.so

RUN case "$TARGETARCH" in \
        amd64) arch=x86_64; sum="$LLVM_X86_64_SHA256" ;; \
        arm64) arch=aarch64; sum="$LLVM_AARCH64_SHA256" ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /tmp/llvm.tar.xz "https://github.com/laputa-systems/llvm-prebuilt-musl/releases/download/llvm-musl-${LLVM_VERSION}-${LLVM_RELEASE_SHA}/clang+llvm-${LLVM_VERSION}-${arch}-linux-musl.tar.xz" \
    && echo "$sum  /tmp/llvm.tar.xz" | sha256sum -c - \
    && mkdir -p /opt/llvm-musl \
    && tar -xJf /tmp/llvm.tar.xz -C /opt/llvm-musl --strip-components=1 \
    && test -f /opt/llvm-musl/lib/libclang.so \
    && rm /tmp/llvm.tar.xz

RUN for target in x86_64-unknown-linux-musl aarch64-unknown-linux-musl; do \
        stub_dir="/usr/lib/musl-crt/$target"; \
        mkdir -p "$stub_dir"; \
        for obj in crtbegin.o crtbeginS.o crtbeginT.o crtend.o crtendS.o; do \
            /opt/llvm-musl/bin/clang --target="$target" -x c -c /dev/null -o "$stub_dir/$obj"; \
        done; \
    done

COPY musl/0001-static-pie-relro.patch musl/test-static-pie-relro.c /tmp/

RUN case "$TARGETARCH" in \
        amd64) arch=x86_64 ;; \
        arm64) arch=aarch64 ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /tmp/musl.tar.gz "https://distfiles.alpinelinux.org/distfiles/v3.24/musl-${MUSL_VERSION}.tar.gz" \
    && echo "$MUSL_SHA256  /tmp/musl.tar.gz" | sha256sum -c - \
    && mkdir /tmp/musl-src \
    && tar -xzf /tmp/musl.tar.gz -C /tmp/musl-src --strip-components=1 \
    && cd /tmp/musl-src \
    && git apply /tmp/0001-static-pie-relro.patch \
    && CC=/opt/llvm-musl/bin/clang \
        AR=/opt/llvm-musl/bin/llvm-ar \
        RANLIB=/opt/llvm-musl/bin/llvm-ranlib \
        LIBCC="$(/opt/llvm-musl/bin/clang --rtlib=compiler-rt --print-libgcc-file-name)" \
        ./configure --prefix=/opt/musl-llvm --target="$arch" --disable-shared \
    && make -j"$(nproc)" \
    && make install \
    && stub_dir="/usr/lib/musl-crt/${arch}-unknown-linux-musl" \
    && for obj in libc.a crt1.o rcrt1.o Scrt1.o crti.o crtn.o; do \
        cp "/opt/musl-llvm/lib/$obj" "/usr/lib/$obj" || exit 1; \
    done \
    && cp /usr/lib/rcrt1.o /opt/llvm-musl/lib/musl/rcrt1.o \
    && cmp /opt/musl-llvm/lib/rcrt1.o /usr/lib/rcrt1.o \
    && cmp /opt/musl-llvm/lib/rcrt1.o /opt/llvm-musl/lib/musl/rcrt1.o \
    && cp /opt/llvm-musl/lib/libunwind.a "$stub_dir/libunwind.a" \
    && for config in clang.cfg:none clang++.cfg:libunwind; do \
        printf '%s\n' "-B$stub_dir" "-L$stub_dir" --rtlib=compiler-rt "--unwindlib=${config#*:}" >> "/opt/llvm-musl/bin/${config%%:*}"; \
    done \
    && /opt/llvm-musl/bin/clang -fuse-ld=lld -fPIE -static-pie -Wl,-z,relro \
        /tmp/test-static-pie-relro.c -o /tmp/static-pie-relro \
    && /tmp/static-pie-relro \
    && /opt/llvm-musl/bin/clang -fuse-ld=lld -fPIE -static-pie -Wl,-z,norelro \
        /tmp/test-static-pie-relro.c -o /tmp/static-pie-no-relro \
    && /tmp/static-pie-no-relro no-relro \
    && cd / \
    && rm -rf /tmp/musl.tar.gz /tmp/musl-src /opt/musl-llvm \
        /tmp/0001-static-pie-relro.patch /tmp/test-static-pie-relro.c \
        /tmp/static-pie-relro /tmp/static-pie-no-relro

RUN case "$TARGETARCH" in \
        amd64) arch=x86_64; sum="$MOLD_X86_64_SHA256" ;; \
        arm64) arch=aarch64; sum="$MOLD_AARCH64_SHA256" ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /tmp/mold.tar.xz "https://github.com/joshuarli/mold/releases/download/mold-musl-${MOLD_VERSION}-${MOLD_RELEASE_SHA}/mold-${MOLD_VERSION}-${arch}-linux-musl.tar.xz" \
    && echo "$sum  /tmp/mold.tar.xz" | sha256sum -c - \
    && mkdir -p /opt/mold \
    && tar -xJf /tmp/mold.tar.xz -C /opt/mold --strip-components=1 \
    && /opt/mold/bin/mold --version \
    && rm /tmp/mold.tar.xz

ENV PATH="/opt/llvm-musl/bin:/opt/mold/bin:/root/.cargo/bin:$PATH" \
    CC="/opt/llvm-musl/bin/clang" \
    CXX="/opt/llvm-musl/bin/clang++" \
    AR="/opt/llvm-musl/bin/llvm-ar" \
    RANLIB="/opt/llvm-musl/bin/llvm-ranlib" \
    LIBRARY_PATH="/opt/llvm-musl/lib" \
    LIBCLANG_PATH="/opt/llvm-musl/lib" \
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER="/opt/llvm-musl/bin/clang" \
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER="/opt/llvm-musl/bin/clang"

FROM native-toolchain AS bootstrap-rust
RUN case "$TARGETARCH" in \
        amd64) arch=x86_64; sum="$RUSTUP_X86_64_SHA256" ;; \
        arm64) arch=aarch64; sum="$RUSTUP_AARCH64_SHA256" ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /tmp/rustup-init "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${arch}-unknown-linux-musl/rustup-init" \
    && echo "$sum  /tmp/rustup-init" | sha256sum -c - \
    && chmod +x /tmp/rustup-init \
    && /tmp/rustup-init -y --default-toolchain none \
    && rm /tmp/rustup-init

ARG RUST_CHANNEL
COPY rust-toolchain.toml /tmp/rust-toolchain.toml
RUN channel="${RUST_CHANNEL:-$(awk -F'"' '/^channel/ {print $2}' /tmp/rust-toolchain.toml)}" \
    && test -n "$channel" \
    && rustup toolchain install "$channel" \
        --target x86_64-unknown-linux-musl \
        --target aarch64-unknown-linux-musl \
        --component rust-src \
    && rustup default "$channel" \
    && rm /tmp/rust-toolchain.toml

RUN host_target="$(rustc -vV | awk '/^host:/ {print $2}')" \
    && host_libdir="$(rustc --print target-libdir)" \
    && for obj in crtbegin.o crtbeginS.o crtbeginT.o crtend.o crtendS.o; do \
        ln -sf "/usr/lib/musl-crt/$host_target/$obj" "$host_libdir/$obj"; \
    done \
    && for obj in crt1.o rcrt1.o Scrt1.o crti.o crtn.o; do \
        ln -sf "/usr/lib/$obj" "$host_libdir/self-contained/$obj"; \
    done

FROM bootstrap-rust AS rust-build
ADD --checksum=sha256:934d9de71c6935eecfded7ea68ee7d37d5f60f60ca127a984b0bf5972abbb3f7 https://codeload.github.com/laputa-systems/buildlib/tar.gz/e17359d523dcc5eaa2639e675b98c40b3a17294d /buildlib.tar.gz
ADD --checksum=sha256:99fbfd556e2f7be427587d9968a26d6379923599984810dc2173f04506976705 https://raw.githubusercontent.com/laputa-systems/stuff/d5da313964cb7e9fa3b1039837f7313438b1a297/.github/tools.lock.json /tools.lock.json
RUN mkdir /buildlib \
    && tar -xf /buildlib.tar.gz -C /buildlib --strip-components=1 \
    && target="$(rustc --print host-tuple)" \
    && bindir="$(PYTHONPATH=/buildlib/src python3 -m buildlib tools install kache --lock /tools.lock.json --cache /tools --target "$target")" \
    && ln -s "$bindir" /opt/kache
ENV RUSTC_WRAPPER=/opt/kache/kache RUSTFLAGS="-Clink-arg=--ld-path=/opt/mold/bin/mold" CARGO_BUILD_JOBS=1
WORKDIR /build

FROM rust-build AS build-rustup
ARG RUSTUP_SOURCE_REV=c162cc6c769c10a16ecd1d803de378bc614a1acf
ADD --checksum=sha256:19e2a5c89601ca0b4ebecbfbef1f102015ef42f9ad727943d670f9d887709ff8 https://codeload.github.com/laputa-systems/rustup/tar.gz/${RUSTUP_SOURCE_REV} /rustup.tar.gz
RUN tar -xf /rustup.tar.gz --strip-components=1 \
    && git init -q \
    && git fetch --depth 2 https://github.com/laputa-systems/rustup.git "$RUSTUP_SOURCE_REV" "refs/tags/$RUSTUP_VERSION:refs/tags/$RUSTUP_VERSION" \
    && git reset --mixed FETCH_HEAD \
    && actual_rev="$(git rev-parse HEAD)" \
    && test "$actual_rev" = "$RUSTUP_SOURCE_REV" \
    && git merge-base --is-ancestor "$RUSTUP_VERSION" HEAD \
    && git diff --quiet \
    && untracked="$(git ls-files --others)" \
    && test -z "$untracked" \
    && target="$(rustc --print host-tuple)" \
    && cargo build --locked --release --bin rustup-init --target "$target" \
           --no-default-features --features reqwest-rustls-graviola,no-self-update \
    && install -Dm755 "target/$target/release/rustup-init" /out/rustup-init

FROM build-rustls AS build-graviola-native
ARG LIBSSH2_COMMIT=891fed4e00b47940f63b9703dc715cab315aa3f4
ARG LIBGIT2_COMMIT=2d3712b1645f20bf50ea5bb03b4f07679bc5ef05
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    pkgconf=2.5.1-r0 zlib-dev=1.4-r0
COPY --from=graviola-python /opt/laputa/cmake /opt/cmake
ENV PATH="/opt/cmake/bin:$PATH" \
    PKG_CONFIG_PATH=/usr/lib/pkgconfig:/usr/local/lib/pkgconfig
ADD --checksum=sha256:6bff80327c89ecd68990c34150dbcb388afaa2191938e18be0e2d5eddf0bae1f https://codeload.github.com/laputa-systems/libssh2/tar.gz/${LIBSSH2_COMMIT} /libssh2.tar.gz
ADD --checksum=sha256:5dcb3b9604cf326ae46f395ec4f5fa2b7dafaa3eddcdff896fa63344a778fb01 https://codeload.github.com/laputa-systems/libgit2/tar.gz/${LIBGIT2_COMMIT} /libgit2.tar.gz
COPY --from=build-rustls /out /usr
COPY build-graviola-native.sh /build-graviola-native.sh
RUN sh /build-graviola-native.sh

FROM scratch AS graviola-native-artifacts
COPY --from=build-graviola-native /out/usr /usr
COPY --from=build-graviola-native /out/usr/local /usr/local

FROM build-graviola-native AS build-cargo
ARG CARGO_COMMIT=c07ac2c4d12237effc4b94f4543769b421790045
ARG CARGO_SOURCE_SHA256=3d44903b4663b6e908cce764796b13414d09d57b51353d3cf66ff955e59afdb4
ADD --checksum=sha256:${CARGO_SOURCE_SHA256} https://codeload.github.com/rust-lang/cargo/tar.gz/${CARGO_COMMIT} /cargo.tar.gz
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    brotli-dev=1.2.1-r0 \
    c-ares-dev=1.34.9-r0 \
    libidn2-dev=2.3.8-r0 \
    libpsl-dev=0.21.5-r3 \
    nghttp2-dev=1.70.0-r0 \
    patch=2.8.1-r0 \
    pkgconf=2.5.1-r0 \
    rust-bindgen=0.72.1-r1 \
    zlib-dev=1.4-r0 \
    zstd-dev=1.6.0-r1
RUN mkdir -p /cargo-source
ADD --checksum=sha256:1f1f6fe01327a2f7a1d6ee519c14651f79530aa4d64e870f4cf672efe697bea5 https://static.crates.io/crates/git2-curl/git2-curl-0.22.0.crate /cargo-source/git2-curl.crate
ADD --checksum=sha256:23c7391e4b9f4ffab1a624223cc1d7385ff9a678f490768add717de7ea2f4d89 https://static.crates.io/crates/libgit2-sys/libgit2-sys-0.18.7%2B1.9.6.crate /cargo-source/libgit2-sys.crate
ADD --checksum=sha256:94fa81ffb1fc35af08b31f0c65f2f68123f517acb234192b1ce23b92747fa0ce https://codeload.github.com/laputa-systems/ssh2-rs/tar.gz/a28a636341453f76fec15439a3fd4af887998899 /cargo-source/ssh2-rs.tar.gz
COPY --from=build-curl /install/usr/include/curl /usr/include/curl
COPY --from=build-curl /install/usr/lib/pkgconfig/libcurl.pc /usr/lib/pkgconfig/libcurl.pc
COPY --from=build-curl /install/usr/bin/curl-config /usr/bin/curl-config
COPY --from=build-curl /out/usr/lib /usr/lib
COPY --from=build-rustls /out /usr
COPY --from=build-graviola-native /out/usr /usr
COPY --from=build-graviola-native /out/usr/local /usr/local
COPY cargo/patches /cargo-manifest-patches
COPY cargo/0001-native-graviola-backends.patch /cargo-manifest-patches/0001-native-graviola-backends.patch
COPY build-cargo.sh /build-cargo.sh
RUN sh /build-cargo.sh

FROM scratch AS cargo-artifacts
COPY --from=build-cargo /out/cargo /cargo
COPY --from=build-cargo /out/rebuilt-version /rebuilt-version
COPY --from=build-cargo /out/cargo-runtime-libraries /cargo-runtime-libraries

FROM build-graviola-native AS build-september-providers
RUN rustup toolchain install nightly-2026-09-15 --profile minimal \
    && rustup default nightly-2026-09-15
RUN host_libdir="$(rustc --print target-libdir)" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so.1" \
    && ln -sf /usr/lib/libc.so "$host_libdir/libc.so"
RUN rm -rf /build/rustls-ffi \
    && sh /build-rustls.sh \
    && target="$(rustc --print host-tuple)" \
    && RUSTFLAGS="$RUSTFLAGS -Zstaticlib-rename-internal-symbols" cargo build --locked --release --target "$target" -j1 \
        --manifest-path /build/libssh2-source/graviola-bridge/Cargo.toml \
        --target-dir /build/libssh2-september-target \
    && install -m644 "/build/libssh2-september-target/$target/release/libgraviola_ssh2_bridge.a" \
        /out/usr/local/lib/libgraviola_ssh2_bridge.a

FROM build-september-providers AS build-cargo-september
ENV CARGO_COMMIT=7941be6fb416b4cd9666aef7b858dfea25587a8c
ADD --checksum=sha256:f0b018db15851b883544b264c2f37c18ef185aa4ccb1cf8e0b18ecfe63ad0561 https://codeload.github.com/rust-lang/cargo/tar.gz/7941be6fb416b4cd9666aef7b858dfea25587a8c /cargo.tar.gz
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    brotli-dev=1.2.1-r0 \
    c-ares-dev=1.34.9-r0 \
    libidn2-dev=2.3.8-r0 \
    libpsl-dev=0.21.5-r3 \
    nghttp2-dev=1.70.0-r0 \
    patch=2.8.1-r0 \
    pkgconf=2.5.1-r0 \
    rust-bindgen=0.72.1-r1 \
    zlib-dev=1.4-r0 \
    zstd-dev=1.6.0-r1
RUN mkdir -p /cargo-source
ADD --checksum=sha256:1f1f6fe01327a2f7a1d6ee519c14651f79530aa4d64e870f4cf672efe697bea5 https://static.crates.io/crates/git2-curl/git2-curl-0.22.0.crate /cargo-source/git2-curl.crate
ADD --checksum=sha256:23c7391e4b9f4ffab1a624223cc1d7385ff9a678f490768add717de7ea2f4d89 https://static.crates.io/crates/libgit2-sys/libgit2-sys-0.18.7%2B1.9.6.crate /cargo-source/libgit2-sys.crate
ADD --checksum=sha256:94fa81ffb1fc35af08b31f0c65f2f68123f517acb234192b1ce23b92747fa0ce https://codeload.github.com/laputa-systems/ssh2-rs/tar.gz/a28a636341453f76fec15439a3fd4af887998899 /cargo-source/ssh2-rs.tar.gz
COPY --from=build-curl /install/usr/include/curl /usr/include/curl
COPY --from=build-curl /install/usr/lib/pkgconfig/libcurl.pc /usr/lib/pkgconfig/libcurl.pc
COPY --from=build-curl /install/usr/bin/curl-config /usr/bin/curl-config
COPY --from=build-curl /out/usr/lib /usr/lib
COPY --from=build-september-providers /out/lib /usr/lib
COPY --from=build-september-providers /out/include /usr/include
COPY --from=build-september-providers /out/usr /usr
COPY --from=build-september-providers /out/usr/local /usr/local
COPY cargo/patches /cargo-manifest-patches
COPY cargo/september/0001-native-graviola-backends.patch /cargo-manifest-patches/0001-native-graviola-backends.patch
COPY build-cargo.sh /build-cargo.sh
RUN sh /build-cargo.sh

FROM scratch AS cargo-september-artifacts
COPY --from=build-cargo-september /out/cargo /cargo
COPY --from=build-cargo-september /out/rebuilt-version /rebuilt-version
COPY --from=build-cargo-september /out/cargo-runtime-libraries /cargo-runtime-libraries
COPY --from=build-curl /out/usr/lib /curl/

FROM build-graviola-native AS build-curl-notices
COPY --from=build-curl /src/COPYING /notice-inputs/curl/COPYING
COPY collect-curl-notices.py /collect-curl-notices.py
RUN target="$(rustc --print host-tuple)" \
    && cd /build/rustls-ffi \
    && cargo metadata --locked --format-version 1 --no-default-features --features graviola \
        --filter-platform "$target" > /build/rustls-metadata.json \
    && cd /build/libssh2-source/graviola-bridge \
    && cargo tree --locked --target "$target" -e normal --prefix none --format '{p}' > /build/ssh-tree \
    && cargo metadata --locked --format-version 1 --filter-platform "$target" > /build/ssh-metadata.json \
    && python3 /collect-curl-notices.py /build/rustls-metadata.json /build/rustls-tree \
        /build/rustls-ffi/Cargo.lock /build/ssh-metadata.json /build/ssh-tree \
        /build/libssh2-source/graviola-bridge/Cargo.lock /notice-inputs/curl/COPYING \
        /build/libssh2-source/COPYING /build/libgit2-source/COPYING /out-notices

FROM scratch AS curl-notice-artifacts
COPY --from=build-curl-notices /out-notices /

FROM bootstrap-rust AS release-toolchain
RUN --mount=from=build-cargo,source=/out/cargo,target=/new-cargo \
    destination="$(rustup which cargo)" && install -m755 /new-cargo "$destination"

FROM native-toolchain
COPY --from=build-curl /out/usr/lib /usr/lib
COPY --from=release-toolchain /root/.rustup /root/.rustup
RUN --mount=from=build-rustup,source=/out/rustup-init,target=/tmp/rustup-init \
    /tmp/rustup-init -y --no-modify-path --default-toolchain none \
    && rustc -V

RUN cat > /usr/local/bin/musl-cargo <<'EOF' \
    && chmod +x /usr/local/bin/musl-cargo
#!/bin/sh
set -eu

target=${MUSL_TARGET:?MUSL_TARGET is required}
case "$target" in
    x86_64-unknown-linux-musl)
        crt=/usr/lib/musl-crt/x86_64-unknown-linux-musl
        ;;
    aarch64-unknown-linux-musl)
        crt=/usr/lib/musl-crt/aarch64-unknown-linux-musl
        ;;
    *)
        exec cargo "$@"
        ;;
esac

mode=${MUSL_BUILD_MODE:-static}
native="-L native=$crt -L native=/usr/lib -Clink-arg=-B$crt -Clink-arg=--ld-path=/opt/mold/bin/mold"
release="-Cpanic=abort"
case "$mode" in
    static|test|driver)
        flags=$native
        ;;
    release-static)
        flags="$native $release -Ctarget-feature=+crt-static"
        ;;
    *)
        echo "musl-cargo: unknown build mode: $mode" >&2
        exit 2
        ;;
esac

target_env=$(printf '%s' "$target" | tr '[:lower:]-' '[:upper:]_')
linker_var="CARGO_TARGET_${target_env}_LINKER"
rustflags_var="CARGO_TARGET_${target_env}_RUSTFLAGS"
export "$linker_var=clang"
if [ "$mode" = driver ] || [ "$mode" = test ]; then
    unset CARGO_ENCODED_RUSTFLAGS
    export RUSTFLAGS="$flags"
else
    export "$rustflags_var=$flags"
fi
exec cargo "$@"
EOF

COPY verify-static-elf /usr/local/bin/verify-static-elf
RUN chmod +x /usr/local/bin/verify-static-elf

WORKDIR /work
