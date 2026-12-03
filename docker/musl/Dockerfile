ARG BASE_IMAGE=alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6
ARG MUSL_TOOLCHAIN_IMAGE=ghcr.io/joshuarli/musl-toolchain@sha256:f088acc11e8573ebee6a0b15c151c1f172ad5dfe902eea0d821830048035b8dd
FROM oci.17166969.xyz/owned-tools@sha256:1a023331b62335ec0929d75f884501d4dd67c6a5f50e75dc731acfdacd75cdfe AS tools
FROM ${BASE_IMAGE} AS upstream
FROM upstream AS package-build
COPY --from=tools /opt/laputa /opt/laputa
ENV PATH="/opt/laputa/bin:$PATH" CC=clang LD=/opt/laputa/bin/ld.lld AR=llvm-ar RANLIB=llvm-ranlib NM=llvm-nm LDFLAGS=-fuse-ld=lld
RUN apk add --no-cache acl-dev=2.3.2-r1 \
    attr-dev=2.5.2-r2 \
    bash=5.3.9-r1 \
    brotli-dev=1.2.1-r0 \
    c-ares-dev=1.34.9-r0 \
    coreutils=9.11-r0 \
    gnutls-dev=3.8.14-r0 \
    libidn2-dev=2.3.8-r0 \
    libgcc=15.2.0-r5 \
    libpsl-dev=0.21.5-r3 \
    linux-headers=7.0.0-r1 \
    lua5.3=5.3.6-r6 \
    make=4.4.1-r4 \
    mbedtls3-dev=3.6.8-r0 \
    mbedtls3-utils=3.6.8-r0 \
    musl-dev=1.2.6-r3 \
    nghttp2-dev=1.70.0-r0 \
    patch=2.8.1-r0 \
    pcre2-dev=10.49-r0 \
    perl=5.42.3-r0 \
    pkgconf=2.5.1-r0 \
    utmps-dev=0.1.3.3-r0 \
    xz=5.8.4-r0 \
    zlib-dev=1.4-r0 \
    zstd-dev=1.6.0-r1
RUN ln -s libgcc_s.so.1 /usr/lib/libgcc_s.so \
    && llvm-ar rcs /usr/lib/libutil.a
WORKDIR /src

FROM package-build AS build-apk
ADD --checksum=sha256:e211db985c45514e61cead682b15fe0f5a4e274024d54cdf5eb5c890c975c8fd https://codeload.github.com/laputa-systems/apk-tools/tar.gz/38400c372a41a3529ed6729e9e2a3882c17bfecf /source.tar
COPY build-apk.sh /build.sh
RUN sh /build.sh

FROM ${MUSL_TOOLCHAIN_IMAGE} AS build-rustls
RUN apk add --no-cache patch=2.8.1-r0
ADD --checksum=sha256:934d9de71c6935eecfded7ea68ee7d37d5f60f60ca127a984b0bf5972abbb3f7 https://codeload.github.com/laputa-systems/buildlib/tar.gz/e17359d523dcc5eaa2639e675b98c40b3a17294d /buildlib.tar.gz
ADD --checksum=sha256:99fbfd556e2f7be427587d9968a26d6379923599984810dc2173f04506976705 https://raw.githubusercontent.com/laputa-systems/stuff/d5da313964cb7e9fa3b1039837f7313438b1a297/.github/tools.lock.json /tools.lock.json
RUN mkdir /buildlib \
    && tar -xf /buildlib.tar.gz -C /buildlib --strip-components=1 \
    && target="$(rustc --print host-tuple)" \
    && bindir="$(PYTHONPATH=/buildlib/src python3 -m buildlib tools install kache --lock /tools.lock.json --cache /tools --target "$target")" \
    && ln -s "$bindir" /opt/kache
