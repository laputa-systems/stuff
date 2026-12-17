#!/bin/sh
# Run a command against the workspace inside the musl Linux image.
# usage: test-linux.sh COMMAND [ARGS...]
# Optional env: ARCH(arm64|amd64) IMAGE_REBUILD=1 CONTAINER_LIMITS (flags for docker run, such as
# "--cpus 4 --memory 8g")
# With RUSTC_WRAPPER=kache and KACHE_CACHE_DIR set (buildlib kache-restore does both) on a Linux host
# of the same architecture, the container compiles through the host's kache binary (the musl-static
# build) and store, so CI keeps the store between runs.
set -eu
OFFLINE=0
if [ "${1:-}" = --offline ]; then
  OFFLINE=1
  shift
fi
if [ "$#" -eq 0 ]; then
  echo "usage: test-linux.sh COMMAND [ARGS...]" >&2
  exit 2
fi
ROOT=$(cd "$(dirname "$0")/.." && pwd)
CONTAINER_LIMITS=${CONTAINER_LIMITS:-}
case "${ARCH:-$(uname -m)}" in
  arm64|aarch64) ARCH=arm64 ;;
  x86_64|amd64) ARCH=amd64 ;;
  *) echo "FAIL: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
. "$ROOT/deploy/musl-linux-image.sh"
IMAGE=$(musl_linux_image "$ARCH" "$ROOT")
TOOLCHAIN=$(sed -n 's/^channel = "\(.*\)"$/\1/p' "$ROOT/rust-toolchain.toml")
WORK=$ROOT/.work/linux
CONTAINER_WORK=/work/.work/linux
mkdir -p "$WORK/tmp" "$WORK/home-$ARCH" "$WORK/cargo-home-$ARCH" "$WORK/rustup-home-$ARCH" "$WORK/target-$ARCH"
KACHE_ARGS=
if [ "${RUSTC_WRAPPER:-}" = kache ] && [ -n "${KACHE_CACHE_DIR:-}" ] && [ "$(uname -s)" = Linux ]; then
  case "$(uname -m)" in
    arm64|aarch64) HOST_ARCH=arm64 ;;
    x86_64|amd64) HOST_ARCH=amd64 ;;
    *) HOST_ARCH= ;;
  esac
  KACHE_BIN=$(command -v kache || true)
  if [ "$HOST_ARCH" = "$ARCH" ] && [ -n "$KACHE_BIN" ]; then
    KACHE_BIN=$(readlink -f "$KACHE_BIN")
    mkdir -p "$KACHE_CACHE_DIR"
    KACHE_ARGS="-v $KACHE_BIN:/opt/kache/kache:ro -v $KACHE_CACHE_DIR:/kache-store -e RUSTC_WRAPPER=/opt/kache/kache -e KACHE_CACHE_DIR=/kache-store"
  fi
fi
NAME=stuff-linux-$ARCH-$$
cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [ "$OFFLINE" -eq 1 ]; then
  "$ROOT/deploy/test-linux.sh" sh -c 'cargo fetch --locked && cargo build --locked -p stuff -p myoci'
fi
# bubblewrap needs unprivileged user namespaces and mounts, which the default seccomp and AppArmor
# profiles deny.
# shellcheck disable=SC2016,SC2086
set -- -d --init $CONTAINER_LIMITS $KACHE_ARGS --name "$NAME" --platform "linux/$ARCH" --user "$(id -u):$(id -g)" \
  --security-opt seccomp=unconfined --security-opt apparmor=unconfined --security-opt systempaths=unconfined \
  -v "$ROOT:/work" -w /work \
  -e "HOME=$CONTAINER_WORK/home-$ARCH" \
  -e "CARGO_HOME=$CONTAINER_WORK/cargo-home-$ARCH" \
  -e "RUSTUP_HOME=$CONTAINER_WORK/rustup-home-$ARCH" \
  -e "CARGO_TARGET_DIR=$CONTAINER_WORK/target-$ARCH" \
  -e "TMPDIR=$CONTAINER_WORK/tmp" \
  -e "RUSTUP_TOOLCHAIN=$TOOLCHAIN" \
  "$IMAGE" sh -c 'mkdir -p "$RUSTUP_HOME/toolchains"; toolchain=$(basename "$(ls -d /opt/rustup/toolchains/* | head -1)"); ln -sfn "/opt/rustup/toolchains/$toolchain" "$RUSTUP_HOME/toolchains/$toolchain"; cp -f /opt/rustup/settings.toml "$RUSTUP_HOME/settings.toml"; exec "$@"' sh "$@"
if [ "$OFFLINE" -eq 1 ]; then
  docker run --network none "$@" >/dev/null
else
  docker run "$@" >/dev/null
fi
STATUS=$(docker wait "$NAME")
docker logs "$NAME" 2>&1
docker rm -f "$NAME" >/dev/null 2>&1 || true
trap - EXIT
exit "$STATUS"
