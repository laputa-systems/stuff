#!/bin/sh
# Run a command against the workspace inside the musl Linux image with only a loopback network.
# usage: test-linux-offline.sh COMMAND [ARGS...]
# It uses the image, toolchain and Cargo directories of this checkout's last test-linux.sh run, so
# build there first whatever COMMAND would otherwise download.
# Optional env: CONTAINER_LIMITS (flags for docker run, such as "--cpus 4 --memory 8g")
set -eu
if [ "$#" -eq 0 ]; then
  echo "usage: test-linux-offline.sh COMMAND [ARGS...]" >&2
  exit 2
fi
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$ROOT/.work/linux
if ! [ -f "$WORK/image" ]; then
  echo "test-linux-offline.sh: nothing is prepared in $WORK; run the build through deploy/test-linux.sh first" >&2
  exit 1
fi
IMAGE=$(cat "$WORK/image")
ARCH=${IMAGE#*:}
ARCH=${ARCH%%-*}
USER_ID=$(id -u)
GROUP_ID=$(id -g)
# bubblewrap needs unprivileged user namespaces and mounts, which the default seccomp and AppArmor
# profiles deny.
# shellcheck disable=SC2086
exec docker run --rm --init --network none --pull never ${CONTAINER_LIMITS:-} --platform "linux/$ARCH" \
  --security-opt seccomp=unconfined --security-opt apparmor=unconfined --security-opt systempaths=unconfined \
  --user "$USER_ID:$GROUP_ID" -v "$ROOT:/work" -w /work --env-file "$WORK/env-$ARCH" -e CARGO_NET_OFFLINE=true \
  "$IMAGE" "$@"
