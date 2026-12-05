# Native host observation, 2026-12-05 (NM7, NS4, STUF-147)

This record is for the owner. It states what a read-only observation of the
native host showed against the open acceptance criteria of NM7 and NS4 and the
remaining live checks of STUF-147. It then gives the exact procedures for the
owner-gated steps, which this observation did not take.

## Scope and method

The observation ran from 19:24 to 19:35 UTC on 2026-12-05, from sentry, against
Stuff `main` at `8f17548e`. It used three vantage points:

- **Threadripper host** (`ssh threadripper`, user `josh`): `rc-status`,
  `/etc/init.d` and `/etc/conf.d` files, `/var/log/messages` (group
  `wheel`), the Stuff primary VM directory `/var/lib/stuff-primary` and
  `ps`.
- **Guest `stuff-primary`** (the operator key in
  `~/.config/stuff/primary/ssh_config`, which logs in as root): `rc-status`,
  `rc-update show`, `docker ps` and `docker inspect`, file listings and
  counts, the instance logs under `/var/log/stuff-native/`, and `GET`
  requests to the loopback control listeners (`/identity`, `/ready`,
  `/metrics`) and reader `/healthz`.
- **Client side**: `GET` requests from sentry to the public hostnames and to
  `https://stuff-publish.17166969.xyz/healthz` over the tailnet.

Nothing was restarted, reconfigured, published or collected. Two short log
aggregation scripts were written to the guest's `/tmp` (`/tmp/nmobs-agg.js`
and `/tmp/nmobs-agg2.js`), run with the guest's Node, and deleted in the same
command.

### What was not observed, and why

| Observation | Blocker |
| --- | --- |
| The independent observer's client-side probes (`/var/lib/stats-observer/`, `/var/log/stats-observer/` on Threadripper) | Owned by `stats-observer` and unreadable by `josh`; reading them needs `doas` |
| Lisa: the live Caddyfile and identity sidecar, the state of the disabled `oo-*` units, replica-sync freshness, ingress logs for the 2026-12-04 outage | Lisa is production and outside this lane |
| The Stats guest's processes (absence of OpenOrange and Rivet inside it) | Its SSH key under `/etc/stats-edge/ssh/` is root-only on Threadripper |
| Coordinator dumps (`GET /coordinators`) | They need the control token, which lives in a root-only env file |
| A GC dry run | `make gc GC_DRY_RUN=1` takes the exclusive GC lease on the production coordinator, which serializes with every publisher |

## Findings

### State of the guest

| Fact | Observed |
| --- | --- |
| Guest uptime | Up since 2026-12-04 01:23:38 UTC (1 day 18 h at observation) |
| Release | All three instances run `native-db5c4ad01313`, source `bb011147` (2026-11-26), Node v26.13.1 |
| Authority | `native`, generation 2, changed 2026-11-26 05:14:02 UTC by handoff `c8133297` |
| Readiness | `/ready` is 200 on reader-a (8091), reader-b (8093) and the publisher (8095); neither reader is withdrawn |
| Reader health | `/healthz` is `ok` on both readers (store, publisher and draining checks ok) |
| Store | Container `stuff-store` (`versitygw@sha256:8319a530…`) started 2026-12-04 01:23:53 UTC in `/stuff.slice/stuff-store.slice` on network `stuff-native` (`stuff0`, `172.29.80.0/24`) at `172.29.80.10`; its log reports bucket versioning enabled |
| Data disk | `/dev/vdb` on `/var/lib/stuff-native`, ext4, 60 GiB of 157 GiB used; guest root 15% used |
| Store files | `data` 324,536, `versions` 244, `iam` 2. The cutover record `/root/native-rename-rollback/store-counts.txt` (2026-11-30 19:55) has 247,536, 86 and 2; the growth is publication since then |
| Coordinator databases | WAL files last written on 2026-12-05: cargo 19:04, pypi 17:48, npm 17:04, oci 13:54, mirror 08:49 UTC |
| Threadripper host | Load average about 92 on 32 cores; 23 GiB memory available; root filesystem 88% used (211 GiB free) |

### Requests since the last guest start

Counters from `/metrics`, covering 2026-12-04 01:23:56 to 2026-12-05 19:28 UTC
(about 42 hours):

