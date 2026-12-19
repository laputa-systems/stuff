# Independent edge definitions

Threadripper runs DNS and the public connector under OpenRC. IaC owns the
live units, Caddy configuration and identity socket. Its stats-edge listener
imports the shared routes. DNS binds only to the tailnet address. The public
tunnel connects to loopback port 18480 and reports readiness at
`http://127.0.0.1:18486/ready`.

These standalone units exercise the candidate identity protocol. Installing
them alongside stats-edge would conflict on port 443 and change the trusted
headers. Use an isolated qualification host with its own bind address.
For production changes use the IaC edge and stats scopes.

## Standalone qualification

In a disposable copy, replace every `100.98.145.91` in `Caddyfile`,
`Corefile` and `dns.openrc` with the isolated host’s `tailscale ip -4`.
Check `rg -nF "$(tailscale ip -4)" Caddyfile Corefile dns.openrc` against
all `bind`, `answer` and readiness lines before installation. Use only test
credentials and an isolated tunnel. Never attach a test connector to the
production tunnel.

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
and `stuff-native/identity:3`. From the repository root, build them on Linux amd64:

```sh
sh deploy/native/edge/build-images.sh
```

Keep Caddy's TLS data and config in
`/var/lib/stuff-native/caddy/` and the shared identity socket under
`/run/stuff-native/identity/`. Registry rollouts use
[`rollout-reader.sh`](../rollout-reader.sh) to withdraw, drain, restart and
restore one reader at a time.
