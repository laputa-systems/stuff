#!/bin/sh
# Local Linux fixture; no egress. Invoke with the exact XSH binary.
set -eu
xsh=$1
repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
work=$(mktemp -d)
pid=
child=
cleanup() {
  if [ -n "$child" ]; then kill -KILL "$child" 2>/dev/null || :; fi
  if [ -n "$pid" ]; then kill -KILL "$pid" 2>/dev/null || :; wait "$pid" 2>/dev/null || :; fi
  rm -rf "$work"
}
trap cleanup EXIT
fixture=$work/fixture
skill=$fixture/dotfiles/base/.agents/skills/todo/SKILL.md
mkdir -p "$(dirname "$skill")" "$fixture/.github"
printf 'todo instructions\n' >"$skill"
printf 'owned fixture\n' >"$work/archive"
digest=$(sha256sum "$work/archive" | cut -d' ' -f1)
printf '{"schema":1,"tools":{"fixture":{"assets":{"x86_64-unknown-linux-musl":{"size":14,"sha256":"%s"}}}}}\n' "$digest" >"$fixture/.github/tools.lock.json"
/usr/bin/git -C "$fixture" init -q
/usr/bin/git -C "$fixture" add .
/usr/bin/git -C "$fixture" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm fixture
rev=$(/usr/bin/git -C "$fixture" rev-parse HEAD)
preflight() {
  "$xsh" "$repo/xsh/cloud-preflight/cli.xsh" "$fixture" "$rev" --stuff "$fixture" "$@"
}
reject() {
  if preflight "$@" >"$work/error-out" 2>"$work/error"; then exit 1; fi
  test ! -s "$work/error-out"
}
preflight --skills todo --print-skills --require-bins git --locked fixture --assets "fixture=$work/archive" >"$work/receipt"
preflight --skills todo --print-skills --require-bins git --locked fixture --assets "fixture=$work/archive" >"$work/repeat"
cmp "$work/receipt" "$work/repeat"
grep -F '"state":"verified"' "$work/receipt"
grep -F '"instructions":"todo instructions\n"' "$work/receipt"
grep -F '"executed_commands":[]' "$work/receipt"
preflight --locked fixture | grep -F '"state":"unverified"'
preflight --locked fixture --assets "fixture=$work/missing" | grep -F '"state":"missing"'
reject --skills ../todo
reject --skills missing
printf 'wrong content\n' >"$work/archive"
reject --locked fixture --assets "fixture=$work/archive"
printf 'modified\n' >"$skill"
reject --skills todo
rm "$skill"
ln -s ../../../.git/config "$skill"
reject --skills todo
# Block the trusted Git executable on an inert local input. No shell or
# fixture executable is placed between the adapter and Git.
rm "$fixture/.git/config"
mkfifo "$fixture/.git/config"
for signal in INT TERM; do
  env --default-signal=INT --default-signal=TERM "$xsh" "$repo/xsh/cloud-preflight/cli.xsh" "$fixture" "$rev" --stuff "$fixture" >"$work/cancel-out" 2>"$work/cancel-err" &
  pid=$!
  for i in $(seq 1 100); do
    children=$(ps -o pid= --ppid "$pid" 2>/dev/null || :)
    set -- $children
    if [ "$#" -eq 1 ] && [ "$(cat "/proc/$1/comm" 2>/dev/null || :)" = git ]; then
      child=$1
      break
    fi
    kill -0 "$pid" 2>/dev/null || exit 2
    sleep .02
  done
  test -n "$child"
  kill -s "$signal" "$pid"
  for i in $(seq 1 100); do
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep .02
  done
  if kill -0 "$pid" 2>/dev/null; then exit 3; fi
  status=0
  wait "$pid" || status=$?
  pid=
  test "$status" -eq 3
  test ! -s "$work/cancel-out"
  test ! -e "/proc/$child"
  child=
  printf '%s: adapter exited without receipt; sole Git child reaped\n' "$signal"
done
printf 'cloud preflight fixture passed\n'