| Instance | Request classes |
| --- | --- |
| reader-a | read 2xx 631,528; read 3xx 49,531; read 4xx 12,795; **read 5xx 0**; publication-forward 2xx 245,469, 4xx 425, 5xx 79 |
| reader-b | read 2xx 3,822; read 3xx 46; read 4xx 25; **read 5xx 0**; publication-forward 2xx 1,445, 4xx 9 |
| publisher | publication 2xx 246,914, 4xx 434, 5xx 72; coordinator admissions 64,459 admitted, 72 refused at the 20 s admission deadline |

The 79 forwarded 5xx are the publisher's 72 admission-deadline 503s
(`Retry-After`, which the publisher's clients retry) plus the 7
`request_failed` entries below. Reader-a carries almost all reads because
Caddy keeps the first healthy upstream.

The instance logs cover every request failure since the cutover on
2026-11-26:

- `request_failed`: 13 entries in total (2 publisher, 11 reader-a, 0
  reader-b). Every one is on `stuff-publish.17166969.xyz`, the tailnet
  publication host. None is a public read. The 7 since 2026-12-04 are
  `read ECONNRESET` on tailnet `/_s3` GETs of PyPI wheels and wheel
  metadata (2026-12-04 13:34–13:52) and Cargo index files (2026-12-05 16:57).
- `request_cancelled` since 2026-12-01: 491 on the publisher, 604 on
  reader-a and 71 on reader-b. They are client disconnects ("Cannot pipe to a
  closed or destroyed stream", "socket hang up", "Premature close"). 419 of
  the publisher's are `PUT /_s3/stuff-mirror/generations/…` during the
  2026-12-04 mirror publication, and the public-read ones are clients that
  closed downloads early.

Public checks at 19:29:57 UTC all answered without `x-stuff-served-by`, so the
origin served them, not the R2 replica: `stuff.17166969.xyz/healthz` 200
(`ok`), `npm.…/current/catalog.json` 200, `pypi.…/current/catalog.json`
200, `crates.…/current/catalog.json` 200, `mirror.…/current/catalog.json`
200, `oci.…/current/catalog.json` 200, `oci.…/v2/` 200 and `stuff.…/`
200. Over the tailnet, `stuff-publish.17166969.xyz/healthz` returned 200 with
role `publisher` and authority `native`. A public `GET` of
`crates.…/_publication/cargo/state` and of `crates.…/_s3/stuff-mycrates/current`
returned 404, so public ingress does not reach publication routes.

### Guest restarts since the cutover

The instance logs record each start (`listening`); a start with no preceding
`draining`/`stopped` pair means the process did not stop cleanly.

| Start (UTC) | Kind | Evidence |
| --- | --- | --- |
| 2026-11-28 20:48 | Unclean: the Threadripper host booted | Host uptime 6 days 22:36 at 2026-12-05 19:24 |
| 2026-11-29 21:55 | Unclean: QEMU crashed and `stuff-primary-vm-watchdog` restarted it | Console kept as `console.log.crash-1795989310`; the cause is not in the retained host logs, which begin 2026-11-30 22:34 |
| 2026-11-30 00:19 | Planned service restart | Drained and stopped on SIGTERM |
| 2026-11-30 19:57 | Planned: the STUF-147 store rename cutover | Drained and stopped on SIGTERM |
| 2026-11-30 21:12 | **Planned guest reboot** (`/sbin/openrc shutdown` at 21:12:20) | Guest `/var/log/messages` |
| 2026-12-04 01:23 | **Unclean: Threadripper's earlyoom killed the guest** | Host `/var/log/messages` |

The 2026-11-30 21:12 reboot came after the canary record (`ed3d84ea3c1`,
21:02 UTC) and has not been recorded until now.

The 2026-12-04 outage, from the host log: at 01:23:16 earlyoom found 14.54%
memory available, below its 15% SIGTERM threshold, and sent SIGTERM to the
largest process, the Stuff guest's QEMU (RSS 8,245 MiB, `oom_score` 724). At
01:23:24 the watchdog saw the service crashed and restarted it (1 of 3 within
3600 s). The guest root filesystem needed journal recovery at boot. The origin
was down from 01:23:16 until the readers listened at 01:23:56 and 01:23:57,
about 41 seconds. Lisa's tunnels reconnected at 01:23:56; one forward to 8092
was refused at 01:23:57 before reader-b listened. Whether the failover Worker
served reads during those 41 seconds is not observable from here.

The guest's QEMU is still the largest process on Threadripper (RSS 8.4 GiB,
`oom_score` 724, `oom_score_adj` 0). `/etc/conf.d/earlyoom` sets
`mem_min_percent=15,10`, `swap_min_percent=90,80` and no `avoid_cmds`, and
Threadripper is now the shared Linux build host. The unit's cgroup
`memory.min 9G` does not stop earlyoom, which kills from user space. The same
kill can recur whenever builds push available memory under 15%.

### Start order on boot

Both boots since the rename started the store before the publisher and both
readers:

| Step | 2026-11-30 reboot | 2026-12-04 restart |
| --- | --- | --- |
| `dockerd` | 21:12:42 | 01:23:51 |
| `stuff-store` | 21:12:42 | 01:23:53 |
| `stuff-native.publisher` | 21:12:43 | 01:23:55 |
| `stuff-native.reader-a` | 21:12:44 | 01:23:56 |
| `stuff-native.reader-b` | 21:12:45 | 01:23:57 |

### Names, units and retained rollback material on the guest

- No `oo-` unit, container, network, bridge, mount or cgroup exists.
  `/var/lib/openorange`, `/run/openorange`, `/etc/openorange`,
  `/var/log/openorange` and `/opt/openorange` are absent. `rc-update` lists
  `stuff-store` and the three `stuff-native.*` instances in `default`.
- Retained rollback material, all still present:
  - `/root/native-rename-rollback/`: the old fstab, unit files, network and
    mount records, and copies `etc-openorange/` and `opt-openorange/`;
  - `/etc/init.d/stuff-native.pre-db5c4ad01313` and
    `stuff-native.pre-reader-user` (not in any runlevel), and
    `/etc/conf.d/stuff-native.{publisher,reader-a,reader-b}.pre-db5c4ad01313`;
  - on the data disk: `engine/` (the Engine depot archive, 521 MiB),
    `handoff-20261126/` (28 MiB), `restore-drill/`,
    `retired-store-init-20261130T001700Z/` and
    `retired-telemetry-env-20261130/`;
  - five earlier releases under `/opt/stuff-native/releases/`
    (`0cd13c02ea11`, `36625eb4443f`, `e8a994772119`, `eda2a3eb6bd5`,
    `edcb4eee56b8`).

### Ingress header: the live release and main disagree

The live release `db5c4ad01313` (source `bb011147`) admits health and
publication on the publish host only with `X-OO-Ingress: tailnet`. None of the
six releases on the guest contains `x-stuff-ingress`. On main, `85e9167c`
("require the renamed ingress headers") accepts only `X-Stuff-Ingress`, and
its message says the compatibility release (`4686701f`, which accepts both)
was deployed; the guest shows it was not. Tailnet publisher health answered 200
through Lisa at 19:32 UTC, and publication was active after Lisa's
`stuff-caddy` restarted in the ctrs cutover at 18:41 UTC, so Lisa's live edge
sends `X-OO-Ingress`. Main's `deploy/native/edge/Caddyfile` sends only
`X-Stuff-Ingress`.

Two consequences follow:

- `make deploy` from main today would make every tailnet publication and the
  publisher health check answer 404 until Lisa's edge also sends
  `X-Stuff-Ingress`.
- Installing main's Caddyfile on Lisa today would do the same to the live
  release.

Procedure B1 below orders the rollout so neither happens.

### Threadripper host

- `openorange-rollout-watchdog` is still in Threadripper's `default`
  runlevel and running: `/usr/bin/python3
  /opt/openorange-rollout/stuff-49b03cc2/deploy/openorange/bin/rollout watchdog`
  every 10 s as `josh`. Its journal directory is empty and its log
  (`~/.local/state/openorange/rollout/watchdog.log`, 382 KB) holds only `[]`
  lines. It is the last OpenOrange process found on the host.
- The Stats VM crashed at 2026-12-04 19:05:49, and the watchdog's restart
  failed. Another session restored it between 05:41 and 05:44 on 2026-12-05
  (host log). Stats `/health` at 19:30 UTC returned 200, `ok`, release
  `stats-node-0e8ef0ad19b0`.

## Against the acceptance criteria

### NM7: observation, GC resume, Rust-serving decision, removal

| Criterion | Status | Evidence |
| --- | --- | --- |
| 24 h post-cutover observation | **Met for the origin**, with three unplanned guest restarts recorded | No public-read `request_failed` since 2026-11-26; 0 read 5xx on both readers over the last 42 h; 2026-11-28, 2026-11-29 and 2026-12-04 restarts above. The client-side view (observer, Lisa) is blocked |
| Restore rehearsal | Done earlier, not repeated | `/var/log/stuff-native/restore-drill.log`: a publisher on release `36625eb4443f` started from `/var/lib/stuff-native/restore-drill` at 2026-11-26 05:21:48 with authority generation 2 and stopped cleanly |
| Rust-serving decision | Done | The native Node reader is the decision (roadmap) |
| Removal of `oo-engine` and the old `oo-app.stuff` image | Done | No `oo-` unit, container or image on the guest |
| GC resume | **Not done: owner-gated** | Procedure A |

### NS4 (Stats roadmap): one controlled improvement, removal of OpenOrange/Rivet

| Criterion | Status | Evidence |
| --- | --- | --- |
| OpenOrange/Rivet removed from the guest | Recorded done by the Stats roadmap (2026-11-26 15:53 UTC); the guest's processes were not inspected (blocked) | Stats `/health` reports the Node release and `ok` checks. The host still runs `openorange-rollout-watchdog` (above) |
| One recorded hypothesis and attributable result | **Not met** | It needs a change and a measurement. A read-only observation cannot produce it, and the campaign's no-benchmarking directive rules out the measurement. Stats #62–#65 (merged performance passes) may be candidate evidence; the Stats roadmap owner decides whether NS4 closes on the removal alone |

### STUF-147 (NM8): remaining live checks

| Criterion | Status | Evidence |
| --- | --- | --- |
| `rg` for old names in `deploy/native`, `docs/native-host.md`, `deploy/replica-sync.sh` is empty | Met | `git grep -n -E 'openorange\|oo-store\|oo0\|oo\.slice\|X-OO-Ingress' origin/main -- …` found nothing at `8f17548e` |
| `sh deploy/test-native-units.sh` passes | Met | Exit 0: "native-units: independent store and replica definitions are consistent" |
| `/healthz` is ok | Met | Public reader and tailnet publisher both `ok` |
| A public read and a tailnet publish succeed | Met | Public catalogs 200 from the origin; 246,914 publication 2xx since 2026-12-04 and Cargo coordinator writes at 19:04 UTC today. This lane published nothing |
| Canary round-trips and replica sync copies it within ten minutes | Met on 2026-11-30 (`ed3d84ea3c1`); current replica freshness not observed | Lisa is blocked |
| A guest reboot starts the store before the readers and publisher with data and IAM intact | **Met by observation** | The 2026-11-30 21:12 planned reboot and the 2026-12-04 01:23 unplanned restart (table above); IAM directory intact (2 files); readers read and the publisher writes through the store. The ticket asked for the reboot after a clean 24-hour window; this one came 75 minutes after the cutover, so the owner decides whether it satisfies the criterion or Procedure B2 should run |
| No `oo-` unit, container, network, mount or cgroup remains | Met on the guest; Lisa not observed | Listings above |
| Header and identity rename deployed | **Not met** | The guest runs a release that accepts only `X-OO-Ingress` (above) |
| Old paths and the rollback set retired; Engine depot decision | **Not done: owner-gated** | Procedure B3 |

## Owner-gated procedures

Nothing below was run. Each procedure lists its pre-checks, steps, checks and
rollback. Commands run from the canonical Stuff checkout on a clean, merged
`main` unless stated. Run a planned change in a quiet window, with
[`window-probe.mjs`](../../deploy/native/window-probe.mjs) recording from a
client vantage.

Two guest helpers are used throughout:

```sh
guest() { ssh -F ~/.config/stuff/primary/ssh_config stuff-primary "$@"; }
probe() { guest 'for p in 8091 8093 8095; do curl -s -m 5 127.0.0.1:$p/ready; echo; done'; }
```

### A. NM7: resume garbage collection

GC deletes generations outside the retention window and unreferenced shared
objects through the native coordinator, under its exclusive GC lease. **A
collected generation cannot be reactivated.** The R2 replica never deletes,
so it keeps a copy of everything collected from the origin until the owner
prunes it.

Pre-checks:

1. `curl -s https://stuff-publish.17166969.xyz/healthz` reports `ok` with
   authority `native`.
2. `stuff lock-path stuff-mycrates` prints a path, which proves the installed
   `stuff` has `lock-path`. `ls -l ~/.config/stuff/credentials.json`
   shows mode 600.
3. `guest 'grep -c "Bucket versioning enabled" /var/log/stuff-native/store.log'`
   is at least 1.
4. No publication is running: take the campaign lock (step 1 below) and
   confirm `activeRequests` is 0 in
   `guest 'curl -s 127.0.0.1:8095/metrics'`.
5. On Lisa, the replica sync service ran within the last ten minutes, so the
   replica holds the generations about to be collected.

Steps:

1. Dry run all registries under the publication lock:

   ```sh
   lockf -k /tmp/stuff-publish.lock make gc GC_BUCKETS="stuff-mycrates stuff-mynpm stuff-mypypi" GC_DRY_RUN=1
   lockf -k /tmp/stuff-publish.lock python3 deploy/r2-gc-blobs.py stuff-oci stuff-oci-blobs --dry-run
   ```

   Read the plan. Each bucket keeps `current`, one previous generation
   (`GC_KEEP_PREVIOUS=1`) and every newer generation. Stop if `current` is
   in the delete set or a generation that a consumer pins is.
2. Run one bucket at a time, smallest first, and check after each:

   ```sh
   lockf -k /tmp/stuff-publish.lock make gc GC_BUCKETS=stuff-mypypi
   lockf -k /tmp/stuff-publish.lock make gc GC_BUCKETS=stuff-mynpm
   lockf -k /tmp/stuff-publish.lock make gc GC_BUCKETS=stuff-mycrates
   lockf -k /tmp/stuff-publish.lock python3 deploy/r2-gc-blobs.py stuff-oci stuff-oci-blobs
   ```

   The mirror and OCI metadata buckets are not in the Makefile's default set;
   collect them only after confirming that `r2-gc.py` supports their layouts.

Checks after each bucket: the registry's `current/catalog.json` returns 200
from the origin; `stuff rollback REGISTRY PREVIOUS_GENERATION --dry-run`
verifies the retained rollback target; `myoci verify` exits 0 after the
blob pass; and the publisher's `/metrics` shows no new `publication:5xx`
beyond admission-deadline refusals.

Abort and rollback: interrupting the helper stops deletion, and a failed lease
renewal stops it too; `current` is never touched. Deleted objects cannot be
restored on the origin. To recover a collected generation, copy it back from
the R2 replica with `deploy/store-copy.py copy` (see
[PUBLISHING.md](../PUBLISHING.md#copy-a-registry-bucket-to-another-store)),
then `stuff rollback` to it.

### B1. STUF-147: roll out the renamed ingress and peer headers

The rollout needs three steps in this order, because the live app accepts only
the old header and main's app and edge accept only the new one. `b1f86d01`
is the edge revision that sends both headers and whose identity sidecar
accepts both peer headers.

Pre-checks:

1. On Lisa: `grep -c X-OO-Ingress /etc/stuff-native/edge/Caddyfile` and
   `grep -c X-Stuff-Ingress /etc/stuff-native/edge/Caddyfile`. If the second
   is already non-zero, step 1 is done.
2. `probe` shows three `"ready":true` lines, and tailnet publisher health
   is `ok`.
3. Keep copies of the live Lisa `Caddyfile` and identity image tag:
   `cp -p /etc/stuff-native/edge/Caddyfile /etc/stuff-native/edge/Caddyfile.pre-stuf147`.

Steps:

1. **Edge sends both headers.** On Lisa, install the `Caddyfile` and identity
   sidecar from `git show b1f86d01:deploy/native/edge/…` as the
   [edge README](../../deploy/native/edge/README.md) describes, then reload
   Caddy once. A reload resets idle keep-alive connections, so expect a few
   client resets. Check: tailnet publisher health is `ok` (the old app reads
   `X-OO-Ingress`), and the public catalogs answer 200.
2. **App requires the new header.** From sentry on merged main, run
   `make deploy`. It stages the artifact, verifies its digest, rolls reader-a
   and reader-b one at a time with `rollout-reader.sh` and restarts the
   publisher. Check: all three `/identity` endpoints report the new release
   and source commit, tailnet publisher health is `ok`, and a canary
   `stuff publish oci --layout` round-trips.
3. **Edge drops the old header.** On Lisa, install main's `Caddyfile` and
   identity sidecar and reload Caddy once. Check as in step 2.

Rollback:

- Step 1: restore `Caddyfile.pre-stuf147` and the previous identity image,
  then reload.
- Step 2: set `stuff_release=db5c4ad01313` and
  `stuff_source_commit=bb011147f1a99281dedbddc2c0217ef6482f1c50` in the
  three `/etc/conf.d/stuff-native.*` files, roll each reader with
  `rollout-reader.sh a` and `b`, and run
  `rc-service stuff-native.publisher restart`. The edge from step 1 still
  sends the old header, so publication resumes.
- Step 3: reinstall the `b1f86d01` edge and reload.

### B2. STUF-147: planned guest reboot

This step is needed only if the owner does not accept the 2026-11-30 reboot
recorded above. It takes the whole origin down for about 25 to 45 seconds: the
2026-11-30 reboot was down 25 seconds and the 2026-12-04 restart 41 seconds.
Public reads fail over to the R2 replica, and publication answers 503 or fails
until the publisher returns.

Pre-checks: no publication in flight (take `/tmp/stuff-publish.lock` on sentry
and check `activeRequests` on 8095); `probe` shows all three ready; replica
sync ran within ten minutes; and Threadripper has at least 16 GiB available
(`free -m`), so earlyoom does not act during the restart.

Steps: on Threadripper, `doas rc-service stuff-primary-vm restart`. The unit
asks the guest to power off, waits up to 90 seconds, and starts QEMU again.

Checks:

```sh
guest 'grep -E "supervise-daemon.*(dockerd|stuff-store|stuff-native)" /var/log/messages | tail -10'
guest 'rc-status default; docker ps --format "{{.Names}} {{.Status}}"; ls /var/lib/stuff-native/store/iam | wc -l'
probe
curl -s https://stuff.17166969.xyz/healthz
```

The `stuff-store` line must come before the three `stuff-native` lines, the
IAM count must be 2, and the store file counts must be at least those in this
record.

Rollback: if `stuff-store` does not start, read
`/var/log/stuff-native/store.log`, confirm `/dev/vdb` is mounted at
`/var/lib/stuff-native` and the `stuff-native` network exists, then
`rc-service stuff-store start` followed by the publisher and readers. The
old `oo-store` unit and fstab line in `/root/native-rename-rollback/`
apply only to the pre-rename layout. Do not use them after the canary.

### B3. STUF-147: retire the rollback set and old state

Run only after B1, with B2 or an accepted reboot, and a clean 24-hour window
after B1. Every step deletes data, so record `ls -la` and `du -sh` of each
path first.

On the guest:

```sh
rm -r /root/native-rename-rollback
rm /etc/init.d/stuff-native.pre-db5c4ad01313 /etc/init.d/stuff-native.pre-reader-user
rm /etc/conf.d/stuff-native.publisher.pre-db5c4ad01313 /etc/conf.d/stuff-native.reader-a.pre-db5c4ad01313 /etc/conf.d/stuff-native.reader-b.pre-db5c4ad01313
rm -r /var/lib/stuff-native/retired-store-init-20261130T001700Z /var/lib/stuff-native/retired-telemetry-env-20261130
```

Then remove earlier releases from `/opt/stuff-native/releases/`, keeping the
live one and the one before it (the code rollback target).

Owner decisions, not steps:

- **Engine depot** `/var/lib/stuff-native/engine` (521 MiB): keep it as an
  archive or delete it. Never rebuild the old writer from it.
- **Handoff journal** `/var/lib/stuff-native/handoff-20261126` (28 MiB) and
  `restore-drill/`: these are the NM6 and NM7 evidence; keep them unless the
  owner retires them.

On Lisa, remove the disabled `oo-*` units and `/etc/openorange` after the
same window (STUF-147 step 6).

Rollback: none after deletion. Keep the B2 and B1 rollback paths available
until this step.

### C. Proposed: stop earlyoom from choosing the Stuff guest

A host configuration change on Threadripper, for the owner:

```sh
doas cp -p /etc/conf.d/earlyoom /etc/conf.d/earlyoom.pre-avoid-vms
printf '%s\n' "avoid_cmds='^qemu-system-x86$'" | doas tee -a /etc/conf.d/earlyoom
doas rc-service earlyoom restart
ps -o args -C earlyoom   # shows --avoid ^qemu-system-x86$
```

This protects both VMs (Stuff and Stats), so earlyoom picks a build process
instead. Rollback: restore `/etc/conf.d/earlyoom.pre-avoid-vms` and restart
earlyoom.

### D. Proposed: retire the OpenOrange rollout watchdog on Threadripper

```sh
doas rc-service openorange-rollout-watchdog stop
doas rc-update del openorange-rollout-watchdog default
```

Keep `/etc/init.d/openorange-rollout-watchdog` and
`/opt/openorange-rollout/` for 24 hours, then delete them with
`~/.local/state/openorange/rollout/`. Rollback before deletion:
`doas rc-update add openorange-rollout-watchdog default` and start it.
