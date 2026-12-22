#!/bin/sh
# Build the musl Linux image the registries' native checks run in, once per architecture, and
# print its tag. Sourced by the scripts that run a command in it.
# usage: . deploy/musl-linux-image.sh; musl_linux_image ARCH(arm64|amd64) ROOT
# Optional env: IMAGE_REBUILD=1
# The tag carries a checksum of the Dockerfile and every file it copies, so editing either builds a
# new image instead of reusing a stale one.
#
# The image holds everything mynpm and mypypi execute on musl Linux: the owned Rust, clang, CPython
# and Node, uv, bubblewrap, auditwheel's patchelf, and the pinned npm and pnpm. See
# deploy/musl-linux.Dockerfile.

musl_linux_image() {
  arch=$1
  root=$2
  sources="$root/.github/tools.lock.json $root/docker/owned-tools/install-tool.xsh"
  for name in buildlib-tasks buildlib-tasks.lock; do
    sources="$sources $root/fleet/policy/buildlib-bootstrap/$name"
  done
  for name in uv-version mypypi-repair-versions provision-mypypi-repair.sh fetch-npm-tarball.py; do
    sources="$sources $root/deploy/$name"
  done
  # shellcheck disable=SC2086
  sum=$(cat "$root/deploy/musl-linux.Dockerfile" $sources | cksum | cut -d' ' -f1)
  tag=stuff-musl-linux:$arch-$sum
  if [ -z "${IMAGE_REBUILD:-}" ] && docker image inspect "$tag" >/dev/null 2>&1; then
    printf '%s\n' "$tag"
    return 0
  fi
  context=$(mktemp -d)
  # shellcheck disable=SC2086
  cp $sources "$context/"
  if docker build --platform "linux/$arch" -t "$tag" -f "$root/deploy/musl-linux.Dockerfile" "$context" >&2; then
    status=0
  else
    status=$?
  fi
  rm -rf "$context"
  [ "$status" -eq 0 ] || return "$status"
  printf '%s\n' "$tag"
}
