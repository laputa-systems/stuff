# stuff-worker

Registry Worker that serves the registry layouts and static artifact mirror
through R2-compatible bindings backed by the host's S3 store. URL routing
and response planning are Rust (`src/map.rs`, `src/api.rs`, shared `stuff-http`
semantics, `deser` for config parsing), with no `worker` SDK and no async
runtime in the dependency tree. Routes match on the request hostname, so each
registry serves from its own domain root (see `STUFF_ROUTES` in
`orange.jsonc`, which also defines the storage bindings).
The thin fetch handler `entry.ts` initializes the compiled wasm once
(`initSync`) and talks to R2 directly.

That boundary is the wasm-bindgen ABI produced by `scripts/build-wasm.sh`.
The exports are synchronous and carry JSON strings and primitives.
workerd and the local runtime instantiate the resulting core module. A WIT component
would need a second host. Workers load core
modules through `WebAssembly.instantiate`, and the platform's Rust path is
wasm-bindgen, so this Worker does not add a component host.

## Build

`pnpm run build` (`scripts/build.xsh`) builds the wasm module and bindgen
glue, compiles the TypeScript with `tsrs`, and writes the native module
manifest under `build/orange/workers/default`. `orange.jsonc` is the source
for runtime bindings and compatibility settings. The build needs the pinned
Rust toolchain with the `wasm32-unknown-unknown` target installed. The scripts
run through `sh ../../fleet/xsh`, which verifies and caches the XSH release pinned
in `fleet/xsh-runtime.toml`, so no `xsh` needs to be on `PATH`.

To check Worker development with the Node release pinned for CI, use Buildlib source
at v0.16.1 (commit `c15befa75a744f5b6f6e3b48de2b0691a8894096`), the version the
fleet policy in `fleet/policy/buildlib.toml` approves. Run these commands from
`crates/stuff-worker`, with that checkout’s `src` directory on `PYTHONPATH`:

```sh
python -m buildlib tools install node --lock ../../.github/tools.lock.json
pnpm install --frozen-lockfile
python -m buildlib check dev --json
```

The check uses the installed locked Node for the render cache test. To run a command
with the same Node after the check passes, use `python -m buildlib exec --require dev -- COMMAND`.

`pnpm run build:wasm` runs only the wasm step. `pnpm run typecheck` checks
the TypeScript without emitting. `pnpm run dev` starts the local runtime
server; `make dev` installs both pinned dependency closures first.
`make worker-check` validates the runtime package without credentials.

Development binds to `127.0.0.1:8787` by default (`PORT` overrides the port).
The unified page links to `/cargo`, `/npm`, `/pypi`, and `/mirror`; OCI uses
`/v2/`. The data is the synthetic registry fixture in a fresh private `0700`
`.work/tmp` directory. It has no production storage or telemetry credentials.
Successful Rust and TypeScript builds are staged before restarting the local runtime;
failed builds leave the last successful build serving. Local data survives
those restarts. SIGINT/SIGTERM close the watchers, builder and runtime.
`make worker-dev-test` exercises a real Rust response change and an invalid
Rust edit against the normal `pnpm run dev` command.

Vite 8 builds with Rolldown. Wrangler is a test dependency and brings esbuild;
the Worker build does not invoke either. `make search-bundle` uses Vite to
rebuild `crates/stuff-catalog/assets/search.js`. `make catalog-css` copies the
stylesheets of the pinned `@laputa-systems/ui-dashboard` devDependency, which
`.npmrc` routes to the stuff npm registry, into
`crates/stuff-catalog/assets/ui-dashboard/`.

The wasm step runs:

```sh
cargo build --target wasm32-unknown-unknown --profile wasm-release -p stuff-worker
wasm-bindgen --target web --out-dir build/wasm ../../target/wasm32-unknown-unknown/wasm-release/stuff_worker.wasm
wasm-opt -O3 --strip-debug --strip-producers build/wasm/stuff_worker_bg.wasm -o build/wasm/stuff_worker_bg.opt.wasm
mv build/wasm/stuff_worker_bg.opt.wasm build/wasm/stuff_worker_bg.wasm
```

