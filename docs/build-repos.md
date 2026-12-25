# Build repositories

A repository tagged `build` produces release archives of upstream software (CPython, Node.js,
CMake, FFmpeg, Git, OpenSSH, Chromium, Pi). This document is the contract those repositories share.
repomod checks it with the `build-release-standard`, `build-make-targets`, and `build-locks` rules.

## Shared build tooling across the fleet

Owner policy, 2026-11-24: every catalog repository adopts `laputa-buildlib`, at least to acquire
owned tools (see [owned tools first](fleet.md#owned-tools-first)); the `assess` and `exempt`
dispositions below are migration states, not end states.

Owner policy, 2026-11-20: use `laputa-buildlib` for material first-party build tooling that
duplicates its verified acquisition, lock readers, release manifests, reproducible archives,
checksums, supported target mapping or binary inspection. This applies beyond `build`-tagged
repositories. Judge custom build behavior, not product language or codebase size. Native
compilers, package managers, product policy and existing user entrypoints keep their roles.

### Dispositions

Every active catalog entry has exactly one disposition. `fleet/policy/buildlib.toml` records
the policy dispositions; a repository that acquires owned tools through buildlib needs no
policy entry:

- `enrolled`: the repository uses shared helpers. The entry names the entrypoints that call them
  and whether it vendors the bootstrap shim.
- tools adoption: the repository has `.github/tools.lock.json` and a workflow step
  `uses: laputa-systems/buildlib/setup@<sha> # <version>` pinned to the SHA
  `fleet/policy/actions.toml` approves for `laputa-systems/buildlib`. `buildlib-usage` checks
  the pin; the `tools-lock` rule owns the lock file's contents.
- `assess`: the repository is eligible but not yet migrated. Lint reports it as pending and
  blocks nothing.
- `exempt`: native tooling is sufficient, the repository is an effectively-upstream fork, or the
  work is deferred. Each exemption has a `reason` and a `reassess` condition. An exemption for
  a repository that is enrolled or adopted through tools is stale and must be deleted.

Simple native commands and established smaller implementations justify an exemption; an unused
import never satisfies enrollment. Keep pristine upstream and vendor code outside migration. Add
an upstream buildlib abstraction only when two consumers demonstrate it. stuff cannot enroll —
its registries must build while its own package registries are unavailable, so it cannot fetch
the stuff-hosted wheel — but it still adopts buildlib to acquire owned tools. Add a new catalog
entry to the policy when it is admitted, unless it already adopts buildlib through owned tools,
or lint reports it as unclassified.

### Pins and the bootstrap

Buildlib's last wheel is 0.16.1; later version tags carry only the GitHub Actions and the XSH
modules. The action pin in `fleet/policy/actions.toml` therefore moves on without the wheel pin
in `fleet/policy/buildlib.toml`.

Consumers of the wheel pin `laputa-buildlib==<version>` and its wheel digest in `pyproject.toml` and `uv.lock`,
with the wheel identity also agreeing in `sources.lock.json` when that file is present.
`fleet/policy/buildlib.toml` owns the approved wheel and bootstrap shim identities; see
[policy development](policy-development.md#release-policy) for the exact checks. A repository that
uses buildlib or needs a newer Python than its distribution ships vendors
buildlib's `bootstrap/buildlib-run` and `bootstrap/python.lock` unchanged at the revision the
policy approves, and runs Python through it (`PYTHON ?= sh bootstrap/buildlib-run --`). The shim
checks the size and SHA-256 of the python-build or uv archive before extracting it and pins the
wheel's SHA-256. On a glibc host without musl 1.2.5 or newer, such as Ubuntu 24.04, it falls back
to the pinned uv and uv's upstream CPython, whose trust path is uv's own metadata.

The shim provisions only Python and the wheel. Each repository keeps a small idempotent
`scripts/setup-dev` for its distribution packages, pinned toolchains and locked development tools,
and a development doc listing each package's consumer. Keep native-only commands usable without
an interpreter download.

Buildlib also releases its standalone XSH modules as `buildlib-xsh.zip` with `SHA256SUMS` and the
consumer lock rows on the immutable `release-<sha>` pre-release. A consumer that runs the XSH task
runner copies Buildlib's `bootstrap/buildlib-tasks` entry verbatim and pins the release's XSH
runtime, archive URL, byte count, SHA-256 and module digests in a lock file beside it. The entry
verifies the runtime and archive, extracts the modules with the pinned runtime without Python,
verifies every module digest, and publishes them under `${XDG_CACHE_HOME:-$HOME/.cache}/buildlib-xsh`
(or `$RUNNER_TEMP/buildlib-xsh`); warm runs verify the cache and need no network. It never vendors
the modules. Stuff keeps the entry in `fleet/buildlib-tasks` and the lock in
`fleet/buildlib-tasks.lock`.

A nested module archive from Buildlib's `scripts/package_xsh.xsh --root` adds one
`runtime <source-revision>` pin row and names its modules by slash-separated path:

```text
<target> <runtime-url> <size> <sha256> <source-revision>
runtime <source-revision>
archive <zip-url> <size> <sha256>
module <directory>/<name>.xsh <sha256>
```

The `runtime` row is required when any `module` row contains a directory, and its revision must
equal the pinned target runtime's source revision. The launcher extracts the archive with the
pinned runtime, refuses any link, extra or missing file, and checks that the extracted tree is
exactly the directories and files named by the `module` rows before verifying every digest. The
archive and lock rows are otherwise the same as the flat form; the producer of the archive keeps
the row list with the release that carries it.

### Owned toolchain inputs

Build tools are inputs like sources. When an owned producer supplies one (gluon for Meson and
Ninja, cmake-build, llvm-prebuilt-musl, python-build, node-build), a build repository pins that
producer's release and digest in its locks instead of installing the distribution package, and
reports a producer gap in the producer's backlog rather than switching back. See
[owned tools first](fleet.md#owned-tools-first) for the substitutions and the allowed reasons to
keep an upstream tool.

### Migration proof

A migration replaces a local implementation; it does not add a dependency beside one.

1. Record the base revision, the entrypoint, the local code replaced and the buildlib API used.
   Keep public Make and CLI entrypoints, compiler flags and consumer-specific lock fields.
2. Exercise the installed wheel through the ordinary user path, and check import provenance so a
   local source tree or `PYTHONPATH` cannot mask it.
3. Keep consumer boundary tests for changed behavior: wrong digest, size or target, incomplete
   downloads, cache reuse, failure propagation and archive layout. buildlib tests its own
   internals once.
4. For changed release code, compare target identity, layout, manifests, checksums and hardening
   on generated artifacts without publishing them.
5. Pass cold `linux-capsule` runs from a clean clone of the delivered commit: `ubuntu:24.04`
   (the uv fallback) and Debian 13 or Ubuntu 26.04 with `musl` (the python-build path). Keep the
   supported macOS checks. Record the selected interpreter branch, commands, exit codes and cold
   cost in the repository's own buildlib adoption doc.
6. Land through the repository's required checks, then enroll it in the policy against the merged
   default branch.

### Enforcement

`buildlib-usage` (`xsh/repomod/buildlib_usage.xsh`) reads the policy. For enrolled repositories it
checks the exact pin and its agreement across `pyproject.toml`, `uv.lock` and the shim's
`python.lock`, the vendored shim's digests, and the declared entrypoints. For tools-adopted
repositories it checks that every `laputa-systems/buildlib/setup` step uses the SHA
`fleet/policy/actions.toml` approves; its fixer rewrites the pin line to
`@<sha> # <version>`. A repository whose
only consumer is the shim, with no `pyproject.toml`, is pinned by `bootstrap/python.lock`. The
rule never runs consumer scripts, fetches artifacts or starts containers. File presence cannot
prove reuse; the consumer's behavior tests do. Adoption does not extend the build-repository
release format to unrelated product releases.

Its fixer moves an enrolled repository to the approved wheel: the `pyproject.toml` pin, the
`laputa-buildlib` entry in `uv.lock`, the buildlib entry in `sources.lock.json`, and the vendored
shims, copied from `fleet/policy/buildlib-bootstrap/`, the released buildlib bootstrap whose
digests the policy approves. To approve a new buildlib release, update `[artifact]` (version,
filename, sha256, size and bootstrap revision), replace the two files in
`fleet/policy/buildlib-bootstrap/` with that release's `bootstrap/`, and run
`fleet/repomod fix --rule buildlib-usage`; it opens one pull request per consumer.

A repository that runs the XSH modules declares `tasks = true` instead of `bootstrap`. The rule then
checks its `bootstrap/buildlib-tasks` and `bootstrap/buildlib-tasks.lock` against the approved
copies, repairs them the same way, and does not look for the wheel. A repository that keeps these files
outside its root `bootstrap/` names the directory in `bootstrap_directory`. When a port off the Python
library merges, move its row to `tasks = true` and list its XSH entrypoints.

## Make targets

The root `Makefile` defines `build`, `verify`, `lint`, and `clean`. `build` produces the release
archives for one target, `verify` checks them, `lint` runs the repository's static checks, and
`clean` removes build output. Optional steps use these names when they exist: `fetch` downloads
and verifies pinned inputs, `package` assembles archives from a finished build, and `repro`
rebuilds and compares archives byte for byte.

`TARGET` selects the target as a Rust target triple: `aarch64-apple-darwin`,
`x86_64-unknown-linux-musl`, or `aarch64-unknown-linux-musl`. No glibc targets are released.

## Pinned inputs

All three lock files are JSON objects with an integer `schema_version` of `1`.

`sources.lock.json` pins every upstream input the build downloads:

```json
{
  "schema_version": 1,
  "inputs": [
    {
      "name": "cpython",
      "version": "3.15.1",
      "url": "https://www.python.org/ftp/python/3.15.1/Python-3.15.1.tar.xz",
      "sha256": "673ae7232d84c894729882c8257d300ef2d26523911bfd3917ec8ce7f526f99b",
      "size": 35789408,
      "role": "source",
      "license": "Python-2.0",
      "purpose": "The distributed interpreter"
    }
  ]
}
```

Each input has a unique `name`, a `version`, a lowercase hex `sha256`, and either `url` (a string)
or `urls` (a non-empty list of mirrors serving identical bytes). `size`, `role`, `target`,
`license`, and `purpose` are optional; repositories may add other fields. Every build repository
has a `sources.lock.json`.

`release-budgets.json`, when present, has a `targets` object keyed by target triple; each value
holds that target's size or resource limits. `bootstrap.lock.json`, when present, pins the
toolchain used to build, and its other keys belong to the repository.

The shared Python package `laputa-buildlib` (repository `laputa-systems/buildlib`, published to
the stuff PyPI registry) reads and validates these files. Python build repositories depend on it
instead of keeping their own readers.

## Releases

`.github/workflows/release.yml` publishes a release. It runs only on `workflow_dispatch` and
starts with a preflight job that rejects any ref other than the default branch.

Each product and target produces two assets:

- `<product>-<version>-<target>.tar.xz`, the archive.
- `<product>-<version>-<target>.manifest.json`, with at least `schema_version` (1), `product`,
  `version`, `target`, `source_revision` (the full commit SHA), and `sources_lock_sha256` (the
  SHA-256 of `sources.lock.json` at that commit).

A repository whose consumers need another layout publishes those assets beside the standard ones
and names the consumer in its README. python-build keeps its python-build-standalone layout
(`cpython-<version>+<date>-<target>-install_only_stripped.tar.gz`) because `uv python install`
reads it.

A `SHA256SUMS` file covers every other asset, sorted by file name, and the workflow checks it with
`sha256sum -c` before publishing.

The tag is `release-${{ github.sha }}`. The workflow refuses to run when the tag exists, creates it
at `$GITHUB_SHA` through the GitHub API, writes notes with the shared `Write release notes` step,
and publishes with:

```sh
gh release create "$RELEASE_TAG" --target "$GITHUB_SHA" --prerelease --verify-tag \
  --notes-file "$RUNNER_TEMP/release-notes.md" <assets>
```

Linux archives are built in a musl builder that passes `linux-musl-toolchain`.

Other workflows (lint, tests, qualification, benchmarks) may exist. A workflow that mirrors a build
input, such as a bootstrap toolchain, publishes outside this contract and never uses a `release-` tag. `lint.yml` runs `make lint`.

### Builder paths in Rust binaries

A Rust binary can name the absolute paths of its dependency sources, so the same source built in
another directory can give another file. Cargo's `trim-paths` profile setting, stable
since Rust 1.101, replaces those paths. When the release build of an owned Rust tool changes for
another reason, add this line to its `[profile.release]`, which `[profile.dist]` inherits:

```toml
trim-paths = "object"
```

Then build the release in two directories and compare the SHA-256 of the two files. With
`nightly-2026-11-09` and no Kache, a two-crate program gave two different files without the setting
and one file with it; through Kache it was one file either way. Kache keys the flag this setting passes from
[kache #343](https://github.com/joshuarli/kache/pull/343) on; an older Kache warns for every crate.
