#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

fail() { echo "native-units: $*" >&2; exit 1; }

for unit in deploy/native/store.openrc deploy/native/replica-sync.openrc; do
  sh -n "$unit" || fail "$unit is not valid shell"
  if grep -Eq '/opt/openorange|oo-common|OO_BIN|oo-[a-z-]+' "$unit"; then
    fail "$unit still depends on OpenOrange"
  fi
done

grep -q 'env-file /etc/stuff-native/store.env' deploy/native/store.openrc || fail "store env file is not root-only external"
grep -q '/etc/stuff-native/replica-sync.env' deploy/native/replica-sync.openrc || fail "replica env file is not root-only external"
grep -q '/var/lib/openorange/store/data:/data' deploy/native/store.openrc || fail "store data path changed"

digest=$(python3 -c 'import json; d=json.load(open("deploy/openorange/images.lock.json")); print(d["images"]["store"]["index_digest"])')
grep -q "$digest" deploy/native/store.openrc || fail "store image pin drifted from images.lock.json"

for script in replica-sync.sh store-copy.py r2_common.py r2-multipart.py r2-put.py publication_service.py; do
  test -f "deploy/$script" || fail "missing replica-sync script $script"
done

echo "native-units: independent store and replica definitions are consistent"
