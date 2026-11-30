#!/bin/sh
set -eu

if [ "$#" -ne 0 ]; then
  echo "Usage: sh deploy/native/edge/build-images.sh" >&2
  exit 2
fi

edge=$(CDPATH= cd "$(dirname "$0")" && pwd)
lock="$edge/../../images.lock.json"
caddy=$(jaq -er '.local_builds.caddy.native_tag' "$lock")
identity=$(jaq -er '.local_builds.identity.native_tag' "$lock")

docker build --platform linux/amd64 -t "$caddy" "$edge/caddy"
docker build --platform linux/amd64 -t "$identity" "$edge/identity"
modules=$(docker run --rm --platform linux/amd64 --entrypoint caddy "$caddy" list-modules)
printf '%s\n' "$modules" | rg -x 'dns.providers.cloudflare'
