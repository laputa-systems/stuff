#!/bin/sh
set -eu

fail() {
    printf 'owned-tools stack smoke: %s\n' "$*" >&2
    exit 1
}

tools=/opt/laputa/bin
PATH=$tools:$HOME/.cargo/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
for tool in git clang mold ld.mold llvm-ar llvm-readelf kache jaq; do
    resolved=$(command -v "$tool") || fail "$tool is not on PATH"
    [ "$resolved" = "$tools/$tool" ] || fail "$tool resolves to $resolved, not $tools/$tool"
done
linker=$(mold --version)
clang_banner=$(clang --version)
compiler=$(printf '%s\n' "$clang_banner" | sed -n 1p)
[ -n "$compiler" ] || fail 'clang --version printed nothing'
git --version
printf '%s\n%s\n' "$compiler" "$linker"
kache --version
rustc --version
cargo --version

host=$(rustc --print host-tuple)
linker_var=CARGO_TARGET_$(printf '%s' "$host" | tr '[:lower:]-' '[:upper:]_')_LINKER
export "$linker_var=clang"
export RUSTFLAGS=-Clink-arg=-fuse-ld=mold
export RUSTC_WRAPPER=kache
export CC='kache clang' CC_KNOWN_WRAPPER_CUSTOM=kache AR=llvm-ar

work=$(mktemp -d "${TMPDIR:-/tmp}/stack-smoke.XXXXXX")
export CARGO_HOME="$work/cargo-home" KACHE_CACHE_DIR="$work/kache"

git init -q -b main "$work/repo"
cp -R /stack-smoke/. "$work/repo/"
git -C "$work/repo" add -A
git -C "$work/repo" -c user.name=owned-tools-smoke -c user.email=owned-tools-smoke@invalid \
    commit -q -m 'stack smoke'
(cd "$work/repo" && cargo fetch --locked)

build_and_test() {
    name=$1
    tree=$work/$name
    git -C "$work/repo" worktree add -q --detach "$tree" HEAD
    (
        cd "$tree"
        cargo build --frozen
        cargo test --frozen
    )
    kache stats --full --format json --root "$tree" > "$work/$name.json"
    jaq -r '"\(.meta.root_filter): \(.summary.local_hits) hits, \(.summary.misses) misses, \([.all_events[] | select(.crate_name | endswith(".c"))] | length) C units"' \
        "$work/$name.json"
}

expect() {
    jaq -e "$2" "$work/$1.json" > /dev/null || fail "$1 build: $3"
}

build_and_test first
build_and_test second
kache daemon stop

for name in first second; do
    expect "$name" '.summary.errors == 0 and .summary.store_failures == 0' 'kache reported errors or store failures'
done
expect first '.summary.local_hits == 0 and .summary.misses > 0' 'an empty cache served hits or compiled nothing'
expect first 'any(.all_events[]; .crate_name | endswith(".c"))' 'no C compile went through kache'
expect second '.summary.local_hits > 0 and ([.all_events[] | select(.result != "local_hit") | .crate_name] - ["cli"] == [])' \
    'a unit other than the cli test, whose compile embeds its worktree path, missed the cache'

comment=$(llvm-readelf -p .comment "$work/first/target/debug/owned-tools-smoke")
case $comment in *"$linker"*) ;; *) fail "the binary was not linked by $linker" ;; esac
case $comment in *"$compiler"*) ;; *) fail "the binary holds no object compiled by $compiler" ;; esac
printf 'owned-tools stack smoke passed on %s\n' "$host"
