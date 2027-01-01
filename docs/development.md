# Development on Linux

On a fresh Ubuntu 24.04, Ubuntu 26.04 or Debian 13 host, one command installs everything
`make lint test` needs:

```sh
scripts/setup-dev
export PATH="$HOME/.local/bin:$HOME/.local/share/stuff-dev/node/bin:$HOME/.cargo/bin:$PATH"
eval "$(scripts/dev-tools)"
make lint test
```

Run it as root, or as a user with `sudo` for the distribution packages. It is idempotent and
verifies every download against a pinned SHA-256. Other distributions are refused.

| Installed | Version source | Consumer |
| --- | --- | --- |
| `pkg-config`, `make` | distribution | Rust build scripts with C sources; the `Makefile` |
| `musl` | distribution | the musl loader that the musl-hosted Rust toolchain runs on |
| Owned CPython, Git, Kache, Node and LLVM | the releases pinned in [`.github/tools.lock.json`](../.github/tools.lock.json), installed by [dev-tools](#owned-tools-from-the-ci-lock) | `make lint test` on the versions CI runs, once `eval "$(scripts/dev-tools)"` selects them |
| clang and LLVM tools | owned `laputa-systems/llvm-prebuilt-musl` release, from the same lock | `cc`, `c++`, `ar` wrappers in `~/.local/bin` for Rust build scripts with C sources |
| musl headers | the musl release that clang bundles | the `cc` wrappers' `-isystem`; Debian's `musl-dev` depends on GCC |
| `bubblewrap` | distribution | mypypi's Linux Python execution boundary in `make test` |
| `python3`, `procps` | distribution | `python3` and `/bin/kill` subprocesses in the Rust tests |
| `git`, `curl`, `ca-certificates`, `xz-utils` | distribution | clones, including buildlib's source at the revision CI pins, verified downloads, the Node archive |
| `libatomic1` | distribution | the upstream Node binary on ARM64, which links it |
| uv | `deploy/uv-version` | Ruff installation and mycrates tests |
| XSH | `fleet/xsh-runtime.toml` | `fleet/xsh` verifies and caches the runtime used to install the tools |
| Rust nightly | `rust-toolchain.toml` | the workspace, hosted on `<arch>-unknown-linux-musl`; also set as rustup's default, because mycrates tests run cargo outside the repository |
| `todo` | the usr revision `.github/workflows/lint.yml` pins | the `TODO.md` check in `make lint`; an existing `~/.local/bin/todo` is kept |
| Node, pnpm | [`fleet/policy/tools-lock.toml`](../fleet/policy/tools-lock.toml), with the nodejs.org checksum in [`mirror/manifest.toml`](../mirror/manifest.toml), and [Worker package.json](../crates/stuff-worker/package.json) | `make ts-lint` and test subprocesses |

No glibc compiler is installed: native code builds for musl with the owned clang. A
musl-hosted `rustc` loads `libgcc_s.so.1` for unwinding, and Debian ships only a glibc build
of it, so `setup-dev` links one from the owned clang's libunwind into
`/usr/lib/<arch>-linux-musl`, the musl loader's search path. `~/.local/bin` must precede
`/usr/bin` on `PATH` so that `cc` is the wrapper.

The pinned XSH launcher can install the tools before CPython is available. It fetches
Buildlib source at the setup revision in `fleet/policy/actions.toml` so the registry
build stays independent of its own registries. See the [Buildlib policy](build-repos.md#dispositions).

Optional workflows need more than this: `make smoke` (pinned npm and repair tools, network),
`make test-smoke-linux`, `make pipecheck-linux`, `make test-oci-publish-linux`, `make test-mypypi-linux-native` and
`deploy/test-linux.sh` (Docker, the musl Linux image below), the Worker
(`wasm32-unknown-unknown`, `wasm-bindgen-cli` and `wasm-opt`; the scripts run on the
pinned XSH release through `fleet/xsh`, see [the Worker README](../crates/stuff-worker/README.md)),
and publication credentials
([PUBLISHING.md](PUBLISHING.md)).

The default branch's `release` workflow builds the `stuff` CLI and attaches the
standalone executables and `SHA256SUMS` to a `release-<sha>` prerelease. Before publication,
it runs the isolated publication round trip with the x86-64 Linux release artifact.

## Owned tools from the CI lock

`scripts/dev-tools` installs every tool `.github/tools.lock.json` pins for the host, on macOS
(Apple Silicon, macOS 27) or Linux, and prints the shell lines that select them:

```sh
eval "$(scripts/dev-tools)"
make test
```

The local installer and CI's jobs load Buildlib's modules at the revision
`fleet/policy/actions.toml` approves for the setup actions, with the same tool lock. LLVM
has Linux assets only. The lines put the tool directories first on `PATH` and set CI's
`UV_PYTHON_PREFERENCE=only-system` and `UV_PYTHON_DOWNLOADS=never`, so uv runs archive tests on the
locked CPython; remove a `.venv` made on another interpreter. Name lock entries to install only
those.
Downloads are verified against the lock and cached in `${XDG_CACHE_HOME:-~/.cache}/laputa-tools`.
The installer trusts this private cache on reuse. Selection checks verify paths and versions.

Before printing, `dev-tools` checks that the new `PATH` selects each locked program and that it
reports the locked version, and writes that selection to `.work/owned-tools.json` in the schema of
buildlib's receipt. CI runs the same check, `sh fleet/xsh scripts/devtools_cli.xsh prove`, after
`buildlib/setup` in the `rust`, `worker-runtime` and `lint` jobs, and also fails unless the
receipt the setup action writes to `$RUNNER_TEMP/laputa-tools/selected.json` exists and records the
same selection.

Worker readiness uses Buildlib's `readiness.prepare`.
It runs the render-cache check and passes the checked environment to pnpm, then verifies
the resulting Node path against the lock. The lint job type-checks `scripts/` and runs its tests.

## Read-only Cloud preflight

Use the checksum-verified XSH version pinned by the fleet and trusted system
Git (Linux, `/usr/bin/git` with `GIT_NO_LAZY_FETCH` support). Run from the Stuff
checkout with an existing, stable, owned usr checkout and its full commit SHA:

```sh
xsh xsh/cloud-preflight/cli.xsh /workspace/usr "$USR_SHA" \
  --skills orchestrate --skills todo --print-skills \
  --require-bins git --locked kache
```

The JSON receipt verifies the selected regular `SKILL.md` bytes against Git's
pinned blobs. It does not apply the instructions, verify resources they reference,
activate hooks, or attest the model. Without `--print-skills`, read the paths in
the same unchanged checkout; the hashes identify the bytes verified. The
`executed_commands` list is empty because no skill command runs.

The optional `--assets TOOL=/absolute/path` checks a local regular archive
against the size and SHA-256 in the tracked Stuff tool lock at HEAD, for the
specified `--target` (default `x86_64-unknown-linux-musl`). The receipt records
the lock digest and distinguishes verified, missing and unverified. Mismatched
bytes fail without a receipt. This does not qualify the installed runtime or
native libc. Archive hashing is bounded to 128 MiB; this is not an installer.
PATH detection never executes the discovered tools.

Only fixed local Git plumbing is spawned (`rev-parse`, `ls-tree`, `cat-file`).
The entry point uses a clean environment, does not run pagers, hooks, filters,
or fsmonitor, and disables lazy fetch and Git protocols. It accepts ordinary
owned, non-promisor checkouts, not arbitrary repositories supplied by other
parties or repos being concurrently modified. No downloads, credentials, home
writes, fleet calls or skill commands are involved. SIGINT and SIGTERM on the
pinned Linux XSH were checked with the sole Git child blocked: no receipt and
the child was reaped. This does not qualify cancellation of arbitrary process
trees.

Replay the local fixture with
`sh xsh/cloud-preflight/smoke.sh /absolute/path/to/pinned/xsh`.

## Serve a local site

`stuff-server` serves a site directory downloaded from a registry:

```sh
cargo run -p stuff-server -- --route /=path/to/site
cargo run -p stuff-server -- --route /mirror=path/to/mirror --max-connections 64
```

The server follows `current` to a generation, serves immutable `generations/` paths, and supports conditional and range requests. Directory requests serve `index.html`. `/`, `/index.html`, `/catalog.json`, `/llms.txt`, and `/simple/...` alias through the current generation.

The native server and Worker support shared wheel/tarball aliases and npm's standard `current/<name>/-/<basename>-<version>.tgz` lookup. Metadata-only npm versions support lockfile checks for excluded platforms without hosting their artifacts; see [mynpm](../crates/mynpm/README.md#metadata-only-versions).

## Check an operation before running it

Run these commands from the repository root in a Python 3.15 environment. Install Buildlib with `uv pip install --index-url https://pypi.17166969.xyz/simple/ laputa-buildlib==0.6.0`. For offline use with a source checkout, set `PYTHONPATH` to the absolute path of its `src` directory at tag `v0.6.0`. Put the source-built `stuff` executable on `PATH`, or download the binary for your target from the [native preflight prerelease](https://github.com/laputa-systems/stuff/releases/tag/release-a2af3b1d017c7069aff42f55152de550432a0891), verify it against the release’s `SHA256SUMS`, and install it as `stuff` on `PATH`. The `dev` profile reads the Rust workspace manifests and exercises the fleet catalog CLI using the prepared Python environment. These checks run offline using the existing `UV_PROJECT_ENVIRONMENT` or `.venv`. An absent environment or Rust toolchain blocks development until it is prepared. Registry reads, Cargo publishing, prepared-wheel publishing and PyPI mirroring each have a separate profile in [buildlib.toml](../buildlib.toml).

```sh
python -m buildlib check dev --json
python -m buildlib check publish-pypi-wheel --json
python -m buildlib exec --require publish-pypi-wheel -- stuff publish pypi --wheel dist/example-0.1.0-py3-none-any.whl
```

Buildlib owns scheduling and process execution, Stuff owns the registry protocol and transactions, and usr owns workstation setup. A missing, skipped or unsupported requirement blocks the command. A passing preflight still reports write evidence as unverified.

The last command publishes the specified wheel once its prerequisites pass. Use the check command to inspect readiness without publishing. Each publishing profile calls the native Stuff preflight in the same working directory and environment as the requested command. Check the target and evidence in its report. Proposal validation, lease acquisition, activation and fresh-client verification occur in their respective publication steps. For registry recovery, invoke the native command directly with `stuff preflight publish-pypi-wheel --json`.

If `publish-pypi-mirror` passes its gateway and coordinator checks but fails `uv` or `repair`, prepare those tools in an activated project virtual environment. On macOS, the repair check also needs Xcode’s `otool` and `install_name_tool`. Run from the repository root with Buildlib installed in that environment.

```sh
(
  export PATH="$VIRTUAL_ENV/bin:$PATH" PYTHON="$VIRTUAL_ENV/bin/python"
  export UV_INDEX_URL=https://pypi.org/simple/
  uv pip install --python "$PYTHON" "uv==$(cat deploy/uv-version)" &&
    sh deploy/provision-mypypi-repair.sh &&
    "$PYTHON" -m buildlib check publish-pypi-mirror --json
)
```

## Command reference

`sh fleet/xsht` acquires the matching test runner alongside the verified interpreter.
The Python rule tests download the Ruff pinned in `uv.lock` once. To run offline, install it with
`uv sync --locked --only-group dev` and set `REPOMOD_RUFF=$PWD/.venv/bin/ruff`.
Use `sh fleet/xsht test xsh/repomod/` for native tests and `make repomod-mutants`
for the [decision controls](repomod-mutation.md) on the committed tree.

Run these from the repository root. The main targets are `make build`, `make test`
(Rust workspace, mycrates and repomod) and `make lint` (`cargo check`, XSHT and TypeScript).
`make clean` removes the root Cargo target, the Worker build output, and the root pytest and
Ruff caches. It preserves installed dependencies and refuses symlinked outputs or Worker parents.

| Area | Commands |
| --- | --- |
| Rust tests | `make test` runs them with Cargo. `make test FREIGHT=DIR/freight` runs them with a checkout of [Freight](https://github.com/laputa-systems/freight#run-the-tests), as CI does on Linux at the commit that `ci.yml` pins. Freight cannot run tests on macOS yet. To run without a network, build first with `make build-tests`, then use `make test-ci`, each with the same `FREIGHT`. |
| Python oracle | `make test-mycrates` (needs Cargo for the native publication proof) |
| repomod | `fleet/repomod --help`; `make repomod-test`, `make repomod-lint`. Set `TMPDIR` to `.work/tmp` for scratch data. |
| Buildlib lint tasks | `fleet/buildlib-tasks fleet/tasks.xsh tasks --json`, `plan lint --json`, `run repomod-lint`, `run lint` run `fleet/tasks.xsh` through the Buildlib consumer entry vendored verbatim from `a32b3f13`. The first run downloads and verifies the pinned XSH runtime and the immutable `release-a32b3f13` Buildlib module archive from `fleet/buildlib-tasks.lock` into `${XDG_CACHE_HOME:-$HOME/.cache}/buildlib-xsh` (or `$RUNNER_TEMP/buildlib-xsh`) without Python; warm runs verify the cache and need no network. `fleet/tasks.xsh` is the authority for `make lint`, `make rust-check`, `make repomod-lint` and `make ts-lint`; their Makefile rules only delegate to `run TASK`, forward a numeric `-jN` as `--jobs N`, and take no prerequisites. `make -n` therefore prints the one delegating command (use `plan lint --json` for the commands), a failing step exits 2 through Make, and the runner starts no further step after a failure. `sh tests/tasks/parity` reruns the parity table against the pre-shim recipes in `tests/tasks/legacy.mk` and the three-sample warm wall-time comparison; restoring those recipes to the Makefile is the rollback. |
| Engine baseline | `sh fleet/xsh xsh/bench/engines.xsh --runs=5` measures fleet reads, repomod upgrade commands and a lint of a scratch clone on the pinned XSH runtime, isolated from canonical checkouts and GitHub: wall time, CPU time of the process tree and peak memory of its largest process. Add `--base=DIR`, the root of another Stuff tree such as an unpacked `git archive`, to run both trees in alternating order; it fails when the CPU time of a command grew by more than `--limit` percent (default 10) and names commands whose output changed. The first wall-time numbers are in [the recorded baseline](evidence/engine-baseline-20261217.md). |
| Fleet dashboard | `make deps` (syncs checkouts, snapshots tracked inventory, renders and serves); `make bench`; `make preview` (canonical preview dataset). See [fleet dashboard](dependency-dashboard.md). |
| Search | `make test-search`; after changing `crates/stuff-catalog/web/`, `make search-bundle` and commit `assets/search.js` (install Worker dependencies first). |
| Browser assets | `make ts-assets` after editing `repomod/dependencies/assets/*.ts`; commit sources and compiled `.js` together. |
| Catalog styles | `make catalog-css` after bumping `@laputa-systems/ui-dashboard` in `crates/stuff-worker/package.json`; commit `crates/stuff-catalog/assets/ui-dashboard/` and regenerate the mycrates golden generation. |
| Worker | `make worker-test`, `make worker-check`; build instructions are in [its README](../crates/stuff-worker/README.md). |
| Publication round trip | Build `stuff` and run `pnpm run build:native` in `crates/stuff-worker`, then run `STUFF_BIN="$PWD/target/debug/stuff" node --test crates/stuff-worker/test/publication-roundtrip.test.mjs` with Cargo, Python and uv on `PATH`. It publishes a unique crate and wheel through a local gateway and coordinator backed by disposable fake S3, then installs each from a fresh client cache. |
| Offline maintenance | `make test-r2`, `make test-publish-lock`; `make test-r2-live` accesses real R2 and is opt-in. |
| Ecosystem smoke | `make smoke` on macOS runs `deploy/ecosystem-smoke.sh` with pinned package managers, CPython, native repair tools and network; use `TMPDIR="$PWD/.work/tmp"`. On Linux, `make test-smoke-linux` runs the same script inside the musl Linux image. |
| OCI | `make test-oci-conformance`, `make test-oci-conformance-push`, `make test-oci-pull`, `make test-oci-push`, `make test-oci-publish` (in the musl Linux image, `make build-oci-publish-linux test-oci-publish-linux`), `make oci-bench`. |

## Verification and CI

The Linux Worker runtime check runs `sh fleet/xsh xsh/ci/setup_binaryen.xsh`.
The launcher verifies the runtime pinned in `fleet/xsh-runtime.toml`. The installer
checks the Binaryen archive digest before extracting into `RUNNER_TEMP` and appends
the binary directory to `GITHUB_PATH`. Run `xsht test xsh/ci/binaryen_test.xsh`
to test installation and refusal cases offline.

`make test`'s macOS
sandbox test needs a real Python first on `PATH`, not Apple's `/usr/bin/python3` shim.

On Linux, CI sets `FREIGHT` to the pinned checkout for both `make build-tests` and
`make test-ci`. Both invoke `xsh/ci/rust_tests.xsh`. Compilers and tests share
8,192 MiB of reservations at 2,048 MiB per
job, up to four jobs within the CPU limit. The runner's memory limit still applies.
The workspace run includes the mirror fixtures. A separate `--doc` pass covers library
examples. Leave `FREIGHT` unset to compare with Cargo or roll back both steps.

PR CI builds the tests with the network, then runs `make test-ci` (the `rust` job in
`.github/workflows/ci.yml`), which is `make test` under `deploy/offline.sh`. That script runs any
command with loopback as its only network: `bwrap --unshare-net` on Linux, a `sandbox-exec` profile
on macOS. `worker-runtime` and the release workflow's `build` and `publication-roundtrip` jobs run
their tests under it too, so a test that needs a download fails there: fetch or build in the step
before. `worker-runtime` also runs `crates/stuff-worker/test/native.test.mjs` against the native
application it builds.

The `ci.yml` and `lint.yml` workflows run the path classifier and table from the preceding
revision. Unknown paths, pins, classifier and workflow changes run the full suite. A change to the
fleet tooling, its policy or a document in `docs/` that no registry build reads runs `fleet-tests`,
lint and the `python-free` jobs, but no registry build. The classifier
also parses both versions of `fleet/catalog.toml` and permits the fast path only when every field
outside `campaigns` is unchanged. Invalid TOML, an empty or unavailable diff, or a pull request
whose first parent does not match the event's base runs the full suite. The fast path covers
`docs/roadmap.md`, `docs/north-star.md`, `docs/stack.md`, dated evidence and JSON records
in `work/tickets` and `work/decisions`. The source policy runs the pinned usr reader on
changed record trees. Separate acceptance artifacts still run the full suite.

On the fast path, `fleet-fast` runs the pinned XSH classifier, fleet and dashboard tests;
`fleet-policy` and the remaining lint checks still run. The two Linux `python-free` jobs
exercise the launchers against a fixture catalog. They run unless
the fast path is taken. The `gate` check requires whichever of `fleet-fast` and `fleet-tests` the
filter selected to succeed and requires every other job to succeed or be explicitly skipped by the
filter. A push is filtered only when its first parent is the replaced tip and that tip's push run
of the same workflow passed. Manual and called workflows run the full suite.
`sh fleet/xsht test xsh/ci/path_filter_test.xsh` covers the classifier and gate decisions.

The Linux jobs that execute package managers and native code, `ecosystem-smoke`,
`mypypi-linux-native` and `pipeline-independence` (which also runs `make test-oci-publish-linux`
against the fake S3 endpoint), run inside the musl Linux image rather than on
the runner's glibc userland, because the [platform floor](stack.md) has no glibc target and both
registries refuse one. `deploy/musl-linux.Dockerfile` builds it from the digest-pinned canonical
musl toolchain image and adds owned musl Node (buildlib, at the pin in `.github/tools.lock.json`),
uv at `deploy/uv-version`, the npm and pnpm releases `mynpm pins` names (checked against their
registry integrity), `bubblewrap`, `patchelf`, auditwheel and oras (for `stuff publish oci --image`). `deploy/musl-linux-image.sh` builds
it once per architecture and tags it with a checksum of its inputs. Run any command in it with
`deploy/test-linux.sh COMMAND`, or without a network, after a build there, with
`deploy/test-linux-offline.sh COMMAND`: `make test-oci-publish-linux` and
`make test-mypypi-linux-native` do that and need their `build-` target first.
`CONTAINER_LIMITS` passes resource flags to `docker run`. Every
assertion in those scripts runs unchanged, including the native execution checks. The jobs set
`kernel.apparmor_restrict_unprivileged_userns=0` on the runner and the container disables seccomp,
AppArmor and masked paths, because bubblewrap needs unprivileged user namespaces. macOS jobs keep
the host toolchain, except that `ecosystem-smoke-macos` runs the locked owned Node and CPython
(buildlib, at the pins in `.github/tools.lock.json`) and the same integrity-checked npm release
(`.github/workflows/scripts/setup-npm.xsh`). `deploy/myoci-writer-container.sh` runs the OCI writer in the same image.

Published-format tests live in `crates/stuff/tests/` (`cli.rs`, `cargo_*.rs`, `npm_publish.rs`,
`pypi_*.rs`, `oci_publish.rs`), `crates/mynpm/tests/` and `crates/mypypi/tests/`. HTTP serving is
covered by `crates/stuff-server/tests/*_compat.rs` and `crates/stuff-http` unit tests; the Worker
runtime by `crates/stuff-worker/test/`. R2 and generation activation use `crates/stuff/tests/r2_*.rs`
against `fake_s3.rs`; live R2 is opt-in. Performance workloads are `make oci-bench` (OCI serving)
and `make bench` (dashboard render); each gates only changes on its own path.

### Niceforge

`.niceforge/workflows/rust.yml` runs the Linux `rust` job's `cargo check`, `make test` (after `uv sync --locked --only-group dev`) and the offline mirror test on a Niceforge runner, a linux/arm64 Debian VM, beside the unchanged GitHub workflows, with `checkpoints: job-end`. `.niceforge/toolchain` installs rustup-init 1.29.1 by digest and the toolchain from `rust-toolchain.toml`, which it makes the rustup default because tests run cargo in temporary projects. Buildlib's `setup/run`, at the revision `ci.yml` pins, installs and verifies ast-grep, cpython, git and kache from `.github/tools.lock.json`; uv comes from `deploy/uv-version`, checked against its release digest; usr's `workflow-lint` comes from the commit `ci.yml` pins. One archive keyed by `rust-toolchain.toml`, `Cargo.lock`, `.github/tools.lock.json`, `deploy/uv-version` and `ci.yml` caches all of them.

`lint.yml` and `dynamic-musl` are not ported yet; `lint.yml` adds a second Buildlib revision, a pinned XSH release, a usr checkout for the work pilot, and pnpm with Node. The musl-image jobs need Docker, the macOS jobs need macOS, and `worker-runtime` runs on x86_64. The workflow is proved on a Niceforge instance, not by `make test`.