ENV RUSTC_WRAPPER=/opt/kache/kache RUSTFLAGS="-Clink-arg=--ld-path=/opt/mold/bin/mold"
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
ARG CURL_COMMIT=1cbfbad214d3f11dcd0eec46bc612460639e9c2e
ADD --checksum=sha256:8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5 https://curl.se/download/curl-8.23.0.tar.xz /source.tar
COPY curl/patches.sha256 /curl/patches.sha256
COPY curl/0001-rustls-capath.patch /curl/0001-rustls-capath.patch
COPY curl/0002-rustls-capath-parse-errors.patch /curl/0002-rustls-capath-parse-errors.patch
COPY curl/0003-rustls-public-key-pins.patch /curl/0003-rustls-public-key-pins.patch
ENV CURL_COMMIT=${CURL_COMMIT}
COPY build-curl.sh /build.sh
RUN sh /build.sh

FROM oci.17166969.xyz/owned-tools@sha256:be78618c72ffc8bba93ab4cab1ed965372d6a58050f749af1258f486513c2021 AS graviola-python

FROM build-curl AS verify-curl-private
COPY --from=graviola-python /opt/laputa/cpython /opt/laputa/cpython
RUN apk add --no-cache ca-certificates-bundle=20261020-r0 git=2.54.1-r0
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
ADD --checksum=sha256:766e48423e79359ea31e41db9e5c289675947a7fcf2efdcedb726ac9d0da3784 https://ftp.gnu.org/gnu/wget/wget-1.25.0.tar.gz /source.tar
COPY build-wget.sh /build.sh
RUN sh /build.sh

FROM package-build AS assemble
COPY --from=upstream / /target/
COPY --from=build-apk /out /packages/apk
COPY --from=verify-curl-private /out /packages/libcurl
COPY --from=build-coreutils /out /packages/coreutils
COPY --from=build-wget /out /packages/wget
COPY assemble-root.sh /assemble-root.sh
RUN sh /assemble-root.sh

FROM scratch AS alpine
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
ARG MOLD_RELEASE_SHA=cfb4aab
ARG MOLD_X86_64_SHA256=d6e47d61b74961a60868ad308acad4dfdc199e7ec97d61d65728e6ef1d6c2565
ARG MOLD_AARCH64_SHA256=2d904b170d804008ada80157f8f18d9920d3ccc1e49e27d80123d01e386668f3
ARG RUSTUP_VERSION=1.29.1
ARG RUSTUP_X86_64_SHA256=331228566cc931f32cd684f9bebc5956a5e5d7394c8d5de595f196a658ab98e6
ARG RUSTUP_AARCH64_SHA256=1ddf36182ac5d1782dbeefcb9bea7f5f9412d88f4a0d5047b1564a223624e8c6

RUN apk add --no-cache \
    bash=5.3.9-r1 \
    binutils=2.45.1-r1 \
    ca-certificates-bundle=20261020-r0 \
    curl=8.23.0-r0 \
    file=5.47-r2 \
    git=2.54.1-r0 \
    libgcc=15.2.0-r5 \
    make=4.4.1-r4 \
    musl-dev=1.2.6-r3 \
    pax-utils=1.3.9-r1 \
    tar=1.35-r5 \
    tzdata=2026f-r0 \
    xz=5.8.4-r0 \
    zlib=1.4-r0

COPY --from=tools /opt/laputa/cpython /opt/laputa/cpython
RUN ln -s /opt/laputa/cpython/bin/python3 /usr/bin/python3

RUN ar rcs /usr/lib/libutil.a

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

