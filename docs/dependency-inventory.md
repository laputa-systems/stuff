# Dependency inventory

repomod keeps a deterministic, read-only inventory of the dependency inputs in every
catalogued repository. The inventory is tracked in `fleet/dependencies/v1/`, so `git show`,
code review, `deps diff`, and the dashboard work
without a database or a background worker. The stored data and generated pages work offline.
The `why`, `report`, and `render` CLI handlers consult cached GitHub visibility and may contact
GitHub. `render --status` also collects live status; `enrich` contacts registries and OSV.
`snapshot`, `check`, and `diff` do not fetch network data.

`snapshot` and `check` read each checkout's `refs/remotes/origin/HEAD` tree through Git
plumbing. They never read the working tree and never fetch. An ignored or untracked lock file
therefore cannot change the inventory. Files under a `fixtures` or `testdata` directory are
skipped, because test fixtures describe other repositories, not the one that holds them. `check` regenerates the same bytes in memory and never
writes. Git tree and blob reads disable lazy fetches, so a missing object becomes a coverage
failure. Extraction never executes managed-repository code, package managers, build scripts,
Swift or Zig manifests, or commands such as `cargo metadata` and `go mod graph`. Static
uncertainty becomes a coverage issue instead of an execution fallback or a guessed edge.

## Commands

### Rust displacement

Run `make deps-rust` after the dependency and LOC snapshots used by
`make deps`. The command writes local JSON Lines to stdout. Keep the output
private because it includes the full catalog, including private checkouts.
It reads pinned Git objects offline and never runs Cargo or build scripts.
Treat a nonzero exit as an incomplete report.

Each package row identifies its repository, commit, manifest path, name,
dependency coverage and review. Workspace roots with a package count once.
Virtual manifests contribute no package. A missing object produces a
`missing_blob` row with its identity and no package claim. When a reviewed
manifest disappears, reconcile its review before accepting a new report.
The scope is the Cargo manifests selected by dependency inventory v1.
Vendored code and tests can appear alongside shipped packages.

`repository_rust_lines` is the repository total repeated on its package
rows. Use it once per repository. It is null for missing, incomplete or
different-revision LOC data. A null review means the package still needs
assessment. [Review decisions](../fleet/policy/crate-reviews.toml) record
the responsibility, requirement and blocker for each assessed manifest.
A `[[review]]` can cover several packages with the same decision. List
each exact repository and manifest path in `manifests`. A new sibling
stays unreviewed. Empty groups, duplicate decisions and stale paths fail
the command. Reconcile deletions when updating the dependency snapshot.
Port application crates, split policy from native mechanisms, retain
load-bearing native code and exclude independent oracles and upstream copies.

For a retirement, compare the same real consumer before and after switching
its default caller. Record behavior, startup, memory and binary size, then
verify deletion of the old source, build steps, shipped executable and
exclusive dependencies. A missing manifest or an incomplete dependency
snapshot cannot establish those outcomes by itself.

### Inventory commands

All commands accept `--repo` and `--tag` where noted. `--repo` and `--tag` select the same
catalog entries as `lint` and `status`. Exit 0 means success; exit 1 means drift, strict coverage
failure, or no `why` path. Operational errors exit 2. JSON modes write JSON to stdout and
reserve stderr for diagnostics.

### `deps snapshot`

Read the selected checkouts and write `fleet/dependencies/v1/`. A repository file is rewritten
only when its bytes change. `index.json` records the commit each repository's inputs were read
at, and keeps it while the inputs and state stay the same, so an application-only commit changes
nothing. This lets stuff, which holds the inventory, reach a fixed point: committing a snapshot
does not change stuff's inputs, so the next snapshot is unchanged. An unfiltered
snapshot deletes files for repositories that are no longer selected. A `--repo` or `--tag`
snapshot is incremental: it touches only the selected files and their `index.json` entries.

```sh
fleet/repomod deps snapshot
fleet/repomod deps snapshot --repo joshuarli/kache --workers 8
```

`--workers` defaults to 4. Output is byte-identical for any worker count. `--strict` exits 1
when a selected repository is `failed` or `unavailable`; the data is still written.

### `deps check`

Regenerate the selected inventory in memory and list every file that differs from
`fleet/dependencies/v1/`. It writes nothing and exits 1 on drift. `--strict` also exits 1 when a
selected repository is `failed` or `unavailable`.

```sh
fleet/repomod deps check --strict
```

### `deps why`

