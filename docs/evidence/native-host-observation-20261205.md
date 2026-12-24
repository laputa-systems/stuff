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
| `rg` for old names in `deploy/native`, `docs/native-host.md`, the replica sync script (since removed) is empty | Met | `git grep -n -E 'openorange\|oo-store\|oo0\|oo\.slice\|X-OO-Ingress' origin/main -- …` found nothing at `8f17548e` |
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

**Superseded** by [Procedure B1 (2026-12-21)](#procedure-b1-2026-12-21):
the edge now runs on Threadripper, and iac owns it.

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

## Refresh, 2026-12-21: procedure B1 on the Threadripper edge

Procedure B1 above assumes the edge runs on Lisa. It no longer does. This
section records a read-only observation of the current topology and replaces
B1. Nothing was installed, reloaded, restarted or deployed. The only writes
were scratch copies under Stuff's `.work/tmp`, and three throwaway
`caddy adapt` containers (`--network none`) that validated the candidate
Caddyfiles.

The observation ran from 2026-12-20 23:56 to 2026-12-21 00:02 UTC on
Threadripper (user `josh`, `doas -n` for reads), against Stuff `main` at
`6fd3a5f3` and iac `master` at `4d82471` on sentry. Lisa is offline
(Tailscale: last seen 1 day ago).

### Where the edge runs and what it sends

| Fact | Observed |
| --- | --- |
| Edge host | Threadripper. OpenRC `stats-edge` runs container `stats-edge` (`stuff-native/caddy:2.11.9-cf0.2.4`, host network). `stats-edge-identity` runs container `stats-edge-identity` (`stuff-native/identity:1`, image `66ab46dfc06d`, built 2026-11-14). `stuff-tunnel` (cloudflared) depends on `stats-edge`. The Docker endpoint is `unix:///run/ctrs/docker.sock` |
| Caddy configuration | `/etc/stats-edge/Caddyfile` holds the Stats sites and `import /etc/caddy/shared.Caddyfile`. That file is `/etc/stuff-native/edge/Caddyfile`, bind-mounted as a single file. The admin socket is `/run/stats-edge/caddy/admin.sock` on the host |
| Headers sent | Only the old names. Every tailnet site, Stuff included, strips `X-OO-Peer` and `X-OO-Ingress`, sets `X-OO-Ingress: tailnet` and sends `X-OO-Peer` to the identity socket. Every public site sets `X-OO-Ingress: public`. Neither file contains `X-Stuff-Ingress` or `X-Stuff-Peer` |
| Identity images | `:1` (running) reads only `X-OO-Peer`, and `:3` (`6a14fdd5c809`, present but unused) reads only `X-Stuff-Peer`. Both were checked in the `identity.py` extracted with `docker save`. No `:2` image exists on Threadripper |
| Owner of the live bytes | iac. `/etc/stuff-native/edge/Caddyfile` and `/etc/stats-edge/Caddyfile` equal iac `render/edge/Caddyfile` and `render/stats/stats-edge.Caddyfile` at `4d82471`, apart from the final newline. The edge scope (`lib/adapters/edge.xsh`) renders both edge units and the shared Caddyfile. The stats scope renders `/etc/stats-edge/Caddyfile` |
| Other readers of the header | Nanoshop's live release `59e87fb2b4e3` (container `nanoshop-native`) rejects tailnet admin requests without `X-OO-Ingress: tailnet` (`src/identity/tailnet_gateway.ts:39` at `59e87fb`). The dual-accepting Nanoshop commit `334ea66` named in the iac roadmap is not in Threadripper's clone and is not deployed. The Stats, Discover and Tansu sources do not read the header. agentctl reads it only in a test gateway |

### What the guest runs and accepts

| Fact | Observed |
| --- | --- |
| Release | `/identity` on 8091, 8093 and 8095: `native-db5c4ad01313`, source `bb011147f1a99281dedbddc2c0217ef6482f1c50`, artifact `db5c4ad0…52f8b6`, Node v26.13.1. Each instance started at 2026-12-19 20:16 UTC. Authority is `native`, generation 2 |
| Header accepted | Only `x-oo-ingress`: three references in the release's `native/main.mjs`, the publisher health forward (line 155) and two gates (lines 233 and 255) |
| Direct check, bypassing Caddy | `curl -H 'Host: stuff-publish.17166969.xyz' http://127.0.0.1:18493/healthz` returned 404 with no header, 200 with `X-OO-Ingress: tailnet` and 404 with `X-Stuff-Ingress: tailnet` |
| Readiness | All three `/ready` are `true`, with `activeRequests` 0 |

### Deployment paths

- **iac does not deploy the app.** The `stuff` workload record covers
  `tunnels`, `replica-sync`, `store`, `vm` and `vm-watchdog`. The `edge`
  record covers `dns` and `tunnel`. The three `stuff-native` instances stay with
  Stuff's own deploy; iac IAC-2 moves them after STUF-147.
- **iac cannot push an edge change.** `iac apply` refuses a non-empty plan
  (`lib/apply.xsh`). A Caddyfile change is committed in iac's render, installed
  by hand on Threadripper, and then proved with `make accept-scope SCOPE=edge`,
  which compares the live bytes with the render.
- **How `make deploy` reaches the guest.** The target is `deploy` →
  `worker-deploy` → `require-iac` and `worker-check`, then
  `deploy/native/deploy-worker.sh`. The script runs
  `ssh -F ~/.config/stuff/primary/ssh_config stuff-primary`, stages the
  artifact under `/opt/stuff-native/.deploy.*` and runs `activate-worker.mjs`
  on the guest. On sentry that config has `ProxyJump threadripper`. On
  Threadripper it connects straight to `127.0.0.1:49187`, so the
  no-self-SSH limit does not apply. `require-iac` needs `IAC_ROOT` or `iac` on
  `PATH`. On sentry neither `iac` nor `node` is on the non-interactive
  `PATH`, so run the deploy from a login shell.

### What changed on main since `b1f86d01`

`b1f86d01` is no longer the edge revision to use:

- Stuff's `deploy/native/edge/Caddyfile` is now a standalone qualification
  copy ([edge README](../../deploy/native/edge/README.md)). It is not the live
  source. Main's copy sends only `X-Stuff-Ingress`. It also has a
  `stats.17166969.xyz` site, which would collide with the same site in
  `/etc/stats-edge/Caddyfile`. `b1f86d01`'s copy predates the Threadripper
  bind addresses (`cc9ee16e`) and the agentctl removal (`5e26786d`).
- The dual-peer identity image of `b1f86d01` (`:2`) does not exist on
  Threadripper. B1 does not need it, because the ingress rename never reaches the
  identity sidecar.
- The app deploy in step 2 ships every worker change since `bb011147`. That
  includes `85e9167c` (only `X-Stuff-Ingress`), `bd137581` (`/ready` now reads
  the `MYCRATES` `current` pointer through a 400 ms store deadline), `8de0c81e`
  and `796b66c0`. No new `conf.d` setting is needed: the `main.mjs` diff from
  `bb011147` is the header and readiness changes only.

So the dual-header edge is iac's live render plus four lines in the two Stuff
sites. The final edge removes the old name from those sites only.

### Procedure B1 (2026-12-21)

This procedure supersedes B1 above. The order is the same: the edge sends both
names, then the app deploy requires the new one, then the edge stops sending the
old one. Only the two Stuff sites change. Nanoshop still needs
`X-OO-Ingress`, and identity `:1` still needs `X-OO-Peer`. Every other
site, and the peer header, stays as it is.

Hosts: **TR** is Threadripper as `josh`. **S** is sentry. A helper marked
TR/S works on both.

```sh
# TR/S
guest() { ssh -F ~/.config/stuff/primary/ssh_config stuff-primary "$@"; }
probe() { guest 'for p in 8091 8093 8095; do curl -s -m 5 127.0.0.1:$p/ready; echo; done'; }
health() {
  curl -s -m 8 https://stuff-publish.17166969.xyz/healthz; echo
  curl -s -m 8 https://stuff.17166969.xyz/healthz; echo
  for h in crates npm pypi oci mirror; do
    curl -s -m 8 -o /dev/null -w "$h %{http_code} served-by=%header{x-stuff-served-by}\n" "https://$h.17166969.xyz/current/catalog.json"
  done
}
# TR only
D='doas docker -H unix:///run/ctrs/docker.sock'
ingress() {
  for h in X-OO-Ingress X-Stuff-Ingress; do for port in 18493 18494; do
    printf '%s %s %s\n' "$port" "$h" "$(curl -s -m 5 -o /dev/null -w '%{http_code}' -H 'Host: stuff-publish.17166969.xyz' -H "$h: tailnet" "http://127.0.0.1:$port/healthz")"
  done; done
  curl -s -m 5 -o /dev/null -w 'public publication %{http_code}\n' -H 'Host: crates.17166969.xyz' http://127.0.0.1:18480/_publication/cargo/state
}
loaded() { doas curl -s --unix-socket /run/stats-edge/caddy/admin.sock http://localhost/config/ | rg -o 'X-(Stuff|OO)-Ingress' | sort | uniq -c; }
reload_edge() { $D exec stats-edge caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile --address unix//run/caddy/admin.sock; }
install_shared() {  # $1: candidate file. Write in place: the single-file bind mount pins the inode
  doas sh -c 'cat "$1" > /etc/stuff-native/edge/Caddyfile' sh "$1" &&
  [ "$(doas sha256sum /etc/stuff-native/edge/Caddyfile | cut -d' ' -f1)" = "$($D exec stats-edge sha256sum /etc/caddy/shared.Caddyfile | cut -d' ' -f1)" ]
}
```

On 2026-12-21 the baseline was: `ingress` gave 200 for `X-OO-Ingress` and 404
for `X-Stuff-Ingress` on both readers, and 404 for public publication. In
`health`, the publisher was `ok` with authority `native`, the reader was
`ok`, and all five catalogs returned 200 with no `served-by` (the origin
served them).

Pre-checks:

1. S: the latest required CI on Stuff `main` is green at the revision to deploy
   (`gh run list -R laputa-systems/stuff --branch main -L 4`). It was green at
   `6fd3a5f3`.
2. TR: `probe` shows three `"ready":true` lines with `activeRequests` 0.
   `health` and `ingress` match the baseline. No publication is running.
   `MemAvailable` in `/proc/meminfo` is above 25% of `MemTotal` (it was 66%).
3. TR: keep the rollback copies:
   `doas cp -p /etc/stuff-native/edge/Caddyfile /etc/stuff-native/edge/Caddyfile.pre-stuf147`.
4. S: start [`window-probe.mjs`](../../deploy/native/window-probe.mjs) for the
   window, with its targets file listing the public catalogs and
   `https://stuff-publish.17166969.xyz/healthz`.

#### Step 1: the edge sends both names (S, then TR)

1. S, in iac: change `render/edge/Caddyfile` in the two Stuff sites only, the
   tailnet site (`# Stuff registries (tailnet)`) and the public site
   (`# Stuff registries (public)`):

   After `request_header -X-OO-Ingress`, add:

   ```text
   request_header -X-Stuff-Peer
   request_header -X-Stuff-Ingress
   ```

   After `request_header X-OO-Ingress tailnet`, add
   `request_header X-Stuff-Ingress tailnet`.

   The public site gets the same lines, with `public` in place of
   `tailnet`. Run `make check`, then
   commit and merge in `joshuarli/iac`.
2. TR: fetch the merged file and validate it in a throwaway container:

   ```sh
   cd ~/repos/laputa-systems/stuff && mkdir -p .work/tmp/b1
   ssh sentry 'cd ~/repos/iac && git fetch -q && git show origin/master:render/edge/Caddyfile' > .work/tmp/b1/edge-dual.Caddyfile
   doas cat /etc/stats-edge/Caddyfile > .work/tmp/b1/stats.Caddyfile
   $D run --rm --network none --read-only --memory 128m \
     -v "$PWD/.work/tmp/b1/edge-dual.Caddyfile:/etc/caddy/shared.Caddyfile:ro" \
     -v "$PWD/.work/tmp/b1/stats.Caddyfile:/etc/caddy/Caddyfile:ro" \
     stuff-native/caddy:2.11.9-cf0.2.4 caddy adapt --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null
   ```

   This command passed on 2026-12-21 for the base, dual and final candidates.
3. TR: `install_shared "$PWD/.work/tmp/b1/edge-dual.Caddyfile" && reload_edge`.

Checks: `loaded` shows 4 `X-Stuff-Ingress` entries (two deletes, two sets).
`ingress` is unchanged from the baseline. `health` shows the publisher
`ok`; it still authorizes on `X-OO-Ingress`. Nanoshop admin and Stats on the
tailnet still answer. On S, `make accept-scope SCOPE=edge` in iac reports no
drift.

Rollback (TR):
`install_shared /etc/stuff-native/edge/Caddyfile.pre-stuf147 && reload_edge`.
Then revert the iac commit.

Client impact: the reload closes idle keep-alive connections on every site of
the shared edge (Stats, Discover, Nanoshop, Tansu, agentctl, and the Stuff
tailnet and public sites). A client that reuses one at that moment sees a
reset. The grace period is 15 s. No status change is expected.

#### Step 2: the app requires the new name (S)

1. S, in a login shell, from a clean and merged canonical checkout:

   ```sh
   cd ~/repos/laputa-systems/stuff && git pull --ff-only
   IAC_ROOT=~/repos/iac make deploy
   ```

   The build and native tests run on sentry, not on the production host. The
   activation rolls reader-a and then reader-b with `rollout-reader.sh`, which
   withdraws the reader, drains it, restarts it and restores it. It then
   restarts the publisher, and it restores the previous selections if any
   instance fails to become ready. The same command also works on TR, but there
   it builds and tests on the production host.

Checks: `probe` and `guest 'for p in 8091 8093 8095; do curl -s 127.0.0.1:$p/identity; echo; done'`
report the new release on all three instances, with `sourceCommit` equal to the
deployed HEAD. On TR, `ingress` now shows 404 for `X-OO-Ingress` and 200 for
`X-Stuff-Ingress` on both readers. `health` is `ok` through the edge. A
canary `stuff publish oci --layout` from S round-trips.

Rollback (TR/S): `activate-worker.mjs` restores the previous selections on a
failed activation. To roll back by hand, first set
`stuff_release=db5c4ad01313` and
`stuff_source_commit=bb011147f1a99281dedbddc2c0217ef6482f1c50` on the guest in
`/etc/conf.d/stuff-native.reader-a`, `stuff-native.reader-b` and
`stuff-native.publisher`. Check the result with
`guest 'cat /etc/conf.d/stuff-native.reader-a /etc/conf.d/stuff-native.reader-b /etc/conf.d/stuff-native.publisher'`.
Then run these from the Stuff checkout:

```sh
guest sh -s a < deploy/native/rollout-reader.sh
guest sh -s b < deploy/native/rollout-reader.sh
guest rc-service stuff-native.publisher restart
```

`rollout-reader.sh` is not installed on the guest, so it is piped from the
checkout. The step 1 edge still sends `X-OO-Ingress`, so publication resumes on
the old release.

Client impact: reads should see no errors, because each reader is drained
before its restart. During the publisher restart, publication requests get 503
with `Retry-After`, which `stuff publish` retries within its 15-minute window.
`/_s3` GET streams still open after 30 s are cut.

#### Step 3: the edge stops sending the old name to Stuff (S, then TR)

1. S, in iac: in the same two Stuff sites, delete
   `request_header X-OO-Ingress tailnet` and `request_header X-OO-Ingress public`.
   Keep `request_header -X-OO-Ingress`, so a client-supplied old header never
   reaches the app. Keep `X-OO-Peer` and every other site unchanged. Merge.
2. TR: fetch it as `.work/tmp/b1/edge-final.Caddyfile`, validate it as in
   step 1, then run
   `install_shared "$PWD/.work/tmp/b1/edge-final.Caddyfile" && reload_edge`.

Checks: `loaded` shows 2 fewer `X-OO-Ingress` entries than after step 1 and
still 4 `X-Stuff-Ingress`. `ingress` and `health` match the end of step 2.
Nanoshop admin still answers. `make accept-scope SCOPE=edge` reports no drift.

Rollback (TR):
`install_shared "$PWD/.work/tmp/b1/edge-dual.Caddyfile" && reload_edge`.
Then revert the iac commit.

Client impact: the same as step 1.

### Not part of B1

- **Peer header rename.** This is edge-only work with no app involvement. Add
  `header_up X-Stuff-Peer {http.request.remote}` beside every
  `header_up X-OO-Peer` in both iac Caddyfiles (the edge and stats scopes), and
  reload. Then point `stats-edge-identity` at `stuff-native/identity:3` and
  restart it; while it restarts, every tailnet site fails closed. Then remove
  `X-OO-Peer`.
- **Removing `X-OO-Ingress` from the non-Stuff sites.** This waits for a
  Nanoshop release that accepts `X-Stuff-Ingress`.
- **Stale docs.** [native-host.md](../native-host.md) still describes
  `recovery-routes.json`, and STUF-147 in TODO.md still names Lisa's units.
