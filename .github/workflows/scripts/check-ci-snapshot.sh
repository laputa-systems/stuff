#!/bin/sh
set -eu

snapshot=fleet/ci/v1/index.json
mkdir -p .work/tmp
baseline=$(mktemp .work/tmp/ci-baseline.XXXXXX)
cleanup() {
    rm -f "$baseline"
}
interrupted() {
    trap - EXIT INT TERM
    cleanup
    kill -s "$1" "$$"
}
trap cleanup EXIT
trap 'interrupted INT' INT
trap 'interrupted TERM' TERM

git show "HEAD^1:$snapshot" > "$baseline"
uv run --locked --no-dev repomod ci check --baseline "$baseline" --current-snapshot "$snapshot"
