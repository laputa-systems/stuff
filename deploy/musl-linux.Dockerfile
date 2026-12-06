# The musl Linux image the registries' native checks run in: the canonical musl toolchain image
# (docs/policy-development.md#canonical-musl-image) plus what mynpm and mypypi execute. Its
# build context is the staging directory deploy/musl-linux-image.sh fills with this file's COPY
# sources, so the Node pin is read from .github/tools.lock.json and the uv pin from
# deploy/uv-version.
FROM ghcr.io/joshuarli/musl-toolchain@sha256:5f6f992eb3c671fde7f41bdd93b07da10ba96bb5a476d99544ad21d6f0dfe9f7

# bubblewrap is mypypi's Linux execution boundary and patchelf is auditwheel's. No owned producer
# ships either.
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    bubblewrap=0.12.0-r0 \
    patchelf=0.18.0-r3

# sdist backends invoke the conventional compiler names, which the toolchain image only has as clang.
# Its clang configuration passes --unwindlib=none, which suits executables, but a C++ extension module
# built that way leaves _Unwind_Resume undefined and fails to import. c++ therefore links libunwind
# into the module, so the wheel needs nothing beyond musl's libc and repairs to musllinux_1_2.
RUN ln -s /opt/llvm-musl/bin/clang /usr/local/bin/cc \
    && printf '#!/bin/sh\nexec /opt/llvm-musl/bin/clang++ --unwindlib=libunwind "$@"\n' > /usr/local/bin/c++ \
    && chmod 755 /usr/local/bin/c++

# The toolchain image keeps rustup under /root, which an unprivileged container user cannot read.
RUN cp -a /root/.rustup /opt/rustup && cp -a /root/.cargo /opt/cargo && chmod -R a+rX /opt/rustup /opt/cargo
ENV RUSTUP_HOME=/opt/rustup CARGO_HOME=/opt/cargo PATH=/opt/cargo/bin:/usr/local/bin:$PATH

# uv, at the pin the registries and CI share, from its musl release.
ARG UV_X86_64_SHA256=5d61f26b6c7213779eda90edc6971ea6b0b796bfb8d49a574c8ad69b59838548
ARG UV_AARCH64_SHA256=819692e404d23e5aae6bc44c0e260f1f5492fd1910ab4693b2c650f926dbe800
COPY uv-version /tmp/uv-version
RUN set -eu; \
    case "$(uname -m)" in \
      x86_64) arch=x86_64; sum=$UV_X86_64_SHA256 ;; \
      aarch64) arch=aarch64; sum=$UV_AARCH64_SHA256 ;; \
      *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;; \
    esac; \
    version=$(tr -d '[:space:]' < /tmp/uv-version); \
    curl --proto '=https' --tlsv1.2 -fsSL -o /tmp/uv.tar.gz "https://github.com/astral-sh/uv/releases/download/$version/uv-$arch-unknown-linux-musl.tar.gz"; \
    echo "$sum  /tmp/uv.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/uv.tar.gz -C /usr/local/bin --strip-components=1 "uv-$arch-unknown-linux-musl/uv" "uv-$arch-unknown-linux-musl/uvx"; \
    rm /tmp/uv.tar.gz; \
    uv --version

# oras, at the version `stuff publish oci --image` requires (myoci ORAS_VERSION), from its static
# Linux release, so deploy/test-oci-publish.sh can exercise that mode. No owned producer ships it.
ARG ORAS_VERSION=1.3.6
ARG ORAS_AMD64_SHA256=66fb0ad7206f3f6fa77ed5b552049d364ccf4b50b1684554f731f76302b52ca0
ARG ORAS_ARM64_SHA256=b84269e78dfc2d5329a4aab373da3200de95e6c138338cf6c66c10c0a3f248c1
RUN set -eu; \
    case "$(uname -m)" in \
      x86_64) arch=amd64; sum=$ORAS_AMD64_SHA256 ;; \
      aarch64) arch=arm64; sum=$ORAS_ARM64_SHA256 ;; \
      *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;; \
    esac; \
    curl --proto '=https' --tlsv1.2 -fsSL -o /tmp/oras.tar.gz "https://github.com/oras-project/oras/releases/download/v$ORAS_VERSION/oras_${ORAS_VERSION}_linux_$arch.tar.gz"; \
    echo "$sum  /tmp/oras.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/oras.tar.gz -C /usr/local/bin oras; \
    rm /tmp/oras.tar.gz; \
    oras version

