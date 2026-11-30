# Independent edge definitions

Lisa runs these edge services under OpenRC on the ctrs engine: each unit needs the `ctrs` service and runs its container through `/usr/local/bin/docker`, which is `ctrs client` (usr's Alpine provisioning installs both). `Caddyfile` forwards each app to
its local process. DNS still listens on Lisa's tailnet address. The public
tunnel targets Caddy on port 18480 and exposes connector readiness locally
at `http://127.0.0.1:18486/ready`.

Install:

```sh
install -d -m 0700 /etc/stuff-native/edge
install -m 0644 Caddyfile /etc/stuff-native/edge/Caddyfile
install -m 0644 Corefile /etc/stuff-native/edge/Corefile
install -m 0600 edge.env /etc/stuff-native/edge.env
install -m 0600 cloudflare-dns.env /etc/stuff-native/cloudflare-dns.env
install -m 0600 tunnel.env /etc/stuff-native/tunnel.env
for unit in caddy dns tunnel identity; do
  install -m 0755 "$unit.openrc" "/etc/init.d/stuff-$unit"
done
```

`edge.env` must define every `{$...}` variable referenced by `Caddyfile`:
`GW_SECRET_AGENTCTL`, `GW_SECRET_DISCOVER`, `GW_SECRET_DISCOVER_PREVIEW`,
`GW_SECRET_DISCOVER_WINE`, `GW_SECRET_NANOSHOP`, `GW_SECRET_RECOVERY_STATS`,
`GW_SECRET_RECOVERY_STUFF`, `GW_SECRET_STATS_PERF` and
`GW_SECRET_TANSU`. `cloudflare-dns.env` defines `CF_API_TOKEN`;
`tunnel.env` defines `TUNNEL_TOKEN`. Copy values from the existing root-only
files with their mode intact; never put them in argv, a repository or a
deployment log.

The Caddy and identity units expect local images `stuff-native/caddy:2.11.9-cf0.2.4`
and `stuff-native/identity:2`. From the repository root, build them on Linux amd64:

```sh
sh deploy/native/edge/build-images.sh
```

Keep Caddy's TLS data and config in
`/var/lib/stuff-native/caddy/` and the shared identity socket under
`/run/stuff-native/identity/`. Registry rollouts use
[`rollout-reader.sh`](../rollout-reader.sh) to withdraw, drain, restart and
restore one reader at a time.