RUN case "$TARGETARCH" in \
        amd64) arch=x86_64 ;; \
        arm64) arch=aarch64 ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /tmp/musl.tar.gz "https://musl.libc.org/releases/musl-${MUSL_VERSION}.tar.gz" \
    && echo "$MUSL_SHA256  /tmp/musl.tar.gz" | sha256sum -c - \
    && mkdir /tmp/musl-src \
    && tar -xzf /tmp/musl.tar.gz -C /tmp/musl-src --strip-components=1 \
    && cd /tmp/musl-src \
    && CC=/opt/llvm-musl/bin/clang \
        AR=/opt/llvm-musl/bin/llvm-ar \
        RANLIB=/opt/llvm-musl/bin/llvm-ranlib \
        LIBCC="$(/opt/llvm-musl/bin/clang --rtlib=compiler-rt --print-libgcc-file-name)" \
        ./configure --prefix=/opt/musl-llvm --target="$arch" --disable-shared \
    && make -j"$(nproc)" \
    && make install \
    && stub_dir="/usr/lib/musl-crt/${arch}-unknown-linux-musl" \
    && for obj in libc.a crt1.o rcrt1.o Scrt1.o crti.o crtn.o; do \
        cp "/opt/musl-llvm/lib/$obj" "/usr/lib/$obj"; \
    done \
    && cp /opt/llvm-musl/lib/libunwind.a "$stub_dir/libunwind.a" \
    && for config in clang.cfg clang++.cfg; do \
        printf '%s\n' "-B$stub_dir" "-L$stub_dir" --rtlib=compiler-rt --unwindlib=none >> "/opt/llvm-musl/bin/$config"; \
    done \
    && cd / \
    && rm -rf /tmp/musl.tar.gz /tmp/musl-src /opt/musl-llvm

RUN case "$TARGETARCH" in \
        amd64) arch=x86_64; sum="$MOLD_X86_64_SHA256" ;; \
        arm64) arch=aarch64; sum="$MOLD_AARCH64_SHA256" ;; \
        *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
    && curl -fsSL -o /tmp/mold.tar.gz "https://github.com/joshuarli/mold/releases/download/mold-musl-${MOLD_VERSION}-${MOLD_RELEASE_SHA}/mold-${MOLD_VERSION}-${arch}-linux-musl.tar.gz" \
    && echo "$sum  /tmp/mold.tar.gz" | sha256sum -c - \
    && mkdir -p /opt/mold \
    && tar -xzf /tmp/mold.tar.gz -C /opt/mold --strip-components=1 \
    && /opt/mold/bin/mold --version \
    && rm /tmp/mold.tar.gz

ENV PATH="/opt/llvm-musl/bin:/opt/mold/bin:/root/.cargo/bin:$PATH" \
    CC="/opt/llvm-musl/bin/clang" \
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

RUN host_libdir="$(rustc --print target-libdir)" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so.1" \
    && ln -sf /usr/lib/libc.so "$host_libdir/libc.so"

FROM bootstrap-rust AS rust-build
ADD --checksum=sha256:934d9de71c6935eecfded7ea68ee7d37d5f60f60ca127a984b0bf5972abbb3f7 https://codeload.github.com/laputa-systems/buildlib/tar.gz/e17359d523dcc5eaa2639e675b98c40b3a17294d /buildlib.tar.gz
ADD --checksum=sha256:99fbfd556e2f7be427587d9968a26d6379923599984810dc2173f04506976705 https://raw.githubusercontent.com/laputa-systems/stuff/d5da313964cb7e9fa3b1039837f7313438b1a297/.github/tools.lock.json /tools.lock.json
RUN mkdir /buildlib \
    && tar -xf /buildlib.tar.gz -C /buildlib --strip-components=1 \
    && target="$(rustc --print host-tuple)" \
    && bindir="$(PYTHONPATH=/buildlib/src python3 -m buildlib tools install kache --lock /tools.lock.json --cache /tools --target "$target")" \
    && ln -s "$bindir" /opt/kache
ENV RUSTC_WRAPPER=/opt/kache/kache RUSTFLAGS="-Clink-arg=--ld-path=/opt/mold/bin/mold"
WORKDIR /build

FROM rust-build AS build-rustup
ADD --checksum=sha256:00f79a02275fd0252be6928d7a44f96bfba706a0cc47a0c85557aa4a875d1181 https://codeload.github.com/rust-lang/rustup/tar.gz/refs/tags/${RUSTUP_VERSION} /rustup.tar.gz
RUN tar -xf /rustup.tar.gz --strip-components=1 \
    && target="$(rustc --print host-tuple)" \
    && cargo build --locked --release --bin rustup-init --target "$target" \
           --no-default-features --features reqwest-rustls-tls,no-self-update \
    && install -Dm755 "target/$target/release/rustup-init" /out/rustup-init