Print every simple path from each selected project to matching package instances, shortest
first and then lexicographically, capped by `--max-paths` per project. Cycles are safe because a
path never repeats a node. The package can be a name, `ecosystem:name`, or either with
`@version`; scoped npm names keep their leading `@`. It reads the inventory only and exits 1 when
no path matches.

```sh
fleet/repomod deps why tokio
fleet/repomod deps why cargo:serde@1.0.229 --max-paths 5
fleet/repomod deps why npm:@types/node --json
```

### `deps report`

Summarize composition, concentration, divergence, source risk, scope, first-party links, and
curated-role overlap from `fleet/dependency-roles.toml`. Every metric carries a unit and a denominator. Freshness and
vulnerability counts come only from the enrichment cache and are labeled with its `fetched_at`;
missing or stale enrichment is `not checked`, never clean.

```sh
fleet/repomod deps report
fleet/repomod deps report --json
```

### `deps ownership`

Classify every inventory component into exactly one ownership class and report the counts per
ecosystem and per repository. It reads only `fleet/dependencies/v1/` plus the policy files
(`fleet/registries.toml` is not consulted; the stuff registries are recognized by their
`17166969.xyz` hosts) — no network access and no checkout reads. `local`, `service`, and `command`
ecosystems are excluded from the classes and reported separately: `local` and `service` as
excluded counts, `command` as the `commands` section described below. Totals and
ecosystem counts deduplicate components per ecosystem and name; repository counts count
instances, each under the class its own source resolves to. A component's class is the highest
precedence class found among its instances. JSON output sorts all keys and is byte-identical
across runs.

```sh
fleet/repomod deps ownership
fleet/repomod deps ownership --include-private --json
```

The classes, in precedence order:

- `owned` — first-party per the inventory (`is_first_party`: the `first_party` flag, a
  catalogued `vcs_url`, the native crates registry, or a workspace/path name in a
  crates-io/pypi-tagged repository), or a source/purl qualifier (`vcs_url`, `repository_url`,
  `registry_url`, or any purl qualifier such as `download_url`) that names a `joshuarli` or
  `laputa-systems` repository or GitHub release. Action owners (`owner/repo` names), image
  namespaces (`ghcr.io/owner/...`), and npm scopes (`@owner/...`) count as naming the owner.
- `mirrored` — an upstream package whose `registry_url` host is under `17166969.xyz`
  (`crates.`, `npm.`, `pypi.`, `stuff.`): our distribution of upstream code.
- `substitutable` — `lookup` in `xsh/repomod/tools.xsh` names an owned producer in
  `fleet/policy/owned-substitutes.toml`; the producer is recorded per package. Manager-keyed
  `system` components look up the package name restricted to that manager's `package:<manager>`
  match kind, so `pkg:system/apt/git` matches only producers declaring an `apt` `git` package.
- `upstream` — everything else.

The `commands` section classifies every `pkg:command` component name into exactly one class, in
precedence order: `owned` (declared in `fleet/policy/owned-tools.toml` producer `commands`),
`substitutable` (the same `lookup` restricted to `package:*` and `label` match kinds),
`baseline` (listed in `fleet/policy/command-baseline.toml`), or `external`. It reports unique-name
totals and instance totals per class, per-repository instance counts per class, a per-name table
with each name's class, producer, repository count, and per-repository instance and surface-kind
detail, and `external_top`, the 40 external names used by the most repositories. Command
components never feed the package classes above. A command's class says only that an owned producer
exists; `owned-tool-substitution` checks which binary a repository installs. Commands started from
inside interpreted programs (Python `subprocess`, Rust `Command`) are not inventoried.

Command names come from `xsh/repomod/dependency_commands.xsh`, which selects workflow
`.github/workflows/*.yml|yaml` `run:` values (parsed as YAML, never line-tokenized), Makefile,
GNUmakefile, and `*.mk` tab-prefixed recipe lines (leading `@`, `-`, and `+` stripped and
`$(MAKE)` treated as `make`), `*.sh`/`*.bash` files and extensionless files whose shebang names
`sh`, `bash`, `dash`, or `ash`, and Dockerfile/Containerfile `RUN` instructions in shell form with
line continuations joined. The assembled shell text of each repository is parsed in one
`ast-grep scan --stdin` invocation using the tree-sitter-bash `command_name` kind; the pinned
binary comes from `REPOMOD_AST_GREP` or `PATH` and must report the `ast_grep_version` recorded in
`fleet/policy/command-baseline.toml`, otherwise snapshot fails with an operational error rather
than skipping. Matches are normalized to basenames and filtered: shell variables and expansions,
shell builtins and keywords, and functions defined in the same file are dropped. `snapshot` and
`check` read the blobs through Git plumbing exactly like every other input; the command files are
recorded in the repository `inputs` list so the fingerprint covers them.

