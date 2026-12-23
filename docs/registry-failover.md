# Registry failover

**Failover is off since 2026-12-23 15:30 UTC.** The `stuff-failover` Worker no
longer holds a route on any registry hostname, so the tunnel and the origin
serve every request and an origin outage is a registry outage. The Worker and
the replica sync still exist ([STUF-229](../TODO.md)). The rest of this page
describes the design as it was deployed. Do not run `deploy/failover-deploy.sh`:
it would put the routes back.

When the origin fails, public registry reads are served from an R2
replica by a route-attached Cloudflare Worker. The replica is a read path:
publishing, OCI pushes and every mutation stay on the origin and are
unavailable during a failover. Registry access and the replica's purpose are
described in [PUBLISHING.md](PUBLISHING.md#registry-access).

The [native registry host](native-host.md) is the origin. Threadripper runs
the only replica scheduler. It reads the guest store through the local
`stuff-store-tunnel` forward at `127.0.0.1:18492`. IaC owns the deployed
`stuff:tunnels` and `stuff:replica-sync` units. The scheduler runs a complete
six-bucket pass, then waits 300 seconds. Check the completion line in
`/var/log/stuff-native/replica-sync.log` and compare the five current
pointers with the origin after publication.

## Shape

| Piece | Location |
| --- | --- |
| Failover entrypoint | `crates/stuff-worker/cloudflare.ts` |
| Failover decision (pure) | `crates/stuff-worker/src/failover.ts` |
| Cloudflare config | `crates/stuff-worker/cloudflare.config.ts` |
| Tests | `crates/stuff-worker/test/failover.test.mjs` |
| Replica copy | `deploy/store-copy.py sync`, driven by `deploy/replica-sync.sh` |
| Sync supervisor | `deploy/native/replica-sync.openrc` |

The Worker is attached to the eight hostnames as **routes**, never as custom
domains. A custom domain would take the hostname away from the tunnel; a route
delivers the request to the Worker and leaves the hostname with the tunnel, so
`fetch(request)` on the route's own hostname is a subrequest that reaches the
origin. The Worker is named `stuff-failover` and declares no Durable Object and
no `COORDINATOR` binding, so it runs with `STUFF_COORDINATOR_ENABLED` unset and
`entry.ts` reads each bucket's `current` object (`entry.ts`, `readPointer`).

Each route sets `request_limit_fail_open`. On the Workers Free plan the account gets 100,000 Worker requests a day. Once a fail-closed route uses them up, Cloudflare answers every request with error 1027 (HTTP 429) until 00:00 UTC. A fail-open route sends the request past the Worker to the tunnel. So exhausting the quota loses failover but not service. Check a route with `GET /zones/<zone>/workers/routes`.

### Fleet hosts read over the tailnet

Every request that reaches a routed hostname through Cloudflare counts against the 100,000 a day, including the fleet's own installs. Fleet hosts therefore resolve the registry names to the tailnet edge, `100.98.145.91` on Threadripper, which serves them straight from the readers with no Worker. The edge's `stuff-dns` (`deploy/native/edge/Corefile`, listening on that address) answers A records with the tailnet address and AAAA records with no answer, so clients do not prefer Cloudflare's IPv6 addresses.

- **Tailnet split DNS:** the tailnet's DNS settings must send `17166969.xyz` to `100.98.145.91`. On 2026-12-21 no such route existed (`tailscale dns status` listed only `ts.net`), so every fleet host, Threadripper, sentry and m1-max included, read the registries through the Worker and used up the daily quota.
- **Threadripper** runs with `--accept-dns=false`, so it gets `/etc/hosts` entries instead (backup `/etc/hosts.pre-tailnet-registries`): `100.98.145.91` and the IPv4-mapped `::ffff:100.98.145.91` for the eight registry names. The mapped IPv6 entry matters: curl's c-ares resolver otherwise asks DNS for AAAA and connects to Cloudflare's IPv6 address first.
- **Not covered:** GitHub-hosted runners and other off-tailnet clients still use the public path and the Worker, and so do containers that do not use the host's resolver.
- **Check:** `curl -s -o /dev/null -w '%{remote_ip}\n' https://crates.17166969.xyz/current/catalog.json` prints the tailnet address, and the response has no `server: cloudflare` header.

## The decision

Only `GET` and `HEAD` are eligible. For those the Worker forwards the request
to the origin and settles at response headers:

- any origin status below 500 — including 200, 206, 304 and 404 — is returned
  unchanged, body streaming, with no `x-stuff-served-by` header;
- an origin 5xx, a thrown network error, or no response headers within
  `ORIGIN_HEADER_TIMEOUT_MS` (8 s, `src/failover.ts`) serves the replica through
  `entry.ts` and adds `x-stuff-served-by: replica`. A replica 404 is not proof
  of absence, because the replica lags the origin, so it becomes a 503 with
  `Retry-After: 5` and `Cache-Control: no-store`; clients retry a 5xx but treat
  a 404 as final.

A non-`GET`/`HEAD` request is forwarded unchanged and never replayed against the
replica, so a rejected write cannot be applied twice.

Bodies are never buffered: the decision is made on headers only, and the origin
response body is passed through unread when the origin answers. When the replica
takes over, the abandoned origin body is cancelled.

## What fails over

Served from the replica for the registry and blob hostnames:

- Cargo sparse index at `crates.`/`current/…`, `.crate` downloads at
  `crates-blobs.`/`blobs/…`;
- npm packuments at `npm.`/`current/…` and tarballs at
  `npm.`/`current/-/tarballs/<digest>.tgz` (shared `tarballs/` alias);
- PyPI simple pages at `pypi.`/`current/simple/…` and wheels at
  `pypi.`/`wheels/…`;
- the static mirror at `mirror.`/`current/…` and `SHA256SUMS`;
- pinned generation URLs (`/generations/<id>/…`) on every registry;
- OCI reads at `oci.`: `/v2/` ping, manifests, blob redirects, tag lists and
  referrers (all computed from the generation's `repository.json`);
- OCI blobs at `oci-blobs.`/`sha256/…`;
- the unified page `stuff.`/ and `stuff.`/llms.txt, rendered from the replica's
  generation catalogs.

## What does not fail over

Never forwarded to the replica, so it fails when the origin is down:

- every non-`GET`/`HEAD` request: `stuff publish`, OCI manifest puts and blob
  uploads, multipart sessions, and the `/_s3/` gateway;
- `stuff-publish.17166969.xyz`: it is not one of the eight routed hostnames, so
  publishing does not even reach this Worker;
- the coordinator paths `/_publication/…` (activate, rollback, GC): the replica
  runs with the coordinator disabled and has no Durable Object.

Best-effort, because they depend on what the last sync copied:

- **Replica lag.** The sync service copies every five minutes, so the replica
  trails the origin by up to that cadence plus the copy time. A generation
  published inside the window is not on the replica yet: the current pointer's
  previous target still answers, while a
  brand-new generation URL answers a retryable 503 until the next sync. Live publication
  therefore keeps working only while the origin does.
- **The unified page** renders only when every one of the five registry buckets
  has a `current` pointer naming a generation whose `catalog.json` the replica
  holds; `sync` moves each pointer last, so this is a lag effect, not a torn
  read.
- **OCI tag listing and referrers** are best-effort in the same sense: they are
  served from the replica generation, so they show the tags that generation
  recorded, not tags pushed after the last sync.

## Replica contents and sync ordering

The replica holds the same six buckets (`stuff-mycrates`, `stuff-mynpm`,
`stuff-mypypi`, `stuff-oci`, `stuff-mirror`, `stuff-oci-blobs`). Generations
live under `generations/<id>/`, the shared stores (`blobs/`, `tarballs/`,
`wheels/`, `manifests/`, `sha256/`) sit at the root, and `current` is a pointer
object naming a generation.

`deploy/store-copy.py sync` copies the shared stores and current generation
names before moving `current`, so an interrupted sync never names a generation
the replica lacks; see
[PUBLISHING.md](PUBLISHING.md#copy-a-registry-bucket-to-another-store).

## Alert on failed reads

[`xsh/registry/watch.xsh`](../xsh/registry/watch.xsh) reads one object from each of six public hostnames and gets an issue opened when one stops answering:

| Hostname | Object | What the first bytes must be |
| --- | --- | --- |
| `stuff.` | `/llms.txt`, rendered by the same handler as the 9.8 MB root page | its title |
| `crates.`, `npm.`, `pypi.` | first KiB of `/current/catalog.json` | the schema version and that registry's name |
| `oci.` | `/v2/` | `{}` |
| `mirror.` | first KiB of `/current/SHA256SUMS` | a SHA-256 line |

It asks 1.1.1.1, then 8.8.8.8, for each address and pins it, so `/etc/hosts` and split DNS cannot send the read over the tailnet. An answer without Cloudflare's `cf-ray` header fails. So does one that the failover replica gave, because then the origin did not answer.

A hostname has failed when three attempts, 20 seconds apart, all fail. The program then starts Stats' [`outside-watch`](https://github.com/joshuarli/stats/blob/master/docs/operations.md#watch-from-outside-threadripper) workflow. That workflow checks again from a GitHub runner, opens one issue that names the owner, and closes it when it finds the endpoints healthy. The program starts it again on recovery, and after ten minutes if the issue did not change. When GitHub cannot be reached either, nobody can be told. The program then exits 3, and if every hostname failed it says that its own network may be the cause.

With a run every two minutes, an outage that answers with errors should open an issue in about five minutes, and one that times out in about seven, plus any wait for a GitHub runner. This is an estimate, not a measurement. Healthy runs send 4,320 requests a day through the Worker, 4.3% of the free quota, and call GitHub only to settle an earlier alert. During an outage the failing hostnames cost three times as much.

### Install

Run it on Threadripper, which has cron, the `gh` login that may start the workflow, and IPv4. The `boxes` VM is independent of Threadripper but has only IPv6, and GitHub has none. From the canonical checkout on an updated `main`, with `crond` enabled (Alpine does not enable it; `rc-service crond status` tells):

```sh
doas rc-update add crond default && doas rc-service crond start
mkdir -p ~/.local/state/stuff/registry-watch
( crontab -l; echo '*/2 * * * * cd /home/josh/repos/laputa-systems/stuff && PATH=/home/josh/.local/bin:/usr/bin:/bin sh fleet/xsh xsh/registry/watch_cli.xsh -- /home/josh/.local/state/stuff/registry-watch/state.json > /home/josh/.local/state/stuff/registry-watch/last 2>> /home/josh/.local/state/stuff/registry-watch/log' ) | crontab -
```

`last` holds the time of the latest run if every hostname answered. `log` keeps every failure and recovery. To remove the watch, delete the line with `crontab -e`.

### What it does not see

- **Threadripper, its network or its cron being down.** The watch stops with them. Only GitHub's own schedule for `outside-watch` covers that, and it runs hours apart (STA-160).
- **`crates-blobs` and `oci-blobs`**, publishing, and any object other than the six above.
- **A failure that only some places see.** It reads over IPv4 from one network. GitHub's runner must see the failure as well.

## Deploy

Deployment is done by the owner. The replica bundle build, bucket seed, sync
unit install, and Worker route deploy are in
[crates/stuff-worker/README.md](../crates/stuff-worker/README.md#read-replica)
and `deploy/failover-deploy.sh`. Keep one scheduled copy process.
Do not add `domains` to the Worker config: a custom domain detaches the
hostname from the tunnel and the origin subrequest no longer resolves.

## Remove

The routes were detached on 2026-12-23. `cf` cannot delete one route, and
`cf workers triggers deploy` skips an empty list, so the staged config from
`deploy/failover-deploy.sh` was applied with one pattern on a hostname that has
no DNS record, `stuff-failover-parked.17166969.xyz/*`. That call replaces the
Worker's whole route list, and the eight hostnames went back to the tunnel.

Detach every route in one call. A call that leaves some routes attached clears
their `request_limit_fail_open`. On 2026-12-23 a one-hostname trial did that
while the day's quota was already used up, and restoring the eight routes kept
them fail-closed. The routed hostnames answered 429 from about 15:29:50 to
15:31:20 UTC, until all routes were detached.

What remains is deleting the Worker, which also drops the parked route. It
cannot be redeployed while R2 is disabled on the account. Check the installed replica sync service
name on Threadripper before removing it. For an installation using `stuff-replica-sync`,
run the following commands.

```sh
doas /sbin/rc-service stuff-replica-sync stop
doas rc-update del stuff-replica-sync
```

The R2 replica buckets can be deleted once nothing reads them.