FROM build-rustls AS build-graviola-native
ARG LIBSSH2_COMMIT=891fed4e00b47940f63b9703dc715cab315aa3f4
ARG LIBGIT2_COMMIT=2d3712b1645f20bf50ea5bb03b4f07679bc5ef05
RUN apk add --no-cache pkgconf=2.5.1-r0 zlib-dev=1.4-r0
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
RUN apk add --no-cache brotli-dev=1.2.1-r0 \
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

FROM build-graviola-native AS build-april-providers
RUN rustup toolchain install nightly-2026-04-20 --profile minimal \
    && rustup default nightly-2026-04-20
RUN host_libdir="$(rustc --print target-libdir)" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so" \
    && ln -sf /usr/lib/libgcc_s.so.1 "$host_libdir/libgcc_s.so.1" \
    && ln -sf /usr/lib/libc.so "$host_libdir/libc.so" \
    && printf 'extern crate proc_macro;\n' > /tmp/april-probe.rs \
    && rustc /tmp/april-probe.rs --crate-type proc-macro -C linker=/opt/llvm-musl/bin/clang \
        -C link-arg=--ld-path=/opt/mold/bin/mold -C target-feature=-crt-static -o /tmp/april-probe.so \
    && rm /tmp/april-probe.rs /tmp/april-probe.so
RUN rm -rf /build/rustls-ffi \
    && sh /build-rustls.sh \
    && target="$(rustc --print host-tuple)" \
    && CARGO_BUILD_JOBS=1 cargo build --locked --release --target "$target" -j1 \
        --manifest-path /build/libssh2-source/graviola-bridge/Cargo.toml \
        --target-dir /build/libssh2-april-target \
    && install -m644 "/build/libssh2-april-target/$target/release/libgraviola_ssh2_bridge.a" \
        /out/usr/local/lib/libgraviola_ssh2_bridge.a

FROM scratch AS april-provider-artifacts
COPY --from=build-april-providers /out/lib/librustls.a /librustls.a
COPY --from=build-april-providers /out/usr/local/lib/libgraviola_ssh2_bridge.a /libgraviola_ssh2_bridge.a

FROM build-april-providers AS build-cargo-april
ARG CARGO_COMMIT=7ecf0285ebb408d596e4a8ac76a0980d8edb7005
ARG CARGO_SOURCE_SHA256=0bb69e173435a071588e1a8a9ff157459130b2a88993501b1598a6e5c806a524
ADD --checksum=sha256:${CARGO_SOURCE_SHA256} https://codeload.github.com/rust-lang/cargo/tar.gz/${CARGO_COMMIT} /cargo.tar.gz
RUN apk add --no-cache brotli-dev=1.2.1-r0 \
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
ADD --checksum=sha256:be8dcabbc09ece4d30a9aa983d5804203b7e2f8054a171f792deff59b56d31fa https://static.crates.io/crates/git2-curl/git2-curl-0.21.0.crate /cargo-source/git2-curl.crate
ADD --checksum=sha256:c9b3acc4b91781bb0b3386669d325163746af5f6e4f73e6d2d630e09a35f3487 https://static.crates.io/crates/libgit2-sys/libgit2-sys-0.18.3%2B1.9.2.crate /cargo-source/libgit2-sys.crate
ADD --checksum=sha256:94fa81ffb1fc35af08b31f0c65f2f68123f517acb234192b1ce23b92747fa0ce https://codeload.github.com/laputa-systems/ssh2-rs/tar.gz/a28a636341453f76fec15439a3fd4af887998899 /cargo-source/ssh2-rs.tar.gz
COPY --from=build-curl /install/usr/include/curl /usr/include/curl
COPY --from=build-curl /install/usr/lib/pkgconfig/libcurl.pc /usr/lib/pkgconfig/libcurl.pc
COPY --from=build-curl /install/usr/bin/curl-config /usr/bin/curl-config
COPY --from=build-curl /out/usr/lib /usr/lib
COPY --from=build-rustls /out /usr
COPY --from=build-graviola-native /out/usr /usr
COPY --from=build-graviola-native /out/usr/local /usr/local
COPY --from=build-april-providers /out/lib /usr/lib
COPY --from=build-april-providers /out/include /usr/include
COPY --from=build-april-providers /out/usr/local/lib/libgraviola_ssh2_bridge.a /usr/local/lib/libgraviola_ssh2_bridge.a
RUN printf 'fn main() {}\n' > /tmp/april-provider-link.rs \
    && rustc /tmp/april-provider-link.rs -C target-feature=-crt-static \
        -C linker=/opt/llvm-musl/bin/clang -C link-arg=--ld-path=/opt/mold/bin/mold \
        -C link-arg=-Wl,-u,rustls_version -L native=/usr/lib -l static=rustls \
        -C link-arg=-Wl,-u,libssh2_graviola_aes256ctr_apply \
        -L native=/usr/local/lib -l static=graviola_ssh2_bridge -o /tmp/april-provider-link \
    && rm /tmp/april-provider-link.rs /tmp/april-provider-link
