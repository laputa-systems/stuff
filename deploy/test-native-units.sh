#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

fail() { echo "native-units: $*" >&2; exit 1; }

for unit in deploy/native/store.openrc deploy/native/replica-sync.openrc deploy/native/edge/*.openrc; do
  sh -n "$unit" || fail "$unit is not valid shell"
  if grep -Eq '/opt/openorange|oo-common|OO_BIN|oo-[a-z-]+' "$unit"; then
    fail "$unit still depends on OpenOrange"
  fi
  if grep -q 'checkpath' "$unit"; then
    fail "$unit uses checkpath, which is unavailable on the host"
  fi
done

if rg -n 'eyJ|Bearer |[A-Fa-f0-9]{32,}' deploy/native/edge/Caddyfile deploy/native/edge/Corefile >/dev/null 2>&1; then
  fail "captured edge configuration contains a literal secret"
fi

grep -q 'env-file /etc/stuff-native/store.env' deploy/native/store.openrc || fail "store env file is not root-only external"
grep -q '/etc/stuff-native/replica-sync.env' deploy/native/replica-sync.openrc || fail "replica env file is not root-only external"
grep -q '/var/lib/stuff-native/store/data:/data' deploy/native/store.openrc || fail "store data path changed"
grep -q '\-lt 90' deploy/native/store.openrc || fail "store readiness window is shorter than the live store's 90s"
grep -q '/var/log/stuff-native' deploy/native/store.openrc || fail "store log directory is not created"
rg -q '127.0.0.1:7070:7070' deploy/native/store.openrc || fail "store host listener is not loopback"
rg -q '^export REPLICA_SYNC_ENV=/etc/stuff-native/' deploy/native/replica-sync.openrc || fail "replica sync does not use the native env"
rg -q '^export REPLICA_SYNC_LEDGER_DIR=/var/lib/stuff-native/' deploy/native/replica-sync.openrc || fail "replica sync does not use the native ledger"
if rg -n '172\.29\.80\.|/rivet' deploy/native/edge/Caddyfile; then
  fail "native edge still refers to retired routes"
fi

digest=$(python3 -c 'import json; d=json.load(open("deploy/openorange/images.lock.json")); print(d["images"]["store"]["index_digest"])')
grep -q "$digest" deploy/native/store.openrc || fail "store image pin drifted from images.lock.json"

python3 - <<'PY' || fail "edge image pins drifted from images.lock.json"
import json, pathlib
lock = json.load(open("deploy/openorange/images.lock.json"))
pins = lock["images"]
expected = {
    "deploy/native/edge/caddy.openrc": lock["local_builds"]["caddy"]["tag"].replace("openorange/", "stuff-native/"),
    "deploy/native/edge/dns.openrc": "docker.io/coredns/coredns@" + pins["coredns"]["index_digest"],
    "deploy/native/edge/tunnel.openrc": "docker.io/cloudflare/cloudflared@" + pins["cloudflared"]["index_digest"],
}
for path, value in expected.items():
    assert value in pathlib.Path(path).read_text(), (path, value)
PY

for script in replica-sync.sh store-copy.py r2_common.py r2-multipart.py r2-put.py publication_service.py; do
  test -f "deploy/$script" || fail "missing replica-sync script $script"
done

echo "native-units: independent store and replica definitions are consistent"
