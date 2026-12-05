#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    printf 'usage: %s INPUT_DIRECTORY NEW_SOURCE_DIRECTORY\n' "$0" >&2
    exit 2
fi

inputs=$1
source_dir=$2
script_path=$(dirname "$0")
script_dir=$(CDPATH='' cd -P "$script_path" && pwd)
patch_dir=$script_dir/../musl/cargo/patches

check() {
    actual=$(shasum -a 256 "$inputs/$1")
    actual=${actual%% *}
    if [ "$actual" != "$2" ]; then
        printf 'unexpected SHA-256 for %s\n' "$inputs/$1" >&2
        exit 1
    fi
}

check cargo.tar.gz f0b018db15851b883544b264c2f37c18ef185aa4ccb1cf8e0b18ecfe63ad0561
check git2-curl.crate 1f1f6fe01327a2f7a1d6ee519c14651f79530aa4d64e870f4cf672efe697bea5
check libgit2-sys.crate 23c7391e4b9f4ffab1a624223cc1d7385ff9a678f490768add717de7ea2f4d89
check curl-sys.crate 97799a0d220bfb3361e0fe4936966ff8c4b24d65c3f06dfc70d7b680b44e7897
check ssh2-rs.tar.gz 94fa81ffb1fc35af08b31f0c65f2f68123f517acb234192b1ce23b92747fa0ce

mkdir "$source_dir"
tar -xf "$inputs/cargo.tar.gz" -C "$source_dir" --strip-components=1
mkdir -p "$source_dir/cargo-patches/git2-curl" "$source_dir/cargo-patches/libgit2-sys" \
    "$source_dir/cargo-patches/curl-sys" "$source_dir/cargo-patches/ssh2-rs"
tar -xf "$inputs/git2-curl.crate" -C "$source_dir/cargo-patches/git2-curl" --strip-components=1
tar -xf "$inputs/libgit2-sys.crate" -C "$source_dir/cargo-patches/libgit2-sys" --strip-components=1
tar -xf "$inputs/curl-sys.crate" -C "$source_dir/cargo-patches/curl-sys" --strip-components=1
tar -xf "$inputs/ssh2-rs.tar.gz" -C "$source_dir/cargo-patches/ssh2-rs" --strip-components=1
patch -p1 -d "$source_dir/cargo-patches/git2-curl" < "$patch_dir/git2-curl.toml.patch"
patch -p1 -d "$source_dir/cargo-patches/libgit2-sys" < "$patch_dir/libgit2-sys.toml.patch"
patch -p1 -d "$source_dir/cargo-patches/curl-sys" < "$script_dir/cargo/0002-curl-sys-darwin-pkg-config.patch"
patch -p1 -d "$source_dir" < "$script_dir/cargo/0001-september-graviola-graph.patch"
