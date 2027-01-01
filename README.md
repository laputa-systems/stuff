# stuff

`stuff` publishes Cargo crates, npm packages, Python wheels, OCI images, and mirrored artifacts.
Browse the searchable catalog, install packages with their ecosystem tools, or use the CLI to
publish and roll back registry generations. Use [repomod](docs/fleet.md) to manage repositories,
check fleet policy, and inspect what the fleet depends on.

Stuff is one part of a larger goal: [Laputa](https://github.com/laputa-systems/laputa), an operating
system that one typed XSH source tree builds, runs and repairs. Read [the north star](docs/north-star.md).

## Install

Download a `stuff-<target>` executable and `SHA256SUMS` from the
[release list](https://github.com/laputa-systems/stuff/releases). Releases include Apple Silicon and
64-bit Arm and x86 Linux musl builds. Verify the executable against `SHA256SUMS`, then install it as
`stuff` on your PATH. If you use `usr`, run `sh dl stuff` from its checkout.

Publication prerequisites, configuration, credentials, and operations are in [docs/PUBLISHING.md](docs/PUBLISHING.md). `stuff --help` provides the complete command reference and examples; command help is also available offline with `-h` or `--help`.

## Registries

| Ecosystem | Client root |
| --- | --- |
| Cargo sparse index | `https://crates.17166969.xyz/current/registry/` |
| npm | `https://npm.17166969.xyz/current/` |
| pip | `https://pypi.17166969.xyz/current/simple/` |
| OCI | `https://oci.17166969.xyz` |
| Static artifact mirror | `https://mirror.17166969.xyz/current/` |

The aggregate catalog is at [stuff.17166969.xyz](https://stuff.17166969.xyz).
Cargo downloads use `crates-blobs.17166969.xyz`; OCI blobs use `oci-blobs.17166969.xyz`.
Each registry activates its own generation through `current`; publishing one does not republish another. The static artifact mirror re-hosts pinned upstream artifacts homogenized to tar.xz; see [PUBLISHING.md](docs/PUBLISHING.md#publish-the-static-mirror).

```sh
stuff publish cargo -p my-crate
stuff publish npm --lockfile pnpm-lock.yaml --project my-project
stuff publish pypi six==1.16.0
stuff publish oci --image example/app=ghcr.io/example/app:v1
stuff publish mirror
```

OCI reads are anonymous and follow the Distribution 1.1 API:

```sh
docker pull oci.17166969.xyz/example/app:stable
oras manifest fetch oci.17166969.xyz/example/app:stable
```

The checked-in deployment disables network pushes. Deployments that enable them need a registry token and a separate blob writer, as described in [publishing operations](docs/PUBLISHING.md#push-writer).

## Browse and inspect

Every published Cargo, npm, PyPI, and OCI generation includes `catalog.json`, an HTML landing page, and an LLM-readable `llms.txt` derived from the published registry state. The static mirror publishes `catalog.json`, `SHA256SUMS`, and one `<id>.tar.xz` per artifact instead; see [mymirror](crates/mymirror/README.md).

```sh
stuff ls
stuff ls --registry npm --versions
stuff search h12tiny
stuff diff before/catalog.json after/catalog.json
stuff doctor --sample-artifacts
stuff render --output index.html
stuff render --output llms.txt
```

Commands read the live registries by default without credentials. Use `--cargo-dir`, `--npm-dir`, `--pypi-dir`, `--oci-dir`, or `--mirror-dir` to inspect a local site, generation, or catalog. `--json` emits inventory as JSON; `--versions` includes every published version.

`stuff render` and `--json` output require every selected catalog to load. Otherwise `ls` and `search`
show the registries that answer, name each other one on standard error, and exit with its failure's code.
`doctor` reports a registry that doesn't load as a failed check and goes on with the rest.

With any local directory supplied, `doctor` skips omitted registries. It refuses `--expected-generation` unless every selected registry is checked. An explicitly selected registry needs its local directory or an explicit base URL when another registry is local. Artifact sampling checks hashes as well as availability.

Catalog pages link packages to their dependencies and dependents, grouped by dependency kind. Search matches package name, registry, and source, and remains hidden when scripts are disabled. The [catalog format](docs/mycrates-contracts.md#catalogjson-schema-4) describes schema compatibility and ecosystem-specific dependency data.

## Serve a local site

To serve a downloaded site locally with `stuff-server`, see
[docs/development.md](docs/development.md#serve-a-local-site).

## Exit codes and further usage

The canonical `stuff publish`, `republish`, `rollback`, and `repair` commands use `0` for success/no-op, `2` for usage/configuration/validation, `3` for conflict, `4` for integrity failure, and `5` for transport failure. `stuff doctor` uses `1` for a failed check and `2` for its own error. Standalone registry tools retain their own exit-code contracts.

Per-registry usage: [Cargo archives](docs/PUBLISHING.md#maintain-a-cargo-archive), [mynpm](crates/mynpm/README.md), [mypypi](crates/mypypi/README.md), and [myoci](crates/myoci/README.md). Known issues are in [work/tickets](work/tickets/).

## License

Apache-2.0 for stuff files; imported crates keep their own license fields.
`crates/stuff-catalog/web/minisearch` is MIT ([license](crates/stuff-catalog/web/minisearch/LICENSE.txt)).
