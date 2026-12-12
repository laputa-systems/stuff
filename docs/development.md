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
| uv | `deploy/uv-version` | repomod and mycrates (`uv run`) |
| CPython 3.15 | `pyproject.toml` | buildlib's runner in `dev-tools`, installed by uv |
| Rust nightly | `rust-toolchain.toml` | the workspace, hosted on `<arch>-unknown-linux-musl`; also set as rustup's default, because mycrates tests run cargo outside the repository |
| Node, pnpm | [setup-dev](../scripts/setup-dev) and [Worker package.json](../crates/stuff-worker/package.json) | `make ts-lint` and test subprocesses |

No glibc compiler is installed: native code builds for musl with the owned clang. A
musl-hosted `rustc` loads `libgcc_s.so.1` for unwinding, and Debian ships only a glibc build
of it, so `setup-dev` links one from the owned clang's libunwind into
`/usr/lib/<arch>-linux-musl`, the musl loader's search path. `~/.local/bin` must precede
`/usr/bin` on `PATH` so that `cc` is the wrapper.

The CPython that runs buildlib comes from uv's pinned release and uv's upstream CPython metadata. That is the trust path of buildlib's
uv fallback, not its python-build path. repomod and the tests run on the owned CPython that `dev-tools` selects. stuff does not vendor buildlib's bootstrap: its builds
must stay independent of its own registries, so the [buildlib policy](build-repos.md#dispositions)
exempts it.

Optional workflows need more than this: `make smoke` (pinned npm and repair tools, network),
`make test-smoke-linux`, `make pipecheck-linux`, `make test-oci-publish-linux`, `make test-mypypi-linux-native` and
`deploy/test-linux.sh` (Docker, the musl Linux image below), the Worker
(`wasm32-unknown-unknown` and `wasm-bindgen-cli`, see
[the Worker README](../crates/stuff-worker/README.md)), and publication credentials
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

It runs `python -m buildlib tools install` through buildlib's source at the revision the CI
workflows pin, so local tests run on the same CPython, Git, Kache and Node releases as CI. LLVM
has Linux assets only. The lines put the tool directories first on `PATH` and set CI's
`UV_PYTHON_PREFERENCE=only-system` and `UV_PYTHON_DOWNLOADS=never`, so uv runs repomod on the
locked CPython; remove a `.venv` made on another interpreter. Name lock entries to install only
those. `PYTHON` names the Python 3.15 that runs buildlib (default: `uv python find 3.15`).
Downloads are verified against the lock and cached in `${XDG_CACHE_HOME:-~/.cache}/laputa-tools`.

Before printing, `dev-tools` checks that the new `PATH` selects each locked program and that it
reports the locked version, and writes that selection to `.work/owned-tools.json` in the schema of
buildlib's receipt. CI runs the same check, `scripts/owned-tools.py prove`, after
`buildlib/setup` in the `rust`, `worker-runtime` and `lint` jobs, and also fails unless the
receipt the setup action writes to `$RUNNER_TEMP/laputa-tools/selected.json` exists and records the
same selection.

## Read-only Cloud preflight

For a Codex Cloud Linux task, supply a local usr checkout and its **full commit SHA**; use the
actual skills relevant to the task. This standalone Python 3.11+ command uses only the standard
library and does not download, install, sync a home, run hooks, or read credentials:

```sh
python3 -B scripts/cloud-preflight.py \
  --usr /workspace/usr --usr-rev FULL_40_CHARACTER_SHA \
  --skill orchestrate --skill todo --print-skills \
  --require-bin git --require-bin uv --require-bin cargo \
  --locked cpython --locked kache --locked kache-engine
```

The JSON receipt contains verified `HEAD` and verified bytes of each selected `SKILL.md`;
`--print-skills` includes the entry instructions, otherwise the receipt gives their absolute
paths and SHA-256s. Path checks describe the files at invocation time; use the printed bytes
when another process might change the checkout. It does not validate other usr files or
referenced skill resources, apply a skill, attest a model, or activate native hooks. Read the entry and referenced resources as
needed and record actual application separately. The checkout must already exist at that exact
SHA; no branch or implicit latest ref is accepted. Names are single usr skill names, not paths.

Supply `--asset TOOL=/absolute/path/to/archive` for a selected `--locked` tool to compare an
existing archive's size and SHA-256 to the unchanged `.github/tools.lock.json` at Stuff HEAD.
The receipt records the Stuff commit and lock digest. Without the archive the pin
is **unverified**; a missing supplied file is **missing**, and a match is **verified**. This
checks archive bytes only, not installed executables, the musl loader, or runtime floors. PATH
probes report missing or present-but-unverified without executing binaries or printing PATH.
Use the lock and `scripts/dev-tools` only when separately authorized to prepare tools; the
preflight does not run the installer. The current Python interpreter is reported independently
from whether it matches `.python-version`.

The receipt's `executed_commands` is empty: selecting or printing a skill does not apply it.
Run any skill command separately after verifying its own source and prerequisites, and record
that execution separately. For example, the pinned usr `todo` launcher supports read-only
`todo list --json` against a checkout's `TODO.md`; a malformed backlog causes it to fail. Verify
the launcher's tracked source and module against the same SHA and check for module shadowing
before running it. Do that on a checkout nobody else is changing. For example, from the usr
checkout root, with `USR_SHA` set to the same full SHA used above:

```sh
test "$(git rev-parse HEAD)" = "$USR_SHA" &&
  git diff --exit-code "$USR_SHA" -- dotfiles/base/.local/bin/todo tools/todo/src/todo.py &&
  test ! -e tools/todo/src/todo && test ! -d tools/todo/src/__pycache__ &&
  python3 -I -B dotfiles/base/.local/bin/todo list --json
```

Invalid input exits 2; operating-system and timeout failures exit 1. Failures do not produce a
receipt. No probe contacts a live fleet or
changes a repository. A verified host is a Linux kernel observation, not native musl or macOS
qualification. Missing and unverified results are not passes for later gates.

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

Run these from the repository root. The main targets are `make build`, `make test`
(Rust workspace, mycrates and repomod) and `make lint` (clippy, ruff, ty).
`make clean` removes the root Cargo target, the Worker build output, and the root pytest and
Ruff caches. It preserves installed dependencies and refuses symlinked outputs or Worker parents.

| Area | Commands |
| --- | --- |
| Python oracle | `make test-mycrates` (needs Cargo for the native publication proof) |
| repomod | `uv sync`, then `uv run repomod --help`; `make repomod-test`, `make repomod-lint`. Set `TMPDIR` to `.work/tmp` for scratch data. |
| Fleet dashboard | `make deps` (syncs checkouts, snapshots tracked inventory, renders and serves); `make bench`; `make preview` (canonical preview dataset). See [dependency dashboard](dependency-dashboard.md). |
| Search | `make test-search`; after changing `crates/stuff-catalog/web/`, `make search-bundle` and commit `assets/search.js` (install Worker dependencies first). |
| Browser assets | `make ts-assets` after editing `repomod/dependencies/assets/*.ts`; commit sources and compiled `.js` together. |
| Catalog styles | `make catalog-css` after bumping `@laputa-systems/ui-dashboard` in `crates/stuff-worker/package.json`; commit `crates/stuff-catalog/assets/ui-dashboard/` and regenerate the mycrates golden generation. |
| Worker | `make worker-test`, `make worker-check`; build instructions are in [its README](../crates/stuff-worker/README.md). |
| Publication round trip | Build `stuff` and run `pnpm run build:native` in `crates/stuff-worker`, then run `STUFF_BIN="$PWD/target/debug/stuff" node --test crates/stuff-worker/test/publication-roundtrip.test.mjs` with Cargo, Python and uv on `PATH`. It publishes a unique crate and wheel through a local gateway and coordinator backed by disposable fake S3, then installs each from a fresh client cache. |
| Offline maintenance | `make test-r2`, `make test-publish-lock`; `make test-r2-live` accesses real R2 and is opt-in. |
| Ecosystem smoke | `make smoke` on macOS runs `deploy/ecosystem-smoke.sh` with pinned package managers, CPython, native repair tools and network; use `TMPDIR="$PWD/.work/tmp"`. On Linux, `make test-smoke-linux` runs the same script inside the musl Linux image. |
| OCI | `make test-oci-conformance`, `make test-oci-conformance-push`, `make test-oci-pull`, `make test-oci-push`, `make test-oci-publish` (`make test-oci-publish-linux` in the musl Linux image), `make oci-bench`. |

## Verification and CI

Warm costs on an M-series Mac: `make test` 163 s, `make repomod-test` 60 s, `make repomod-lint`
under 1 s, `make lint` 19 s. The count is a snapshot, not a contract. `make test`'s macOS
sandbox test needs a real Python first on `PATH`, not Apple's `/usr/bin/python3` shim.
PR CI runs `make test` (the `rust` job in `.github/workflows/ci.yml`).

The Linux jobs that execute package managers and native code, `ecosystem-smoke`,
`mypypi-linux-native` and `pipeline-independence` (which also runs `make test-oci-publish-linux`
against the fake S3 endpoint), run inside the musl Linux image rather than on
the runner's glibc userland, because the [platform floor](stack.md) has no glibc target and both
registries refuse one. `deploy/musl-linux.Dockerfile` builds it from the digest-pinned canonical
musl toolchain image and adds owned musl Node (buildlib, at the pin in `.github/tools.lock.json`),
uv at `deploy/uv-version`, the npm and pnpm releases `mynpm pins` names (checked against their
registry integrity), `bubblewrap`, `patchelf`, auditwheel and oras (for `stuff publish oci --image`). `deploy/musl-linux-image.sh` builds
it once per architecture and tags it with a checksum of its inputs. Run any command in it with
`deploy/test-linux.sh COMMAND`; `CONTAINER_LIMITS` passes resource flags to `docker run`. Every
assertion in those scripts runs unchanged, including the native execution checks. The jobs set
`kernel.apparmor_restrict_unprivileged_userns=0` on the runner and the container disables seccomp,
AppArmor and masked paths, because bubblewrap needs unprivileged user namespaces. macOS jobs keep
the host toolchain, except that `ecosystem-smoke-macos` runs the locked owned Node and CPython
(buildlib, at the pins in `.github/tools.lock.json`) and the same integrity-checked npm release
(`.github/workflows/scripts/setup-npm.py`). `deploy/myoci-writer-container.sh` runs the OCI writer in the same image.

Published-format tests live in `crates/stuff/tests/` (`cli.rs`, `cargo_*.rs`, `npm_publish.rs`,
`pypi_*.rs`, `oci_publish.rs`), `crates/mynpm/tests/` and `crates/mypypi/tests/`. HTTP serving is
covered by `crates/stuff-server/tests/*_compat.rs` and `crates/stuff-http` unit tests; the Worker
runtime by `crates/stuff-worker/test/`. R2 and generation activation use `crates/stuff/tests/r2_*.rs`
against `fake_s3.rs`; live R2 is opt-in. Performance workloads are `make oci-bench` (OCI serving)
and `make bench` (dashboard render); each gates only changes on its own path.