### `deps diff`

Compare `fleet/dependencies/v1` at two Git revisions. `--from` defaults to `HEAD`; `--to`
defaults to the working tree. Versions order with PEP 440 for PyPI and numeric dotted keys for
other ecosystems; a comparison that neither orders is `changed`. It reports added and removed
repositories, instances, versions, sources, and issues. When the `--from` revision has no
inventory it prints `no baseline`.

```sh
fleet/repomod deps diff
fleet/repomod deps diff --from HEAD~1 --to HEAD --json
```

### `deps enrich`

Query latest versions and OSV for resolved Cargo, PyPI, npm, and Go components. Results are
written to `io.cache_file("deps-enrichment.json")`, outside the repository, as
`{fetched_at, results: {purl: {latest, latest_source, upstream_checked, vulns, fetched_at, size?}}}`.
Latest versions come from public upstream registries, with configured registries used when the
package is unavailable upstream. `latest_source` identifies the registry used. Existing entries
without `upstream_checked: true` are refreshed on the next online enrichment. Entries older than
24 hours are stale. `--refresh` refetches everything; `--offline` reads only the cache and
never opens a socket. Components in other ecosystems render as `not checked`.

```sh
fleet/repomod deps enrich
fleet/repomod deps enrich --offline --json
```

Enrichment also caches the repository and homepage URLs that public crates.io, npm, and PyPI list
for each package, under `sources`, keyed by package URL. They are fetched once per package and
again only with `--refresh`. A package the public registry does not publish, such as one only on
a private registry, is cached with no URLs. The World page reads these URLs to find each
package's owner.

Enrichment also caches the registry size of each Cargo, npm, and PyPI version a repository
resolves from a registry, as `size: {bytes, kind, files?, platform?}` on that version's result
entry. Git, path, workspace, and first-party instances, and other ecosystems, get none. `kind`
says what `bytes` measures:

| Ecosystem | `kind` | Source |
| --- | --- | --- |
| npm | `unpacked` | `dist.unpackedSize` of the version, with `dist.fileCount` as `files`, and the version's `os`, `cpu`, and `libc` lists, always written, empty when the version has no restriction |
| Cargo | `crate` | `crate_size`, the compressed `.crate` archive, from crates.io's versions list |
| PyPI | `wheel` or `sdist` | one file of the release: a macOS arm64 wheel, else a Linux x86_64 wheel, else Linux aarch64, else a pure `any` wheel, else the sdist; `platform` names the wheel (`macos-arm64`, `linux-x86_64`, `linux-aarch64`, `any`) and ties go to the filename that sorts first |

A version the registry lists with no size, or does not publish, is cached with `bytes: null` and
is not asked again. A failed lookup is not cached, counts as an unresolved lookup, and is retried.
Sizes of published versions do not change, so they are fetched once and again only with
`--refresh`; the 24-hour advisory refresh keeps them. A cache written before sizes existed needs no
migration: its entries simply lack `size`, and the next online enrich fetches only the sizes. An
npm size written before the platform lists existed lacks `os`, so the next enrich fetches that
version's document again and no other registry's.
Crates are read through the shared crates.io client, one request per crate for all its versions;
npm and PyPI use one request per version. The Weight page reads these sizes.

Every enrich run also reads the stuff catalog (`<origin>/current/catalog.json`) behind each
registry in `fleet/registries.toml` and caches each package's served versions under `mirror`. A
catalog that cannot be read keeps its previous copy. Malformed package names, version arrays
or version records reject the entire catalog and preserve the previous copy. Empty package and
version arrays remain valid. Extra fields are ignored.

All crates.io API requests, including those from `audit`, go through one client that sends at
most one request per second, as the crates.io crawler policy asks. When crates.io answers 429 or
503, the client waits for `Retry-After`, or backs off from 2 seconds up to 60, and retries. It
gives up after 30 minutes of waiting on one request. Enrich reads latest versions and source
URLs for crates in batches of 50 per request.

Enrich exits 2 when any lookup is still unresolved: an OSV failure, crates.io data that never
arrived, a failed source or size lookup, or an unreadable stuff catalog. Unresolved packages are not
written as checked, so the next run retries them.

