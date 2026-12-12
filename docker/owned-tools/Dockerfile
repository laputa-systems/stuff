# Owned build tools for fleet Dockerfiles; see docs/fleet.md "Acquiring owned tools".
# The fetch stage builds on the fleet Alpine root ([alpine_image] in
# fleet/policy/musl-toolchain.toml), which ships no OpenSSL; the published stage is scratch plus
# /opt/laputa only, so consumers supply their own libc.
ARG TOOLS_TREE=fetch
FROM oci.17166969.xyz/fleet/alpine@sha256:2d75a80170d9754876d0afe00242df944d95f78d69098c39b1651fcb5aa789c4 AS fetch
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub

ARG TARGETARCH
RUN apk add --no-cache \
        --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
        --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
        curl=8.23.0-r0 \
        ca-certificates-bundle=20261020-r0 \
        tar=1.35-r5 \
        xz=5.8.5-r0

WORKDIR /src
COPY bootstrap/ /src/bootstrap/
COPY tools.lock.json /src/tools.lock.json

RUN set -eu; \
    case "$TARGETARCH" in \
        amd64) triple=x86_64-unknown-linux-musl ;; \
        arm64) triple=aarch64-unknown-linux-musl ;; \
        *) echo "owned-tools: unsupported TARGETARCH $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    export BUILDLIB_CACHE=/cache; \
    mkdir -p /cache /opt/laputa/bin; \
    for tool in cmake cpython fd ffmpeg-runtime git gluon jaq kache llvm mold oxish rg ssh; do \
        bindir=$(sh /src/bootstrap/buildlib-run -- -m buildlib tools install "$tool" \
            --lock /src/tools.lock.json --cache /cache --target "$triple"); \
        case "$(basename "$bindir")" in \
            bin) tree=$(dirname "$bindir"); rel=bin/ ;; \
            *) tree=$bindir; rel= ;; \
        esac; \
        mv "$tree" "/opt/laputa/$tool"; \
        newbindir="/opt/laputa/$tool/$rel"; \
        for program in "$newbindir"/*; do \
            { [ -f "$program" ] || [ -L "$program" ]; } && [ -x "$program" ] || continue; \
            ln -sfn "$program" "/opt/laputa/bin/$(basename "$program")"; \
        done; \
    done

RUN set -eu; \
    /opt/laputa/bin/git --version; \
    [ "$(/opt/laputa/bin/git --exec-path)" = /opt/laputa/git/libexec/git-core ]; \
    /opt/laputa/bin/git init -q /tmp/git-smoke; \
    [ -f /tmp/git-smoke/.git/hooks/pre-commit.sample ]; \
    rm -rf /tmp/git-smoke; \
    /opt/laputa/bin/git ls-remote https://github.com/laputa-systems/git-build.git HEAD | grep -q 'HEAD$'; \
    /opt/laputa/bin/python3 -c 'import ssl'; \
    /opt/laputa/bin/cmake --version; \
    /opt/laputa/bin/meson --version; \
    /opt/laputa/bin/ninja --version; \
    /opt/laputa/bin/clang --version; \
    /opt/laputa/bin/rg --version; \
    /opt/laputa/bin/jaq --version; \
    [ "$(readlink -f /opt/laputa/bin/kache-engine)" = /opt/laputa/kache/kache-engine ]; \
    /opt/laputa/bin/kache --version; \
    /opt/laputa/bin/kache-engine --version; \
    /opt/laputa/bin/ssh -V; \
    /opt/laputa/bin/ssh-keygen -q -t ed25519 -N '' -f /tmp/ssh-smoke-key; \
    [ -s /tmp/ssh-smoke-key.pub ]; \
    rm -f /tmp/ssh-smoke-key /tmp/ssh-smoke-key.pub; \
    /opt/laputa/bin/oxish-server --help; \
    /opt/laputa/bin/oxish-keygen --help

FROM ${TOOLS_TREE} AS tree

FROM ghcr.io/joshuarli/musl-toolchain@sha256:5f6f992eb3c671fde7f41bdd93b07da10ba96bb5a476d99544ad21d6f0dfe9f7 AS stack-smoke
RUN rm -rf /opt/llvm-musl /opt/mold \
    && apk del --no-network git
COPY stack-smoke/ /stack-smoke/
COPY stack-smoke.sh /stack-smoke.sh
RUN --mount=type=bind,from=tree,source=/opt/laputa,target=/opt/laputa \
    env -i HOME=/root sh /stack-smoke.sh
COPY --from=tree /opt/laputa /opt/laputa

FROM scratch
COPY --from=stack-smoke /opt/laputa /opt/laputa
