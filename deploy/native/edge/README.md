# Independent edge definitions

These files capture the effective edge configuration of `lisa` so the services
can be reconstructed without `oo`, `apps.toml`, an Engine or an app manifest.
They are definitions, not an activation: the `oo-ingress`, `oo-identity`,
`oo-dns` and `oo-tunnel` services remain authoritative until a separate,
reload-safe cutover is rehearsed.

No secret values are stored here. `Caddyfile` and `Corefile` are captured
verbatim from the live configuration and contain only environment references.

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
`GW_SECRET_RECOVERY_STUFF`, `GW_SECRET_RIVET`, `GW_SECRET_STATS_PERF` and
`GW_SECRET_TANSU`. `cloudflare-dns.env` defines `CF_API_TOKEN`;
`tunnel.env` defines `TUNNEL_TOKEN`. Copy values from the existing root-only
files with their mode intact; never put them in argv, a repository or a
deployment log.

The units use different container names from the `oo-*` services so both
sets can exist during a staged cutover. TLS data and bucket data stay at
their current `/var/lib/openorange/...` paths. Do not reload Caddy to switch
routes: Stuff's native rollout withdraws, drains, restarts and restores one
reader at a time because reloads have produced connection resets.
