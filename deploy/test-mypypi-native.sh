#!/bin/sh
# Build a native C and C++ sdist through mypypi's build, repair, validation,
# and publication path, then install and import the published wheel.
#
# usage: test-mypypi-native.sh [WORKDIR]
# Optional env: PYTHON. Linux hosts must be musl: the fleet platform floor has no glibc target, and
# wheels built on musl are repaired to musllinux_1_2 (make test-mypypi-linux-native).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK_IN=${1:-"$ROOT/.work/native-smoke"}
mkdir -p "$WORK_IN"
WORK=$(cd "$WORK_IN" && pwd)
rm -rf "$WORK"
mkdir -p "$WORK"

fail() { echo "FAIL: $1" >&2; exit 1; }

if [ -z "${PYTHON:-}" ]; then
  PYTHON=$(uv python find 3.15) || fail "CPython 3.15 is not installed"
fi
export PYTHON

case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) PLATFORM=linux-musl-x86_64 ;;
  Linux-aarch64|Linux-arm64) PLATFORM=linux-musl-aarch64 ;;
  Darwin-arm64) PLATFORM=macos-arm64 ;;
  *) fail "unsupported host $(uname -s)-$(uname -m)" ;;
esac

case "$PLATFORM" in
  linux-*)
    readelf -l "$PYTHON" | grep -q 'ld-musl-' \
      || fail "native Linux wheels must build with a musl interpreter ($PYTHON is not one); run make test-mypypi-linux-native"
    ;;
esac

STATE="$WORK/state"
OUT="$WORK/out"
mkdir -p "$STATE/wheels"
cat > "$WORK/pyproject.toml" <<EOF
[project]
name = "native-smoke"
version = "0.1.0"
requires-python = ">=3.15,<3.16"

[tool.mypypi.targets]
platforms = ["$PLATFORM"]
EOF
cat > "$WORK/packages.toml" <<'EOF'
[[packages]]
name = "native-probe"
version = "0.1.0"
EOF

(cd "$ROOT" && MYPYPI_NATIVE_STATE="$STATE" cargo test -q -p mypypi --lib \
  native_sdist_builds_a_repaired_extension_wheel -- --ignored) \
  || fail "native sdist build"

WHEELS=$(find "$STATE/wheels" -maxdepth 1 -name 'native_probe-*.whl' -type f)
COUNT=$(printf '%s\n' "$WHEELS" | grep -c . || true)
[ "$COUNT" -eq 1 ] || fail "expected one built native wheel, found $COUNT"
WHEEL=$WHEELS

case "$PLATFORM" in
  linux-*)
    case "$(basename "$WHEEL")" in
      *-musllinux_1_2_*) ;;
      *) fail "wheel was not repaired to musllinux_1_2: $WHEEL" ;;
    esac
    mkdir -p "$WORK/unpacked"
    python3 -m zipfile -e "$WHEEL" "$WORK/unpacked"
    for module in "$WORK"/unpacked/native_probe*.so; do
      # musl does not version its symbols; the floor is that each module needs musl's libc and
      # nothing from glibc.
      if readelf --version-info "$module" | grep -q 'GLIBC_'; then
        fail "$(basename "$module") requires glibc symbol versions"
      fi
      needed=$(readelf -d "$module" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
      printf '%s\n' "$needed" | grep -Eq '^libc\.musl-(x86_64|aarch64)\.so\.1$' \
        || fail "$(basename "$module") does not link musl's libc: $needed"
      if printf '%s\n' "$needed" | grep -q '^libc\.so\.6$'; then
        fail "$(basename "$module") links glibc's libc.so.6"
      fi
    done
    "$PYTHON" -m auditwheel show "$WHEEL" > "$WORK/auditwheel-show.txt" \
      || fail "auditwheel show rejected the repaired wheel"
    grep -q 'musllinux_1_2' "$WORK/auditwheel-show.txt" \
      || fail "auditwheel does not report the wheel as musllinux_1_2"
    ;;
  macos-*)
    FLOOR=$(sed -n 's/^macos_deployment_target = "\([0-9]*\.[0-9]*\)"$/\1/p' "$ROOT/fleet/policy/platforms.toml")
    [ -n "$FLOOR" ] || fail "fleet/policy/platforms.toml names no macOS deployment target"
    case "$(basename "$WHEEL")" in
      *-macosx_"${FLOOR%.*}_${FLOOR#*.}"_*) ;;
      *) fail "wheel does not carry the macOS $FLOOR deployment floor: $WHEEL" ;;
    esac
    mkdir -p "$WORK/unpacked"
    python3 -m zipfile -e "$WHEEL" "$WORK/unpacked"
    for module in "$WORK"/unpacked/native_probe*.so; do
      if otool -L "$module" | grep -Eq '/opt/homebrew|/usr/local'; then
        fail "$(basename "$module") still links a host library: $(otool -L "$module")"
      fi
      minos=$(otool -l "$module" \
        | awk '/LC_BUILD_VERSION/{found=1; next} found && $1=="minos"{print $2; exit}')
      if [ -z "$minos" ]; then
        minos=$(otool -l "$module" \
          | awk '/LC_VERSION_MIN_MACOSX/{found=1; next} found && $1=="version"{print $2; exit}')
      fi
      [ "$minos" = "$FLOOR" ] \
        || fail "$(basename "$module") has minos ${minos:-unknown}, not $FLOOR"
    done
    ;;
esac

M="--catalog $WORK/packages.toml --config $WORK/pyproject.toml --state-dir $STATE"
(cd "$ROOT" && cargo run -q -p mypypi -- $M --output "$OUT" --platform "$PLATFORM" validate) \
  || fail "mypypi validate"
(cd "$ROOT" && cargo run -q -p mypypi -- $M --output "$OUT" --platform "$PLATFORM" publish) \
  || fail "mypypi publish"

uv venv -q --python "$PYTHON" "$WORK/.venv" || fail "uv venv"
VIRTUAL_ENV="$WORK/.venv" uv pip install -q --python "$WORK/.venv/bin/python" \
  --index-url "file://$OUT/current/simple/" --only-binary :all: "native-probe==0.1.0" \
  || fail "install from published index"
"$WORK/.venv/bin/python" -I -c \
  'import native_probe, native_probe_cpp; assert native_probe.answer() == 42; assert native_probe_cpp.answer() == 42' \
  || fail "import native extensions"
echo "OK: native wheel build, repair, validation, publication, and install green ($(basename "$WHEEL"))"
