# mymirror

Builds the static artifact mirror: a flat set of deterministic `.tar.xz` downloads for
binaries and scripts whose upstreams ship in incompatible formats and layouts.

Each manifest entry names an upstream URL, the upstream SHA-256, and an optional
keep list of files to retain. The builder downloads the upstream once (verifying
the SHA-256), extracts it, drops everything outside the keep list, and re-writes
the survivors as a deterministic tar.xz with sorted entries, fixed timestamps, zero
uid and gid, empty owner and group names, Unix file types and permissions, and
symlink targets that stay inside the archive root. Long names use deterministic
GNU extensions; no PAX headers are written.
Consumers extract the new generations with tar.xz support; older generations retain their zip files.

`stuff publish mirror` is the entry point; the manifest lives in
`mirror/manifest.toml` in this repository.

## Manifest

```toml
schema_version = 1

[[artifact]]
id = "node-v26.13.1-linux-x64-musl"
version = "26.13.1"
url = "https://nodejs.org/dist/v26.13.1/node-v26.13.1-linux-x64-musl.tar.xz"
sha256 = "c2ade3fc8a670f0b110eb68c020026daf1ac57b4fceed1ca471106fc144d8720"
strip_components = 1
keep = ["LICENSE", "bin/**", "lib/**"]
```

Every entry:

- `id`: path-safe slug (`^[a-z0-9][a-z0-9._-]{0,127}$`); the published file is `<id>.tar.xz`.
- `version`: advertised in the catalog; bumping it is a version drop like in the other registries.
- `url`: `https` only, public host. `stuff publish mirror` reads a URL under the mirror's own
  `current/` from the live generation in the store, when that generation has the file, because the
  mirror's name may resolve to a tailnet address. The archive format comes from the URL path:
  `.tar.gz`/`.tgz`, `.tar.xz`/`.txz`, `.zip`, anything else is stored as a raw file.
- `sha256`: 64 lowercase hex characters of the upstream bytes; verified on every fetch.
- `strip_components`: leading path components to drop from every member (default 0).
- `keep`: glob patterns (`**`, `*`, `?`) matched against member paths after stripping;
  absent keeps everything. A keep list matching nothing fails the build.
- `verbatim`: `true` publishes the upstream bytes unchanged as the file `<id>` (no `.tar.xz`
  suffix, no extraction), so its published SHA-256 equals the upstream SHA-256 and a consumer's
  existing pin verifies the mirrored copy. It excludes `strip_components` and `keep`. Pinned
  Alpine APKs use it with the content-addressed id `sha256-<hex>.apk`, served at
  `current/sha256-<hex>.apk`. Omitting the key keeps a manifest's existing generation id.

- `alpine` (top level, optional): path of the Alpine repository manifest, relative to this
  manifest. The generation then also carries a signed Alpine package repository; see below.
  A verbatim artifact may not use the id `alpine`.

## Alpine repository

`mirror/alpine.toml` pins the packages the Alpine repository serves. `repomod deps apks --write`
generates its packages ([fill](../../docs/fleet.md#pinned-alpine-packages)); edit only `branch` and
`key` by hand.

```toml
schema_version = 1
branch = "v3.24"
key = "keys/stuff-078fd572.rsa.pub"

[[package]]
repository = "main"
arch = "x86_64"
name = "make"
version = "4.4.1-r4"
url = "https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/make-4.4.1-r4.apk"
sha256 = "..."
```

- `branch`: the Alpine release branch, `vMAJOR.MINOR`.
- `key`: the public index signing key, relative to `alpine.toml`. Its file name must be
  `stuff-<first 8 hex digits of the SHA-256 of its DER SubjectPublicKeyInfo>.rsa.pub`; the
  builder derives the name from the key and refuses a file named otherwise.
- `repository`: `main` or `community`; `arch`: `x86_64` or `aarch64`. One `arch`, `name` and
  `version` appears once.
- `url` and `sha256`: where the package bytes come from and their SHA-256, verified on every
  fetch like an artifact's.

The builder fetches each package, checks that its `.PKGINFO` declares the pinned name and
version, and derives the package's `APKINDEX` record from the package itself: the `C:` identity
is the SHA-1 of the compressed control member, `S:` the file size, and the other fields come from
`.PKGINFO` in `apk index` order, with `noarch` rewritten to the index architecture. A record
matches Alpine's own index byte for byte (`tests/fixtures/alpine`). Every repository and
architecture gets an index, even an empty one, so apk never fails on a missing component.

Each `APKINDEX.tar.gz` is two gzip members: a tar entry `.SIGN.RSA256.<key name>` holding an
RSASSA-PKCS1-v1_5 SHA-256 signature, then the `DESCRIPTION` and `APKINDEX` tar the signature
covers. apk verifies the index against `/etc/apk/keys/<key name>` and each downloaded package
against its index identity, so a consumer needs only the stuff key, not Alpine's, and never
`--allow-untrusted`. The signing key never enters the manifest or the repository: the publisher
loads it, checks that it matches `key`, and signs (see [publishing](../../docs/PUBLISHING.md#publish-the-alpine-repository)).
Generate a key pair with `cargo run -p mymirror --example alpine-keygen -- PRIVATE_KEY_FILE PUBLIC_KEY_DIR`;
it refuses to overwrite the private key and writes it with mode 600.

## Published layout

One immutable generation, advanced through `current` like the other registries:

```
generations/<sha256 of the canonical payload>/
  <id>.tar.xz       one archive per entry, members at their stripped, kept paths
  catalog.json      schemaVersion, registry, generation, artifacts (sha256/bytes/files/
                    upstream provenance), and a `packages` list for the shared drop guard
  SHA256SUMS        `<archive sha256>  <path>` for every archive and Alpine file, sorted by path
  alpine/keys/<key name>                          the public index signing key
  alpine/<branch>/<repository>/<arch>/APKINDEX.tar.gz
  alpine/<branch>/<repository>/<arch>/<name>-<version>.apk
current             pointer to the live generation
```

`catalog.json` gains an `alpine` section (branch, key, and per repository and architecture the
index and its packages), and its `packages` list carries one drop-guard row per
`alpine/<branch>/<repository>/<arch>/<name>` with every served version, so removing a package
version needs `--allow-drops` like any other drop.

The generation id is a hash of the manifest (and, when present, the Alpine manifest, public key
and Alpine renderer version) plus the base URL and renderer version (including the archive format),
so republishing an unchanged manifest is a no-op and changed inputs produce a fresh
generation. The published `catalog.json` is the drop-guard input: entries share the
other registries' `packages` shape, so a version bump requires `--allow-drops`,
exactly like bumping a package in npm or PyPI.

Upstream hard links are rejected; extended attributes, ACLs and ownership are not
preserved. Tar timestamps are pinned to zero for reproducibility. Archives are
subject to a 1 GiB decompressed size limit. Gzip tar extraction checks that limit
after buffering each member. The upstream download limit is 2 GiB.

## Local behavior

Downloads are cached by upstream SHA-256 under the mirror cache directory and
re-verified on every reuse. Extracted members are held in memory; artifacts are
written to a staging directory before being moved into the generation.
