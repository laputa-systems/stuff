# Publish

For the complete publication command reference and examples, run `stuff --help` offline.


`stuff publish cargo|npm|pypi|oci|mirror` is the normal entry point. `stuff publish --help` is authoritative for its grammar, options, and exit codes. A publish reads the live generation and manifest, prepares the requested packages against them, validates the complete result, uploads only missing objects, activates the generation through the durable coordinator, reads back, and reports; a request whose bytes are already published reports `unchanged` and promotes nothing.

## Check prerequisites

| Requirement | Use | Check |
| --- | --- | --- |
| Owner-only publishing service credentials | Authenticate the gateway and coordinator | `~/.config/stuff/credentials.json`, mode 600 |
| Owner-only Alpine index signing key | Sign the mirror's Alpine repository indexes | `~/.config/stuff/alpine-signing-key.pem`, mode 600 |
| Publication state | Extend the live registry instead of replacing it | A publish reads the live generation; local state is optional |
| Python 3.11+ | Run the kept R2 maintenance scripts | `python3 --version` |
| Rust nightly | `cargo publish` for crates | `cargo --version` |
| Node and npm | `mynpm` fetches npm packages | `node --version` |
| uv and CPython 3.15 | `mypypi` resolves and builds wheels | `uv --version` |
| `auditwheel` or `delocate` | `mypypi` repairs native wheels | `deploy/provision-mypypi-repair.sh` installs the pin |
| `sandbox-exec` (macOS, built in) or `bwrap` (Linux) | Confine sdist build backends and wheel import checks | `bwrap --version`; the container needs the flags in the mypypi README |
| Network | Fetch crates, npm tarballs, and Python wheels | |
| OCI writer host (optional) | Stream authenticated pushes through signed upload URLs | `deploy/myoci-writer.sh` runs with the shared secret and publishing service credentials |

The native publisher reads the service credential file described below. It does not invoke Cloudflare or mint backing-store credentials. The gateway accepts immutable uploads under renewable leases; the coordinator owns activation, rollback and collection. Ordinary publishers receive only service credentials.
`stuff` keeps configuration (the per-registry `bucket` and `public_base_url`, and `cargo.download_base_url`) in `${XDG_CONFIG_HOME:-$HOME/.config}/stuff/config.json`, a disposable cache in `${XDG_CACHE_HOME:-$HOME/.cache}/stuff/<registry>`, and durable state in `${XDG_STATE_HOME:-$HOME/.local/state}/stuff/<registry>`; `STUFF_CONFIG_HOME`, `STUFF_CACHE_HOME`, and `STUFF_STATE_HOME` override each. The kept maintenance scripts use the same state root. Back up the state directories. The live generation, not local state, is the publication source of truth.

## Publish a registry

Run `stuff publish` from the repository that owns the packages:

```sh
stuff publish cargo -p crate-a -p crate-b

stuff publish cargo --lockfile Cargo.lock

stuff publish npm --lockfile pnpm-lock.yaml --project my-project

stuff publish npm --tarball joshuarli-ui-0.1.0.tgz

stuff publish pypi six==1.16.0

stuff publish pypi numpy==2.3.5 --built-wheel dist/numpy-2.3.5-cp315-cp315-musllinux_1_2_x86_64.whl

stuff publish pypi --wheel dist/laputa_buildlib-0.1.0-py3-none-any.whl
```

`stuff publish cargo` processes the `-p` crates in the order given. Cargo uses the destination registry to resolve already-published workspace dependencies, including members omitted from the command. List new dependencies before their dependents so they are available during verification. The publisher skips packaging and verification for versions already published. A run that fails before promotion forgets the versions it packed, and a selected version that an earlier run packed without promoting it is packed again from the current source. A version that a rollback took back keeps the archive it was served with. Versions in the local state that are neither live nor selected stay out of the generation, so a stopped run or a rollback is not completed or undone by the publish of another crate; name them with `-p` to publish them. When the registry has no live generation although this machine promoted one, the publish refuses, because it would leave only the named crates in the registry. The plan lists selected versions that still need promotion. A workspace with uncommitted or untracked files is refused.

`--registry NAME` selects the name the workspace uses for the destination (default `stuff`). A crate whose dependencies say `registry = "mycrates"` needs `--registry mycrates`.

Cargo records the workspace dependency resolution in the dependent's packaged `Cargo.lock`. The publisher stores those entries with the crates.io source declared by the packaged manifest. A dependency declared on the destination registry, such as `registry = "stuff"`, names that registry's public sparse index, `<public_base_url>/current/registry/`, in both the packaged manifest's `registry-index` and the lock. These rewrites keep the archive reproducible across runs. An upload that still names the loopback index is rejected.

`--dry-run` stages the requested change without uploading or promoting. `stuff` prepares against the live generation rather than replacing it with a local subset. When a registry has no live generation although this machine promoted one, `stuff publish cargo|npm|pypi|oci` refuses with exit 3, also in a dry run, because it would replace what the registry held. A machine that never promoted to the registry cannot tell a lost one from a new one. Validation and drop checks precede uploads; an upload failure can leave unactivated objects. Keep one publishing machine per registry, as described under conditional promotion below. PyPI acquisition can currently populate persistent wheel state during a dry run.

Every writer of a registry holds one lock file: `$STUFF_STATE_HOME/<registry>/publish.lock` for `cargo`, `npm`, `pypi`, and `mirror`, and `$STUFF_STATE_HOME/oci/transaction/publish.lock` for OCI publish and rollback. `stuff lock-path BUCKET` prints it for any bucket in the configuration, including custom names and the OCI blob bucket; `stuff lock-path --registry NAME` prints it by registry. `r2-gc.py`, `r2-gc-blobs.py`, and `mypypi-container.sh` resolve their lock through it and fail on an unconfigured bucket, so the `stuff` on `PATH` (or `$STUFF`) must include `lock-path`; `make install` rebuilds it into `$PREFIX/bin` (default `~/.local/bin`).

