#!/bin/sh
# Verify the query pilot with an already provisioned Linux runtime.
set -eu

fail() { printf 'work-pilot: %s\n' "$*" >&2; exit 2; }

hash_is() {
    checksum=$(sha256sum < "$1") || fail "cannot hash $1"
    [ "${checksum%% *}" = "$2" ] || fail "SHA-256 mismatch for $1"
}

[ "$#" -eq 3 ] ||
    fail 'usage: sh xsh/work-pilot/verify_linux.sh --ci XSH_SOURCE USR_CHECKOUT | --usr-proof BIN_DIR USR_CHECKOUT'
mode=$1
runtime=$(CDPATH='' cd -- "$2" && pwd -P) || fail 'runtime directory is missing'
usr=$(CDPATH='' cd -- "$3" && pwd -P) || fail 'usr checkout is missing'
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
cd "$here/../.."

export LC_ALL=C XSH_PREPARED_CACHE=off GIT_NO_LAZY_FETCH=1 GIT_OPTIONAL_LOCKS=0
host_os=$(uname -s)
host_arch=$(uname -m)
[ "$host_os" = Linux ] || fail "expected Linux, found $host_os"
ci_pin=30a551d1192466e874a650caff8c5e89e2f07189
proof_pin=5cafd2c0ba162a51e526c248c71a4af969303784

case "$mode" in
    --ci)
        [ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_OS:-}" = Linux ] &&
            [ "${RUNNER_ARCH:-}" = ARM64 ] && [ "$host_arch" = aarch64 ] && [ "${GITHUB_JOB:-}" = lint ] ||
            fail 'exact-pin mode requires the existing Linux ARM64 lint job'
        case "${GITHUB_WORKFLOW_REF:-}" in
            laputa-systems/stuff/.github/workflows/lint.yml@*) ;;
            *) fail 'exact-pin mode requires Stuff .github/workflows/lint.yml' ;;
        esac
        source_pin=$(git -C "$runtime" rev-parse HEAD) || fail 'missing XSH source checkout'
        [ "$source_pin" = "$ci_pin" ] || fail "XSH source is $source_pin, expected $ci_pin"
        git -C "$runtime" diff --quiet HEAD -- || fail 'XSH source has tracked changes'
        bindir=$runtime/target/release
        for binary in xsh xsht; do
            tool=$bindir/$binary
            [ -f "$tool" ] && [ -x "$tool" ] && [ ! -L "$tool" ] || fail "missing same-job release executable $binary"
            header=$(readelf -h "$tool") || fail "cannot inspect $binary"
            case "$header" in
                *Machine:*AArch64*) ;;
                *) fail "$binary is not an AArch64 ELF executable" ;;
            esac
        done
        printf 'Runtime: Stuff CI %s, Linux %s, same-job release profile\n' "$source_pin" "$host_arch"
        ;;
    --usr-proof)
        [ "$host_arch" = x86_64 ] || fail 'the usr proof pins are for Linux x86-64'
        bindir=$runtime
        hash_is "$bindir/xsh" 5ba7b2e8a5eadfd5e9da28a4b0c489ac2c4b418a2cbc2f091147c6751d33547a
        hash_is "$bindir/xsht" e72a7fcb667559ac05a27ef177dbbcfd8c1f5ddac0e583a04aea502f31502801
        printf 'Runtime: usr %s, Linux %s, proof only\n' "$proof_pin" "$host_arch"
        ;;
    *) fail "unknown mode $mode" ;;
esac

producer=861ae6b7ecca226b0763070b88682b7322a8670d
producer_pin=$(git -C "$usr" rev-parse HEAD) || fail 'missing usr checkout'
[ "$producer_pin" = "$producer" ] || fail "usr checkout is $producer_pin, expected $producer"
fixtures=$usr/tools/work/compact
hash_is "$fixtures/standalone-v2.json" 8b3bc3c80f320435c89c648a23b7abf838a45b652ed24968c770582725b2cc0a
hash_is "$fixtures/named-shadow-v2.json" 808572ee9ffbdc8a1543e2fb4d64c196a4423bf17c95721683c684f1fe7f7dfb
sha256sum "$bindir/xsh" "$bindir/xsht"

"$bindir/xsht" check xsh/work-pilot/
"$bindir/xsht" fmt --check xsh/work-pilot/
"$bindir/xsht" lint xsh/work-pilot/
for suite in projection portfolio compact; do
    test_file=xsh/work-pilot/${suite}_test.xsh
    listed=$("$bindir/xsht" test --list "$test_file")
    case "$listed" in
        *"$test_file"*) ;;
        *) fail "no tests discovered in $test_file" ;;
    esac
    "$bindir/xsht" test "$test_file"
done
exec "$bindir/xsh" xsh/work-pilot/verify_replay.xsh "$bindir/xsh" "$fixtures"
