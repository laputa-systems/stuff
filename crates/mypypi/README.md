# mypypi

Python wheel index: resolves and builds wheels, validates native wheels by
installation/import and foreign wheels by static inspection, and publishes
immutable generations under a `current` pointer.

## Ingest pins from lockfiles

`mypypi add` takes exact `name==version` pins and resolves their
dependencies with `uv pip compile` for every configured target. Pins can come
from the registry packages of `uv.lock` files and from requirements files
(comments and `--hash` continuations are ignored):

```sh
mypypi --catalog packages.toml --config pyproject.toml --state-dir state add \
  --uv-lock ../app/uv.lock --requirements pins.txt extra==1.0
```

Only `[[package]]` entries whose `source` is a registry are read; virtual,
editable, path, and git packages are skipped. Run `add` once per lockfile:
one invocation rejects two versions of the same package, and lockfiles in a
fleet usually disagree. The lockfile hashes are not carried into the catalog;
compare them with the published wheel hashes after publishing.

## Publish and validate platforms

mypypi accepts exactly the fleet platform floor (`crates/stuff-catalog/src/platform.rs`,
held equal to `fleet/policy/platforms.toml`): the musl Linux targets `linux-musl-x86_64`
and `linux-musl-aarch64` and the macOS target `macos-arm64`, the fleet's supported Python
hosts. Fleet Python is python-build's musl CPython, so no supported host installs manylinux
wheels. A configuration naming any other target, such as the glibc `linux-x86_64` and
`linux-aarch64` or `macos-x86_64`, fails with a configuration error (exit 2), and so does
the removed `linux_repair_policy` key. Retired targets stay readable: manifest rows that
record them stay served and are carried forward, and the planner skips a retired recorded
target instead of failing, so the live manifest needs no surgery; an unknown, never-configured
target still fails planning.
A musl target accepts `musllinux_1_0` through `musllinux_1_2`
and never a manylinux tag, so an Alpine host can install from the mirror only
when each package has a musllinux wheel, a source archive built with
`--allow-sdist`, or a wheel built from its sdist elsewhere and supplied with
`stuff publish pypi SPEC --built-wheel PATH` (see
[docs/PUBLISHING.md](../../docs/PUBLISHING.md#publish-a-built-python-wheel)).
A built wheel is an ordinary mirrored row, validated like any other. A package
with none of the three fails the publish for the musl targets.
`mypypi add` resolves dependencies for the musl targets with
`uv pip compile --python-platform x86_64-unknown-linux-musl` (or
`aarch64-unknown-linux-musl`). macOS resolution sets `MACOSX_DEPLOYMENT_TARGET` to the same floor wheels are selected and built with, because uv's own default (13.0) rejects wheels built for later macOS releases.

The local target is `linux-musl-<arch>` when the interpreter named by `PYTHON`
(default `python3`) is an ELF executable whose program interpreter is
`ld-musl-*`. A glibc Linux interpreter has no local target, so commands that need one
fail instead of building for a platform the fleet does not support. Native sdist
builds are repaired with `auditwheel` to `musllinux_1_2`.

Publication installs and imports new wheels for the local target. For foreign
targets it inspects metadata, RECORD hashes, tags, and native binary headers
without running the package. A foreign target marked validated therefore does
not imply an import check on that operating system.

Standalone `mypypi validate` uses the same distinction. Select the local target
with `--platform` and use a matching runner or the Linux container for
installation and import checks:

```sh
deploy/mypypi-container.sh arm64 linux-musl-aarch64 build
deploy/mypypi-container.sh arm64 linux-musl-aarch64 validate
deploy/mypypi-container.sh arm64 linux-musl-aarch64 publish
deploy/mypypi-container.sh amd64 linux-musl-x86_64 validate   # Rosetta/QEMU on an arm64 host
```

An emulated x86_64 userspace satisfies the native-target check on an arm64
host. Use a real x86_64 runner when execution on that hardware matters.
`add` rewrites the catalog and takes no `--platform`; run it before these
commands. Catalog entries can restrict `platforms` or declare
`exclude_platforms`/`validate_skip_imports` with a reason.

The container helper keeps its state under `$STUFF_STATE_HOME/mypypi/`, not the
publisher's `$STUFF_STATE_HOME/pypi/`. Both hold the same publish lock,
`$STUFF_STATE_HOME/pypi/publish.lock`.

## First-party wheels

`stuff publish pypi --wheel PATH` hosts a wheel that exists nowhere upstream
(see [docs/PUBLISHING.md](../../docs/PUBLISHING.md)). A `none-any` wheel passes
the same static inspection as a foreign-target wheel on every configured target,
must hold no native code, and is not installed or imported. A platform wheel
serves the floor targets its tags fit, and its row records only those targets;
it passes the static inspection and the architecture check for each of them,
and the wheel serving the host's native target is installed and imported inside
the execution boundary with only the given wheels available. Each version names
exactly one wheel per configured target. Each
`manifest.json` row carries the extra key `"first_party": true`, which is absent
from every other row, so existing manifests and generation ids are unchanged.
`schema_version` stays 1. The live manifest is the only place the record
persists, so mirror publishes and `stuff republish pypi` carry it forward.
A first-party name cannot reuse a mirrored name, a mirror publish cannot add
another version of a first-party name, and a first-party version is immutable:
it cannot gain or change wheels.
Older binaries reject a manifest that contains a first-party row.

## Build environment

`add`, `build`, and `validate` require `uv` 0.13.6 (pinned in
`deploy/uv-version`), the version installed in the musl Linux image;
another version on `PATH` fails the command before it reads or writes the
catalog or state, instead of resolving dependencies differently per platform.

Native wheels are repaired with `auditwheel` on Linux and `delocate` on
macOS. Their versions are pinned in `deploy/mypypi-repair-versions`, and
`deploy/provision-mypypi-repair.sh` installs the matching tool into the build
interpreter. The musl Linux image installs it from that same pin.

```sh
PYTHON=$(uv python find 3.15) deploy/provision-mypypi-repair.sh
```

`deploy/musl-linux.Dockerfile` builds the musl Linux image every Linux native check runs in
(`deploy/musl-linux-image.sh`). It starts from the digest-pinned canonical musl toolchain image
(owned CPython, Rust and clang) and adds owned musl Node from buildlib, the pinned uv, the pinned
npm and pnpm, `bubblewrap` and `patchelf`, so Linux compilations link against musl and wheels
repair to `musllinux_1_2`. `deploy/test-mypypi-native.sh` builds a C and C++ sdist through
build, repair, validation, publication, and installation, then checks the wheel's platform tag,
that its extensions need only musl libc, and the macOS deployment floor. Linux hosts run it
through `make test-mypypi-linux-native` inside the image; a glibc interpreter is refused.

Build subprocesses get an allowlisted environment and run with a scratch
`HOME`, `CARGO_HOME`, and `RUSTUP_HOME`. The scratch homes link to the
installed Cargo bin and rustup toolchains, so Rust-backed sdists find the host
toolchain without inheriting the publisher's Cargo cache or credential
variables. The allowlist is defense in depth; the execution boundary below is
what keeps package code away from the publisher's files.

Build dependencies are pinned by `deploy/build-constraints.txt`, a
hash-pinned `uv` universal constraints file that `mypypi` embeds in the
binary and applies with `--build-constraints`. An sdist whose
`build-system.requires` names a package outside that set, or uses a direct
URL, fails before any fetch; names are compared after PEP 503 normalization,
and a requirement that does not parse fails closed. The requirements
are parsed and checked against the effective constraints file before the prime
stage runs `uv`, and both its compile and install steps pass
`--only-binary=:all:`, so the prime stage cannot build a distribution. An sdist
without a `build-system` table resolves to `setuptools` and `wheel` and obeys
the same check. When `--require-build-hashes` is on (the default, in
`mypypi build` and in `stuff publish pypi`), a distribution whose bytes do not
match the pinned hashes fails instead of installing.

The pins are a policy, not a universal resolver: an sdist whose backend caps
its requirement below or above a pin (for example `flit_core>=3.9,<4` against
`flit-core==4.2.0`) fails loudly rather than selecting an unvetted version.
Keep the pins compatible with the ranges the ecosystem actually declares.

Refresh the file with:

```sh
$EDITOR deploy/build-constraints.in
TMPDIR="$PWD/.work/tmp" uv pip compile deploy/build-constraints.in \
  --universal --generate-hashes -o deploy/build-constraints.txt
```

`deploy/build-constraints.in` lists build backends and build tools by name
(with version ranges where the ecosystem standard caps them, such as
`flit-core<4`); the compile resolves the transitive closure pinned to exact
versions with sha256 hashes for every supported platform and interpreter.
Commit both files together, and keep `cargo test -p mypypi` green:
`embedded_build_constraints_pin_hashes_for_every_requirement` fails when a
pin loses its hashes. To admit a failed sdist, add the missing backend to the
`.in` file and refresh rather than loosening anything.

## Execution boundary

Package code never runs as the bare publisher. Two steps execute it, and both
run inside an operating-system sandbox that `mypypi` builds around the child:

- the sdist build backend, through `uv build --offline` (reached only with
  `--allow-sdist`), after a separate network stage resolves the build
  requirements, and
- the import check of every new native-target wheel, `python -I -c
  __import__(...)`, which runs even without `--allow-sdist`.

Installing a wheel (`uv venv`, `uv pip install --no-index --only-binary`),
repairing it (`auditwheel`, `delocate`), and the catalog's `custom_prebuild`
commands run outside the sandbox. None of them executes package code, and
`custom_prebuild` is curated catalog configuration.

A confined child can read the operating system's own files, the interpreter
and its prefix, the `uv` executable, the Cargo `bin` and rustup `toolchains`
directories named by `CARGO_HOME`/`RUSTUP_HOME` (default `~/.cargo`,
`~/.rustup`), the selected Xcode bundle on macOS, the `--build-constraints`
file in effect (by default the embedded `deploy/build-constraints.txt`), and
the certificate bundles named by `SSL_CERT_FILE` and its siblings. It can
write only to its own scratch: the build staging directory, or the validation
scratch directory. Every other path, including the publisher's home, the state
directory, and other staging directories, is unreadable and unwritable.

The sdist build backend itself never reaches the network. When an sdist
declares `build-system.requires`, `mypypi` first refuses any requirement that
is a direct URL, does not parse, or names a package absent from the
effective constraints file, then runs a confined prime stage with the same
boundary plus network access: it resolves the remaining requirements against
the default index with `uv pip compile --constraints ... --only-binary=:all:`
and installs them with `uv pip install --only-binary=:all:`, verifying hashes
into a stage-local uv cache (`UV_CACHE_DIR` under the staging directory). The
wheel then builds inside the boundary with `--offline`, so the resolution can
only draw from that cache, and `--require-build-hashes` fails the build when a
resolved distribution does not match the constraints file. Import checks have
no network. The prime stage touches only the declared requirements and runs no
build backend; `custom_prebuild` commands still install whatever they fetch,
outside the sandbox, as curated catalog configuration.

| Host | Mechanism | Posture |
| --- | --- | --- |
| macOS | `/usr/bin/sandbox-exec` with a generated profile | `(deny default)` plus `system.sb`, then explicit allows. Credential directories under the home (`.ssh`, `.aws`, `.config`, `.gnupg`, `.cargo/credentials*`, `Library/Keychains`, and similar) are also denied last. Metadata (`stat`) stays readable because `uv` treats `EPERM` on an ancestor's `pyproject.toml` or `.venv` as fatal; contents and directory listings do not. The Keychain and process listing are unreachable from inside. |
| Linux | `bwrap` (bubblewrap) | New user, PID, IPC, UTS and cgroup namespaces, `--cap-drop ALL`, `--die-with-parent`, and `--unshare-net` for builds and imports (the prime stage keeps the network). Only `/usr`, `/bin`, `/sbin`, `/lib*`, `/etc`, `/opt`, a tmpfs `/tmp`, and a tmpfs over the publisher's home are mounted, then the granted paths. An unmounted path does not exist, so a probe sees `FileNotFoundError` where macOS reports `PermissionError`. |

The boundary fails closed. When `sandbox-exec` or `bwrap` is missing, or the
host cannot create the sandbox, the stage fails with `execution boundary
unavailable (...)` (exit 1, `Dependency`) and no package code runs. There is no
opt-out. A grant that would contain the publisher's home is refused as a
configuration error (exit 2). Linux needs unprivileged user namespaces. In a
container, allow them with `--security-opt seccomp=unconfined --security-opt
apparmor=unconfined --security-opt systempaths=unconfined` (Docker's default
AppArmor profile denies the mounts `bwrap` makes); `deploy/test-linux.sh` and
`deploy/mypypi-container.sh` pass all three, and `deploy/musl-linux.Dockerfile`
installs `bubblewrap`. On Ubuntu 24.04 and later, `kernel.apparmor_restrict_unprivileged_userns=0`
is also required; CI sets it.

Credentials stay in the publisher process. `stuff` mints R2 credentials in
its own process and uploads from it; children receive only the allowlisted
variables above, never `R2_S3_*`, `AWS_*`, or any `cf` state, and cannot
inspect the publisher's memory.

The boundary does not make the built wheel trustworthy. A confined backend can
still emit a malicious wheel, so `mypypi` treats it as untrusted: identity,
metadata, RECORD hashes, tags, and architectures are checked, and a native
wheel is imported inside the boundary before publication. A build backend can
still read anything in its scratch, which is why the backend builds with no
network; the prime stage is the only part of an sdist build with one.
Hash-pinned build constraints bound which dependencies a build selects, not
what they do; `--require-build-hashes` makes an unpinned or tampered
distribution fail instead of install. `sandbox-exec` is deprecated by Apple
but is what the system tools use; its negative tests run with `cargo test -p mypypi`.

Tests: `cargo test -p mypypi` runs a hostile wheel (its import tries to read a
sentinel outside scratch and to write outside scratch) and a hostile sdist
backend (same attempts), each beside an unconfined control that proves the
attempt would succeed, plus a benign wheel import and a benign sdist build.
The wheel and sdist tests need `uv` and a CPython on `PATH` and fail, naming the
missing one; set `MYPYPI_TEST_HOST_WITHOUT_PYTHON_TOOLS=1` on a host that is
known not to have them to skip them. The `sandbox` unit tests fail with the reason
when the boundary cannot start; on a Linux host that cannot run one, set
`MYPYPI_TEST_HOST_WITHOUT_SANDBOX=1` to skip them. Every test that would run
package code still fails closed there. Three ignored
tests need more: `an_sdist_fetches_its_build_requirements_inside_the_boundary`
reaches the network and exercises the prime stage and the offline backend
end to end, `rust_sdist_build_finds_the_host_toolchain` needs Rust
(`deploy/ecosystem-smoke.sh`), and `native_sdist_builds_a_repaired_extension_wheel`
(`deploy/test-mypypi-native.sh`) builds a C and C++ extension, repairs it, and
imports it inside the boundary.

## Configuration

Project settings live in the configured `pyproject.toml`. In addition to the
targets under `[tool.mypypi.targets]`, `[tool.mypypi] public_base_url` names
the origin clients should use:

```toml
[tool.mypypi]
public_base_url = "https://pypi.example.net"

[tool.mypypi.targets]
platforms = ["linux-musl-x86_64", "linux-musl-aarch64", "macos-arm64"]
```

Platform names and the retired `macos-x86_64` are in
[Publish and validate platforms](#publish-and-validate-platforms).

The publisher writes that origin into the generation's `llms.txt`, so a
deployment at another origin publishes pip instructions for its own index.
When the setting is absent it defaults to `https://pypi.17166969.xyz`.

## Publication format

Generations are identified by `mypypi-simple-html-v5`. Older
`mypypi-simple-html-v4` generations stay readable and are not rewritten.
First-party rows add `first_party` to the manifest row without a version change.