Enrichment never adds edges and never changes package identities.
An OSV transport, response, or classification failure exits 2 and records an error in JSON output.
Failed refreshes preserve previous advisories and their check timestamps, marking them stale.
Packages without a successful check remain `not checked`. A later successful refresh clears the error.

### `deps render`

Write the static dashboard under `.work/dependencies/dashboard/` by default. Generation reads
the inventory and enrichment cache and consults GitHub visibility. `--status` adds live status.
See [the dashboard guide](dependency-dashboard.md).

```sh
fleet/repomod deps render
fleet/repomod deps render --output .work/dependencies/dashboard
```

### Source risk

`deps report` counts the inputs that can change without a new commit. Each source-risk metric
prints one line per location as `repository evidence-file package-url`; `--json` carries the
same rows under `source_risk.locations`. Pinned GitHub Actions are not also counted as Git
sources. Only the repository-root `.gitmodules` is read, so nested copies such as test data are
ignored. A download counts as pinned when its output file is verified with `sha256sum -c` or
`shasum -a 256 -c` and a 64-character SHA-256 anywhere in the same `run` block, including on a
later line. A regex fragment whose URL stops at a backslash is not a download.

Repositories tagged `fork` are reported apart, under `source_risk_forks` and a separate text
section, because their upstream workflows stay outside local policy. `source_risk` and the
dashboard count only the other repositories. An instance used by both kinds counts in both.

A catalog `rust-project:lockfile:DIR` override also hides that directory's missing-lock issue
from the report, so lint and the inventory share one exemption.

## Data layout

A filtered snapshot validates the existing index before writing repository records. An invalid
index or obsolete parser version rejects the snapshot without changing those records. This
preflight does not make writes across all inventory files atomic.

- `index.json` records the schema, `PARSER_VERSION`, and each repository's commit,
  inputs fingerprint, and state.
- `repos/OWNER/REPO.json` records tags, `{path, blob}` inputs, the inputs fingerprint, projects,
  components, instances, edges, and coverage issues.
- `inputs_fingerprint` is the SHA-256 of the sorted `(path, blob)` list plus `PARSER_VERSION`.
- Components are canonical package URLs. Instances are `<purl>#<context>`; the context is a
  pnpm peer suffix, a uv resolution-marker digest, or a Cargo source digest when one name and
  version exists in more than one source.
- A repository is `complete` with no issues, `partial` with only gaps, `failed` with an error
  issue, and `unavailable` when its checkout or default ref cannot be read. Zero dependencies is
  `complete` with no edges.
- Coverage issue kinds are closed: `checkout_missing`, `origin_mismatch`,
  `default_ref_missing`, `git_failure`, `parse_error`, `lock_mismatch`, `missing_lock`,
  `unsupported_format`, `dynamic_value`, `symlink_skipped`, `submodule`, `vendored_unknown`,
  and `non_utf8`.

The tracked inventory includes structured metadata from private managed repositories: names,
versions, source identities, relative evidence paths, and locators. Reporting visibility is a
separate contract described in [tagging](tagging.md). Repository code remains private: never
store file contents, excerpts, script bodies, or command lines, and never copy private source
files into fixtures. Use synthetic inputs or public examples.

The output contract excludes absolute paths, timestamps, credentials, `.npmrc` auth lines,
`_authToken`, `.netrc` contents, environment values, and `GITHUB_TOKEN`-style expressions.
Strip userinfo from every URL and queries and fragments from download and registry URLs.
This applies to constraints, origin fields, identity qualifiers, evidence, and diagnostics.
YAML parser diagnostics omit source excerpts because they can contain partial credentials.
Record useful sanitized source information instead of skipping the dependency.

### Identity and resolution

Each package has an ecosystem, used as the `pkg:<ecosystem>` purl type. Registry-backed types
(`cargo`, `pypi`, `npm`, `golang`, `swift`, `apk`, `docker`, `github`) mean the package exists
in that registry or forge. The inventory also records identities that no registry owns, as
unregistered purl types that exist only inside this inventory:

- `local` — a package inside (or pointed at on) the local filesystem: workspace members and
  path dependencies, first-party or not. The `first_party` flag records whether it is inside
  the repository.
- `toolchain` — a language or package-manager toolchain, such as `pkg:toolchain/node@22.14.0`
  from `.nvmrc` or `pkg:toolchain/go@1.24.3` from a `go.mod` toolchain directive.
