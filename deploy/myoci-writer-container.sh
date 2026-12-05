#!/bin/sh
# Run the OCI writer in the musl Linux image (deploy/musl-linux.Dockerfile).
# Env: MYOCI_WRITER_PORT (5000), MYOCI_WRITER_SECRET (host path to the shared HMAC secret),
#      MYOCI_WRITER_STATE (host state dir), MYOCI_WRITER_PUBLIC_ORIGIN, IMAGE_REBUILD=1,
#      R2_S3_* (passed through).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PORT=${MYOCI_WRITER_PORT:-5000}
SECRET=${MYOCI_WRITER_SECRET:-$ROOT/.work/oci-writer-secret}
STATE=${MYOCI_WRITER_STATE:-$ROOT/.work/oci-writer-state}
case "$(uname -m)" in
  arm64|aarch64) ARCH=arm64 ;;
  x86_64|amd64) ARCH=amd64 ;;
  *) echo "myoci-writer-container: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
[ -r "$SECRET" ] || { echo "myoci-writer-container: secret is not readable: $SECRET" >&2; exit 1; }
mkdir -p "$STATE"
# shellcheck source-path=SCRIPTDIR source=musl-linux-image.sh
. "$ROOT/deploy/musl-linux-image.sh"
IMAGE=$(musl_linux_image "$ARCH" "$ROOT")
TOOLCHAIN=$(sed -n 's/^channel = "\(.*\)"$/\1/p' "$ROOT/rust-toolchain.toml")
docker run --rm --platform "linux/$ARCH" --name stuff-myoci-writer -p "$PORT:5000" \
  -v "$ROOT:/work" -v "$SECRET:/run/secrets/oci-push-secret:ro" -v "$STATE:/state" \
  -w /work -e "RUSTUP_TOOLCHAIN=$TOOLCHAIN" \
  -e "CARGO_HOME=/work/.work/linux/cargo-home-writer-$ARCH" \
  -e "RUSTUP_HOME=/work/.work/linux/rustup-home-writer-$ARCH" \
  -e "CARGO_TARGET_DIR=/work/.work/linux/target-writer-$ARCH" \
  -e MYOCI_WRITER_SECRET_FILE=/run/secrets/oci-push-secret \
  -e "MYOCI_WRITER_STATE=/state" -e MYOCI_WRITER_BIND=0.0.0.0:5000 \
  -e "MYOCI_WRITER_PUBLIC_ORIGIN=${MYOCI_WRITER_PUBLIC_ORIGIN:-https://oci.17166969.xyz}" \
  -e R2_S3_ENDPOINT -e R2_S3_ACCESS_KEY_ID -e R2_S3_SECRET_ACCESS_KEY \
  -e R2_S3_SESSION_TOKEN -e R2_S3_REGION \
  "$IMAGE" sh -c 'mkdir -p "$RUSTUP_HOME/toolchains"; toolchain=$(basename "$(ls -d /opt/rustup/toolchains/* | head -1)"); ln -sfn "/opt/rustup/toolchains/$toolchain" "$RUSTUP_HOME/toolchains/$toolchain"; cp -f /opt/rustup/settings.toml "$RUSTUP_HOME/settings.toml"; exec deploy/myoci-writer.sh'
