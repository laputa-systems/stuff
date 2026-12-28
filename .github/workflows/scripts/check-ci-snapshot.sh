#!/bin/sh
set -eu

snapshot=fleet/ci/v1/baseline.json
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

parent=$(git ls-tree --name-only HEAD^1 -- "$snapshot")
git show "HEAD^1:${parent:-fleet/ci/v1/index.json}" > "$baseline"
sh fleet/xsh xsh/repomod/ci_gate.xsh -- "$baseline"