# Owned musl Node from node-build, installed by buildlib at the revision CI pins, from the release
# .github/tools.lock.json records. node-build ships no npm.
ADD --checksum=sha256:5674ad14e6c6c2072dfaaa14caa0cbeb4bbd68740f99bb44710e64a29f701d67 https://codeload.github.com/laputa-systems/buildlib/tar.gz/33193d4e6de02cd035fd4f8aff99b87e2f82eb86 /tmp/buildlib.tar.gz
COPY tools.lock.json /tmp/tools.lock.json
RUN set -eu; \
    mkdir /tmp/buildlib; \
    tar -xzf /tmp/buildlib.tar.gz -C /tmp/buildlib --strip-components=1; \
    bindir=$(PYTHONPATH=/tmp/buildlib/src python3 -m buildlib tools install node --lock /tmp/tools.lock.json --cache /opt/tools --target "$(uname -m)-unknown-linux-musl"); \
    ln -s "$bindir/node" /usr/local/bin/node; \
    rm -rf /tmp/buildlib /tmp/buildlib.tar.gz; \
    node --version

# The npm and pnpm releases mynpm pins (`mynpm pins`), from the npm registry, checked against their
# registry integrity. Node ships neither, and no owned producer does. pnpm 12 is a native
# executable: its musl package carries it.
ARG NPM_VERSION=12.2.1
ARG NPM_INTEGRITY=sha512-bKCmFRVT/BB+YPEYbZwQ1XUI3N5t4xKSpU1MxOjo7z3iWzKBJ0ZXRC1xFdEN+TC7N5TdywaBzf2dMXGJq/e2PQ==
ARG PNPM_VERSION=12.20.0
ARG PNPM_X64_INTEGRITY=sha512-DHS61C8f5Yjt4X3R4HnfTtihVPCC3vpCgE3zLIfUAyy1J5Gh4sgZSMGII6V595X7W29mH4kUjKrCiR0A6atzTg==
ARG PNPM_ARM64_INTEGRITY=sha512-sNhQjnRnpoFSQFiQ8N9ktQuLF7t9e8IB4DB3YAK9CvY+mw6P63IAEeBJPKj+pox0nN8UdlTFHAkLWtuHN/q+yw==
COPY fetch-npm-tarball.py /usr/local/libexec/fetch-npm-tarball.py
RUN set -eu; \
    python3 /usr/local/libexec/fetch-npm-tarball.py "https://registry.npmjs.org/npm/-/npm-$NPM_VERSION.tgz" "$NPM_INTEGRITY" /opt/npm; \
    printf '#!/bin/sh\nexec node /opt/npm/bin/npm-cli.js "$@"\n' > /usr/local/bin/npm; \
    chmod 755 /usr/local/bin/npm; \
    case "$(uname -m)" in \
      x86_64) pnpm_arch=x64; pnpm_integrity=$PNPM_X64_INTEGRITY ;; \
      aarch64) pnpm_arch=arm64; pnpm_integrity=$PNPM_ARM64_INTEGRITY ;; \
    esac; \
    python3 /usr/local/libexec/fetch-npm-tarball.py "https://registry.npmjs.org/@pnpm/exe.linux-$pnpm_arch-musl/-/exe.linux-$pnpm_arch-musl-$PNPM_VERSION.tgz" "$pnpm_integrity" /opt/pnpm; \
    ln -s /opt/pnpm/pnpm /usr/local/bin/pnpm; \
    npm --version; pnpm --version

# mypypi's native wheel repair tool, at the version deploy/mypypi-repair-versions pins.
COPY mypypi-repair-versions provision-mypypi-repair.sh /tmp/repair/
RUN PYTHON=/usr/bin/python3 sh /tmp/repair/provision-mypypi-repair.sh && rm -r /tmp/repair

ENV PYTHON=/usr/bin/python3 UV_PYTHON_DOWNLOADS=never UV_PYTHON_PREFERENCE=only-system