- `artifact` — an arbitrary downloaded file, such as `pkg:artifact/musl-1.2.6.tar.xz?download_url=…`.
- `git` — a git repository dependency that is not a tagged forge package, with `vcs_url` as identity.
- `command` — an external command name invoked by shell surfaces in the repository: workflow
  `run:` values, Makefile recipe lines, shell scripts, and Dockerfile `RUN` instructions. The
  component is `pkg:command/<name>` and each instance is `pkg:command/<name>#<surface>`, where the
  surface is `workflow`, `makefile`, `shell`, or `dockerfile`.
- A workflow step using `./` calls the repository's root action. It has
  the local identity `pkg:local/.` and keeps its workflow source location.
- `system` — a system library from CMake `find_package` or pkg-config, such as `pkg:system/ZLIB`,
  or an operating-system package install recorded by the installs adapter. Package-manager
  installs key the name by manager: `pkg:system/apt/git`, `pkg:system/brew/cmake`,
  `pkg:system/dnf/ninja-build`, and `pkg:system/pacman/mold` for `apt`/`apt-get`/`aptitude`,
  `brew`, `dnf`/`yum`, and `pacman -S` commands in workflows, Dockerfiles, Makefiles, `*.mk`,
  `flake.nix`, `scripts/`, and `docker/` files. `apk add` packages reuse the `apk` ecosystem
  (`pkg:apk/git`) outside the Dockerfiles the containers adapter already reads, so Alpine
  packages share one identity. The installs adapter and the `owned-tool-substitution` rule
  share one parser, `xsh/repomod/dependency_installs.xsh`, over the same surfaces; workflow `uses:`
  actions stay with the actions adapter and are not recorded twice.
  Unsupported install arguments produce coverage issues at the source line.
  Redirects and shell fragments cannot serve as evidence of installed packages.
- Owned-artifact locks (`tools.lock.json`, `sources.lock.json`, bootstrap `python.lock`,
  `setup-dev.lock`) become `artifact` instances, one per locked input and target. Each instance
  has a `download_url` and `checksum` qualifier. When the input is a GitHub release asset, the
  instance also records `repository_url` and the `release-<sha>` commit. Its context records
  `role=`, `product=` and `target=`, and the edge condition is `target == <triple>`. Wheels
  become `pypi` instances and `image` inputs become `docker` instances. `reference` inputs are
  optional edges. [Upgrade planning](upgrades.md) reads these to order producers before
  consumers.
- `service` — a service binding from Wrangler or `orange.jsonc`, or an app namespace, bucket, or host from a tracked `apps.toml`. Orange runtime package closures use the existing JavaScript lockfile extraction; generated descriptors are not tracked source evidence.
- `generic` — the residual bucket for components with no better identity. Anything new that
  adapters emit must land in one of these types or carry explicit qualifiers; `generic` carries
  no meaning beyond "some other dependency".

Configured mirrors of public registries map to public package identities while retaining the
observed registry URL. Native and distinct registries retain source qualifiers. Action subpaths
and Docker registry qualifiers are identity fields; collapsing them loses dependencies.
Extraction deduplicates these instances by their complete canonical ID. Before writing a repository,
every edge must connect an emitted project or instance to an emitted instance.
Evidence locators are structured key paths or line references, never source excerpts.
First-party links require positive evidence as defined in [tagging](tagging.md), never a
similar package name.

Edge resolution distinguishes `resolved`, `conditional`, `declared_only`, `unknown`, and
`unsupported`. A declared dependency whose target cannot be resolved stays visible as an
unresolved declaration, rather than disappearing or gaining a guessed version. The model in
`xsh/repomod/dependency_model.xsh` and `dependency_wire.xsh` define the snapshot format; there is no separate JSON Schema authority.
Serialization sorts records deterministically. Snapshot replacement is atomic per file, not
one transaction across the whole inventory.

## Layering

The XSH modules under `xsh/repomod/` own snapshot generation and checks.
The XSH library `stdlib.git` reads committed objects. `dependency_discovery.xsh` classifies inputs.
`dependency_adapters.xsh` sends each input to every matching parser, so a workflow
can contribute both action pins and installation commands. `dependency_inspect.xsh`
collects the results before `dependency_store.xsh` compares or writes any files.
The storage layer checks repository identifiers and existing symlinks before it
writes. Use a trusted inventory directory. Concurrent changes to its ancestors
can race those checks.

Native JSON decoding rejects duplicate keys and nonfinite numbers. Native parser
diagnostics can differ from Python's wording. Python dependency markers are limited
to 256 tokens and group expansion to 128 levels and 100,000 entries.