`--target web` with explicit init is used because the bundler target's
namespace import does not resolve to the wasm exports. The `wasm-release`
profile uses `opt-level = 3`, fat LTO, one codegen unit, and
`panic = "abort"`. `wasm-opt -O3` is the speed-oriented Binaryen pass;
size-oriented `-Oz` is not used. Binaryen's `wasm-opt` must be on `PATH`.
`scripts/build-wasm.sh` reads the bindgen version from `Cargo.lock` and
installs/replaces `wasm-bindgen-cli` with `cargo install --locked` when it
is missing or mismatched.

## Test

`make worker-test` builds the bundle and runs the Node test suite
(`pnpm run test:runtime` → `node --test`, see `package.json`). The runtime tests
seed local storage and cover cold-HEAD caching, root links, pinned artifact
aliases, OCI reads, and OCI writes. The route comparison builds
`stuff-server` with Cargo by default. To run in a container without Cargo,
build `cargo build --locked -p stuff-server` from the same checkout and set
`STUFF_SERVER_BIN` to the executable's absolute path inside the container.

`pnpm run check` builds the Worker, runs Oxlint and the TypeScript checker, and
runs the Worker tests. The Node.js requirement is `engines.node` in `package.json`.

## Bench

`cargo bench -p stuff-worker --bench request_paths` times the Rust half of
the request paths that production metrics show as hot, with allocation
counts:

- the unified page at small (one package per registry), production
  (`tests/fixtures/catalogs`), and heavy (production ×10) scale;
- the unified `llms.txt` on the production catalogs;
- a cargo index revalidation burst: route mapping, pointer resolution,
  and a 304 plan for every crate in the production catalog.

The JavaScript glue, the wasm boundary, and R2 latency are not in these
numbers. Read those from production with the `stats-improve` workflow.

`node benches/reader-cpu.mjs -h` compares the process CPU of native reader builds
(`pnpm run build:native` outputs) per 1,000 requests, with paired interleaved
rounds against a local fake store and telemetry sink: sparse, tarball and page
reads, Caddy's readiness probes, or both.

The wasm step must run before `tsrs` because `entry.ts` imports the generated
wasm glue. The runtime tests use the build output from the same directory.

## Runtime and deployment

`orange.jsonc` is the runtime descriptor. `sh ../../fleet/xsh scripts/orange.xsh OUTPUT RELEASE`
writes it, rejects unmapped fields, derives the S3 bucket binding map and sets
`STUFF_RELEASE`. Descriptor decoding rejects duplicate JSON keys and requires
`vars` to be an object, so `vars: []` is an error rather than the former
Node script's silent omission of generated names. `make worker-orange-test`
runs the built Worker under the pinned local runtime with seeded storage for
every registry hostname.

