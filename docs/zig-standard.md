# Zig project standard

This standard applies to every repository tagged `zig` in `fleet/catalog.toml`. It sets a common
floor through configuration, CI, and documentation. It does not require source rewrites, renames,
or limits on language features such as `@ptrCast`. Each repository keeps its own domain gates.

## Requirements

| ID | Area | Requirement |
| --- | --- | --- |
| Z1 | Toolchain | `.zig-version` is exactly `0.17.1`, and `minimum_zig_version` in `build.zig.zon` matches it. A single-file project without `build.zig` needs only `.zig-version`. |
| Z1a | CI toolchain | Pin the approved `laputa-systems/zig-build` release in `tools.lock.json` and install it with the pinned `laputa-systems/buildlib/setup` action. Offline consumers may bundle the pinned release archives and verify their digests at launch. |
| Z1b | CI caches | A Zig cache key includes the compiler release pin and, for dependency caches, `hashFiles('build.zig.zon')`. |
| Z2 | Dependencies | Each remote dependency has an immutable URL and a `.hash`. `build.zig.zon` declares `.fingerprint` and explicit `.paths`. A build step fetches outside the Zig package manager only with a verified checksum. |
| Z3 | Formatting | No workflow, Makefile, or hook runs `zig fmt`, including `zig fmt --check`. The fleet `no-formatters` rule applies without a Zig exception. |
| Z4 | Entry points | The root Makefile defines `make test` and `make lint` as thin wrappers over the repository's `zig build` gates. `make lint` runs a compile or static check, never a formatter. |
| Z5 | Known failures | A tracked document lists each known test failure by exact name with its reason. A known failure never hides a new failure. |
| Z6 | Published artifacts | Each published artifact has a fixed, documented optimize mode, target, and CPU baseline. A published artifact never targets the host's native CPU. |

## Toolchain resolution

The version in `.zig-version` is the language and standard library version.
The tools lock identifies the compiler build by producer, release tag and
archive digest. The [owned tool setup](fleet.md#acquiring-owned-tools)
installs the matching archive and adds its `bin` directory to `PATH`.
When caching compilation, include the tools lock hash in the cache key and
restore prefixes so recompiling the same Zig version uses a separate cache.

## Repository-owned gates

These gates stay outside the shared standard:

- tf owns its kernel contract, Metal, CUDA and HIP builds, and `-Dcpu` and `-Dfixed-cpu` selection.
- ghostty owns its renderer, application runtime, and platform packaging gates.

## Exceptions and enforcement

The fleet `no-formatters` rule enforces Z3. No repomod rule enforces the other requirements yet.