`stuff publish pypi` mirrors wheels for the three fleet platform floor targets: `linux-musl-x86_64`, `linux-musl-aarch64`, and `macos-arm64`. The glibc `linux-x86_64` and `linux-aarch64` targets and `macos-x86_64` are retired and never planned, so `manylinux`, Intel macOS and Windows wheels are never taken. Wheels already on the mirror stay served and are carried forward into new generations unchanged. A publishing host whose live manifest records a retired target skips it when planning (unknown, never-retired targets still fail loudly), so a retired target needs no manifest surgery. The musl targets take `musllinux_1_0` through `musllinux_1_2` wheels only, so Alpine hosts install from the mirror; a package with no musllinux wheel and no source archive fails the publish, one with only a source archive needs `--allow-sdist`, and a wheel built elsewhere is supplied with `--built-wheel` (see [Publish a built Python wheel](#publish-a-built-python-wheel)). A package whose upstream wheels are platform-specific by design is the exception: `PLATFORM_RESTRICTIONS` in `crates/stuff/src/publish/pypi.rs` records, with a reason, the targets such a package is resolved and published for (today the macOS-only MLX family: `mlx`, `mlx-metal`, `mlx-audio`), so it is neither resolved nor required on the other targets. A package that requires a restricted one needs its own row. The publishing host's native target is `linux-musl-<arch>` when its Python interpreter links against musl; a host whose interpreter links glibc is refused.

A `stuff publish npm --lockfile` run that fails leaves the local inventory as it was, so a lockfile that cannot be published does not block the next one. An inventory that an earlier `stuff` left blocked names the refused package in every npm publish; move `$STUFF_STATE_HOME/npm/inventory.json` away, because a publish takes what it needs from the live generation.

`stuff publish npm --lockfile` acquires packages for the three floor targets `linux-x64-musl`, `linux-arm64-musl`, and `mac-arm64`. A locked package whose `os`, `cpu` or `libc` fits none of them, such as a glibc, Intel macOS or Windows build, is recorded as a metadata-only stub and its tarball is never downloaded. Tarballs already on the mirror stay served, including those acquired for the retired `linux-x64-gnu`, `linux-arm64-gnu` and `mac-x64` targets; the publisher drops those target IDs from its local inventory on its next run. Both registries take their targets from `crates/stuff-catalog/src/platform.rs`, which its tests hold equal to `fleet/policy/platforms.toml`. The one exception is the `[[npm_glibc]]` table of that policy file: npm also acquires the `linux-x64-gnu` and `linux-arm64-gnu` variants of the exact packages it lists, for consumers whose CI runs pnpm on glibc runners (see [crates/mynpm/README.md](../crates/mynpm/README.md)).

PyPI publication inspects foreign-target wheels statically and executes native-target installation/import checks. Use matching runners or `deploy/mypypi-container.sh` for foreign-platform execution checks; see [crates/mypypi/README.md](../crates/mypypi/README.md).

Package code runs only inside an execution boundary. Sdist build backends (`--allow-sdist`) run under `sandbox-exec` on macOS or `bwrap` on Linux with no network; their `build-system.requires` are checked first against the hash-pinned build-constraints set (`deploy/build-constraints.txt`): a direct URL, an unparseable requirement, or a package outside that set fails before any fetch, and the confined prime stage resolves and installs only pinned names with `--only-binary=:all:`, so an unapproved backend cannot be fetched or built with the network on. The import check of every new native wheel runs in the same boundary, also with no network. If the sandbox tool is missing or cannot start, the publish fails with `execution boundary unavailable` (exit 2) before any package code runs, and nothing is promoted. R2 credentials never leave the `stuff` process. The grants, host requirements, and residual risks are in the [mypypi README](../crates/mypypi/README.md#execution-boundary).

To ingest a whole fleet locally, `deploy/fleet-ingest.sh OUT_DIR --cargo LIST --npm LIST --pypi LIST` (`make fleet-ingest`) runs each registry's import, fetch, verify or validate, and publish into `OUT_DIR/{mycrates,mynpm,mypypi}/site`. Lists hold Cargo.lock paths, pnpm-lock.yaml paths, and `name==version` requirements. It never writes to R2; publish through `stuff publish`.

`stuff publish cargo --lockfile PATH` (repeatable) extends the crates.io mirror view (`current/crates-io/`) with every crates.io package the locks pin; it does not combine with `-p`, `--manifest-path`, or `--registry`. Git, path, and other-registry entries are skipped (`--verbose` lists them). A package neither the local state nor the live generation holds is taken from `https://index.crates.io/` with its exact index line; its archive comes through the index's `dl` template and must match both the lock checksum and the index `cksum` before it is scanned and stored, or the run fails with exit 4 and promotes nothing. Packages already mirrored are not downloaded again, and a run that adds nothing reports `unchanged`. `repomod deps mirror` drives this, `stuff publish npm --lockfile`, and `stuff publish pypi` for the fleet; see [fleet](fleet.md#dependency-upgrades).

## Publish a first-party npm package

`stuff publish npm --tarball PATH.tgz` hosts a package that exists nowhere upstream beside the mirror. Pack it first with `npm pack` or `pnpm pack` (`--tarball` may repeat), and run the pack's `prepack` build yourself; `stuff` reads the tarball and never runs package scripts. `--tarball` and `--lockfile`/`--project` are separate modes and do not combine.

```sh
(cd packages/ui && npm pack --pack-destination /tmp/packs)
stuff publish npm --tarball /tmp/packs/joshuarli-ui-0.1.0.tgz --dry-run
stuff publish npm --tarball /tmp/packs/joshuarli-ui-0.1.0.tgz
```

The publish extends the live generation exactly as a lockfile publish does, so every mirrored package and version stays. The tarball is stored in the shared tarball store and served at `current/-/tarballs/<sha512>.tgz`; the packument carries `dist.integrity` (sha512), `dist.shasum`, `dist-tags.latest` (the newest publish; of versions published together, the highest stable one), `time`, and these `package.json` fields: `description`, `license`, `type`, `main`, `module`, `types`, `exports`, `sideEffects`, `bin`, `engines`, `os`, `cpu`, `libc`, and the dependency maps (`dependencies`, `optionalDependencies`, `peerDependencies`, `peerDependenciesMeta`, `bundleDependencies`). `bundledDependencies` is served as `bundleDependencies`. A `preinstall`, `install` or `postinstall` script is announced as `hasInstallScript`, which npm needs to run it; the scripts themselves are not copied.

Rules, all exit 3 on violation:

- A published `name@version` is immutable. The same bytes report `unchanged`; different bytes conflict.
- A first-party name cannot reuse a name the mirror hosts (any mirrored version or metadata-only stub).
- A later lockfile publish cannot mirror another version of a first-party name from upstream.

First-party records live in the generation manifest as artifacts marked `"firstParty": true`, and nothing reads them from local state but a [rebuild](#rebuild-a-lost-registry), so later mirror publishes and `stuff republish npm` carry them forward and a machine with no state sees them. Consumers install by version:

```ini
@joshuarli:registry=https://npm.17166969.xyz/current/
```

A lockfile that names a first-party `name@version` resolves from the generation, not from npmjs.

### When the store holds a damaged npm tarball

Every npm publish hashes the tarballs it carries forward. `shared tarball tarballs/<sha512>.tgz does not hash to its name`, or `tarballs/<sha512>.tgz differs from the live listing`, means that the store itself holds damaged bytes. The publish stops with exit 4 and changes nothing. A damaged copy in the local state directory needs nothing from you: the next publish replaces it.

1. Find an undamaged copy of the tarball. For a mirrored package, download it from npmjs. For a first-party package, use the file that was published; packing it again usually gives other bytes. Search the generation's `manifest.json` for the digest to find the package and version.
2. Preview, then repair:

```sh
stuff repair npm tarballs/<sha512>.tgz --original PATH.tgz --dry-run
stuff repair npm tarballs/<sha512>.tgz --original PATH.tgz
```

The command writes only bytes that hash to the digest in the name, and only over an object that does not. A file with another digest exits 4, and a whole object reports `unchanged`. It holds the publish lock and the coordinator's lease, and reads the object again afterwards. It moves no generation. An original above 300 MiB is refused.

The gateway accepts a replacement only for this case. A publishing service from before this rule refuses it: the command then exits 3 and changes nothing, and the service must be deployed first.

The command names each generation whose manifest records the damaged copy, which happens when the damaged file was the one uploaded. After the repair, `stuff rollback` refuses those generations. When the live one is among them, `stuff doctor` and `stuff republish npm` also fail until a publish that adds or changes a package makes a new generation.

A client or proxy may keep the damaged copy that it fetched earlier, because tarballs are served as immutable. npm rejects it by its integrity.

Without an undamaged copy, go back instead: choose the last generation that does not list the digest, preview with `stuff rollback npm <generation-id> --dry-run`, then run it without `--dry-run`. This also takes back every npm package published after that generation. Publish those packages again, and give the damaged package a new version, because the old name stays taken. Do not overwrite or delete the object by hand.

## Publish a first-party Python package

`stuff publish pypi --wheel PATH.whl` hosts a package that exists nowhere upstream beside the mirror. Build it first with `uv build --wheel`, `pip wheel` or `maturin build` (`--wheel` may repeat); `stuff` never runs a build backend. `--wheel` and `SPEC`/`--allow-sdist` are separate modes and do not combine.

```sh
(cd ../buildlib && uv build --wheel --out-dir /tmp/wheels)
stuff publish pypi --wheel /tmp/wheels/laputa_buildlib-0.1.0-py3-none-any.whl --dry-run
stuff publish pypi --wheel /tmp/wheels/laputa_buildlib-0.1.0-py3-none-any.whl
```

The publish extends the live generation exactly as a mirror publish does, so every mirrored wheel stays. The wheel is stored at `wheels/<filename>` with its `.metadata` sidecar and served by the same simple pages as a mirrored wheel, including `#sha256=`, `data-requires-python`, and `data-core-metadata`. Each wheel is inspected statically for every configured target it serves (METADATA name and version against the filename, `WHEEL` tags, `RECORD` hashes and sizes, unsafe members, native binaries).

A wheel is either pure or a platform wheel:

- A `none-any` wheel serves every target and must hold no native code. It is not installed or imported, so its dependencies need not resolve at publish time.
- A platform wheel, such as a maturin `cp315-abi3-musllinux_1_2_x86_64` build, serves the floor targets whose tags it carries, and its native binaries must match each target's architecture. A wheel that fits no floor target exits 2. The wheel serving the publishing host's native target is installed and imported inside the [execution boundary](../crates/mypypi/README.md#execution-boundary) with only the given wheels available, so a platform wheel's dependencies must be among them; the other targets' wheels are inspected statically, as for the mirror.

Each version names exactly one wheel for every configured target: a version with no wheel for a target exits 2, and two wheels serving the same target exit 3. Publish a native package's macOS arm64, musl x86-64 and musl aarch64 wheels together:

```sh
stuff publish pypi --wheel dist/shadowdriver-0.1.0-cp315-abi3-macosx_11_0_arm64.whl \
  --wheel dist/shadowdriver-0.1.0-cp315-abi3-musllinux_1_2_x86_64.whl \
  --wheel dist/shadowdriver-0.1.0-cp315-abi3-musllinux_1_2_aarch64.whl --dry-run
```

Rules, all exit 3 on violation:

- A first-party `name==version` is immutable. The same wheels report `unchanged`; different bytes, or a wheel filename the published version does not already hold, conflict.
- A first-party name cannot reuse a name the mirror hosts.
- A later mirror publish cannot add another version of a first-party name.

First-party wheels live in the generation manifest as rows marked `"first_party": true`, and nothing reads them from local state but a [rebuild](#rebuild-a-lost-registry), so later mirror publishes and `stuff republish pypi` carry them forward and a machine with no state sees them. Rows of mirrored wheels are unchanged, so existing generations and their ids are unaffected; older binaries reject a manifest that contains a first-party row. Consumers install by version:

```sh
uv pip install --index-url https://pypi.17166969.xyz/current/simple/ laputa-buildlib==0.1.0
```

A mirror publish resolves its specs against upstream PyPI, so a spec or dependency naming a first-party package fails to resolve there (exit 2) instead of using the hosted wheel.

## Publish a built Python wheel

Upstream PyPI sometimes has no wheel for a configured target: `numpy` 2.3.5 and `pydantic-core` 2.46.5 have no cp315 musllinux wheel. The python-build wheel lane builds one from the upstream sdist with the owned CPython 3.15 and toolchain and runs its own native-target execution check on the result. `stuff publish pypi SPEC --built-wheel PATH` then publishes that wheel as an ordinary mirrored wheel. It is neither `--allow-sdist`, which has `stuff` build from source, nor `--wheel`, which hosts first-party pure-Python wheels. `--built-wheel` repeats, may combine with `--allow-sdist`, and does not combine with `--wheel`.

```sh
stuff publish pypi numpy==2.3.5 \
  --built-wheel dist/numpy-2.3.5-cp315-cp315-musllinux_1_2_x86_64.whl \
  --built-wheel dist/numpy-2.3.5-cp315-cp315-musllinux_1_2_aarch64.whl --dry-run
```

Before anything resolves or uploads, each wheel must pass admission, and a failure exits 2:

- `PATH` is a readable file with a `.whl` name that parses, and its package and version equal one requested `SPEC` exactly. A dependency, another version, or a source archive is refused; to supply a dependency's wheel, request the dependency as its own `SPEC`.
- The wheel installs on at least one configured target by the tag rule the planner uses, after `PLATFORM_RESTRICTIONS`. A `manylinux` wheel, a `cp314` wheel, or a musllinux wheel for a macOS-only package fits none.

A built wheel is used for the targets it fits. Those targets download no upstream wheel and build no source archive. Every other target resolves as before: an upstream wheel, `--allow-sdist`, or failure. Resolution still runs against upstream PyPI for the whole `SPEC` first, so it must resolve there.

Validation is the mirror's: new native-target wheels are installed and imported inside the execution boundary, foreign-target wheels are inspected statically, and `stuff` runs no build backend for a built wheel. The wheel becomes a mirrored `manifest.json` row with no `first_party` key and no schema change, so later mirror publishes and `stuff republish pypi` carry it forward like any other row, and `stuff doctor` reads it the same way. Nothing re-derives a mirrored row from upstream.

The built wheel lives in the staging selection only: it is never written to the persistent wheel cache, and a dry run does not add it to local state. A wheel filename names one set of bytes:

- The same filename with different bytes than the wheel cache or the live generation holds exits 3.
- Repeating the same command after a successful publish reports `unchanged` and promotes nothing.

## Publish the OCI registry

The protocol, storage, and activation design is in
[oci-design.md](oci-design.md).

`stuff publish oci` imports every image into its state, renders one OCI
generation, syncs blobs before metadata, and flips `current`. The metadata
bucket is `stuff-oci`; blob bytes live in `stuff-oci-blobs` under
`sha256/<hex>`. `oci.bucket` and `oci.blobs_bucket` in
`${XDG_CONFIG_HOME:-$HOME/.config}/stuff/config.json` override both names.

```sh
stuff publish oci --image example/app=ghcr.io/example/app:v1

stuff publish oci --layout tests/fixtures/oci/layout --repository example/app \
  --tag stable

stuff publish oci --inventory deploy/oci-mirror.toml --lock deploy/oci-mirror.lock

stuff republish oci
```

An empty `stuff-oci` bucket makes the first publication.

The mirror input mode publishes the entries from an inventory file and
their lock. The inventory pins a source by digest or tag; `myoci mirror
resolve --config <inventory> --lock <lock>` refreshes the lock, verifying
roots, graphs, platforms, and referrers, then writes the lock atomically.
A publish with `--inventory` and `--lock` never resolves tags: it acquires
exactly the locked descriptors, verifies the batch, applies the declared
aliases in one recoverable transaction, renders the generation, and
promotes it. It is mutually exclusive with `--image` and `--layout`. The
published generation carries a deterministic `provenance.json` sidecar
recording the inventory fingerprint, policy, resolved platforms, and
applied aliases; roll back generations as usual with
`stuff rollback oci <generation>`. Acquiring the batch does not enforce
pinned aliases alone: an unmanaged alias whose bytes differ from the lock
aborts the publication before anything is promoted, and no alias moves.
The publish prepares local state and site first, then syncs blobs and
metadata, then promotes `current` conditionally; a failure before
promotion leaves the previously promoted generation untouched, and the
report separates local preparation from remote promotion. A publish builds
on the live generation, so a home whose local generation fell behind
publishes on top of live; if `current` moves after that sync, promotion is
refused with exit 3 instead of overwriting the competing publication.

`--image` imports through pinned `oras`; `--layout` imports a local OCI image
layout. Import verifies every digest and size, walks indexes and referrers,
and rejects sparse indexes, missing blobs, foreign layers, and schema 1. A tag
move or push creates a new content-derived generation; a rollback is
`stuff rollback oci <generation>`. With no local state, a publish rebuilds what
it needs from the published generation. Blobs it finds in the blob bucket are not
downloaded; the state lists them in `remote-blobs.json`, so `myoci verify --state-dir`
hashes the blobs held locally and counts the rest as held only in the blob store.

Blob garbage collection is separate from generation GC:
`deploy/r2-gc-blobs.py [--dry-run]` unions every retained generation's
`blobs.json` and deletes unreferenced `sha256/*` objects. `myoci verify`
exits 3 on any digest, size, tag, or referrer mismatch.

Blob GC keeps everything younger than `--grace-minutes` (default 60, the
upload session lifetime): recent blobs, generations whose manifest is recent,
and the `blobs.json` of a recent generation still awaiting its manifest. A
recent generation without `blobs.json` blocks blob deletion entirely. Before
each delete batch it re-reads the metadata bucket and aborts if `current`, a
manifest, or the generation set changed. `--grace-minutes 0` is only safe
when no network push or publication can be in flight. Retain the blobs for
every generation you need to restore: `stuff rollback oci`, including
`--dry-run`, reads the target's `blobs.json` and refuses, with `current`
unchanged, when any referenced blob is missing from the blob bucket.

The registry is sha256-only. Limits: repository name 255 characters, tag 128
characters, manifest 4 MiB, upload session one hour, one upload 20 GiB.
Reads are anonymous. Writes require `Authorization: Basic` with the registry
push token; delete endpoints are not implemented.

### Recompress a CI image with zstd

Docker unpacks zstd layers faster than gzip, so a CI job with a large `container.image` starts
sooner from a recompressed copy. Asterinas CI runs in `fleet/asterinas-kernel-dev`, a copy of
upstream's linux/amd64 `asterinas/kernel-dev`. To move it to a newer upstream image, publish a new
copy first. Run this on a host with a Docker API and publishing credentials:

```sh
SOURCE=asterinas/kernel-dev@sha256:<linux/amd64 manifest digest>
OUT=$PWD/.work/tmp/zstd-image
mkdir -p "$OUT/context"
printf 'FROM %s\n' "$SOURCE" >"$OUT/context/Dockerfile"
docker buildx create --name zstd-image --driver docker-container --driver-opt memory=4g
docker buildx build --builder zstd-image --provenance=false \
  --output "type=oci,dest=$OUT/layout,tar=false,compression=zstd,compression-level=9,force-compression=true,oci-mediatypes=true" \
  "$OUT/context"
docker buildx rm zstd-image
stuff publish oci --layout "$OUT/layout" --repository fleet/asterinas-kernel-dev \
  --tag <upstream tag>-zstd
```

The build prints a config digest. It must equal the source's: the config lists the digest of every
uncompressed layer, so a match proves that only the compression changed. Pin the consumer to the
printed manifest digest, not the tag.

### Push writer

The checked-in Worker configuration supplies no `STUFF_OCI_PUSH_TOKEN`, `STUFF_OCI_PUSH_SECRET`, or `STUFF_OCI_WRITER_ORIGIN`, so writes return the OCI `405 UNSUPPORTED` error. Use `stuff publish oci`. The optional network-push path uses the writer below on a TLS host and those three Worker settings.

The front (`myoci serve --push`) owns authentication, manifest validation,
generation creation, and the `current` flip. A separate `myoci writer` owns
only blob bytes: it accepts upload `PATCH`/`PUT`s on an HMAC-signed,
repo-bound, one-hour `Location`, streams and verifies the digest, then writes
`sha256/<hex>` to the blob bucket through `deploy/r2-put.py` and
`deploy/r2-multipart.py`. The writer never sees registry credentials.

```sh
MYOCI_WRITER_SECRET_FILE=/run/secrets/oci-push-secret \
  MYOCI_WRITER_BUCKET=stuff-oci-blobs deploy/myoci-writer.sh

target/debug/myoci serve --site-dir SITE --state-dir STATE --push \
  --writer-url https://oci-writer.example \
  --push-token-file /run/secrets/oci-push-token \
  --push-secret-file /run/secrets/oci-push-secret \
  --bind 0.0.0.0:5000
```

Worker bindings: `OCI` and `OCI_BLOBS`, `STUFF_OCI_HOST`,
`STUFF_OCI_PUSH_TOKEN`, `STUFF_OCI_PUSH_SECRET`, and
`STUFF_OCI_WRITER_ORIGIN`. `STUFF_OCI_BLOB_ORIGIN` is set in `crates/stuff-worker/orange.jsonc` to
`https://oci-blobs.17166969.xyz`, so blob GET/HEAD returns a `307` to
`<origin>/sha256/<hex>`; the `oci-blobs` bucket domain needs the Cache Rule
for `/sha256/*`. The rule may give the year-long lifetime only to 200 and 206 responses: a miss
(`404`, sent with `cache-control: no-store`) can precede the blob's upload and must not be
cached. Layers over 300 MB upload through S3 multipart. The writer
host needs `R2_S3_*` for `stuff-oci-blobs`; mint them with:

```sh
eval "$(stuff credentials stuff-oci-blobs)"
```

Offline proofs: `make test-oci-pull`, `make test-oci-push`,
`make test-oci-publish`, `make test-oci-conformance`,
`make test-oci-conformance-push`, `make oci-bench`, and
`R2_S3_* make test-r2-multipart`.

#### Containerized writer

`deploy/myoci-writer-container.sh` runs `deploy/myoci-writer.sh` in the musl Linux image
(`deploy/musl-linux.Dockerfile`), which `deploy/musl-linux-image.sh` builds on first use and tags
`stuff-musl-linux:<arch>-<checksum>`. The container is named `stuff-myoci-writer` and publishes
`MYOCI_WRITER_PORT` (default `5000`). It mounts the checkout at `/work`, `MYOCI_WRITER_SECRET` at
`/run/secrets/oci-push-secret` and `MYOCI_WRITER_STATE` at `/state`, and passes `R2_S3_*` through.
It builds myoci at start into `.work/linux/target-writer-<arch>`. Until December 2026 the script
built a glibc image instead, tagged `stuff-myoci-writer:2026-11-01-manylinux_2_28`, with its Cargo
cache in `.work/linux/{cargo-home,rustup-home,target}-writer`.

Move a writer host from the glibc image to the musl image as follows. The owner runs these steps
from the writer host's stuff checkout, with no push in flight: restarting the writer drops any
upload session it holds.

1. Check that the host has room for the image, about 1.2 GB for each architecture:
   `df -h /var/lib` (or the engine's storage root).
2. Bring the checkout to a `main` that contains this change: `git fetch && git merge --ff-only origin/main`.
3. Build the image while the old writer still serves. On the writer host, take the build lock:
   `flock /tmp/stuff-build.lock sh -c '. deploy/musl-linux-image.sh && musl_linux_image amd64 "$PWD"'`.
4. Record what runs now: `docker inspect stuff-myoci-writer --format '{{.Config.Image}}'` prints
   `stuff-myoci-writer:2026-11-01-manylinux_2_28`.
5. Stop the old writer (`docker stop stuff-myoci-writer`; the container is `--rm`) and start
   `deploy/myoci-writer-container.sh` the way the host supervises it, with the same
   `MYOCI_WRITER_PORT`, `MYOCI_WRITER_SECRET`, `MYOCI_WRITER_STATE`,
   `MYOCI_WRITER_PUBLIC_ORIGIN` and `R2_S3_*` as before. The first start compiles myoci, which
   takes a few minutes; the log ends with `listening on 0.0.0.0:5000`.
6. Verify: `docker inspect stuff-myoci-writer --format '{{.Config.Image}}'` prints
   `stuff-musl-linux:amd64-<checksum>`, `docker exec stuff-myoci-writer cat /etc/alpine-release`
   prints an Alpine release, and an unsigned upload is refused:
   `curl -s -o /dev/null -w '%{http_code}\n' -X PATCH --data x http://127.0.0.1:5000/v2/probe/blobs/uploads/forged`
   prints `403`. If network push is enabled, push one small image and pull it back.

Roll back by running the glibc writer from the commit before the change, in its own worktree so
the checkout stays on `main`. The old `deploy/myoci-writer.sh` executes `target/debug/myoci`
rather than the build in its `CARGO_TARGET_DIR`, so build that binary in the old image first:

```sh
docker stop stuff-myoci-writer
git worktree add --detach .work/writer-rollback 329e7cf7^
cd .work/writer-rollback
docker run --rm -v "$PWD:/work" -w /work -e CARGO_TARGET_DIR=/work/target \
  stuff-myoci-writer:2026-11-01-manylinux_2_28 cargo build -q -p myoci
MYOCI_WRITER_SECRET=<secret path> MYOCI_WRITER_STATE=<state path> deploy/myoci-writer-container.sh
```

Give the same `MYOCI_WRITER_PORT`, `MYOCI_WRITER_PUBLIC_ORIGIN` and `R2_S3_*` as in step 5.
The secret and state paths must be given explicitly, because the old script's defaults resolve
under the worktree. If `docker image inspect stuff-myoci-writer:2026-11-01-manylinux_2_28` finds
no image, build it in the worktree before the `cargo build` step:
`cd deploy && docker build --platform linux/amd64 --build-arg MANYLINUX_IMAGE="$(cat manylinux_2_28-amd64)" -t stuff-myoci-writer:2026-11-01-manylinux_2_28 -f mypypi-linux.Dockerfile .`
Once the musl writer has served a clean window, remove
`stuff-myoci-writer:2026-11-01-manylinux_2_28` and the old
`.work/linux/{cargo-home,rustup-home,target}-writer` directories. The container runs as root, so
its `.work/linux` directories are root-owned.

## Operate the OCI mirror

The mirror copies declared upstream images into this registry with locked,
verified descriptors into a reproducible local state. Commands run from the
repository root; the inventory and lock live in `deploy/oci-mirror.toml` and
`deploy/oci-mirror.lock`. myoci exit codes: `2` usage, `3` integrity,
`4` conflict, `5` limit, `6` network, `1` other.

### Add or change an entry

1. Add the `[[entries]]` block to `deploy/oci-mirror.toml`: a `source`
   reference (tag or digest; Docker Hub shorthand is normalized), a
   `destination` repository, `aliases`, `platforms`, and `referrers`
   (`snapshot` to observe referrers, `none` to skip discovery). Each
   destination may appear once across the inventory; two entries cannot
   write one destination. `platforms` names only fleet platform floor
   pairs (`linux/amd64`, `linux/arm64`, `linux/arm64/v8`,
   `darwin/arm64`); any other platform fails the inventory. The mirror
   still copies a whole upstream index, because a sparse index is
   rejected, so excluded platforms inside a required root are carried, not
   required.
2. Regenerate the lock:
   `myoci mirror resolve --config deploy/oci-mirror.toml --lock deploy/oci-mirror.lock`.
   It verifies the root, the full graph (nested indexes, configs, layers,
   embedded attestations) and referrer discovery, then writes the lock
   atomically; one failed entry aborts the whole resolution and nothing is
   written. Attachments whose media types are not manifests or indexes are
   not recorded; resolve prints how many were skipped.
3. Review the lock diff. Commit inventory and lock together.

### Refresh a selected entry

`myoci mirror resolve --entry manylinux-amd64 --config deploy/oci-mirror.toml --lock deploy/oci-mirror.lock`
refreshes one entry and preserves every unselected entry byte for byte;
unrelated provenance and ownership carry forward.

### Review the plan

`myoci mirror plan --config deploy/oci-mirror.toml --lock deploy/oci-mirror.lock --state-dir <state> [--json]`
reports desired aliases, local conflicts (aliases unmanaged at a different
digest, managed aliases moved by hand, adopted identical unmanaged aliases),
missing objects (present, missing, total), and deduplicated transfer bytes.
It is local and read-only, never initializes the state, and refuses to
proceed while a mirror transaction is pending — the message says which
command recovers it. A missing or stale transfer cache degrades estimates
to `unknown`, never zero.

### Locked sync

`myoci mirror sync --locked --config deploy/oci-mirror.toml --lock deploy/oci-mirror.lock --state-dir <state> [--json]`
acquires exactly the locked digests (never a tag, never an implicit
upgrade), verifies digests and sizes, and commits aliases into
`mirror.json` plus `provenance.json` as one recoverable transaction. A tag
that moved upstream since `resolve` does not change what is acquired.
`Exit 4` with `conflict-unmanaged`: an alias at the destination is not
managed by the mirror and points at a different digest — inspect the
destination, then add the destination to the inventory intentionally or move
the tag by hand; nothing moves. `Exit 4` with `conflict-stale`: a managed
alias was moved by hand away from the last applied mapping — same recovery,
but decide deliberately before re-resolving. Foreign layers and identical
content across entries transfer at most once; acquired immutable objects may
remain after a failure.

### Offline replay

Add `--offline` to replay purely from local state:
`myoci mirror sync --locked --offline --config ... --lock ... --state-dir <state>`.
It succeeds only with complete local content and otherwise fails naming the
missing objects; it performs zero network requests.

### Publish

`stuff publish oci --inventory deploy/oci-mirror.toml --lock deploy/oci-mirror.lock`
validates the batch, acquires and verifies the locked descriptors, commits
local metadata, renders, syncs blobs and metadata, and promotes `current`
conditionally. It never resolves tags. An inventory with zero entries is
refused with a usage error; an empty generation is never promoted. The
generation carries a deterministic `provenance.json` sidecar. The publishing
machine first reconciles its local state with the live generation by adopting
into a fresh directory and swapping it in, so a concurrent command never
observes a half-rebuilt state; the previous directory is removed only after
the swap. Reconciling never downloads the live generation's blobs: a blob
the machine lacks is checked against one listing of `stuff-oci-blobs` for its
key and for the size its manifest descriptor states, and the new generation
still lists it in `blobs.json`. The publication uploads only blobs it adds;
bytes it has locally keep full digest verification. A blob missing from the
bucket is uploaded again from the local blob cache when a valid copy exists;
otherwise, or when the stored size differs, the publication fails (exit 4)
before anything is promoted. A failure before promotion leaves
the previously promoted generation untouched; the report separates local
preparation from remote promotion. The `stuff-oci-layout` and `--image`
modes stay mutually exclusive with this one.

### Repair missing content

A missing local object: run `myoci mirror plan` to see it, then re-run the
locked sync; acquisition re-fetches exactly the missing digests.
Interrupted acquisitions can leave `mirror-*.tmp` files under `.uploads/`;
they are swept automatically once older than two hours. A missing
remote object: `stuff publish oci --inventory ... --lock ...` re-uploads it
and repairs the generation before reporting success; the previously promoted
generation keeps serving until then. Conflicting immutable remote objects
fail before any upload (exit 3) and `current` stays put; resolve which side
is wrong, never force past the conflict.

### Adopt a generation

`myoci adopt --state-dir <state> --site-dir <site>` rebuilds state from a
published generation. The `provenance.json` sidecar restores the managed
alias ownership; generations without a sidecar adopt cleanly with no
managed aliases, and the next locked sync adopts identical aliases back
into managed ownership. Finish with `myoci verify --state-dir <state>`.

### Roll back

`stuff rollback oci <generation-id>` verifies the target generation's
metadata and every referenced blob (against `stuff-oci-blobs`) before moving
`current`; `--dry-run` verifies without promoting. Retained generations are
adoptable and republishable. Missing referenced blobs make the rollback
refuse with `current` unchanged.

### Initial publication and consumer cutover

Initial publication and consumer cutover are operator steps, not CI:

1. Publish with the mirror mode; note the promoted generation.
2. Verify the live registry:
   `oras manifest fetch oci.17166969.xyz/<repo>:<alias>` and a blob pull,
   plus `stuff doctor --sample-artifacts`.
3. Cut consumers over repository by repository, pinning the mirrored
   digest or alias, verifying one consumer before the next. Do not cut a
   consumer over before the promoted generation verifies.
## Publish the static mirror

`stuff publish mirror` re-hosts static artifacts the `~/usr` installer downloads — Node.js, Codex, OpenCode, installer scripts, and dwl — under `mirror.17166969.xyz` as one homogeneous format: every pinned upstream is extracted, filtered to a list of members that matter, and repacked once. New generations provide `<id>.tar.xz`; existing generations retain their zip files. The manifest lives in [`mirror/manifest.toml`](../mirror/manifest.toml); [crates/mymirror](../crates/mymirror/README.md) documents the format. GitHub-hosted artifacts are deliberately not mirrored yet.

```sh
stuff publish mirror --dry-run
stuff publish mirror
```

Each entry pins an upstream URL, an upstream SHA-256, and an optional keep list (`keep = ["bin/**", "lib/**"]`) applied after stripping leading components. The build downloads the upstream once, verifies the SHA-256 before anything else happens, extracts (`.tar.gz`, `.tar.xz`, `.zip`, or a raw file), drops members outside the keep list, and writes a deterministic tar.xz (fixed timestamps and ownership, Unix file types and modes, symlink targets that stay inside the archive root). The generation contains `<id>.tar.xz` per entry plus `catalog.json` (schemaVersion 1, with the standard `packages` list used by the drop guard) and `SHA256SUMS`; `current` selects the live generation like the other registries. Downloads are cached by upstream SHA-256 under `~/.cache/stuff/mirror/objects` and re-verified on every reuse. When the live marker already names the generation derived from the manifest and every expected remote object is present, the publish rebuilds nothing: it only ensures the local `current` symlink points at that generation and reports `unchanged`, so a republish of an unchanged manifest downloads nothing, uploads nothing, and touches no upstream.

Because bumping an artifact's pinned `version` removes the old row from `packages`, the shared drop guard treats a version bump as a removal: `stuff publish mirror` exits 3 and lists the dropped pins. Pass `--allow-drops` when the bump is intended — this is the one publish verb that accepts the flag; `stuff republish mirror` also rebuilds from the manifest (with `--allow-drops` like the other registries and `--manifest PATH` to use a non-default manifest), and `stuff rollback mirror GENERATION` restores a previous generation. The bucket is `stuff-mirror` (configurable as the `mirror` section in `config.json`, like `npm`), the publish is a normal transaction against it, and the Worker custom domain `mirror.17166969.xyz` serves it like the static registries. The OCI inventory mode is separate and unrelated: it re-hosts container images through `stuff publish oci --inventory`.

The mirror's `catalog.json` carries the artifact manifest itself (`artifacts` with upstream URL and upstream SHA-256, `baseUrl`, `renderer`, `schemaVersion`, `registry: "mirror"`) alongside the standard `packages` list, so the drop guard only needs the packages section and `stuff doctor`, `stuff ls`, and `stuff render` all understand the mirror like any other registry: `stuff doctor --registry mirror --sample-artifacts` checks the immutable catalog, that `current/SHA256SUMS` lists the first artifact, and hashes that artifact against it.

## Publish the Alpine repository

The mirror generation also carries a signed Alpine package repository, so builds that pin
`apk add name=version` keep working after Alpine deletes the revision they pin. `mirror/manifest.toml`
names it with `alpine = "alpine.toml"`; `mirror/alpine.toml` pins every package by repository,
architecture, name, version, source URL and SHA-256 ([format](../crates/mymirror/README.md#alpine-repository)).
`stuff publish mirror`
publishes it with the static artifacts as one generation, and the drop guard covers its package versions.

Consumers add `https://mirror.17166969.xyz/current/alpine/v3.24/main` and `.../community` as apk
repositories and install the stuff public key, `mirror/keys/stuff-078fd572.rsa.pub`, into
`/etc/apk/keys/stuff-078fd572.rsa.pub`. The generation publishes the same key at
`current/alpine/keys/stuff-078fd572.rsa.pub`; consumers pin its SHA-256 rather than trusting the
download. apk then verifies each index signature and each package against its index entry, with no
`--allow-untrusted` and no Alpine key required. [Pinned Alpine packages](fleet.md#pinned-alpine-packages)
shows the consumer pattern and how `repomod deps apks --write` fills `mirror/alpine.toml`.

The private key is a publishing secret like the service credentials. `stuff publish mirror` reads it
from `alpine-signing-key.pem` in the configuration directory (`${STUFF_CONFIG_HOME:-$XDG_CONFIG_HOME/stuff}`)
or from the file `STUFF_ALPINE_SIGNING_KEY` names, and refuses to publish, dry runs included, when the
file is missing, readable by anyone but its owner, or not the private half of the committed public
key. Never commit it; back it up with the credential file. Losing it means a key rotation.

To rotate the key, generate a pair with
`cargo run -p mymirror --example alpine-keygen -- ~/.config/stuff/alpine-signing-key.pem mirror/keys`
(it refuses to overwrite an existing private key, so move the old one aside first), point `key` in
`mirror/alpine.toml` at the new public key file, publish, and move consumers to the new key name and
digest. Remove the old public key file once no consumer installs it.

## Republish without new packages

A renderer or catalog change reaches a registry's pages only when that registry publishes again. `stuff republish cargo|npm|pypi` reads the live generation, renders it again, and promotes it without package inputs. `stuff republish oci` fingerprints the catalog and public URL in its generation v2, so a renderer or origin change produces a new generation. `stuff republish mirror` re-derives its generation from the manifest; an unchanged manifest uses cached downloads and produces no new generation. Older manifests remain until `make gc` prunes them outside its retention window.

Republish uses the observed live generation as its promotion base even when this machine's last promoted generation is older. If another publisher changes `current` during the operation, republish refuses the competing update; rerun it to render the new live generation.

```sh
stuff republish cargo
stuff republish npm
stuff republish pypi
```

## Rebuild a lost registry

When the store lost its objects, no generation is left to roll back to. A publish then refuses with exit 3, because it would leave only the named packages in the registry. This shows what the publishing machine can still bring back:

```sh
stuff republish cargo --from-local-state
stuff republish cargo --from-local-state --confirm GENERATION
stuff republish npm --from-local-state
stuff republish npm --from-local-state --confirm GENERATION
stuff republish pypi --from-local-state
stuff republish pypi --from-local-state --confirm GENERATION
stuff republish oci --from-local-state
stuff republish oci --from-local-state --confirm GENERATION
```

Without `--confirm` the command only prints a plan. It starts from the generation that this machine promoted last and finds that generation's index (for npm, its manifest) in the local site or the download cache under `$STUFF_CACHE_HOME`, because the local state also holds versions that no one was ever served. The plan lists the versions it can bring back, each with the archive and checksum it was served with, the versions whose archive is gone, and the versions it leaves out because a stopped run packed them or a rollback took them back. With `--confirm` it publishes the plan that named `GENERATION`, and refuses if the plan has changed since. When nothing is missing, that is the lost generation again, unless a newer `stuff` renders it differently.

Both refuse with exit 3 while the registry has a live generation. If the plan says that the store still holds a generation, try `stuff rollback REGISTRY GENERATION` first. A generation that another machine promoted later is not known here. Without the index or manifest of the lost generation the command refuses too; publish the packages again from their sources.

A pypi publish keeps nothing of its rendered site, so each pypi publish and `stuff republish pypi` puts a copy of the manifest and the wheels it serves under `$STUFF_STATE_HOME/pypi/served`. That takes about as much space as the registry's wheels, less those in the wheel cache, and spares later publishes from downloading them again. Only publishes since this was added can be rebuilt. A pypi version comes back with all its wheels or not at all, so that a first-party version that lacks one can be published again.

An oci publish never downloads the layers that the registry already has. So an image comes back when its layers are still in the blob bucket, or when this machine published them itself. An image index comes back only with all its images. If the index or one of its images is lost, the other images still come back, without the tag: pull them by the digest that the plan names. A signature or SBOM comes back only with the image it describes. Mirror the images that are missing again with `stuff publish oci --inventory`. When another machine promoted later and this one has published since, the local site no longer has the generation that this machine promoted, and the command refuses.

## Shared stores

Generation-scoped aliases (`wheels/`, `tarballs/`, `-/tarballs/`, listed in `deploy/shared-store-paths.txt`) are not uploaded. The Worker resolves them to the shared store, including direct `generations/<id>/...` requests. Files over the 300 MB single-PUT cap upload through S3 multipart and are skipped when the remote multipart ETag already matches.

## Upload and activate

The publishing service provides the S3-compatible upload gateway and the durable
coordinator. A writer acquires a renewable five-minute lease, uploads immutable
objects and their manifest, and activates against the revision it read. SQL
commits the revision, generation, manifest identity and receipt together. Stable
receipt keys make a lost response safe to retry. The S3 `current` object is a
repairable projection; serving and publishers read the coordinator authority.

`stuff credentials BUCKET` prints shell exports for authenticated maintenance
reads through the gateway. It does not mint a token or grant a write lease.
The native publisher and Python writer/GC helpers acquire their own leases from
the same service credential file. Keep backing-store credentials on the server.
Explicit `R2_S3_*` credentials remain for archive/oracle maintenance; a configured
publishing service takes precedence over them, and partial credentials fail.
The retired `cf_profile` configuration field is rejected.

## Publish from a new machine

A pull needs no credentials or Tailscale: the registry and blob URLs accept
anonymous GET and HEAD requests. Publishing uses
`https://stuff-publish.17166969.xyz`, which resolves directly to Threadripper's
tailnet address. The public listener blocks other methods and the upload and
coordinator paths. Publishers need Tailscale access and the protected service
credential file; they do not need split DNS.

A machine with no local state reads the live generation and manifest, verifies the objects it uses against listing size and ETag, and prepares against that snapshot. The coordinator serializes writers across machines. A conflicting lease or revision returns a conflict without replacing another writer's generation.

`deploy/r2-pull.py BUCKET DEST` only reads the bucket. It fetches the current generation and the shared stores and checks each object against its listing ETag, using the multipart ETag algorithm for objects uploaded in parts. After the download it checks every entry of the generation's manifest (key, size, ETag) against the pulled tree; a generation published before manifests existed is pulled without that check. With the publishing service credentials, or explicit archive `R2_S3_*`, it lists through the S3 API and downloads `R2_PULL_JOBS` objects in parallel. `R2_PULL_CF_ONLY=1` forces the paced `cf` transport.

## Maintain a Cargo archive

`stuff archive cargo` keeps a local archive of the crates.io packages that lockfiles pin, and builds a static site from it. It never publishes. `stuff archive cargo --help` lists every command, default and exit code.

From a directory outside the project, archive the project's dependencies, then check that Cargo resolves the project from the result alone:

```sh
stuff archive cargo init
stuff archive cargo config set-public-base-url http://127.0.0.1:8000
stuff archive cargo import-lock PROJECT/Cargo.lock --project demo
stuff archive cargo fetch
stuff archive cargo verify
stuff archive cargo build-site
make -C STUFF serve SITE_DIR="$PWD/.work/site" &
stuff archive cargo validate --project demo --project-dir PROJECT
```

`import-lock` lists the Git, path and other-registry packages it leaves out. `fetch` takes an archive only when its bytes match both the lockfile and the index, keeps what it already stored when a later package fails, and stays within the [configured limits](mycrates-contracts.md#configjson). `validate` runs `cargo metadata --locked` and `cargo fetch --locked` on a copy of the project with the network denied except for the mirror. An archive holds only the versions its lockfiles name, so it can't resolve an unlocked project. `deploy/import-cargo-locks.sh STATE_DIR LOCKFILE...` imports many lockfiles, each under its own project name.

To rebuild an archive from a site that `r2-pull.py` fetched, run `init`, `config set-public-base-url`, then `adopt --from-site SITE`. It refuses a blob that doesn't match its index checksum, and `build-site` then reproduces the same generation. `migrate-state` converts the TOML records of the oldest archives; every other command refuses them. `stuff publish cargo` [migrates its own legacy state](mycrates-migration.md).

## Deploy the serving application

```sh
make deploy
```

`make deploy` builds and tests the native Worker artifact, stages it on the
Stuff primary guest, verifies the digest there, rolls the two readers one at a
time and restarts the publisher. A failed activation restores the changed
instance selections. The [native host runbook](native-host.md#build-release-and-rollout)
covers manual release and recovery. Runtime configuration and service
credentials stay on the host; a deployment does not publish registry content.

`make deploy` and `make worker-deploy` require the `stuff` scope from `iac`. Put `iac` on
PATH or point `IAC_ROOT` to its checkout. This repository owns the build, activation, and rollback.

## Registry access

Registry and blob hostnames accept anonymous GET and HEAD through the public
tunnel and loopback ingress. Package clients need no Tailscale connection,
Cloudflare login, or browser challenge. `stuff-publish.17166969.xyz` resolves
directly to Threadripper's tailnet ingress for authenticated publication. The
[native host runbook](native-host.md#reads-and-publication) defines both listeners.
An origin outage is a registry outage.

Cargo downloads `.crate` files from `crates-blobs.17166969.xyz`; that reader
accepts only `/blobs/` paths. OCI redirects blob reads to
`oci-blobs.17166969.xyz`, which accepts only SHA-256 blob paths. Both readers
stream from the same private S3 store and preserve HEAD, conditional and ranged
reads. Published generation URLs and artifact hashes remain unchanged.

## Verify the publication

```sh
make smoke-deployed
```

This builds the `stuff` binary and runs `deploy/deployed-smoke.sh`. The check is read-only and needs no Cloudflare credentials. It runs `stuff doctor --sample-artifacts` against the active generations, catalog objects, and sample artifact hashes, plus `npm view`, `uv pip install --dry-run`, and `oras manifest fetch` probes, and verifies the static artifact mirror by downloading the first `SHA256SUMS` artifact and hashing it.

## Roll back a generation

```sh
stuff rollback cargo <generation-id>
```

`stuff rollback` verifies every object in the target generation's manifest before moving `current`, and records the target as this machine's promoted generation. For OCI it also HEADs every digest in the target generation's `blobs.json` against the blob bucket and refuses the rollback, with `current` unchanged, when any referenced blob is missing. `--dry-run` performs the verification without promoting. To roll forward, run the same command with the newer generation id; gc keeps generations newer than `current` by default, so the target survives.

## Reclaim storage

`make gc` deletes R2 generations outside its retention window and shared-store objects no retained manifest references, then prints per-bucket and total storage before and after. It keeps `current` plus `GC_KEEP_PREVIOUS` older generations (default 1) and `GC_KEEP_NEWER` newer generations (default `all`). Preview with `GC_DRY_RUN=1`. `GC_BUCKETS` defaults to `stuff-mycrates stuff-mynpm stuff-mypypi`; name `stuff-mirror` or `stuff-oci` to collect them. `deploy/r2-gc-blobs.py` collects OCI blobs.

Generation and OCI blob collection use the same renewable exclusive coordinator
lease as publishers. A collector checks every retained manifest and blob inventory,
records exact S3 version IDs as retired before deleting them, and leaves each
generation manifest until its bounded deletion batches finish. A generation that
has been collected cannot be reactivated. New versions of shared immutable content
can be uploaded safely. Bucket versioning must be enabled and verified.

## Fix common failures

Exact error strings live in the CLI (`crates/stuff/tests/cli.rs` pins the contract). Common causes:

- No service credential file is configured — install the owner-only credential file below.
- Another publisher moved `current`, or this machine lags the live generation — pull the new generation, re-plan, and republish; a no-op republish does not clear a stale promoted record.
- A local immutable file differs from the remote, or a pulled object fails its manifest ETag — find which side is wrong; immutable objects are never overwritten.
- An object exceeds the 300 MB single-PUT cap — set `R2_S3_*` for multipart.
- The registry has no live generation, but this machine promoted one — bring that generation back with the `stuff rollback` command the message names, or [rebuild a cargo, npm, pypi or oci registry](#rebuild-a-lost-registry) that lost its objects; remove the named record only when the registry was emptied on purpose.
- Another publish, rollback, or GC holds the lease — wait for it to finish.
- A proposed catalog drops versions served by the live generation — re-plan against the current publication; use explicit rollback for a deliberate generation switch.

## Copy a registry bucket to another store

`deploy/store-copy.py copy SOURCE DEST --ledger FILE` copies every object of a bucket to another
S3-compatible store and records each verified object in a JSON Lines ledger (key, size, SHA-256,
source and destination ETags). Source credentials come from `STUFF_COPY_SOURCE_S3_*` or, when unset,
`stuff credentials SOURCE`; destination credentials come from `STUFF_COPY_DEST_S3_*`. Objects stream
through a temporary file. A multipart object is re-uploaded with the source's part sizes (read with
`HEAD ?partNumber=N`, or the 64 MiB publication part size), so its ETag and every manifest that
records it stay valid; the ledger's `etagPreserved` says whether that held. A rerun skips ledger
entries whose source and destination still match and re-copies changed sources.

`deploy/store-copy.py verify SOURCE DEST --ledger FILE [--deep]` compares both listings, sizes and
ETags with the ledger and, with `--deep`, re-downloads the destination and checks SHA-256. It exits 1
naming each missing, extra, changed or corrupted key. `make test-store-copy` proves both offline.

### Publication coordinator

The publishing service's Durable Object owns each registry's activation revision;
R2 `current` is a repairable compatibility projection, not the authority. The
management endpoint, lease and activation operations, and retirement rules are in
the [Worker README](../crates/stuff-worker/README.md#coordinated-native-uploads).
The service requires `STUFF_COORDINATOR_ENABLED=true`; enable it only after
validating copied registries and fencing legacy writers during cutover.

Native publication, rollback, both GC helpers and optional OCI manifest pushes
use this authority. Immutable uploads stream through the authenticated S3 gateway,
including multipart requests, under the renewable writer lease. The gateway
refuses direct `current` writes, immutable replacement and arbitrary deletion. The one replacement it
accepts is [the repair of a damaged npm tarball](#when-the-store-holds-a-damaged-npm-tarball).
GC retires exact object versions before deletion, so a delayed deletion cannot
remove a later upload of the same content. For a single-part immutable upload,
a create-only conflict is accepted only after the existing object matches every
local byte; different or unreadable content stops publication. The store's root and application backend keys remain on the runtime host.

## Coordinated publishing service

A configured publishing service owns the registry revision and grants one
renewable upload lease per registry. Native publication and rollback use that
revision, upload immutable objects through the service's signed `/_s3` route,
and activate the exact manifest through the coordinator. A lost activation
response retries the same receipt identity. Dry runs acquire no upload lease.

Store service credentials in `~/.config/stuff/credentials.json` with mode 600
(or select a file with `STUFF_CREDENTIAL_FILE`). `STUFF_CONFIG_HOME` and
`XDG_CONFIG_HOME` follow the existing configuration directory rules. The JSON
has schema 1 and requires `endpoint`, `coordinator_token`, `access_key_id`,
`secret_access_key`, and `region`. Use `auto` for the service region; other values
are rejected before any network request, matching the gateway (see below).
The endpoint is the management origin, for
example `https://stuff-publish.17166969.xyz`; its S3 route is derived from that origin.
These are service credentials, distinct from the backing store credentials.
The service must be enabled and verified before installing this file.

For isolated runs the equivalent bindings are `STUFF_COORDINATOR_URL`,
`STUFF_COORDINATOR_TOKEN`, `STUFF_S3_ACCESS_KEY_ID`, `STUFF_S3_SECRET_ACCESS_KEY`,
and optional `STUFF_S3_REGION` (must be `auto`). Partial service configuration
fails before publishing. Endpoint URLs require HTTPS except for local test
servers. Service tokens and secret keys are omitted from debug output.

`make gc` and `deploy/r2-gc-blobs.py` use the same service credential file.
They resolve bucket ownership through `stuff lock-path`, acquire a renewable
exclusive GC lease before planning, and send generation and shared-object
deletions to the coordinator. Renewal failure stops deletion. The coordinator
checks every retained manifest or OCI blob inventory and retires exact S3
version IDs before deletion; a later upload of the same content remains safe.
Dry runs hold the lease while planning and release it without deleting objects.
Backend credentials must never be given to an ordinary publisher.

Optional OCI HTTP manifest pushes use the same activation lease and receipt
protocol. The native `myoci writer` uploads completed blobs through the service
using the same credential file; single PUT and multipart helpers acquire and
renew an upload lease. Repeated immutable uploads verify the existing bytes.
Each upload session holds a file lock across append, digest verification and
storage, and separate sessions use separate staging directories. Lock files
remain stable between requests; remove them only while the writer is stopped.
HTTP push remains disabled unless its push token, session secret and writer
origin are configured. Native `stuff publish oci` needs none of those settings.

When application telemetry is configured, activation, rollback and OCI manifest
requests emit `registry.publication.attempt.<registry>`; other requests emit
`registry.request`. Receipt retries count as attempts. Operation names contain
no package names, paths or tokens. Delivery is bounded and does not gate serving
or publication when Stats is unavailable.

The publishing service signing region is `auto`. Both credential-file `region` and
`STUFF_S3_REGION` reject other values before any network request, matching the gateway.

`stuff preflight publish-cargo --json`, `stuff preflight publish-pypi-wheel --json`, and
`stuff preflight publish-pypi-mirror --json` check the selected publishing configuration,
host prerequisites, authenticated coordinator current state, and authenticated bucket listing.
These checks do not acquire a lease or write objects. Exit status 0 means all prerequisite checks
passed; a failed or skipped check returns 1. The JSON report identifies the operation, registry,
bucket, checks and remediation hints. Its `evidence.planning`, `evidence.write`, and `evidence.roundtrip` fields remain
`unverified`: authenticated reads do not prove that a publication can write or complete. The
coordinator check is skipped for maintenance credentials, so that mode cannot pass this preflight.
`stuff doctor` separately checks public registry health.

`stuff preflight registry-read --json` fetches and validates the Cargo, npm, PyPI and OCI
public catalogs at their configured registry origins. It reports `evidence.public_read`; all four
catalogs must identify the expected registry for the command to pass. The `STUFF_*_BASE` environment variables select remote origins; local files are never used.
The mirror operation also verifies the configured CPython minor version, pinned `uv`, the native execution boundary and the native
repair tool using the same checks as the publisher. These host checks do not validate a particular
package or ensure its acquisition and publication will succeed.

Preflight stops on interrupt or termination after its current bounded operation and terminates
the active prerequisite probe. A guard closes the probe process group when preflight exits, including when an outer deadline
kills the command. Publication subprocesses retain their existing groups.
