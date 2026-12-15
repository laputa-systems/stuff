#!/usr/bin/env bash
set -euo pipefail
umask 077
mode=$1
target=x86_64-unknown-linux-musl
test "$(uname -m)" = x86_64
buildlib="$PWD/.work/buildlib-source"
test "$(git -C "$buildlib" rev-parse HEAD)" = 6e809fdd5f3540ed7725a82f4de93e9562280937
proof=$(mktemp -d "$RUNNER_TEMP/gha1-proof.XXXXXXXX")
trap 'rm -rf -- "$proof"' EXIT
archives="$RUNNER_TEMP/gha1-archives"
read -r triple url size digest revision < <(grep "^$target " "$buildlib/bootstrap/xsh-runtime.lock")
test "$triple" = "$target"
curl -fLsS --max-time 90 "$url" -o "$proof/xsh"
test "$(wc -c < "$proof/xsh")" = "$size"
printf '%s  %s\n' "$digest" "$proof/xsh" | sha256sum -c
chmod 500 "$proof/xsh"
"$proof/xsh" -V | grep -F "$revision"
export XSH_MODULE_PATH="$buildlib/src/buildlib/xsh"
"$proof/xsh" .github/qualification/gha1-archives.xsh -- -- .github/tools.lock.json "$target" plan > "$proof/manifest"
test "$(wc -l < "$proof/manifest")" -eq 4

if [[ "$mode" == seed ]]; then
  mkdir "$archives"
  while read -r name digest size url; do
    curl -fLsS --max-time 90 "$url" -o "$archives/$name"
    test "$(wc -c < "$archives/$name")" = "$size"
    printf '%s  %s\n' "$digest" "$archives/$name" | sha256sum -c
  done < "$proof/manifest"
  export GHA_ARCHIVES="$archives"
  "$proof/xsh" .github/qualification/gha1-archives.xsh -- -- .github/tools.lock.json "$target" "$proof/cold"
  exit
fi

test "$mode" = warm
test "$(find "$archives" -mindepth 1 -maxdepth 1 | wc -l)" -eq 4
image=$(sh -ec '. ./deploy/musl-linux-image.sh; musl_linux_image amd64 "$PWD"')
docker image inspect --format '{{.Id}} {{.Os}}/{{.Architecture}}' "$image"
docker run --rm --network=none --user "$(id -u):$(id -g)" --workdir /work \
  --env XSH_MODULE_PATH=/work/.work/buildlib-source/src/buildlib/xsh \
  --volume "$PWD:/work:ro" --volume "$proof:/proof" --volume "$archives:/archives:ro" \
  --entrypoint /bin/sh "$image" -euc '
  test -r /etc/alpine-release
  target=x86_64-unknown-linux-musl
  probe() { /proof/xsh .github/qualification/gha1-archives.xsh -- -- .github/tools.lock.json "$target" "$1"; }
  mkdir /proof/tools /proof/missing-input /proof/missing-output /proof/bad-input /proof/bad-output
  export GHA_ARCHIVES=/archives
  probe /proof/tools > /proof/paths
  test "$(wc -l < /proof/paths)" -eq 3
  "$(sed -n "1p" /proof/paths)/python3" --version
  "$(sed -n "2p" /proof/paths)/git" --version
  "$(sed -n "3p" /proof/paths)/kache" --version
  read -r name digest size url < /proof/manifest
  export GHA_ARCHIVES=/proof/missing-input
  if probe /proof/missing-output 2>/proof/missing.err; then exit 1; fi
  grep -F "No such file or directory" /proof/missing.err
  test -z "$(find /proof/missing-output -name python3 -type f -print)"
  truncate -s "$size" "/proof/bad-input/$name"
  export GHA_ARCHIVES=/proof/bad-input
  if probe /proof/bad-output 2>/proof/corrupt.err; then exit 1; fi
  grep -F "served sha256" /proof/corrupt.err
  test -z "$(find /proof/bad-output -name python3 -type f -print)"
'