Policy rules stay read-only and fixers
keep explicit, validated file plans. The inventory does not feed lint or fix decisions
automatically; it informs people and agents. Do not add a database, a background worker, or a
generic workflow framework to support it.

## Updating the inventory

1. Change the adapter or model. Bump `PARSER_VERSION` in `xsh/repomod/dependency_wire.xsh` when extraction output
   changes, so fingerprints and incremental snapshots invalidate.
2. Run `fleet/repomod deps snapshot`.
3. Run `fleet/repomod deps check --strict` and `fleet/repomod deps render`.
4. Commit code and data together. A data-only commit is `chore(deps): ...`; an adapter change
   that replaces data is one coherent commit with both.
5. Run `make repomod-test`. For adapter or model changes, compare the inventory across
   worker counts and repeated runs on the canonical fleet. Check parser errors, audit
   coverage and preservation of each checkout's HEAD and status.

Source reads must stay EOL-independent: the inventory records blob IDs and content, so Git
line-ending conversion cannot change a fingerprint.

## Budgets and residual limits

These are acceptance targets, not current measurements. Measure representative fleet data
before claiming a target is met. Visibility and live-status network time are separate from
the original render target.

| Workflow or artifact | Target |
| --- | --- |
| Tracked inventory | 15 MB total; 1.5 MB per repository |
| Fleet snapshot CPU; fleet check | 15 seconds each |
| `deps why serde`; `deps report --json` | 2 seconds each |
| Inventory-to-dashboard render, without live status | 10 seconds |
| Dashboard bytes; initial overview render | 10 MB; 1.5 seconds |
| Full test suite; one dependency test file | 30 seconds; 10 seconds |
| CLI help imports | Neither `ruamel` nor `packaging` |

- Detection-only formats (`meson.build`, Conan recipes, `vcpkg.json`, `.pc`, `flake.nix`,
  Makefiles, Gradle, Maven, and `Gemfile`) produce `unsupported_format`. Add a parser when a
  concrete managed consumer justifies it; never execute the file to discover dependencies.
- JavaScript lock parsing supports pnpm v9 and npm package-lock v3. Yarn and Bun locks are
  detected as unsupported. Swift manifests use a static scan and Zig uses a literal ZON subset.
- Go dependency edges come from `go.mod`. `go.sum` and `go.work` are fingerprinted but add no
  edges, and `go.mod` exclusions are not modeled. Free-form vendored metadata such as
  `README.chromium` is not parsed.
- Local workspace and path packages are `pkg:local` first-party instances, not registry
  packages. The audit rules still see their own notions; the inventory is a superset where the
  audit drops a second locked version.
- The inventory reads the committed `origin/HEAD` tree. Ignored, untracked, or working-tree
  locks are not read. Nested locks are more precise than a root-only read. Replacements are
  recorded at their resolved target.
- Unpinned or lockless declarations become versionless instances with `declared_only` or
  `unknown` edges. A value the adapter cannot resolve statically becomes `dynamic_value`, never
  a guessed edge.
- A Cargo manifest whose package is locked as a path package by another lock in the same
  repository, such as a vendored crate excluded from the workspace, resolves through that lock
  instead of reporting `missing_lock`. A cargo-fuzz harness with `[package.metadata] cargo-fuzz =
  true` is development-only and does not report `missing_lock` either, and a stale fuzz lock that
  does not resolve its declarations is a `missing_lock` gap rather than a `lock_mismatch` error.
  A manifest whose package name is a template placeholder such as `test-<test_name>` is a
  `dynamic_value` gap, not a lock mismatch. Other lockless manifests still do.
- A `pyproject.toml` under a uv workspace root is a member only when `members` lists its
  directory; any other project is standalone and reads its own `uv.lock`. Requirements files
  accept per-requirement pip options such as `--hash=sha256:...`, including backslash
  continuations; the options are not recorded. An npm `optionalDependencies` entry that the
  package-lock omits stays a declared-only edge instead of a parse error.
- The dashboard caps consumers at 20 per package and transitive expansion at 8 per direct edge
  for size. Use `why`, `report --json`, or `diff --json` for complete data.

The inventory supplements the audit rather than replacing its collectors or upgrade decisions.
Curated roles provide deterministic comparisons. A hosted service, history ledger, speculative
functional-overlap inference, extra network enrichment, and CycloneDX export need a concrete
consumer before they become part of this subsystem.

See [the dependency audit](audit.md) for the policy rules that consume related lock data, and
[the dashboard guide](dependency-dashboard.md) for the generated site.