See [deploy the serving application](../../docs/PUBLISHING.md#deploy-the-serving-application)
for the deployment command and the [native host runbook](../../docs/native-host.md)
for ingress, storage, credentials, rollout, and recovery. The checked-in app configuration
enables the coordinator and private publishing host, with anonymous public
registry reads. Optional OCI HTTP pushes require separate configuration.

The aggregate catalog and `/llms.txt` read all five generation catalogs. The Worker caches
up to 64 rendered pages and 16 MiB, evicting the least recently used pages. Responses use
`Cache-Control: public, max-age=60`. A missing or invalid generation pointer, or a missing
catalog on a cache miss, returns 404. If some catalogs fail to parse, the renderer serves the
compatible catalogs and reports the failures. It fails when none can be parsed.

### Read replica

`cloudflare.ts` is a separate Cloudflare entrypoint for a route-attached Worker
that serves the registry hostnames from an R2 replica when the origin does not
answer. `cloudflare.config.ts` is its configuration (`stuff-failover`,
six R2 bindings, no Durable Object, no `domains`). The failover decision lives in
`src/failover.ts` so it is testable without a network, and
[registry failover](../../docs/registry-failover.md) owns the routed hosts, the
replica sync, and what does not fail over. `pnpm run check:failover` type-checks
the entrypoint and its config, `pnpm run build:failover` emits it under
`build/failover`, and `pnpm run test:failover` runs its tests.

Cloudflare-specific surfaces and what replaced them:

| Surface | Native runtime |
| --- | --- |
| `ctx.exports.Registry.fetch` with `cf.cacheKey` | Removed; one fetch handler. The runtime builds `request.url` from the Host header, so hostname routing is unchanged |
| `caches.default` render cache | In-process LRU of rendered unified pages (64 entries, 16 MiB) keyed by origin, release, generation ids and path; artifact bodies always stream from storage |
| `env.VERSION` | `STUFF_RELEASE` text binding |
| `.wasm` import + `initSync` | The runtime loads `.wasm` imports as `WebAssembly.Module`; unchanged |
| Conditional R2 `put` | The S3 facade pins the write with `If-None-Match: *` or `If-Match`; the self-hosted store honors both |

The facade spools streamed S3 PUT bodies to a temporary file. Publishers upload
natively through the Rust S3 client, so only Worker-side OCI pushes take that
path. GET and range reads stream. The runtime is pinned in `orange/package.json`
and not vendored here, so its source line numbers are not quoted.

### Coordinated native uploads

The management host exposes signed S3 requests at `/_s3/BUCKET/KEY` when
`STUFF_COORDINATOR_ENABLED` is true. `STUFF_S3_BUCKET_BINDINGS` is generated
from the built R2 bindings. Publishers use a separate service key and sign
the upload lease in `x-amz-security-token`. The gateway checks the payload
while streaming and keeps the final bytes back until its digest matches.
Backing S3 credentials stay inside the Worker. Immutable PUTs and multipart
completion use conditional creation. Direct writes to `current` are refused.

The management endpoint is `/_publication/<registry>/<operation>` on the stuff
host, with registries `cargo`, `npm`, `pypi`, `oci`, and `mirror`. Requests use
`Authorization: Bearer <STUFF_COORDINATOR_TOKEN>`. `GET current` returns
`revision`, `generation`, `manifest`, and `pending`; all other operations are
POST with JSON. `begin` and `gc-claim` return an exclusive five-minute lease,
expiry in Unix milliseconds, and the current revision; `renew` and `abort` take
`{"token":"..."}`. `activate` and `rollback` take `token`, `key` (idempotency
key), `generation`, `manifest` (lowercase SHA-256 of the manifest bytes), and
`expectedRevision`; both verify the existing version-1 manifest and its objects
before committing, and a replay of the same key and payload returns its receipt.
`gc-delete` takes a GC `token` and `generation`, refuses the current generation
and references from other manifests, and does not collect shared objects. The
Durable Object serializes operations and checks lease expiry. Its SQLite row is
the authority for revision, generation, manifest identity and pending state;
R2 `current` is a repairable compatibility projection, so mutable reads use
SQLite and the next operation repairs drift. Before any delete it durably
retires the exact S3 version IDs; retirement is permanent and the immutable
generation ID is never reused for different bytes.

Direct Stats events use the vendored producer 0.3.0 artifact, whose source
revision and hashes are recorded under `vendor/stats-producer`. Configure
`APPLICATION_EVENTS_ENDPOINT`, `APPLICATION_EVENTS_SERVICE`, and
`APPLICATION_EVENTS_TOKEN`. Native instances enable interval frames and keep
1% of successful `registry.request` detail events, while failure capture keeps
the first five a minute per operation and code and then 1 in 100; every other
operation keeps 100% detail. The Cloudflare Worker sends no interval frames
and keeps all detail events. `stuff.native.runtime` reports every five minutes
from one-minute in-process readings: counters are summed over the interval,
event-loop delay and utilization cover the whole five minutes, and gauges are
reported as their maxima in `rss_max_kib`, `heap_used_max_kib`,
`active_requests_max`, and `active_streams_max`. Delivery holds at most 256
queued events, sends 64 per batch, and uses two retries with a two-second
request deadline. Events report integer wall time. Error messages are
redacted, and delivery failure does not reject a registry request. No platform
CPU or billing data is inferred.
