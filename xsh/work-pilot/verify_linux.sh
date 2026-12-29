#!/bin/sh
# Provision the pinned CI runtime and verify the query pilot on Linux.
set -eu

fail() { printf 'work-pilot: %s\n' "$*" >&2; exit 2; }

hash_is() {
    checksum=$(sha256sum < "$1") || fail "cannot hash $1"
    [ "${checksum%% *}" = "$2" ] || fail "SHA-256 mismatch for $1"
}

check_checkout() {
    checked=$(git rev-parse --verify HEAD) || fail 'missing Stuff source checkout'
    [ "$checked" = "${GITHUB_SHA:-}" ] && [ "$checked" = "${GITHUB_WORKFLOW_SHA:-}" ] ||
        fail 'Stuff checkout or workflow revision differs from the main push'
    changes=$(git status --porcelain --untracked-files=all --ignored=matching -- \
        .github/workflows/lint.yml xsh/work-pilot xsht-config.ini) || fail 'cannot inspect work-pilot scope'
    [ -z "$changes" ] || fail 'work-pilot scope differs from the checkout'
}

# A runtime bump replaces these four values together: the release commit, its
# aarch64 musl archive, and the xsh and xsht binaries inside that archive. fleet/xsh-runtime.toml,
# the runtime repomod and fleet download, moves to the same release.
ci_pin=05cec99bc39763b404473e53a82a91b471a5f492
ci_archive_sha256=bfbba4ed9934e26dd67138fa41dd0ab0f5216bc692e97be7c939e5291006ab4a
ci_xsh_sha256=ebae9646b604d342815f49ef5ba2936470e596fc7eecabf71778db59e6acb211
ci_xsht_sha256=9204e07805a6ab9d8c15519ad49a31d467af0a39f44ba851eb9056c04b86db97
if [ "$#" -eq 2 ] && [ "$1" = --install-ci ]; then
    : "${GITHUB_PATH:?GITHUB_PATH is required}"
    mkdir -p "$2"
    cd "$2"
    archive=xsh-release-$ci_pin-aarch64-unknown-linux-musl.tar.xz
    curl --fail --silent --show-error --location --max-time 120 --output "$archive" \
        "https://github.com/laputa-systems/xsh/releases/download/release-$ci_pin/$archive"
    hash_is "$archive" "$ci_archive_sha256"
    tar -xJf "$archive"
    printf '%s\n' "$PWD" >> "$GITHUB_PATH"
    exit 0
fi

[ "$#" -eq 3 ] ||
    fail 'usage: verify_linux.sh --install-ci BIN_DIR or --ci|--usr-proof BIN_DIR USR_CHECKOUT'
mode=$1
bindir=$(CDPATH='' cd -- "$2" && pwd -P) || fail 'runtime directory is missing'
usr=$(CDPATH='' cd -- "$3" && pwd -P) || fail 'usr checkout is missing'
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
cd "$here/../.."

export LC_ALL=C XSH_PREPARED_CACHE=off GIT_NO_LAZY_FETCH=1 GIT_NO_REPLACE_OBJECTS=1 GIT_OPTIONAL_LOCKS=0
unset WORK_PILOT_RECEIPT
host_os=$(uname -s)
host_arch=$(uname -m)
[ "$host_os" = Linux ] || fail "expected Linux, found $host_os"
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
        for binary in xsh xsht; do
            tool=$bindir/$binary
            [ -f "$tool" ] && [ -x "$tool" ] && [ ! -L "$tool" ] || fail "missing release executable $binary"
            header=$(readelf -h "$tool") || fail "cannot inspect $binary"
            case "$header" in
                *Machine:*AArch64*) ;;
                *) fail "$binary is not an AArch64 ELF executable" ;;
            esac
        done
        hash_is "$bindir/xsh" "$ci_xsh_sha256"
        hash_is "$bindir/xsht" "$ci_xsht_sha256"
        printf 'Runtime: Stuff CI %s, Linux %s, published release\n' "$ci_pin" "$host_arch"
        ;;
    --usr-proof)
        [ "$host_arch" = x86_64 ] || fail 'the usr proof pins are for Linux x86-64'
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
standalone_fixture=8b3bc3c80f320435c89c648a23b7abf838a45b652ed24968c770582725b2cc0a
named_fixture=808572ee9ffbdc8a1543e2fb4d64c196a4423bf17c95721683c684f1fe7f7dfb
hash_is "$fixtures/standalone-v2.json" "$standalone_fixture"
hash_is "$fixtures/named-shadow-v2.json" "$named_fixture"
xsh_hash=$(sha256sum < "$bindir/xsh")
xsht_hash=$(sha256sum < "$bindir/xsht")
printf '%s  %s\n' "${xsh_hash%% *}" "$bindir/xsh" "${xsht_hash%% *}" "$bindir/xsht"

if [ "$mode" = --ci ] && [ "${GITHUB_REPOSITORY:-}" = laputa-systems/stuff ] &&
    [ "${GITHUB_EVENT_NAME:-}" = push ] && [ "${GITHUB_REF:-}" = refs/heads/main ]; then
    check_checkout
    case "${RUNNER_TEMP:-}" in
        /*) ;;
        *) fail 'expected an absolute runner temporary directory' ;;
    esac
    WORK_PILOT_RECEIPT=$RUNNER_TEMP/stuff-work-pilot-acceptance.json
    [ ! -e "$WORK_PILOT_RECEIPT" ] && [ ! -L "$WORK_PILOT_RECEIPT" ] || fail 'receipt path already exists'
    export WORK_PILOT_RECEIPT
    export WORK_PILOT_XSH_REVISION="$ci_pin" WORK_PILOT_USR_REVISION="$producer_pin"
    export WORK_PILOT_XSH_SHA256="${xsh_hash%% *}" WORK_PILOT_XSHT_SHA256="${xsht_hash%% *}"
    export WORK_PILOT_STANDALONE_SHA256="$standalone_fixture" WORK_PILOT_NAMED_SHA256="$named_fixture"
fi

"$bindir/xsht" check xsh/work-pilot/
# The verifier imports fleet modules. Unused exports need every caller in scope.
"$bindir/xsht" lint xsh/ crates/stuff-worker/scripts/
for suite in projection portfolio compact; do
    test_file=xsh/work-pilot/${suite}_test.xsh
    listed=$("$bindir/xsht" test --list "$test_file")
    case "$listed" in
        *"$test_file"*) ;;
        *) fail "no tests discovered in $test_file" ;;
    esac
    "$bindir/xsht" test "$test_file"
done
if [ -n "${WORK_PILOT_RECEIPT:-}" ]; then
    "$bindir/xsh" xsh/work-pilot/verify_replay.xsh "$bindir/xsh" "$fixtures"
    check_checkout
else
    exec "$bindir/xsh" xsh/work-pilot/verify_replay.xsh "$bindir/xsh" "$fixtures"
fi