COPY cargo/april/patches /cargo-manifest-patches
COPY cargo/april/0001-native-graviola-backends.patch /cargo-manifest-patches/0001-native-graviola-backends.patch
COPY build-cargo.sh /build-cargo.sh
RUN --mount=type=cache,id=stuf148-april-cargo-target,target=/work/target \
    --mount=type=cache,id=stuf148-april-cargo-registry,target=/root/.cargo/registry \
    sh /build-cargo.sh

FROM scratch AS cargo-april-artifacts
COPY --from=build-cargo-april /out/cargo /cargo
COPY --from=build-cargo-april /out/rebuilt-version /rebuilt-version
COPY --from=build-cargo-april /out/cargo-runtime-libraries /cargo-runtime-libraries

FROM build-rustls AS build-curl-notices
ADD --checksum=sha256:8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5 https://curl.se/download/curl-8.23.0.tar.xz /curl-source.tar.xz
ADD --checksum=sha256:6bff80327c89ecd68990c34150dbcb388afaa2191938e18be0e2d5eddf0bae1f https://codeload.github.com/laputa-systems/libssh2/tar.gz/891fed4e00b47940f63b9703dc715cab315aa3f4 /ssh-source.tar.gz
ADD --checksum=sha256:5dcb3b9604cf326ae46f395ec4f5fa2b7dafaa3eddcdff896fa63344a778fb01 https://codeload.github.com/laputa-systems/libgit2/tar.gz/2d3712b1645f20bf50ea5bb03b4f07679bc5ef05 /git-source.tar.gz
COPY collect-curl-notices.py /collect-curl-notices.py
RUN tar -xJf /curl-source.tar.xz -C /build curl-8.23.0/COPYING \
    && mkdir /bridge /git \
    && tar -xzf /ssh-source.tar.gz -C /bridge --strip-components=1 \
    && tar -xzf /git-source.tar.gz -C /git --strip-components=1 \
    && cd /build/rustls-ffi \
    && target="$(rustc --print host-tuple)" \
    && cargo metadata --locked --format-version 1 --no-default-features --features graviola \
        --filter-platform "$target" > /build/rustls-metadata.json \
    && cd /bridge/graviola-bridge \
    && cargo tree --locked --target "$target" -e normal --prefix none --format '{p}' > /build/ssh-tree \
    && cargo metadata --locked --format-version 1 --filter-platform "$target" > /build/ssh-metadata.json \
    && python3 /collect-curl-notices.py /build/rustls-metadata.json /build/rustls-tree \
        /build/rustls-ffi/Cargo.lock /build/ssh-metadata.json /build/ssh-tree \
        /bridge/graviola-bridge/Cargo.lock /build/curl-8.23.0/COPYING /bridge/COPYING /git/COPYING /out-notices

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
