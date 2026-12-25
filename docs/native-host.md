# Native registry host

Production Stuff runs the existing Worker entry (`crates/stuff-worker/entry.ts`),
its wasm planner and the publication coordinator (`src/coordinator.ts`) under
plain Node: `node:http` serves requests and `node:sqlite` holds coordinator
state. Cloudflare, the Threadripper ingress, Versity and the bucket/version identities
are unchanged.

## Processes

The Threadripper guest `stuff-primary` runs three OpenRC instances of
`/etc/init.d/stuff-native` ([unit](../deploy/native/stuff-native.openrc)),
each configured by `/etc/conf.d/stuff-native.NAME`:

| Instance | Listener / control | Role |
| --- | --- | --- |
| `reader-a` | `127.0.0.1:8090` / `8091` | stateless reader on forward `127.0.0.1:18493` |
| `reader-b` | `127.0.0.1:8092` / `8093` | stateless reader on forward `127.0.0.1:18495` |
| `publisher` | `127.0.0.1:8094` / `8095` | coordinators and authority record in `/var/lib/stuff-native/main/state` |

Threadripper forwards each reader through the guest SSH port with a tunnel service of its
own, `stuff-reader-tunnel` and `stuff-reader-b-tunnel`, so one dead SSH process leaves the
other reader reachable. Until [STUF-134](../TODO.md#stuf-134--p2--roll-out-one-tunnel-per-native-reader) is rolled out, the live
`stuff-reader-tunnel` still carries both, with reader b on 18494.

The guest's Versity process starts from
[`deploy/native/guest-store.openrc`](../deploy/native/guest-store.openrc),
installed as `/etc/init.d/stuff-store`. The unit uses `/etc/stuff-native/store.env`
(root 0600). It requires the attached data disk at `/var/lib/stuff-native` and the
internal Docker bridge `stuff-native`, subnet `172.29.80.0/24` with bridge device
`stuff0`. On a fresh guest, create the bridge with
`docker network create --driver bridge --internal --subnet 172.29.80.0/24 --opt com.docker.network.bridge.name=stuff0 stuff-native`.
The Store keeps `172.29.80.10:7070`, its data, IAM and versions directories,
and its admin socket and cgroup paths under `/run/stuff-native/store-admin` and
`/stuff.slice/stuff-store.slice`.

Each instance runs `/opt/stuff-native/releases/<artifact>/native/main.mjs`
with `/opt/stuff-native/node-v26.13.1-linux-x64-musl/bin/node` as the
unprivileged user named by `stuff_user`: `stuff-native` for the publisher and
`stuff-reader` for both readers. Secrets live in root-owned 0640 env files
under `/etc/stuff-native/` (mode 0711, so no one can list it), and never in
argv: `main.env` (group `stuff-native`) holds the store owner's credential,
and `reader.env` (group `stuff-reader`) holds a store user whose bucket
policies allow only `GetObject`, `GetObjectVersion`, `ListBucket` and
`GetBucketLocation` on the six Stuff buckets. A reader therefore cannot
write the store or read `main.env`.

Threadripper's Caddy sends every Stuff hostname, public and tailnet, to a primary
route with two health-checked upstreams, 18493 and 18495 (`render/edge/Caddyfile` in iac,
`health_uri /.well-known/stuff-native/ready`). Caddy keeps the first healthy reader (`lb_policy first`, one-second
checks). Readers answer that path only for a loopback `Host`, so it is not
visible through Cloudflare. The readiness answer also reads the `MYCRATES`
`current` pointer through a 400 ms store deadline, so a reader whose store
cannot be reached answers 503. A successful read is reused for two seconds,
so the two Caddy sites and their one-second checks cost about one signed store
read every two seconds per reader instead of two a second (a read cost about
0.9 ms of CPU, STUF-231); a failed read is not cached, and withdrawal and
draining are answered before the store is consulted.

## Reads and publication

A reader runs the entry with `STUFF_COORDINATOR_ENABLED=false` and read-only
bucket adapters: it reads `current` from the store and cannot seed, repair or
advance publication state. Tailnet requests to `stuff-publish` under `/_s3` or
`/_publication` are forwarded to the publisher; while the publisher is
unreachable the reader answers 503 with `Retry-After: 5`, which the native
publisher retries within its 15-minute window. Public ingress never reaches
publication routes (`X-Stuff-Ingress: public` is refused, and Caddy denies the
paths).

The publisher owns one WAL database per registry (`synchronous=FULL`,
exclusive lock, so a second publisher on the same directory exits). Each
coordinator serializes its whole operation, as the Durable Object did, behind a
bounded queue (256 waiting, 20 s admission deadline, then 503 with
`Retry-After`); a started operation always runs to completion before the next
one is admitted. A commit is durable before `sync()` returns, so the
acknowledgement contract is unchanged: an activation answers 200 only after its
row is committed and `current` is projected. Publication request bodies are read
before admission with the existing 16 KiB limit (8 MiB for `import`), so a
stalled body never holds the registry's queue. It ends with 408 after 10 s
without a chunk, or when it falls more than 30 s behind 16 KiB/s. The whole
body therefore takes at most 31 s, or 542 s for `import`.

`state/authority.json` records who answers publication: `legacy` proxies the
routes unchanged to the old app, `native` uses the local coordinators. Changes
are compare-and-set on its `generation` through the control listener and are
written with fsync and an atomic rename. A change to `legacy` requires all native
coordinators to be frozen and idle, with no native publication request in flight.

## Control listener

Loopback only. `GET /identity` and `/ready` report release, source commit,
artifact SHA-256 (of `native/artifact.json`), Node version, role and authority;
`GET /metrics` reports process, event-loop, GC, HTTP, stream, S3 and
coordinator counters. `POST /withdraw` and `/restore` take a reader out of and
back into the ingress rotation. With the control token: `GET /coordinators`,
`GET /coordinators/REGISTRY/dump` (SQL only, never touches the store) and
`POST /coordinators/REGISTRY/import` (only while authority is `legacy`, only
into an empty coordinator). Every five minutes each instance also sends one
`stuff.native.runtime` application event with those counters to Stats.

Withdrawal persists across reader restarts in `/run/stuff-native/NAME/NAME.withdrawn`; the unit creates that directory for the instance user.
`STUFF_NATIVE_RUNTIME_DIR` changes the directory and `STUFF_NATIVE_NAME` names the instance.
Restore removes the file. A failed reader rollout attempts to restore the reader and names it
if restoration fails.

## Health

`GET /healthz` on `stuff.17166969.xyz` reports reader health. The same path on
`stuff-publish.17166969.xyz` reaches the publisher through the reader and requires tailnet
ingress. Both return JSON with `status`, `service`, `role`, `release`, and timed `checks`.
An `ok` or `degraded` result returns 200. A `down` result returns 503. Responses use
`Cache-Control: no-store` and are at most 4 KiB.

Readers check the current pointer in each registry, publisher reachability, and withdrawal or
draining. A partial store failure or unreachable publisher degrades the result. Losing every
store pointer or withdrawing the reader makes it down. Publishers check the same store
pointers, coordinator availability and load, and the readable authority record. Each check
has a deadline below 500 ms. Instances share concurrent checks and cache results for one
second. Withdrawal and draining change the reported status immediately.

## Alert on failed reads

[`xsh/registry/watch.xsh`](../xsh/registry/watch.xsh) runs every two minutes on Threadripper and reads one object from each of six public hostnames; it gets an issue opened when one stops answering:

| Hostname | Object | What the first bytes must be |
| --- | --- | --- |
| `stuff.` | `/llms.txt`, rendered by the same handler as the 9.8 MB root page | its title |
| `crates.`, `npm.`, `pypi.` | first KiB of `/current/catalog.json` | the schema version and that registry's name |
| `oci.` | `/v2/` | `{}` |
| `mirror.` | first KiB of `/current/SHA256SUMS` | a SHA-256 line |

It asks 1.1.1.1, then 8.8.8.8, for each address and pins it, so `/etc/hosts` and split DNS cannot send the read over the tailnet. An answer without Cloudflare's `cf-ray` header fails.

A hostname has failed when three attempts, 20 seconds apart, all fail. The program then starts Stats' [`outside-watch`](https://github.com/joshuarli/stats/blob/master/docs/operations.md#watch-from-outside-threadripper) workflow. That workflow checks again from a GitHub runner, opens one issue that names the owner, and closes it when it finds the endpoints healthy. The program starts it again on recovery, and after ten minutes if the issue did not change. When GitHub cannot be reached either, nobody can be told. The program then exits 3, and if every hostname failed it says that its own network may be the cause.

With a run every two minutes, an outage that answers with errors should open an issue in about five minutes, and one that times out in about seven, plus any wait for a GitHub runner. This is an estimate, not a measurement.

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

## Build, release and rollout

```sh
cd crates/stuff-worker
pnpm run build:native      # build/native/app with native/artifact.json (file digests, source commit)
pnpm run test:native       # native tests and the runtime suite on the native host
```

Follow [the deployment procedure](PUBLISHING.md#deploy-the-serving-application).
The guest staging path contains the previous instance configs if an interrupted
deployment requires manual repair. To verify a built artifact and current service
readiness without restarting anything,
run `sh deploy/native/deploy-worker.sh --check`.

A deploy or manual release also changes the release iac selects for the `stuff`
scope (`lib/adapters/stuff.xsh`, `inventory/artifacts/stuff.toml`, the three
`render/stuff/stuff-primary/stuff-native.*` files and their digests in
`tests/xsh/test-stuff.xsh`). Update it, then run `make accept-scope SCOPE=stuff`
in iac on Threadripper: it compares the conf.d files, the three instance
identities and the artifact digest with the selection.

For a manual release or recovery, copy `build/native/app` to `/opt/stuff-native/releases/<first 12 of the
artifact digest>/`, set `stuff_release` and `stuff_source_commit` in the conf.d
file, then roll each reader with
[`rollout-reader.sh`](../deploy/native/rollout-reader.sh) `a` and `b`: it
withdraws the reader, waits for its requests to finish, restarts it and
restores it, with no ingress reload. Restart the publisher with
`rc-service stuff-native.publisher restart`. After 30 seconds by default the publisher
cancels publication requests that have not started and cuts every connection except those of publication
requests it has fully received; started coordinator operations finish. Set `stuff_drain_s` to change the drain deadline. OpenRC does
not force-kill a publisher that still has a started operation. Publication requests may receive 503 with `Retry-After` during the restart.
A Caddy reload is not a zero-error
operation: it closes idle keep-alive connections, and a client that reuses
one at that moment sees a reset (observed 2026-11-26 05:02:28 and 05:12:02).

[`parity.mjs`](../deploy/native/parity.mjs) compares two origins byte for
byte over the live catalogs; [`window-probe.mjs`](../deploy/native/window-probe.mjs)
records every request of a change window from a client vantage.

## Pending ingress rollout

Delete this section when it has run. It installs three prepared changes in one window: a tunnel of
its own for reader b (STUF-134), memory floors for the public ingress (STUF-235), and the new peer
header beside the old one (STUF-147). iac owns the live files, and its `fix/stuff-ingress` branch
carries them.

**Expected interruption:** one Caddy reload. It closes idle keep-alive connections on every site of
the shared edge, so a client that reuses one at that moment sees a reset. Requests in flight get 15
seconds. No service that carries public traffic restarts while it is in use.

Run it on Threadripper as `josh`, with nothing publishing. Merge the iac branch directly before
starting: from the merge until step 4, `make accept-scope SCOPE=edge` and `SCOPE=stats` report drift.

```sh
cd ~/repos/iac && git pull --ff-only
D='doas docker -H unix:///run/ctrs/docker.sock'
guest() { ssh -F ~/.config/stuff/primary/ssh_config stuff-primary "$@"; }
ready() { curl -s -m 5 -o /dev/null -w "$1 %{http_code}\n" "http://127.0.0.1:$1/.well-known/stuff-native/ready"; }
public() { for h in stuff.17166969.xyz/healthz crates.17166969.xyz/current/catalog.json oci.17166969.xyz/v2/ stuff-publish.17166969.xyz/healthz; do curl -s -m 8 -o /dev/null -w "$h %{http_code}\n" "https://$h"; done; }
low() { cat "/sys/fs/cgroup/ctrs/$($D inspect -f '{{.Id}}' "$1")/memory.low"; }
reload_edge() { $D exec stats-edge caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile --address unix//run/caddy/admin.sock; }
record() {
  python3 -I -c 'import sys, tomllib
for e in tomllib.load(open("inventory/workloads/edge.toml", "rb"))["environments"]:
    for c in e.get("config", []):
        if c["path"] == sys.argv[1]: sys.stdout.write(c["content"])' "$1"
}
```

1. **Check and keep copies.** `ready 18493`, `ready 18494` and every line of `public` must answer 200.

   ```sh
   doas mkdir -m 0700 /root/ingress-rollback
   doas cp -p /etc/stuff-native/edge/Caddyfile /root/ingress-rollback/shared.Caddyfile
   doas cp -p /etc/stats-edge/Caddyfile /root/ingress-rollback/stats.Caddyfile
   doas cp -p /etc/init.d/stats-edge /etc/init.d/stuff-tunnel /etc/init.d/stuff-reader-tunnel /root/ingress-rollback/
   ```

2. **Start reader b's tunnel.** Nothing uses it yet. `ready 18495` must then answer 200.

   ```sh
   make deploy-units TARGET=stuff:reader-b-tunnel
   ```

   Rollback: `doas rc-service stuff-reader-b-tunnel stop && doas rc-update del stuff-reader-b-tunnel default`.

3. **Give the running containers their floors,** then install the units that repeat them. Write the
   units before the deploy: it restarts cloudflared if the installed bytes differ from the record.

   ```sh
   $D update --memory-reservation 128m stuff-tunnel stats-edge
   low stuff-tunnel; low stats-edge          # 134217728 each
   doas install -m 0755 units/stats/stats-edge.openrc /etc/init.d/stats-edge
   record /etc/init.d/stuff-tunnel | doas tee /etc/init.d/stuff-tunnel >/dev/null
   record /etc/init.d/stuff-tunnel | doas cmp - /etc/init.d/stuff-tunnel && make deploy-units TARGET=edge:tunnel
   ```

   Rollback: copy the two units back, then write 0 to each container's `memory.low`.

4. **Move Caddy to the new ports.** Validate first. Write both files in place, because each is a
   single-file bind mount that pins the inode.

   ```sh
   $D run --rm --network none --read-only --memory 128m \
     -v "$PWD/render/edge/Caddyfile:/etc/caddy/shared.Caddyfile:ro" -v "$PWD/render/stats/stats-edge.Caddyfile:/etc/caddy/Caddyfile:ro" \
     stuff-native/caddy:2.11.9-cf0.2.4 caddy adapt --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null &&
   doas sh -c 'cat render/edge/Caddyfile > /etc/stuff-native/edge/Caddyfile && cat render/stats/stats-edge.Caddyfile > /etc/stats-edge/Caddyfile' &&
   reload_edge
   doas curl -s --unix-socket /run/stats-edge/caddy/admin.sock http://localhost/config/ | rg -o '127.0.0.1:1849[345]' | sort | uniq -c
   ```

   The last command must print 18493 and 18495 twice each and no 18494. `public` must answer 200.
   Rollback: `cat` both copies back over the live files, then `reload_edge`. The old tunnel still carries 18494 until step 5.

5. **Drop the second forward from the first tunnel.** Withdrawing reader a moves traffic to reader b,
   so the restart finds nothing in flight. If the drain takes longer than you can wait, restore the reader and stop here.

   ```sh
   guest 'wget -q -O /dev/null --post-data= http://127.0.0.1:8091/withdraw'; sleep 4
   until guest 'wget -q -O - http://127.0.0.1:8091/metrics' | rg -q '"activeRequests":0,'; do sleep 1; done
   make deploy-units TARGET=stuff:tunnels
   guest 'wget -q -O /dev/null --post-data= http://127.0.0.1:8091/restore'
   cat /sys/fs/cgroup/openrc.stuff-reader-tunnel/memory.min /sys/fs/cgroup/openrc.stuff-reader-b-tunnel/memory.min   # 67108864 each
   ```

   Rollback: withdraw and drain reader a again, copy the old unit back,
   `doas rc-service stuff-reader-tunnel restart`, restore reader a, then undo step 4.

6. **Prove it.** Stop one tunnel while `public` runs in a loop in a second shell. Every line must stay
   200. Downloads running through that tunnel break.

   ```sh
   doas rc-service stuff-reader-tunnel stop; sleep 20; doas rc-service stuff-reader-tunnel start
   make accept-scope SCOPE=edge && make accept-scope SCOPE=stats
   ```

To undo everything, undo the steps in reverse order and revert the iac merge.

## Writer handoff and recovery

[`handoff.mjs`](../deploy/native/handoff.mjs) moves publication authority in
eight journaled steps under an exclusive controller lease: prepare, freeze the
old authority, drain (export refuses while a lease lives), export, import and
compare canonically, fence the old app, compare-and-set the authority record,
admit. `--until STEP` stops after a step and a later run resumes from the
journal. Any failure before admission unwinds to the old writer, and the hold
is bounded below the publisher's retry window. The 2026-11-26 run is
journaled in `/var/lib/stuff-native/handoff-20261126/` with the five exports
and before/after store inventories.

Recovery is three separate operations:

- **Reader**: withdraw the failing reader; Caddy serves from the other one.
  Readers hold no state.
- **Code**: install the previous artifact in the conf.d files and roll the
  instances; the coordinator schema is the Durable Object's.
- **Authority**: after the native authority accepted any mutation, return to
  another writer only through a fenced reverse handoff (freeze, drain, export
  from the native publisher, import elsewhere). The previous writer's units and
  images were removed; never rebuild that writer from its retained depot, whose
  coordinator would rewrite `current` from stale state.

## Diagnosis

Request failures are logged as `request_failed` with method, host, path,
range/conditional flags and a bounded stack. Store responses are held until
their bodies are consumed: undici cancels the body of a collected fetch
Response, which on 2026-11-26 failed four public reads before it was fixed
(`b013ec18c6`).
