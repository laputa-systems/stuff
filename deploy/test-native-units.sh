#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

fail() { echo "native-units: $*" >&2; exit 1; }

for unit in deploy/native/store.openrc deploy/native/*-tunnel.openrc deploy/native/edge/*.openrc; do
  sh -n "$unit" || fail "$unit is not valid shell"
  if grep -Eq '/opt/openorange|oo-common|OO_BIN|oo-[a-z-]+' "$unit"; then
    fail "$unit still depends on the retired host runtime"
  fi
  if grep -q 'checkpath' "$unit"; then
    fail "$unit uses checkpath, which is unavailable on the host"
  fi
  if grep -Eq '/usr/bin/docker|need [^#]*\bdocker\b' "$unit"; then
    fail "$unit uses Docker Engine; units run on the ctrs engine through /usr/local/bin/docker"
  fi
  if grep -q '/usr/local/bin/docker' "$unit" && ! grep -Eq 'need [^#]*\bctrs\b' "$unit"; then
    fail "$unit runs containers but does not need the ctrs service"
  fi
done

for unit in deploy/native/reader-tunnel.openrc deploy/native/reader-b-tunnel.openrc deploy/native/store-tunnel.openrc; do
  rg -q 'need net stuff-primary-vm' "$unit" || fail "$unit must wait for the guest"
  if rg -q -- '-J |ProxyJump' "$unit"; then
    fail "$unit must not jump through another host"
  fi
  rg -q -- '-p 49187 .*root@127\.0\.0\.1"' "$unit" || fail "$unit must reach the local guest"
  [ "$(rg -o -- '-L ' "$unit" | wc -l)" -eq 1 ] || fail "$unit must carry one forward, so its death cannot take two upstreams"
done

forwards=$(rg -o --no-filename -- '-L 127\.0\.0\.1:[0-9]+:127\.0\.0\.1:809[02]' deploy/native/reader-tunnel.openrc deploy/native/reader-b-tunnel.openrc | cut -d: -f2 | sort | tr '\n' ' ')
upstreams=$(rg -o --no-filename 'reverse_proxy 127\.0\.0\.1:[0-9]+ 127\.0\.0\.1:[0-9]+ \{' deploy/native/edge/Caddyfile | sort -u)
[ "$upstreams" = "reverse_proxy 127.0.0.1:18493 127.0.0.1:18495 {" ] || fail "Caddy's registry sites do not share one pair of reader upstreams"
[ "$forwards" = "18493 18495 " ] || fail "the reader tunnels do not carry the ports Caddy sends to: $forwards"

if rg -n 'eyJ|Bearer |[A-Fa-f0-9]{32,}' deploy/native/edge/Caddyfile deploy/native/edge/Corefile >/dev/null 2>&1; then
  fail "captured edge configuration contains a literal secret"
fi

grep -q 'env-file /etc/stuff-native/store.env' deploy/native/store.openrc || fail "store env file is not root-only external"
grep -q '/var/lib/stuff-native/store/data:/data' deploy/native/store.openrc || fail "store data path changed"
grep -q '\-lt 90' deploy/native/store.openrc || fail "store readiness window is shorter than the live store's 90s"
grep -q '/var/log/stuff-native' deploy/native/store.openrc || fail "store log directory is not created"
rg -q '127.0.0.1:7070:7070' deploy/native/store.openrc || fail "store host listener is not loopback"
if rg -n '172\.29\.80\.|100\.68\.104\.43|/rivet' deploy/native/edge/Caddyfile deploy/native/edge/Corefile deploy/native/edge/dns.openrc; then
  fail "native edge still refers to retired routes"
fi

digest=$(jaq -er '.images.store.index_digest' deploy/images.lock.json)
rg -qF "$digest" deploy/native/store.openrc || fail "store image pin drifted from images.lock.json"
guest=deploy/native/guest-store.openrc
sh -n "$guest" || fail "$guest is not valid shell"
rg -qF "$digest" "$guest" || fail "guest Store image pin drifted from images.lock.json"
rg -q 'mountpoint -q "\$state"' "$guest" || fail "guest Store must require its data disk"
rg -q 'until docker info' "$guest" || fail "guest Store must wait for the Docker daemon before inspecting its network"
rg -q '^state=/var/lib/stuff-native$' "$guest" || fail "guest Store data path changed"
rg -q '^admin=/run/stuff-native/store-admin$' "$guest" || fail "guest Store admin path changed"
rg -q '^parent=/stuff.slice/stuff-store.slice$' "$guest" || fail "guest Store cgroup path changed"
rg -q -- '--name stuff-store --network stuff-native' "$guest" || fail "guest Store names changed"
rg -q 'after stuff-store' deploy/native/stuff-native.openrc || fail "native instances do not order after the store"
if rg -n '/var/lib/openorange|/run/openorange|network openorange|oo-store|oo\.slice|oo0' deploy/native docs/native-host.md; then
  fail "native definitions still use the retired host names"
fi
if rg -n 'X-OO-|OO_TAILSCALE_SOCKET|OO_IDENTITY_SOCKET|OO_WHOIS_TIMEOUT|oo-identity' deploy/native docs/native-host.md crates/stuff-worker/native; then
  fail "native definitions still use the retired protocol names"
fi
if rg -n '/opt/openorange|oo-common|OO_BIN' "$guest"; then
  fail "guest Store still depends on the retired runtime"
fi

pins=$(jaq -er '
  ("deploy/native/edge/caddy.openrc " + .local_builds.caddy.native_tag),
  ("deploy/native/edge/identity.openrc " + .local_builds.identity.native_tag),
  ("deploy/native/edge/dns.openrc docker.io/coredns/coredns@" + .images.coredns.index_digest),
  ("deploy/native/edge/tunnel.openrc docker.io/cloudflare/cloudflared@" + .images.cloudflared.index_digest)
' deploy/images.lock.json)
while read -r unit image; do
  rg -qF "$image" "$unit" || fail "$unit image pin drifted from images.lock.json"
done <<EOF
$pins
EOF

for unit in deploy/native/reader-tunnel.openrc deploy/native/reader-b-tunnel.openrc; do
  rg -q '^rc_cgroup_settings="memory\.min 64M"$' "$unit" || fail "$unit has no memory floor"
done
for unit in deploy/native/edge/tunnel.openrc deploy/native/edge/caddy.openrc; do
  rg -q -- ' --memory-reservation 128m ' "$unit" || fail "$unit has no memory floor of its own; the engine's floor does not reach its containers"
done

for script in store-copy.py r2_common.py r2-multipart.py r2-put.py publication_service.py; do
  test -f "deploy/$script" || fail "missing deployment script $script"
done

echo "native-units: independent store and native definitions are consistent"
