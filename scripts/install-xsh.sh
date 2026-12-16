#!/bin/sh
# Install the XSH release pinned in fleet/xsh-runtime.toml as DIR/xsh and, in
# GitHub Actions, put DIR on PATH.
set -eu

fail() { printf 'install-xsh: %s\n' "$*" >&2; exit 2; }

[ "$#" -eq 1 ] || fail 'usage: install-xsh.sh DIR'
case "$(uname -s)-$(uname -m)" in
    Linux-x86_64) target=x86_64-linux-musl ;;
    Linux-aarch64) target=aarch64-linux-musl ;;
    Darwin-arm64) target=aarch64-apple-darwin ;;
    *) fail "no pinned XSH release for $(uname -s) $(uname -m)" ;;
esac
pin=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)/fleet/xsh-runtime.toml

field() {
    awk -v section="[targets.$target]" -v key="$1" '
        $0 == section { inside = 1; next }
        /^\[/ { inside = 0 }
        inside && $1 == key && $2 == "=" { value = $3; gsub(/"/, "", value); print value; exit }
    ' "$pin"
}
url=$(field url)
sha256=$(field sha256)
[ -n "$url" ] && [ -n "$sha256" ] || fail "$pin has no url and sha256 for $target"

mkdir -p "$1"
dir=$(CDPATH='' cd -- "$1" && pwd -P)
if [ -d "$dir/xsh" ]; then fail "$dir/xsh is a directory"; fi
staged=$(mktemp "$dir/.xsh.XXXXXX")
trap 'rm -f "$staged"' EXIT
curl --fail --silent --show-error --location --max-time 120 --output "$staged" "$url"
if command -v sha256sum >/dev/null; then actual=$(sha256sum < "$staged"); else actual=$(shasum -a 256 < "$staged"); fi
[ "${actual%% *}" = "$sha256" ] || fail "SHA-256 mismatch for $url"
chmod 755 "$staged"
mv "$staged" "$dir/xsh"
if [ -n "${GITHUB_PATH:-}" ]; then
    printf '%s\n' "$dir" >> "$GITHUB_PATH"
fi
printf 'installed XSH %s into %s\n' "$target" "$dir" >&2
