# Policy development

Rules live in `xsh/repomod/` and are registered in `xsh/repomod/rule.xsh`. Each rule has a
stable ID, a read-only check, and an explicit tag predicate. See [tagging semantics](tagging.md)
for tag classification and repository filters.

Return structured `Finding` values with concrete messages and deterministic ordering. Report
unavailable tools, unreadable files, and failed API calls as operational findings, not policy
violations. Probe a checkout path with `Path.kind()?`: it is null only for a missing path and fails,
naming the path, for one it cannot reach. `is_file() ?? false` reads both as absent. List and search
directories through `xsh/repomod/checkout_tree.xsh`, which fails the same way.

Lint IDs are durable catalog policy codes. Catalog version 4 supports per-repository
`[overrides."OWNER/REPO"]` entries with `ignore = ["rule-id"]` and a required `ignore_reason`
string. A bare rule ID silences that rule for the whole repository; rules with a path-scoped
exemption policy (`platform-support`, `shell-portability`, `generated-artifacts`, `no-formatters`) should exempt paths instead. Validate each code against the
registered rule IDs. An entry of the form `mdtool:R005` ignores one `mdtool` finding code in that
repository and keeps the rest of the documentation audit. An entry of the form
`audit-upgrades:crates:NAME` (ecosystem `pypi`, `npm`, `crates`, or `go`) exempts one dependency
from `audit-upgrades`. An entry of the form `audit-banned:transitive:NAME` exempts one transitive
Rust crate from `audit-banned` without allowing it as a direct dependency. `audit-banned:direct:NAME`
exempts one direct Rust dependency and its lockfile entry. An entry of the form
`registry-sources:git:NAME` silences the `registry-sources` warning for one
git-sourced package named `NAME`. `rust-project:lockfile:DIR` stops `rust-project` from asking
for a `Cargo.lock` at the workspace root `DIR` (relative to the repository root) and keeps its other
checks. Document policy changes alongside the rule.

## Fixers

A fixer returns complete UTF-8 file contents keyed by repository-relative path. It does not edit,
stage, or commit files. Declare the smallest safe `allowed_paths` and a rule-specific
Conventional Commit subject. Add a validator when the plan needs a rule-specific check.

The runner rejects out-of-scope paths, invalid plans, new policy errors, and remaining fixable
findings for that rule. A changed fixer gets one local commit. Use fixers only for deterministic
repairs. Keep human release choices out of automatic fixes. Do not generate placeholder README,
license, or agent files.

## Language policy

The `legacy-scripting` rule and `fleet/languages/v1` share one classifier
(`xsh/repomod/language_class.xsh`) and one policy file (`fleet/policy/language-policy.toml`);
see [language inventory](fleet.md#language-inventory-and-legacy-scripting). The rule stays read-only
and a warning. It fails closed: only the policy and the narrow bootstrap definition cover a new
script, never a folder-name heuristic, which only suggests a role for the inventory. It compares
the checkout with the surface's baseline commit instead of a hand-kept list of legacy files, and
reports an unreadable baseline, workflow or policy as an operational finding rather than judging
by guesswork. Cover a legitimate file with an `[[exception]]` row and a reason, not a new heuristic.

## Dependency inventory boundary

The dependency inventory is derived data, not policy. `xsh/repomod/deps.xsh` and its `dependency_*` modules read
Git objects and the tracked inventory; they do not edit checkouts, rules, or fix plans. Policy
rules stay read-only, and fixers keep their explicit file plans. `snapshot` and `render` write
only the inventory or dashboard, and `enrich` writes only the local cache. Do not add a
database, background worker, or generic workflow framework to support the inventory. See
[dependency inventory](dependency-inventory.md).

## Release policy

The [shared build-tooling policy](build-repos.md#shared-build-tooling-across-the-fleet) also
applies outside `build`-tagged repositories. `buildlib-usage` is implemented in
`xsh/repomod/buildlib_usage.xsh` with its admission data in `fleet/policy/buildlib.toml`. That policy owns the
native XSH archive identity, legacy wheel identity, bootstrap shim identities, and each
active repository's classification: `enrolled` declares entrypoints, whether the bootstrap is
required, and any declared local shim difference; `assess` marks an eligible repository that is
reported informationally; `exempt` requires a reason and a reassessment condition. An active
catalog repository outside the policy is reported as an informational `unclassified` finding.
For `tasks = true` consumers, the rule rejects the legacy wheel in the project,
uv lock and source lock. Declared native archives must match the [native record](../fleet/policy/buildlib.toml)
by filename, digest and size. The bootstrap task lock has its own approved
digest. This check alone cannot establish which version executed.
For legacy Python consumers the rule checks the exact `laputa-buildlib==<approved>` pin in the
`[project]`, optional-dependency, and dependency-group sections, agreement on the approved wheel
identity and digest in `uv.lock` and `sources.lock.json` when present, required bootstrap files and
their approved or declared digests, and declared entrypoints that exist as regular files reached
without symlinks. A consumer that requires the bootstrap and has no `pyproject.toml` (play) is
pinned by the shim's approved `python.lock` alone. The rule reads files only: it never executes consumer scripts, fetches artifacts, starts containers or publishes. Keep
consumer behavior proof separate from static lint, reconcile existing lock-validator semantics,
and preserve stuff's ability to build while its own registries are unavailable.

`fleet/policy/actions.toml` owns approved GitHub Action channels, versions, and commit SHAs.
`fleet/policy/release-policy.toml` owns package release conventions and the `[binary]` native
prerelease target contract (portable and single-OS target sets plus forbidden glibc
markers). Publishing checks require the matching catalog opt-in tag. Update these
policy files when changing approved release rules.

`build-make-targets`, `build-locks`, and `build-release-standard` apply to public repositories
tagged `build` and check the [build repository contract](build-repos.md). `build-make-targets`
requires the root Makefile to define `build`, `verify`, `lint`, and `clean`. `build-locks` requires a
valid `sources.lock.json` and validates `release-budgets.json` and `bootstrap.lock.json` when they
exist. `build-release-standard` requires `.github/workflows/release.yml` to be dispatch-only with a
default-branch preflight, a `release-${{ github.sha }}` tag, the shared release-notes step, a
`gh release create` with `--prerelease`, `--verify-tag`, `--target "$GITHUB_SHA"` and the notes file,
a `sha256sum -c` check of `SHA256SUMS`, and `.tar.xz` archives with `.manifest.json` manifests. `release-archive-format` checks release workflows and their invoked packaging code for nonstandard archives. `fleet/policy/release-policy.toml` holds its exemptions: `[[archive.exemptions]]` names an ecosystem-format asset pattern, and `[[archive.path_exemptions]]` names one `repository`, the `paths` globs whose findings it covers (matched like the `platform-support` exemptions) and a `reason`. Lint reports each path exemption's covered-finding count as an info finding and warns about one that covers nothing so it is removed. The `binary-release-standard` fixer converts the ish packaging template to deterministic `.tar.xz` archives; other shapes require manual changes.

`binary-release-static` checks public tool prereleases that publish Linux ELF files, including fork
workflows. It skips private repositories and tools tagged `macos`. Its release-job smoke runs
after artifact download and before packaging. The ELF checks live once in
`xsh/repomod/binary_static.xsh`: ELF64 with the x86-64 or AArch64 machine, no `PT_INTERP`, and
no `DT_NEEDED`. When the smoke scans an artifact directory it also requires at least one artifact
per Linux architecture; explicit artifact paths are checked individually. The checked-in
`docker/musl/verify-static-elf` and the workflow step are rendered from the same script text, and
a test keeps the image copy byte-identical. The fixer inserts the step when the workflow downloads
artifacts in its prerelease job before publication. It leaves the workflow for manual work when the
job has a verifier step of its own, which may check more than the shared one, or when an image-mode
job doesn't write the linker trace the verifier must read.

After extraction from a package, image or private release, producers can opt in to checking
one named executable with `verify-static-elf --machine x86_64 --sha256 DIGEST PATH`. Supply the
expected SHA-256 of the executable itself from the producer's evidence. The check requires the
named machine and a file-backed executable entry point in an ELF executable or PIE. A declared
`DT_NEEDED` fails even if its library name metadata is missing or malformed. Repeat the check
for every shipped executable and helper on both Linux architectures. Success reports static
ELF structure and byte identity. Pinned musl link provenance and loader-free behavior require
separate producer evidence. Existing prerelease smoke steps remain valid during adoption.

### No glibc in fleet-controlled Linux environments

Owned Linux build stages, CI test userspace, tool bootstraps, base images,
containers, and deployed services must use musl end to end. A musl executable
running its tests on a glibc host does not qualify the test environment: tools
can choose native libraries by host libc instead of the selected executable.
Install build/test dependencies from the approved musl image and package locks;
exclude GNU/glibc prebuilt targets, `gcompat`, and separate glibc loaders from
those environments. This rule is separate from the static requirement below:
Alpine or a dynamic musl test dependency is not evidence that a shipped product
links statically.

The intended end state is a musl-native runner for owned Linux CI. During the
transition, provider runner control planes that cannot yet be replaced may only
orchestrate a pinned musl guest/container. Record any remaining host-side owned
bootstrap as migration debt; move tool acquisition, builds, packaging, and
tests inside the musl boundary rather than adopting the host as an oracle.
Keep externally mandated upstream compatibility checks and historical
benchmarks isolated from the owned build and release paths. Where an owned
check still depends on glibc, retire that dependency or prove a matched musl
replacement before removing the control; it is not an enduring exception.
No host OS replacement or service rollout is authorized by this policy.

Start with the existing toolchain and static-ELF gates. Inventory the real
execution stages and final image, verify both architecture manifests and
installed package/ELF evidence, and run each consumer's normal tests using the
actual selected toolchain. Detect the dynamic interpreter, shared dependency
closure and GNU symbol requirements rather than relying on image names or a
version string. Add a glibc negative control before claiming enforcement.
Track remaining sources in the [fleet roadmap](roadmap.md#node-runtime-consolidation-pass-2026-12-11);
do not call a fleet-wide migration complete until owned consumers and runners
are verified. Leave production switches to the separate rollout process.

### Static musl for owned Linux builds

The [P0 native runtime migration](roadmap.md#consumer-owned-crabc-runtime-p0)
requires Crabc libc and its native allocator through the final link. Verify
the new provider path before removing the old gate. While a Linux executable
still uses musl, its release must meet the following transitional contract.

Every unmigrated Linux-native executable we build and ship must link musl statically by default. The owner decision of 2026-12-16 permits a narrowly scoped product-contract exception for Node and CPython where their existing in-process native module/embedding ABI requires dynamic musl; do not commission alternative loaders or drop supported functionality to satisfy static linkage. Keep exact musl dependency closure, ABI and consumer smoke requirements. These products remain explicit dynamic exceptions, not static passes. The exception is executable: `release-policy.toml` `[[binary.dynamic_musl]]` names each approved product, its executables and its necessary modules, and `scripts/dynamic_musl_cli.xsh` qualifies the exact locked archive (see [Dynamic-musl exceptions](#dynamic-musl-exceptions)). It is not a static pass and grants no other product a bypass. This
includes main programs, interpreters, toolchain binaries, helpers and subprocesses,
regardless of whether the product ships as an archive, package, container image,
or private artifact. A dynamically linked musl executable is migration debt, not
compliance. Bundling a loader, depending on Alpine, or making a launcher invoke
a packaged loader does not satisfy the requirement. Non-Linux products keep their
native linkage. Build-only upstream tools and third-party fixtures are not first-party
deliverables and must not be relabeled to exempt a shipped helper.

Verify the final packaged bytes, not just linker flags or an artifact name. Reuse
`binary-release-static` and `verify-static-elf`; require the expected ELF machine,
no `PT_INTERP` and no `DT_NEEDED` on shipped executables. Separately require pinned
musl build/link evidence for the bytes checked; a static ELF by itself could have
been built with another libc. Verify the package's actual entry points and helpers
from a loader-free runtime and run the producer's normal behavior tests for each
shipped Linux architecture. An archive-level checksum, static startup or a build
on one architecture is not proof for the others.

Do not classify shared-library plugins, object files or static archives as
executables to make an ELF check pass. For a product that ships a necessary shared
module, document and qualify its module/host ABI and dependency closure against the
same no-host-libc requirement. If the static host cannot support that runtime
contract, keep the producer migration open. Do not remove functionality, weaken
sandboxing, or hide dynamic helpers to obtain a pass.

New Linux deliverables and migrated producers must pass before promotion. Inventory
already-published dynamic products and missing evidence in owning roadmaps, then
migrate in checked batches without breaking consumers of old versions. Expand the
existing gate to cover owned Linux deliverables beyond public tool prereleases;
do not create a second verifier or say the fleet is green while artifacts remain
unverified. No automatic release, production rollout, pin change, or destruction
of old artifacts.

The [first cohort](evidence/static-musl-cohort.md) records the exact sampled releases,
ELF results, and remaining provenance and runtime gaps.

`binary-release-notes` requires every public tool prerelease to publish a changelog. The
notes list each commit from the newest non-draft release to the triggering SHA, oldest first, as
`- <12-hex sha> <subject>`, and end with a compare link. The step builds them from the GitHub
compare API, so the release job does not need a checkout. With no earlier release, the notes
record an initial release. When the triggering SHA is not ahead of the previous release, the step
fails, because a diverged history has no single changelog. GitHub's `--generate-notes` is not
used because it lists merged pull requests, and these repositories commit directly to the default
branch. The fixer inserts the step text from `xsh/repomod/binary_notes.xsh` before the
`gh release create` step and adds the `--notes-file` flag. A drifted copy of the step is reported
and replaced. Publishers that use `softprops/action-gh-release` are manual findings.

An image-mode builder, whose Dockerfile starts from the published canonical image by digest, must
pass `--trace "$RUNNER_TEMP/linker-trace"` to the verifier. The trace must name the builder's
`/usr/lib/libc.a` and CRT objects, and it must not contain a rustup self-contained path, a
prebuilt `rustlib` path, or a glibc path. A `rustlib` path counts as built by the link only when
it is relative and stays inside the link directory, as in Chromium's in-tree
`local_rustc_sysroot`, which compiles the standard library from source. Pinned-mode builders may omit the trace until they migrate. The
verifier never executes a release artifact; the owner-run canary runs each repository's own smoke
command on the target instead.

Action checks live in `xsh/repomod/action_policy.xsh` and their fixes in `xsh/repomod/action_fix.xsh`.
Package checks live in `xsh/repomod/release_policy.xsh`.
Rules inspect repository files but do not install dependencies, build projects, or execute release
scripts. Use offline fixtures under `tests/` for policy behavior. Tests use local Git repositories
and fake GitHub responses. Follow the commands in [AGENTS.md](../AGENTS.md).

`gha-settings` requires the shared concurrency group (G001), cancellation
(G002), and `bash -euo pipefail {0}` defaults (G003) in every GitHub workflow.
The group gives a pull request one run, cancelled by its next commit, and gives pushes to a branch
one running and one waiting: GitHub drops a waiting run when a newer push arrives, so a burst of
merges tests its first and last commits. A dropped commit has no result of its own, so a release
gate reads the newest one. The earlier group, which ends in `github.head_ref || github.run_id` and
runs every push in full, is still accepted; move a workflow off it when its repository has many
pushes to its default branch.
A workflow with a `workflow_call` trigger may put a literal prefix before the shared group: inside a
call `github.workflow` names the caller, so the bare group would cancel or deadlock its own caller.
For `release.yml` and `release.yaml`, the
[Buildlib release gate](https://github.com/laputa-systems/buildlib/blob/main/README.md)
also permits `release-${{ github.event.workflow_run.head_sha || github.sha }}`
with `cancel-in-progress: false` for `workflow_run` and optional manual dispatch.
This serializes runs for the same commit when several upstream checks finish.
The fixer leaves concurrency in these two files for manual review. Replacing a
custom release group with a run ID could allow simultaneous publication.
Scheduled jobs can also need a single writer. A workflow triggered only by
`schedule` and optionally `workflow_dispatch` may use its filename without
the extension as a literal group with `cancel-in-progress: false`. For example,
`outside-watch.yml` in Stats must finish checking for an incident before another
run can open one. The fixer leaves existing scheduled concurrency for review.
Invalid settings still produce findings. Shell defaults remain repairable.
It validates the result with `workflow-lint`.
Findings carry the file, line, column, and code; `lint` prints the
`file line:col CODE` format and each code's description as a legend. `gha-triggers`
requires `push` to scope branches to the local default branch whenever `pull_request`
is present, so a commit pushed to a PR branch runs CI once. Its fixer resolves the
default branch from local Git and leaves an unactionable manual finding when it cannot.
It also keeps ticket and prose pull requests light. In a repository with
its own `fleet-policy` workflow, every other pull request workflow must list `work/**` in
`paths-ignore`, because `fleet-policy` checks those records. Repositories in
the `docs` list of `fleet/policy/ci-paths.toml` also ignore `docs/**`, `TODO.md` and `AGENTS.md`
outside their lint workflow. The narrower `roadmap` list excludes only
`docs/roadmap.md` from product checks while retaining lint and all other docs.
Add a repository there only after searching it: a build
or test that reads its own docs must keep running. The same file lists repositories
whose required check is a product job; a skipped workflow would leave it pending. The
rule filters default-branch pushes only for an audited repository and product workflow
listed under `[nonrelease]` in that file. Check that the repository cuts no releases
and that product tests read none of the ignored paths. The product and reader workflows
must be the only two workflows, both targeting the same default branch. The policy
workflow must cover every push there. Adding another workflow invalidates that
qualification. Restore full product pushes before introducing releases. Outside lint, the filter
also covers `fleet-policy.yml`, so raising its pin runs no product CI. The fixer adds the
filter to a trigger that has none and extends one it wrote; other filters are left alone.

Stuff's release preflight keeps its check for red or unfinished runs on the
requested SHA. It also walks the default branch's first parents from that
checkout, evaluating each diff separately with the CI path table. Only a
change that selects no product group can inherit evidence. A mixed commit,
a move out of a covered directory or an unrecognized path ends the walk.
The nearest product change must have a successful default-branch push of
`.github/workflows/ci.yml`. On its latest attempt, the release preflight checks
each required job against the run, attempt and commit. Both paths require
`gate`, `changes`, `fleet-policy` and both Linux `python-free` jobs.

- A fleet-only run also requires `fleet-tests`.
- A full run requires `rust (ubuntu-26.04)`, `pipeline-independence`,
  `worker-runtime` and both Linux architectures for each of `ecosystem-smoke`,
  `mypypi-linux-native` and `dynamic-musl`. This also applies when a full build
  ran for a fleet change.

Missing history, truncated pages, duplicate required jobs or a skipped
required job fail preflight. The preflight only reads evidence. It never
starts a release.

`laputa-systems/xts` filters its default-branch pushes. `joshuarli/iphone`
qualifies and takes the filter with its next change. A review on 2027-01-02 of
the 105 repositories with a `fleet-policy` workflow left the rest unfiltered:

- `laputa-systems/laputa-ui-dashboard` is published to npm from its default branch.
- `laputa-systems/xd` is paused.
- The other 101 have more than one workflow beside `fleet-policy`, so they do
  not meet the two-workflow rule above.

`gha-macos` requires GitHub Actions macOS runners to use the `xcode-27` image
(`xcode-27` or `xcode-27-xlarge`); it flags `macos-latest`, version-pinned macOS labels, and
other `xcode-*` labels in runner declarations and matrix values. Its fixer rewrites them to
`xcode-27`, mapping an `-xlarge` suffix to `xcode-27-xlarge`. Intel labels have no
`xcode-27` image (the image is Apple Silicon only), so they stay unchanged. `gha-ubuntu` requires
`ubuntu-26.04` or `ubuntu-26.04-arm`; `ubuntu-latest` is banned so a job never silently moves
between Ubuntu releases. Its fixer keeps each job's architecture: ARM labels become
`ubuntu-26.04-arm`, and `ubuntu-latest` and the other x86 labels become `ubuntu-26.04`.
Moving a job to ARM is a manual change, because a fixer cannot tell whether the job builds or
runs x86 code. An ARM label on a job or matrix entry that mentions `linux/amd64` is reported and
moved to `ubuntu-26.04`, because an ARM runner cannot execute those images. Both runner rules skip
repositories tagged `fork`, which keep their upstream workflows.
`gha-syntax` validates GitHub Actions files offline with `workflow-lint` and checks direct
action refs against `fleet/policy/actions.toml`.
`no-formatters` rejects formatter
commands, formatter dependencies, and formatter configuration files. Ruff lint commands such as
`ruff check` remain allowed. Ruff's format command and format configuration are banned. The rule
also bans SwiftLint commands, configuration, and `Package.swift` dependencies. Use
[swift-bylaws](https://github.com/joshuarli/swift-bylaws) for Swift project rules. `mdtool`
runs the read-only documentation audit at `~/.local/bin/mdtool` for each repository,
except repositories tagged `fork`, which are exempt. Set `REPOMOD_MDTOOL` to an
absolute executable path to qualify a published revision without replacing the
installed tool. An unavailable command or a timeout after 180 seconds is an
operational failure. Both rules skip paths under directories
excluded from the Cargo workspace, since vendored fork crates are not maintained documentation.
mdtool's consumer advisories (C001, C002, C003) say that code reads or embeds a document, so they
are not repository defects and `mdtool` does not report them. A README title that is the repository's own name is not a developer-topic
heading (T003), so `node-build` is not flagged for containing "build".
`workflow-redundancy` flags a workflow other than `lint.yml` or `lint.yaml` that runs `make lint` as a
`run` command when the lint workflow also runs it and the two workflows share a trigger event. Lookalikes such as
a `lint-fix` target, `echo make lint`, or step names do not count, and a workflow whose triggers cannot be read is
skipped. The finding is not fixable because choosing which workflow keeps the step is a human decision.
`mirrored-docs` compares `.agents/skills` with `.claude/skills`, and the `agents` directories under `.agents/` and `.claude/`.
For each path that is a regular file in both trees with identical bytes it reports the `.claude` copy; the
owner makes one tree a symlink to the other. Symlinks, files present in only one tree, and files that differ
are not reported, and repositories tagged `fork` are skipped. The finding is not fixable.
`generated-artifacts` reports tracked build outputs and requires ignore coverage for
language artifact directories. Operating-system metadata files such as `.DS_Store` and
`Thumbs.db` are environment noise covered by the global ignore file, so the rule does not
require in-repository patterns for them. Its fixer appends missing language patterns to the end of
a regular or absent root `.gitignore`, preserving existing content; a symlinked `.gitignore` and
tracked outputs stay manual findings.

`apple-tools` warns where tracked build files call a program that needs Xcode or the Command Line
Tools (`xcrun`, `xcodebuild`, `xcode-select`, `install_name_tool`, `otool`, `lipo`,
`dsymutil`), use a path inside their directories, or select an `xcode-*` runner. In a repository
whose Cargo configuration links macOS with `rust-lld`, it also warns about `-Wl,` arguments, which
`rust-lld` rejects, and about overrides of the macOS linker. It reads workflows, Makefiles, shell,
XSH and Rust, and skips vendored, fixture and Linux-named paths. `codesign` is part of macOS and is
allowed. `fleet/policy/apple-tools.toml` keeps the rule advisory with `enforce = false` and holds
`[[exception]]` entries with `repository`, `path`, `code`, `owner`, `reason` and `removal`; an
exception that matches nothing is an error.

`generated-artifacts` and `no-formatters` accept path-scoped exemptions for upstream trees that a
repository carries byte for byte. `fleet/policy/generated-artifacts.toml` and
`fleet/policy/no-formatters.toml` hold `version = 1` and `[[exempt]]` entries in the format of
`fleet/policy/platforms.toml` (`repository`, `reason`, optional `paths`; `[[fleet_exempt]]` covers
`paths` in every repository), parsed and applied by `xsh/repomod/path_exemptions.xsh`, which
`platform-support` shares. Globs match like the `platform-support` exemptions. `generated-artifacts`
exempts artifact paths before it groups them by artifact, so an artifact of the same kind outside the
exempted paths is still reported. A missing policy file holds no exemptions. Lint reports each entry's covered-finding
count as an `info` finding against its policy file and warns about an entry that covers nothing.
Prefer these over a catalog `ignore`, which silences the rule for the whole repository: the rattle
fork exempts `antt/**`, `rattle/**` and `x86-model/**` this way and keeps both rules on its own files.

## GitHub Actions lockfiles

Keep usr's [lock-aware workflow-lint](https://github.com/joshuarli/usr/blob/5a2b3b29fec74461775a1846c5165cfb6439c694/tools/workflow-lint/README.md)
on `PATH` with support for `$/` local references. The `gha-syntax` rule runs
`workflow-lint --profile=default --format=json` on
workflows and action metadata. Workflow fixers use the `correctness` profile to validate
their edits.

For each remote `uses:` reference in a workflow or composite action file, repomod checks approval against
`fleet/policy/actions.toml`. Pin the repository once, including for subactions.
For example, the mutation lane requires the full `laputa-systems/buildlib/setup`
step but looks up `laputa-systems/buildlib` in policy and the workflow lock.
An inline SHA passes if it equals the approved SHA. A tag
in a workflow step passes if the workflow lists it in `.github/workflows/actions.lock`
and the dependency resolves to the approved SHA, provided the catalog version is a full
release tag distinct from its channel. Actions with moving catalog versions require an
approved inline SHA. Missing approval requires catalog review.
Local paths and Docker references are outside the catalog check.

In repositories with `.github/workflows/actions.lock`, `gha-syntax` flags `./` calls
to local actions that invoke remote actions directly or through other local actions.
Use `$/` to run the local action from the workflow's commit and include its remote
dependencies in the lock. Local actions with no remote dependencies do not require migration.

Repomod fixers use the catalog release tag for eligible workflow steps, preserve action
subpaths, and remove old inline version annotations when moving a pin into the lockfile.
Workflow steps with moving catalog versions, composite steps, and remote reusable workflow
calls use the approved inline SHA. The fixers share an authenticated
`gh actions-lock` step in a detached scratch worktree under `.work/tmp` or the configured
`TMPDIR`. The `gha-syntax` fixer rewrites nested `./` calls in `.github/actions/`
action metadata before passing `--migrate-local-actions` to update workflow references
and regenerate the lock for affected workflows. Lock generation verifies the direct
dependencies listed under `workflows:` against the catalog and refuses to move an
existing direct dependency without approval.
The lockfile records transitive dependencies at the refs selected by their parent actions.
Existing lock coverage for workflows outside the fix is preserved. Repomod validates the
resulting workflow, action metadata, and lockfile changes as a file plan before committing them. Lint runs
offline and lockfile generation uses GitHub.

`gha-lint-workflow` requires every repository to have `.github/workflows/lint.yml` (or
`lint.yaml`) that runs `make lint`. Its fixer creates the workflow from a template pinned to the
current `fleet/policy/actions.toml` checkout when it is missing, provisioning the lint toolchain from the
approved pins (`astral-sh/setup-uv` with the approved uv and Python 3.15 for Python sources,
`pnpm/setup` with the approved pnpm and Node for TypeScript sources; Rust resolves its pinned
toolchain file via rustup with no setup step). A present workflow that does not run
`make lint` is a manual finding. `make-lint-target` requires a root `Makefile` that defines a
`lint` target, and pins the linter by detected language: `cargo check` with warnings denied for Rust
(the fleet does not use Clippy), `ruff`
for Python (never `flake8`), and `oxlint` (or a `pnpm`/`npm` `lint`/`check` script, which
`typescript-stack` already pins to Oxlint) for TypeScript. The rest of the lint command
stays a per-repository human choice, so a missing Makefile or a missing target is always
manual: add the target running the repository's linters as a non-mutating check.
`make-lint-target` rejects `--fix` in the lint recipe. Linter versions ride the existing
pins: the `rust-toolchain` nightly for `cargo check`, `fleet/policy/python-tools.toml` for ruff, and
`fleet/policy/typescript-tools.toml` for oxlint. `make-clean-target` checks for a root
Makefile `clean` target. Each repository defines which generated outputs the command owns.
In a disposable checkout, prove that `make clean` removes those outputs, preserves tracked
fixtures and unrelated local state, and succeeds when repeated. Recipe safety needs that
behavioral check. Repomod only inspects the entrypoint and has no generic clean fixer.
`make-test-target` checks for a declared root `test` rule across the catalog,
including repositories with local-only verification. A `.PHONY` entry alone
does not satisfy it. Choose the native tests for each repository and verify
that the target exercises its bounded Change suite.

## Fleet policy

Stuff's unfiltered `fleet-policy` CI job checks the pull request merge tree or
push revision against its exact base. The two pinned checkouts run the preceding
and proposed checkers against the same candidate. The first rollout bootstraps
from the existing convergence checker. A skipped or failed job blocks `gate`
even when the build filter excludes other jobs. Branch enforcement requires
an independent server rule. Keep deployment and release gates in place.

The [convergence policy](../fleet/policy/convergence.toml) selects source
ratchets by existing rule ID. The candidate catalog must load before they run.
This catches a campaign or policy naming an unregistered repository even
when the dependency inventory has not changed. Run the [inventory comparison](dependency-dashboard.md#convergence)
with `FLEET_POLICY_BASE_TREE` pointing to a clean checkout of the base and
`GITHUB_REPOSITORY` set to the enrolled repository and `GITHUB_SHA` to the
candidate commit. The regular fleet sweep
still reports migration debt. Stale snapshots, unknown compiler use and
incomplete coverage do not certify execution.

An enrollment is a required destination. Measure deployment separately. Run
`fleet/repomod fix --rule fleet-policy --repo OWNER/REPO --dry-run` to check
selection, then replace `--dry-run` with `--no-mirror --no-auto-merge` to
open a reviewed change from the canonical checkout. The explicit fixer
creates a missing [workflow](../fleet/policy/fleet-policy.yml) or upgrades
an exact match for the pre-reader template in public consumers. A repository runs the rules
of the revision it pins, so a new rule reaches it only with a new pin.
`fleet/policy/fleet-policy.minimum` names the oldest revision a consumer may pin. Raise it
when a rule must reach every repository; lint then reports older pins and the fixer moves
them to the current revision. The old
workflow still fails lint until upgraded. Retire the frozen template once
the last enrolled consumer migrates. Customized jobs need manual review.
Stuff and XSH use integrated jobs.
With an existing Actions lock, generate coverage for the new workflow
and verify the resolved checkout commit. Otherwise use the approved inline SHA.

Require a successful job on the proposed merge and default-branch revision.
Verify the tree, check publisher and both workflow inputs before enabling
the strict server rule. Audit with `fleet/repomod lint --repo OWNER/REPO
--rule fleet-policy --rule github-protection --strict`. The check compares
the entire tracked scripting surface to the event base even for a consumer
without a historical migration baseline. The periodic inventory retains its
separate fixed baselines.

Run the dedicated `fleet-policy` job with read-only contents permission on
every pull request and default-branch push. Use three sibling checkouts. Pin Stuff
to a reviewed full commit SHA in `policy`, check out `github.sha` in
`candidate`, and check out the pull request base or push `before` revision in
`previous`. Disable credential persistence for all three. A composite loaded
from a separate checkout can hide its nested actions from the lock generator.

Run the [shared checker](../xsh/repomod/convergence_check.xsh) from `policy`
with `POLICY_BASE` set to that base SHA and `FLEET_POLICY_BASE_TREE` set to
the absolute path of `previous`.

```sh
fleet/xsh xsh/repomod/convergence_check.xsh -- "$POLICY_BASE" --root "$GITHUB_WORKSPACE/candidate"
```

The consumer supplies source files, never the rule definitions or runtime.
Only Stuff validates its catalog and compares centralized inventory records.
The consumer check rejects new source debt, including changes hidden behind
a consumer-local copy of the policy. It cannot certify compiler execution
or enforce its own presence on the server.

## Compile cache

`compile-cache` reports Cargo jobs that lack buildlib's `kache-restore` before the first compile
step or `kache-save` after the last one. It recognizes direct Cargo commands and root Makefile
recipes, including their named prerequisites. It reports warnings during rollout. Commands hidden
inside reusable workflows, separate scripts, and generated Make recipes need manual inspection.
`fleet/policy/compile-cache.toml` holds the exemptions. Unchanged legacy rows
are debt. New or changed rows require `repository`, workflow `file`, `job`,
a concrete `reason`, removal condition in `reassess`, `ticket` linking to a
producer issue or pinned ticket and an owner-approved `review` point.
The checker verifies scope, reference shape and presence. Reviewers verify
authority and the technical blocker. Remove rows that no longer match a finding.
Provide a non-publishing qualification mode for release-only jobs.

`cache-read-without-write` reports a workflow job that reads a cache without writing it. A buildx
`cache-from` input or `--cache-from` flag needs a `cache-to` in the same job with the same backend
identity: the `scope` for `type=gha` (default `buildkit`), the `ref` and other parameters for
`type=registry`, and the remaining parameters for other backends, where `local` differs only in
`src` and `dest` and `mode` is ignored. An `actions/cache/restore` step needs an
`actions/cache/save` in the same job. A read and a write in different jobs do not match. Step
conditions are not evaluated, and composite actions, reusable workflows and cache flags assembled
at runtime are outside the static check. Findings are warnings.

`pytest-parallel` reports a Python repository's test entrypoint that runs pytest without the owned
`joshuarli-pytest-parallel` runner, or that runs it with `--serial`, `-j 0`, `-p no:parallel`, or a
pytest-xdist `-n`, because a serial run does not install the runner's socket network guard. A serial
`PYTEST_ADDOPTS` or `tool.pytest.ini_options.addopts` is reported the same way. The rule reads
workflow `run` steps with their `working-directory` and `PYTEST_ADDOPTS`, the root Makefile `test`
and `test-ci` recipes with their literal prerequisites, and shell scripts those commands invoke
through checkout-relative paths that resolve inside the worktree.
The producer's own repository is skipped. Dynamic working directories and environment, Make
includes or `eval`, invalid `pyproject.toml`, and unreadable scripts are operational findings.
Commands hidden in container images, tox or nox, shell functions and variables, and reusable
workflows are outside the static view and need manual inspection.

`test-network-isolation` reports a workflow job whose tests run with network access. The
`pytest-parallel` guard covers only Python's socket API, so this rule checks for an OS-level
network denial around everything a job's test step runs. A job runs tests when a POSIX-shell `run`
step invokes `make test` or `make test-*`, or a runner directly: `cargo test` or `nextest`,
`pytest`, `python -m unittest`, `vitest`, a package-manager `test` script, `node --test`,
`go test`, `zig build test`, `swift test`, or `ctest`. The rule recognizes the denials the fleet
uses: `docker`, `podman`, or `nerdctl` `run`, `create`, or `build` with `--network none` or
`--net none`; `unshare` with a network namespace (`-n`, `--net`, or a cluster such as `-rn`);
`bwrap --unshare-net`, or `--unshare-all` without `--share-net`; and `sandbox-exec` with the
`no-network` or `no-internet` profile, or a profile that denies `network*` or `network-outbound`
or denies by default without allowing network. It follows the step's `working-directory`, the
selected Make targets with their literal prerequisites and both branches of Make conditionals,
recursive `make` and `$(MAKE)` calls, `sh -c` strings, and repository shell scripts, up to four
levels of nesting; it does not follow symlinks or paths that resolve outside the repository. A
script whose denial wraps `"$@"`, such as an `offline-run.sh` wrapper, isolates the command passed
to it. Commands that cannot reach the network themselves (file and text utilities,
shell builtins, local `git` subcommands, container `rm` or `inspect`) are ignored. Any other
command outside a denial counts as network access, including dependency installs and image builds
inside the test target. Findings are warnings, one per job, naming the first exposed command and
the number of others. A job `container` is not a denial, because GitHub does not accept
`--network` in its `options`. Isolation applied inside a program (a Python or TypeScript harness
that starts its children in a namespace), dynamic commands such as `$python` or `$(CARGO)`, Make
includes, reusable workflows, and composite actions are outside the static view and report as
network access: move the denial into the Make recipe, or record a catalog override with its reason.
A job that needs the network to prove what it tests gets an `[[exempt]]` entry in
`fleet/policy/network-isolation.toml` with its `repository`, workflow `file`, `job` and `reason`, all
required. An entry whose job no longer exists, or no longer runs a test with network access, is an
error.

During the cache rollout, run `repomod fix --rule compile-cache --repo OWNER/REPO --no-auto-merge`
for a selected consumer. The fixer handles native Cargo jobs and simple root Make recipes that
invoke Cargo directly. Existing caches, cross-compilation, matrices, and container jobs need a
manual plan. Run a successful cold job and confirm that the store was saved before rerunning the
same commit to measure a warm job.

`owned-command-selection` reports a hosted job that invokes a declared owned command before
an unconditional pinned `buildlib/setup` step selects the producer release from a repository lock.
It checks literal command starts on shell lines; `meson` and `ninja` resolve to the `gluon` pin. Commands
of a producer that installs dev-host launchers from `bin` directories (usr's `sh`, `bash` and
`docker` shims) are not checked, because a hosted runner runs its own commands of those names and
buildlib cannot lock the launchers. Commands inside scripts, evaluated shell syntax,
and container jobs still need runtime canaries. Container jobs are not checked until buildlib
setup can install into a container (buildlib BLIB-11), and upstream workflow files in forks are not read.
The rule reports warnings while coverage grows.

Its fixer adds the approved release to `.github/tools.lock.json` and selects it through the
pinned `buildlib/setup` step. When the job has no setup step, it inserts one before the first
step that runs a missing command; when one unconditional setup step reading that lock already runs
earlier, it appends the tools to its `tools` input. It bumps the workflow's setup pins to the
approved buildlib release, and `python3` selects the owned `cpython`. The fixer edits text in
place and refuses a rewrite whose parsed workflow differs from the intended change. A finding
stays manual, and says why after `manual:`, when the fix PR could not prove the change or the
edit is not mechanical: no approved release or buildlib tool (`gh`), a workflow
that does not run on `pull_request` or whose path filters skip the changed files (release and
dispatch-only workflows), a conditional job, a `runs-on` that is not one literal
`ubuntu-26.04`, `ubuntu-26.04-arm` or `xcode-27` runner with an asset for every tool, no
checkout before the command, a setup step that is repeated, conditional, later than the command
or reads another lock, a lock that pins another release (run the `tools-lock` fixer first), and
buildlib's own workflows. A repository with a workflow it cannot read or parse gets no plan.

`pins refresh` fetches stable releases and commit SHAs for `fleet/policy/actions.toml`.
`--only actions|python|typescript|musl` restricts the run to one
pin domain, and `--check` reports the files that would change without writing them (exit 1 on
drift). A failing fetch or malformed source exits 2 and writes nothing.

## Musl toolchain lock

`fleet/policy/musl-toolchain.toml` is the single approved lock for musl Linux build inputs. It owns:

- the upstream musl release and release date;
- the `stable` Alpine channel, with the approved `image` tag, index digest,
  per-architecture (`amd64`, `arm64`) manifest digests, and Alpine release;
- the exact direct `apk` versions per architecture (`x86_64`, `aarch64`);
- the LLVM, mold, and rustup version and archive pins with SHA256 checksums;
- the bespoke builder adapters (`python-build`, `cmake-build`, `chromium-build`,
  `node-build`, `git-build`, and `zzz`);
- an optional `[image]` reference and digest for the published canonical builder.

Alpine edge is not approved. Edge keeps only the newest revision of each package, so exact
pins against it break whenever a package is rebuilt. Builders use the stable channel.
Start from the approved Alpine base and add the packages the build commands
need with their dependency closure. Keep qualification-only packages scoped
to the tests that use them.
The shared contract pins base digests, direct APK versions, and toolchain archive checksums.
It does not guarantee the complete transitive APK closure or offline installation. Bespoke
builders retain their own closure and qualification machinery.

The loader rejects a lock whose version is not `1`, whose only channel is not `stable`, whose
digests are not `sha256:` values with 64 lowercase hex characters, whose
`musl` and `musl-dev` versions differ within a channel and architecture, whose musl package
does not match the upstream release, whose adapter kind or fields are unknown, or whose
adapter paths escape the repository. The `stable` branch is an Alpine major/minor line.

`pins refresh --only musl` reads the musl release page, the stable main and
community `APKINDEX` files for both architectures, and the Docker image metadata for the
approved image. It parses `P:`/`V:`/`S:` records directly rather than shelling out to
`apk`, keeps the approved package set, and verifies that each package still exists. Unrelated
packages that appear more than once in an index do not affect the approved set. A missing
package, a malformed index, a failed fetch, a Docker failure, or a rendered lock that does not
round-trip fails the refresh without writing.

The refresh updates the upstream release, channel digests, manifests, Alpine releases, and
package versions. It preserves the manually owned LLVM, mold, and rustup versions and
checksums; those bumps are explicit, checksum-verified edits. The stable channel
approves one immutable patch, so `pins refresh --only musl` prints the current release of the
moving `alpine:<branch>` tag as an observation but does not write it. A newer branch patch
does not fail `--check`; a newer musl package revision, a changed channel digest, or a stale
approved image does. To approve a newer patch, update `image` and `index_digest`, refresh,
build the canonical image, and run its smoke test. The package table covers every package the
conventional builders, tansu, and `git-build` install directly; add a package only when a
real builder uses it, with its live index version.

`linux-musl-toolchain` enforces the lock at error severity. It applies to every repository,
returns no findings when no musl builder exists, and skips private, `fork`, and
`macos` repositories. It scans regular `Dockerfile`, `Dockerfile.*`, `*.Dockerfile`, and
`docker/*.Dockerfile` files outside build, vendor, and fixture trees, plus builders named by
release or CI workflows that build a Linux musl target. A Dockerfile is in scope when its raw
text mentions musl or when its referencing workflow step mentions musl or the file does.
An Alpine Edge base or an Edge APK repository in an `apk add` override or a shell redirect to
`/etc/apk/repositories` also puts the Dockerfile in scope. The check resolves Dockerfile build
argument defaults. A workflow that declares Alpine Edge as a job container, service image,
or `docker://` step gets a manual finding at the corresponding image field.

For every in-scope Dockerfile, each Alpine base must carry the approved stable digest
(the index digest, or the per-architecture manifest for a `--platform` stage). An
`alpine:edge` base is a manual finding; the fixer does not move it to stable, because the
stable package set can differ. `ARG` defaults are resolved, so a build
argument that controls a base image or package version must carry an approved default.
Every `apk add` package must be an exact `name=version`; `musl` and `musl-dev` must equal the
channel, other packages must equal the lock when it records them, and an unrecorded package
requires an exact pin plus a manual finding to add it to the table. Architecture-specific
versions require an architecture-conditional argument. A `--repository` other than the stuff
Alpine repository's `main` and `community` URLs, or a direct `.apk` URL, is a finding. CMake's controller supplies local, hash-verified APKs to
an offline Docker build. Its adapter checks the Dockerfile's base and requires stable
repository URLs, sizes, and SHA-256 digests for the locked APKs on both architectures.
The OpenSSL CLI used by qualification must also come from the approved stable branch.
Musl builders must not use `apt-get`, a Debian or Ubuntu
final stage, or an `unknown-linux-gnu` target; `chromium-build` may keep its digest-pinned
Debian compiler-host stage and its documented `x86_64-unknown-linux-gnu` compiler-layout
symlink. Remote installers must be versioned archives with SHA256 verification. A binary
prerelease that builds Linux musl targets on `ubuntu-*` must use a container or Docker; the
`zzz` adapter is exempt once its Zig archive is checksum-pinned.

The full Rust release-builder contract applies when a Rust repository has a binary
prerelease contract. It keeps the versioned rustup and `llvm-prebuilt-musl` archives with
checksums, both musl targets, `rust-src`, `musl-cargo`, the CRT stubs, and `libutil.a`, and
requires the root Makefile's `release` or `dist` recipe to build std with `-Z build-std=std`
and `-Z build-std-features=`. The LLVM, mold, and rustup versions in `ARG` defaults or
literal archive URLs must equal the lock. The canonical image builds musl libc from the
locked source with clang and installs no `gcc` package, so released Linux ELFs carry no GCC
runtime dependency and no `GCC:` `.comment` entry; the shared `verify-static-elf` step enforces
both. `libgcc` stays installed only because the host `rustc`, `cargo`, and `mold` binaries link
`libgcc_s.so.1`, and `/usr/lib/libgcc_s.so` links it for the host proc-macro dylibs of every toolchain rustup installs. A Rust builder without that contract, such as a
CI check image or benchmark image, is checked only for its base digest and package pins.

Each adapter has its own check. `python-build` validates the `bootstrap.lock.json` release,
index and image digests, and both architectures' musl and musl-dev closure entries.
`chromium-build` checks the headless AMD64 package lock, the approved Alpine
`BASE_IMAGE` digest, and the compiler-host stage digest. For archive-backed
installs, the Dockerfile must install from the named APK context with networking
disabled, and the lock must record the approved `musl` and `musl-dev` APKs
with stable URLs, hashes, and sizes.
`node-build` validates `ALPINE_AMD64` and the workflow's `apk add` versions. `git-build`
requires exact package pins. `zzz` requires the approved Zig version and a verified archive
checksum. Adapter mismatches are manual findings that name the repository's own refresh
command; none of them rewrites a generated lock.

When `[alpine_image]` names the fleet Alpine root, every stock Alpine base the rule checks is
also a warning: a Dockerfile stage on stock `alpine`, the `python-build`
bootstrap lock's stock index digest, and the `chromium-build` `BASE_IMAGE`. Stock Alpine ships
`libssl3` and `libcrypto3` because its apk-tools links them; the fleet root ships neither, and
`chromium-build` may name it as `BASE_IMAGE`. The warning names the fleet root and is never
fixed automatically, because moving a stage can change what its `apk add` resolves. A
`[[stock_alpine_exemptions]]` entry in `fleet/policy/musl-toolchain.toml` (`repository`,
`paths`, `reason`) exempts the named files of one repository; the rule then reports an
`info` finding with the count, and a `warning` for an entry that exempts nothing.
Exemptions are owner decisions.

The fixer rewrites the base digest and exact package versions in conventional builders and
tansu, preserving formatting, comments, and multi-stage structure. It accepts `Dockerfile`,
`Dockerfile.*`, and `*.Dockerfile` at any depth in the rule's scan. For a canonical image
set through a single global build argument with a literal default, the fixer updates the
default so the stage still accepts build-argument overrides. It only edits packages when
every package in the file has an approved version.

An `[owner_rebuilds."OWNER/REPO"]` table maps exact repository-relative Dockerfile paths
to rebuild instructions for consumers that lock those files. Lint still reports stale pins
and includes the owner instructions. For example, XSH's CI checks the hash of
`Dockerfile.test` in `dev/images.lock`.

The fixer may rewrite the `node-build` workflow's
`apk add` line when every package there is approved, and it adds the approved checksum to the
`zzz` download. Bespoke lock mismatches stay manual. The dependency inventory records the
pins on each consumer's synced default branch and is refreshed with
[`repomod deps snapshot`](dependency-inventory.md#deps-snapshot).

## Alpine package repository

`alpine-apk-repository` keeps pinned Alpine packages installable after Alpine deletes the revision
they pin. It reads `mirror/alpine.toml` and the approved `[artifacts] alpine` URL in
`fleet/registries.toml`, applies to every repository, and skips forks. It scans tracked
Dockerfiles, shell scripts, Makefiles, and workflow and composite-action YAML outside fixture,
vendor, and `testdata` trees. Each `apk add name=version` is resolved with the file's build-argument
defaults and shell assignments; a token that still holds a variable is not checked.

A pin the repository does not serve on both `x86_64` and `aarch64` is a manual finding. The repair
is `repomod deps apks --write` and a mirror publication in stuff, or a repin when Alpine no longer
serves the version. In a Dockerfile, every pinned `apk add` must pass `--repository=` with both the
`main` and `community` URLs, and its stage, or a named stage it inherits, must install the stuff
public key with
`ADD --checksum=sha256:<key digest> <alpine>keys/<key> /etc/apk/keys/<key>` before the install.
An `apk add` that uses `--repositories-file` is a bespoke offline install and is skipped. A stage whose
`alpine:<major>.<minor>` base names another Alpine branch is a manual finding, because the repository
serves one branch. A pinned `apk add` in a shell script, Makefile, or workflow is a manual finding:
the container it runs in must receive the key first.

The fixer edits Dockerfiles only. It inserts the missing `--repository=` flags after the last
option before the first package and adds the key instruction after the stage's `FROM`. It replaces
an `ADD` or `COPY` that installs the key under its name with a different source or digest.
`linux-musl-toolchain` approves both repository URLs.

## Canonical musl image

`docker/musl/Dockerfile` is the canonical builder source for the conventional Rust builders.
Its `BASE_IMAGE`, LLVM, mold, and rustup `ARG` defaults must equal `fleet/policy/musl-toolchain.toml`, and
its direct `apk` packages must equal the approved stable versions for both architectures.
`repomod musl build --platform linux/amd64|linux/arm64 --output PATH` validates those
defaults and the image's `rust-toolchain.toml`, builds with the lock's build arguments, and
writes a local OCI layout. It prints the layout's manifest digest and has no push path. A
failed build or a Dockerfile/lock mismatch exits nonzero without replacing the output.

The Clang-built musl static PIE startup protects `PT_GNU_RELRO` after
self-relocation and before C constructors run. The image installs the patched
`rcrt1.o` in `/usr/lib` for sysroot consumers and in Clang's preferred
`/opt/llvm-musl/lib/musl` directory. The `native-toolchain` stage
checks the full page-aligned range through `/proc/self/maps` in a constructor
and runs a second static PIE linked with `-z norelro`. A failed protection
syscall aborts process startup before handing control to the application.

For an Alpine root without the compiler or Rust toolchain, use the
`alpine` target in the same Dockerfile. Its published multi-platform image is
`oci.17166969.xyz/fleet/alpine:3.24.2-f47c67b7`. Pin consumers to the index digest in
`[alpine_image]` of `fleet/policy/musl-toolchain.toml`. Repomod checks its packages against
the stable channel and preserves the fleet repository when repairing a stale digest.
The root retains apk package signature verification and uses the Graviola libcurl transport.

When `[image]` records a published reference and digest, a conventional builder may start from
that image by digest; the rule accepts the stage and exempts it from package and toolchain
checks because the image owns them, and a release Dockerfile whose final stage is that image
meets the Rust toolchain contract through it unless the file installs or copies in another toolchain. A different digest is a finding. Until `[image]` is
present, pinned Alpine mode is the only accepted form: a musl builder must use an approved
Alpine base, not an unpublished canonical reference. The fixer never switches a builder to
image mode; that migration is an owner-run step after publication.


### Dynamic-musl exceptions

Node and CPython ship dynamic musl by owner decision, because their in-process
native module ABI needs a dynamic loader. `release-policy.toml`
`[[binary.dynamic_musl]]` is the complete list: each entry names the producer
repository, the tool name in `.github/tools.lock.json`, the executables that may
use the musl loader, the shared modules they may load, a smoke command, and where
the producer records the musl it built with.

`sh fleet/xsh scripts/dynamic_musl_cli.xsh node cpython --smoke` (with
`XSH_MODULE_PATH=xsh:xsh/repomod`) downloads the exact locked archive for the
host's Linux target, checks its size and SHA-256 against the lock, and extracts it.
It then requires:

- every declared executable to use `/lib/ld-musl-<arch>.so.1`, and every declared
  module to be a shared object with no interpreter;
- each `DT_NEEDED` entry to be the musl libc or a library bundled in the same
  archive, with no glibc symbol versions and only `$ORIGIN`-relative run paths;
- every image to match the target architecture, and every ELF outside the declared
  paths to be fully static;
- the producer's build record to match `musl-toolchain.toml`: Node's manifest
  `hardening.deployment_target` equals the pinned musl version, and CPython's
  build receipts name the pinned Alpine image digest for the architecture;
- with `--smoke`, the product's smoke to pass in that pinned Alpine image on a
  native host: Node loads a shared object through `process.dlopen`, CPython
  imports its extension modules, `ctypes` and `sqlite3`.

`--target aarch64-unknown-linux-musl` checks the other architecture's closure
and provenance without the smoke; the smoke never runs under emulation. CI's
`dynamic-musl` job runs it on x86-64 and arm64 runners, so a lock change that
promotes a new Node or CPython must qualify on both. A tool the policy does not
name is rejected, and `xsh/repomod/dynamic_musl_test.xsh` holds the negative
witnesses: a glibc loader, an undeclared or glibc dependency, a wrong
architecture, a host run path, a dynamic image outside the declared paths, a
missing executable and a mismatched build record. Adding a product to the
exception needs an owner decision and a change to that test.
### Publication and migration

Refresh stays manual; do not recreate a scheduled refresh without an owner request.
Review pin changes, rebuild and publish the image, qualify canaries, then update consumer digests.
The local platform-manifest digest printed by `repomod musl build` is not the published
multi-architecture index digest.

After refreshing pins, synchronize the Dockerfile's `ARG` defaults, direct APK pins, and
`docker/musl/rust-toolchain.toml` with `fleet/policy/musl-toolchain.toml`. Complete at least one local
`repomod musl build`; it validates the image definition against the lock. Stop if that build
fails, and use the same validated sources for publication. Choose a registry reference and
tag, then publish the multi-architecture image with Docker Buildx:

```sh
fleet/repomod musl build --platform linux/amd64 --output .work/musl-amd64
REPOMOD_IMAGE=ghcr.io/OWNER/musl-toolchain:VERSION
docker buildx build --platform linux/amd64,linux/arm64 --push \
  -t "$REPOMOD_IMAGE" -f docker/musl/Dockerfile docker/musl
docker buildx imagetools inspect "$REPOMOD_IMAGE"
```

Record the published reference and index digest in `[image]` of `fleet/policy/musl-toolchain.toml`.
Run `fleet/repomod pins refresh --check --only musl` and the image-mode policy fixtures.
Qualify the `srv` and `tm` canaries on both Linux architectures: verify asset checksums,
run the shared ELF verifier, and execute each repository's runtime smoke command on its target.
Current verifier defects are tracked in [work/tickets](../work/tickets/); a green directory scan alone is
not sufficient qualification while that defect is open.

Consumers that install Rust distribution components can use the rebuilt Cargo with the same
installer. Run `docker/musl/package-cargo-component.sh ARCHIVE SHA256 CARGO OUTPUT` in a fleet
musl builder on the matching architecture. Supply the original Cargo distribution archive, its
locked SHA-256, the physical rebuilt executable and an output path. Set `TMPDIR` to a writable
scratch directory. Packaging checks the release, commit and host against the distribution binary
and verifies that libcurl reports the Graviola provider. It rejects a Cargo executable whose ELF
dependencies directly name libssl or libcrypto. Consumers must also qualify the built-in Git
transport and supply the matching libcurl runtime. The component preserves the distribution's
documentation and licenses.

Consumers pinned to `nightly-2026-09-15` build the opt-in `cargo-september-artifacts` target.
It installs that nightly in the Cargo builder and rebuilds the Rustls FFI and libssh2 bridge
archives with its compiler, so Cargo links a single Rust runtime. It then builds Cargo
`7941be6fb` against the image's Graviola libcurl, libgit2 and libssh2. The target exports Cargo
at `/cargo` and the libcurl it was built against under `/curl`. `curl-notice-artifacts` exports the
license inventory for that libcurl and Cargo's static providers. Package Cargo with the component
packager above and the libcurl with `package-curl-companion.sh LIBCURL SHA256 NOTICES OUTPUT`.
Then pair both archives with `package-cargo-runtime.py LAYOUT CARGO CURL TAG` and publish the
layout with `stuff publish oci --layout LAYOUT --repository fleet/cargo --tag TAG`. Consumers pin
the two layer blobs by digest. A different nightly needs its own stage and Cargo graph patch.

On native arm64 macOS, pass the static provider prefix as a fifth argument and set `NM` to the
LLVM symbol tool matching the Rust archives. The packager checks the provider prefix, macOS 11
compatibility, Cargo identity, Graviola runtime and Mach-O dependencies before replacing only
`cargo/bin/cargo`. It verifies static provider markers when symbols are present; stripped binaries
use the provider-prefix and runtime checks. Darwin output is reproducible and installed with the
same component installer.

Migrate a conventional Rust builder to `[image].reference@[image].digest`, remove duplicated
toolchain setup, and have its release workflow supply the required linker trace. Recheck the
canaries before broader migration. Bespoke Python, Chromium, Node, Git, and Zig adapters retain
their own build systems; policy coverage does not require moving them to the shared Rust image.
Run their heavy qualification on an appropriate Linux host and confirm commands against their
current documentation.

The owner has declined migrating conventional Rust builders to the shared image; each keeps its
own musl toolchain under this rule and the static ELF verifier. The image and procedure above
remain for a future owner-run migration.

## Owned-tool support

`fleet/policy/owned-tools.toml` maps owned repositories in the `joshuarli` and `laputa-systems`
namespaces to their commands, declaring for each a help source and test, a `gap`, or an `exempt`
reason, plus install evidence (`install_manifest`, `record`, `launcher_dir`, `installed_from`) and
`[not_applicable]` entries. The read-only `owned-tool-support` rule checks that data against
manifests and installers. The lookup contract, evidence table, and status meanings live in
[owned tools](fleet.md#owned-tools).

`fleet/policy/owned-substitutes.toml` backs the `owned-tool-substitution` rule, which
implements [owned tools first](fleet.md#owned-tools-first). Per producer it lists the upstream
package names per package manager (`apk`, `apt`, `brew`, `dnf`, `pacman`; a leading `^` marks a
regular expression matched against the whole package name, so `clang-19` and `clang22` match
clang while `clang-format` does not), the setup actions it replaces, and the download URL
prefixes it replaces. The rule scans `.github/workflows/*.yml|yaml`, `Dockerfile*`/`*.Dockerfile`/
`Containerfile*`, files under `docker/`, `Makefile`/`*.mk`, files under `scripts/`, and
`flake.nix`, joining `\` continuations and expanding simple `NAME=value` variables in install
arguments. It flags `apk add`, `apt`/`apt-get`/`aptitude install`, `brew install`,
`dnf`/`yum install`, and `pacman -S`-family commands, `uses:` references to the mapped actions,
matching download URLs, and `uv python install` (which always maps to the producer that owns
`astral-sh/setup-uv`). `astral-sh/setup-uv` itself is flagged only when its `with:` block sets
`python-version` or a later step runs `uv python install`, because uv is not an owned tool and
only those uses provide Python. Package names match whole tokens after stripping `=version`,
`<`/`>`/`!`/`~`/`^` specifiers and `:arch` suffixes, so `git` is flagged only as a package
argument, never as a command. `[exempt."owner/repo".producers."producer/id"]` entries carry
`reason` (one of the grounds in [owned tools first](fleet.md#owned-tools-first)) and `reassess`;
they suppress that producer's findings in that repository, and an exemption matching no finding
is stale and reported. Exemptions for producers or repositories the substitutes or catalog
policies do not know are findings. Findings are violations naming the file, line, upstream
package or action, and the owned producer to use through `buildlib.tools` or the
`laputa-systems/buildlib/setup` action. Its fixer rewrites only the uniform
`astral-sh/setup-uv` + `uv python install` workflow shape in `.github/workflows/*.yml|yaml` when
the requested version matches the approved cpython major.minor: it inserts the pinned
`laputa-systems/buildlib/setup` step, merges `UV_PYTHON_DOWNLOADS: never` and
`UV_PYTHON_PREFERENCE: only-system` into the workflow-level `env:`, removes the install step, and
writes `.github/tools.lock.json` with the approved cpython entry in the `buildlib tools lock`
layout. It also rewrites Dockerfiles: `fleet/policy/owned-tools-image.toml`'s `[packages.apk]`
table maps each upstream apk package the owned-tools image replaces to its image tool, and on
Alpine stages the fixer strips those packages from `apk add` lines, drops emptied RUN
instructions or `&&`/`;`-chained apk commands, and inserts (or digest-updates) the
`COPY --from=<reference>@<digest>` plus `ENV PATH=$PATH:/opt/laputa/bin` pair once per touched
stage. apt stages and RUN shapes it cannot rewrite safely stay manual findings.

`fleet/policy/tools-lock.toml` backs the `tools-lock` rule (`xsh/repomod/tools_lock.xsh`). It reads
`tools.lock.json` and `.github/tools.lock.json`, requires schema 1 and tool names from buildlib's
tool table, and reports each entry that differs from the approved release. A lock may list
fewer platforms than the approval, and the fixer keeps the ones it lists. The fixer rewrites
those entries to the approval and writes the file as `buildlib tools lock` does: two-space
indent, sorted keys and a trailing newline. It asks GitHub when both releases were published and
fails when a locked one is newer than the approval, because the policy is then the side to update. See
[acquiring owned tools](fleet.md#acquiring-owned-tools).

## Platform support

`fleet/policy/platforms.toml` backs the read-only `platform-support` rule
(`xsh/repomod/platform_support.xsh`), which enforces the owner `platform` standard in
[usr](https://github.com/joshuarli/usr). The file lists the host targets by architecture, OS and
ABI, the compile-only architectures, the allowed OCI and Go platform pairs, a pattern for excluded
runner labels, and the vendored components and file suffixes the scan skips. Change it together with
the standard.

Findings are warnings while the [platform floor campaign](roadmap.md#campaign-platform-floor)
trims the fleet, so `repomod lint` stays green; `--strict` makes them fail. Each finding's `code`
names its category: `target` (an excluded target triple or platform pair), `runner` (an excluded
hosted runner), `code` (a conditional or file for an excluded platform), `dependency` (a manifest
conditional for one), `resolution` (uv or pnpm resolving for every platform) and `tree` (a committed
symlink, case collision or exfat-invalid name). A file name counts as platform code when it names
`win32`, `win64`, a BSD, Android or iOS; `windows` is also an ordinary word (time windows, tmux
windows), so a name holding it counts only under Go's `_windows.go` constraint or beside a sibling
that swaps it for `unix`, `linux`, `macos`, `darwin`, `posix` or `apple`. Target spellings are judged by architecture, OS and
ABI, so Rust, Zig, Clang and Debian forms agree; a Linux spelling without an ABI is too vague to
judge and is skipped. Cargo lockfiles are not read, because Cargo resolves every target. Repositories
tagged `fork` are skipped unless they are also `fork-diverged`.

Reasoned exemptions live in the same file, and each needs a `reason`. `generated-artifacts` and `no-formatters` read the same entry format from their own policy files (see `generated-artifacts` above). An `[[exempt]]` entry names one
repository (`repository = "OWNER/REPO"`) and optional `paths` globs; without `paths` it covers the
whole repository. A `[[fleet_exempt]]` entry covers its `paths` in every repository. Globs match
repository-relative paths: `*` stays within one path component and `**` spans any number of them.
An exemption covers findings of every category at its paths, `tree` findings included, whereas
`skip_components` only stops content scanning: a symlink under `vendor/` stays a `tree` finding until
an exemption covers it. Operational findings are never exempted. Lint reports how many findings each
entry covered as an `info` finding against `fleet/policy/platforms.toml`, which never fails lint, even
with `--strict`, and warns about an `[[exempt]]` entry that covers nothing so it is removed rather than
kept. These reports carry no `code`. A missing or blank reason, an unknown key, an empty or absolute
glob, or a malformed repository makes the rule operational, and the tests require every `[[exempt]]`
repository to be an active catalog entry.

Exempt only upstream code that keeps upstream's platform support so it stays mergeable with upstream,
plus the agent instruction and skill links every harness reads at fixed paths (fleet-wide). That
upstream code is an upstream-tracking fork (whole repository) or an upstream source tree carried in a
first-party repository (its paths). A carried tree the fleet has rewritten is first-party code and is
trimmed instead.

## Shell portability

`fleet/policy/shell-portability.toml` backs the `shell-portability` rule
(`xsh/repomod/shell_portability.xsh`), the command-audit lint the
[portability standard](https://github.com/joshuarli/usr) asks fleet adoption to add. The rule
reuses the inventory's ast-grep `command_name` parse in `xsh/repomod/command_scan.xsh` — workflow
`run:` steps, Makefile recipes, shell scripts, and Dockerfile `RUN` lines — through
`commands.call_sites`, which exposes each call site's file, line, command name, and argument
words without changing the stored dependency inventory. It runs the pinned ast-grep like the
inventory does and reports a missing or wrong binary as an operational finding.

Each `[[rule]]` entry names the command words it applies to plus the portable replacement
reported in the finding. `options` lists forbidden spellings (`--long` also matches
`--long=value`; `-x` matches that short option alone, inside a single-dash cluster, or with an
attached value; a longer `-word` matches the exact argument word; an entry containing a space
matches that word sequence), `arguments` requires leading argument words, and `patterns` are
regular expressions searched in each argument word. All option and pattern matching stops at a
`--` operand separator, and `letters` can restrict cluster matching to a command's real option
letters. The shipped policy encodes the standard's table: `shasum`, `md5`, `md5sum`, `nproc`,
`flock`, `getopt`, `tac`, and `which` are forbidden outright; `stat -c`/`-f`, `sed -i`,
`grep -P`, `date -d`/`-j`/`-v` and `%N` formats, `find -printf`/`-regextype`, `sort -V`,
`du -b`, `readlink -e`/`-m`, `cp --reflink`/`-T`, `mv -T`, `ln -r`, `install -D`, `tail -r`,
`echo -e`/`-n`, `openssl dgst`, and `sysctl -n hw.ncpu` are forbidden forms, as are the GNU
regex escapes `\s`, `\w`, `\+`, `\?`, and `\|` in `sed` and `grep` script arguments.

The standard's exemptions are honored: paths under a `darwin`, `macos`, `linux`, or `alpine`
directory, files named `*_linux.*`, `*_darwin.*`, `*_macos.*`, `*-linux`, or `*-macos`,
Dockerfiles and Containerfiles, and workflow `run:` steps in jobs whose `runs-on` resolves to a
single operating-system family (a fixed label such as `ubuntu-latest` or `macos-15`, or a list
sharing one family; matrix expressions and OS-spanning lists stay checked). A per-repository
`[exempt."owner/repo"]` table entry with `reason` and `reassess` suppresses the whole
repository, and an exemption matching no finding is itself a stale finding, like
`owned-tool-substitution`. The rule is read-only and has no fixer.

## Other policy rules

`gha-test-workflow` requires a workflow triggered by `pull_request` to run `make test` or
`make test-ci` as a command, so CI and local verification share the repository's own test entry
point. Other `make test-*` targets do not count. A pull request workflow that calls a test runner
directly (`cargo test`, `pytest`, `vitest`, a package-manager test script, `node --test`, or
`go test`) is reported per workflow for manual repair, because its setup or matrix is
repository-specific. Without any test step, a repository that has a `test` target and no `ci.yml`
gets a fixer that writes `.github/workflows/ci.yml` from the lint workflow
template with a `make test` step; one without a `test` target, or with an existing `ci.yml`, is a
manual finding. The rule covers every managed fork and reports unreadable workflows or
undeterminable triggers as operational findings.

`workflow-script-checkout` reports workflow steps that execute or source a repository script
or use a workspace-relative `uses: ./path` action before checkout in the same job. It reads
every workflow of every repository, forks included. Checkout-free `uses: $/path` references,
remote and Docker actions, and job-level reusable workflow calls are outside the rule's scope.

A repository script is `./path`, a relative path with a script extension, a relative path
given to `bash`, `sh`, `python`, `node`, `source` or `.`, or a path under `$GITHUB_WORKSPACE`
or `${{ github.workspace }}`. The rule skips ambiguous script paths, such as absolute paths,
`cd` targets, steps with another `working-directory` or a non-POSIX `shell`, and paths named
earlier in the job. For a generated local action, the rule recognizes an earlier workspace
`run:` step with the default or a named POSIX shell and no `if` or `continue-on-error`. It
recognizes a `printf` with a single-quoted format and value redirected to `action.yml` or
`action.yaml` in that exact directory.
A literal block may create the directory with `mkdir -p` first. Other generation patterns can
still require manual review.

Any `*/checkout` action counts as checkout. Git commands such as `git clone` and `git checkout`,
`download-artifact`, `cache`, and extracting or downloading commands can also populate the
workspace, so the rule stops checking the job after them.

The rule has no fixer, by decision (STUF-201), and findings require manual repair. Adding checkout
means choosing a repository and a ref, and the workflow text doesn't say which. Under
`pull_request_target` or `workflow_run` that choice decides whether untrusted code runs with the
job's token. Moving a later checkout across the reported step isn't safe either, because that step's
effects are unknown. There is also nothing for a fixer to repair: the only finding on 2026-12-25 came
from an outdated `joshuarli/gh` checkout, and `gh`'s own fix (`0053a5089`) had to choose
`ref: ${{ github.sha }}` and `persist-credentials: false`. Reconsider this if findings start to recur in
one shape whose repository, ref and trigger are fixed.

The diagnostic distinguishes a later checkout *candidate in the same job* from no recognized
later candidate. A candidate is only a syntactic `*/checkout` step: it may be conditional,
check out another repository or ref, use another path, or depend on prior step outputs. It is
not a recommendation to move or copy that step. If there is no candidate, a checkout in
another job does not provide this job's workspace.

For each finding, inspect the failing step and its job, then choose the intended repository,
ref, and workspace path. Review the candidate's inputs and condition, earlier and intervening
steps' context, environment, outputs and workspace effects, and the behavior on failure or
skip before manually adding or changing checkout. In particular, the reported script or local
action itself can have unknown effects, so crossing it cannot be justified from workflow text
alone. Rerun the rule after the manual edit and validate the workflow in the repository's own
CI. The rule does not infer or apply a checkout edit.

`fork-workflow-names` checks the names of all workflow files in a managed fork. GitHub
status and workflow policy recognize the same names in
`xsh/repomod/workflows.xsh`. For forks, `gha-syntax` checks the test and lint workflow
files. Release workflows follow the release rules. Compare workflow changes with the
upstream merge base to catch files with the same name that carry upstream jobs.

The supported `gha-test-workflow` shape uses an unrestricted `pull_request` trigger, or
`branches` including the known default branch and `types` including opened, synchronize and
reopened. `branches-ignore` and path filters are unsupported, except the `paths-ignore` that
`gha-triggers` requires. The test job has no reusable
workflow call or enabled `continue-on-error`. Its only accepted `if` is
`needs.FILTER.outputs.NAME == 'true'`, for a path filter job it needs, and only when an `always()`
job needs both the filter and the test job. For unregistered workflows this structural check does
not prove the gate's commands reject failures or unexpected skips; inspect them separately. The gate's
condition may add only `!inputs.NAME` and the pull request or push event test, which cannot disable
it on those events. Its test
step has no `if` or enabled `continue-on-error`, uses bash or sh, and runs a single `make test` or `make test-ci` command.
Make variable assignments may appear before or after the target. Put container execution in a
Make target and call that target in its own step.

`fleet/policy/retention.toml` lists repositories holding mutation, coverage, and strict-profile
guarantees. `mutation-lane`, `coverage-target`, and `strict-profile` check those guarantees
without fixers. Eligibility is independent of repository files so deleting a campaign record,
target, workflow, or configuration cannot disable its own check.
Rust workspace settings are checked against each discovered member's
effective lints, including explicit inheritance from `workspace.lints`.
The target check reads literal Make rules. It also accepts conditionals whose
branches contain only simple variable assignments. Conditional rules or
recipes, included Makefiles, and dynamic rules require separate inspection.

Python-only repositories retain a pull-request job that runs the consumer's `mutants-diff` target with
full checkout history, pinned setup-uv, and a matching exact mutmut development
pin in `pyproject.toml` and `uv.lock`.

Buildlib retains its native `mutate-xsh` target and a pull-request job with full checkout
history that passes the pull request base SHA through `BASE`. The rule recognizes its
exact workflow command; the target bootstraps the pinned XSH and xsht pair.

`fleet/policy/rust-tools.toml` records the approved cargo-mutants release;
`mutants-diff-lane` pins the job to it.

`strict-typing-profile` checks the adopted settings in the same retention policy for eligible
Rust repositories. Register a setting only after its qualification passes.

`make-coverage-target` and `mutants-diff-lane` extend the same guarantees to Rust repositories that
`fleet/policy/retention.toml` registers explicitly (`[coverage-target]` and `[mutation-lane]`);
campaign records, Makefile targets and other repository files never select them. Plain forks are
excluded unless they are tagged `fork-diverged`. `mutants-diff-lane`
additionally requires the pull-request workflow job to pin cargo-mutants at the approved
release, to check out with full history, and to pass `BASE_REF` through `env`
(`github.base_ref`). Its fixer writes the reference gate
([script](../repomod/fixers/mutants_gate.py) and [test](../repomod/fixers/test_mutants_gate.py)),
the `BASE ?= origin/main`, `mutants-selftest`, and `mutants-diff` Makefile block, and the srv job
inserted as the first job after the workflow's `jobs:` key; a repository without a
pull_request workflow keeps the tooling but needs a test workflow first (`gha-test-workflow`).
It also upgrades byte-for-byte copies of the previous reference script and self-test to
classify `.github/workflows/actions.lock` as irrelevant to mutation selection.

The fixer never writes a mutation scope. Blocking mutation covers a small scope around an
important contract, so the repository declares it in `.cargo/mutants-gate.toml`: `scope`, an
explicit list of `.rs` files (no directory or glob), and `critical`, a regex over mutant names
that selects the important functions. A repository whose own gate script reads per-file
`[[critical]]` tables (each an explicit `.rs` `file` and an optional function `regex`, as
diff-pretty's does) declares its scope that way instead. A missing or invalid declaration is a
non-fixable `mutants-diff-lane` finding. The gate selects by change: production changes mutate their
changed lines only; a change to tests, fixtures, build configuration, the gate, or test code
inside a production file (including deleting a protecting test) also mutates `scope` filtered
by `critical`; a mixed change selects both; documentation-only changes select nothing. A timeout
is replayed at 3x on exactly one mutant (a one-line `--in-diff` plus an exact-name `--re`,
because cargo-mutants 27.1.0 lists struct-field deletions regardless of `--re`); a replay that
cannot select exactly that mutant leaves an unresolved timeout, which fails the gate. Broad audits
stay advisory.
Neither rule fixes Python or TypeScript repositories.

`github-protection` combines effective branch rules with classic protection.
Owner-only repositories require zero approving reviews. Each `[[ratchets]]`
entry in [convergence.toml](../fleet/policy/convergence.toml) requires an
effective strict `fleet-policy` rule bound to GitHub Actions (app 15368),
including on branch creation. Losing an enrollment fails Stuff's source
check. A missing check outside the enrolled set remains migration debt.
For dedicated workflows, the source gate and enrollment audit reserve
`fleet-policy` across job IDs, explicit names and statically expanded matrices.
Step names do not publish checks. Review bypass actors and the producing
workflow separately. A name and Actions app ID cannot authenticate a workflow,
and expressions or reusable workflows can leave names unresolved. A consumer
that removes the checking job can also prevent it from inspecting the change.
Closing that gap requires a required workflow controlled outside the consumer
or an independent publisher bound to the candidate commit.

The rule reports required GitHub Actions checks that no workflow produces, expanding job
`name:` templates over `strategy.matrix` (including `include` and `exclude`) and falling back to
the job id. Reusable workflow calls, names containing context fields such
as `${{ github.sha }}` or `${{ inputs.runner }}`, and expression-based matrices such as
`fromJSON` contribute no verified names. If another
job declares each required name directly, the audit can verify those names.
Otherwise the call leaves unresolved names unverified and raises an operational
finding. Malformed workflows and incomplete pagination also fail closed.
GitHub applies each `include` to the original combinations without overwriting original values;
a later include can overwrite values added by an earlier one, and an unmatched include becomes a
separate combination that later includes do not match
([GitHub's include semantics](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/run-job-variations#expanding-or-adding-matrix-configurations)).
The rule reads remote settings and has no fixer.

`rust-release-profiles` rule for binary-shipping Rust repositories. `[profile.release]`
is for performant testing and CI: `opt-level = 3`, `lto = "thin"`,
`panic = "abort"`, `strip = false`, and no `codegen-units` cap, so debug
and test builds link fast while staying optimized. Final prerelease binaries
are built with `--profile dist`, never `--release`:

```toml
[profile.dist]
inherits = "release"
lto = "fat"
codegen-units = 1
strip = true
```

`[profile.release]` may also set `trim-paths`; the fixer keeps it, and `dist` inherits it. See
[builder paths](build-repos.md#builder-paths-in-rust-binaries) for when to set it.

CI workflows build and test the `release` profile; prerelease workflows package
`target/<triple>/dist/`. Libraries without shipped binaries need no `dist` profile.

`rust-toolchain` requires Rust repositories to pin `nightly-2026-11-09` in the root
`rust-toolchain.toml` and include `rust-src`. Its fixer preserves other toolchain
settings and extra components. When it replaces a dated nightly, it also replaces that same nightly
in the repository's workflows, outside comments, and leaves any other toolchain they name. It leaves malformed TOML,
symlinks, non-table `toolchain` values, invalid component arrays, and toolchain settings declared
outside `[toolchain]` for manual repair. A workflow that names any other nightly older than the
approved one gets a warning, which no fixer clears: the job may test that nightly on purpose.

`python-standard` requires a minimum of Python 3.15 or newer and exact uv, Ruff, and ty pins. `fleet/policy/python-tools.toml` records
the approved releases. `pins refresh` updates them from PyPI, and the fixer regenerates `uv.lock` in
a disposable copy before returning its file plan. It updates `.python-version` pins and explicit
GitHub Actions Python versions below 3.15, and removes matrix rows made identical by that update.
The fixer preserves other version constraints. A Python 3 upper bound below the floor or an
exclusive ceiling at the floor makes the whole project refresh manual, including CI and lock
changes. Qualify project compatibility before changing that ceiling.
Block-style workflow version lists remain manual findings. When a repository has no
`pyproject.toml`, the fixer creates an unpackaged project (`[tool.uv] package = false`, version
`0.0.0`, no runtime dependencies, repository name as project name, approved dev pins) and its
`uv.lock`; it never replaces or merges an existing file.

`python-network-tests` reports a Python test function that calls `socket`, `urllib`, `requests`, or
`httpx` without `@pytest.mark.enable_network` and a reason. The reason is a non-empty comment on
the marker line or on the contiguous comment lines directly above it. Module-level `pytestmark`,
class markers, `from pytest import mark`, and the usual import aliases are recognized. Findings
are warnings at the first call's location, and the rule has no fixer. It scans files under `test`
and `tests` directories plus root-level `test_*.py` and `*_test.py`, skipping hidden, vendored,
and generated trees and an embedded Python standard library's tests. The scan is static: it sees
imports and call paths written in the test file, so dynamic imports (`importlib`, `__import__`),
imports inside `if`, `try`, or `TYPE_CHECKING` blocks, aliases made by assignment rather than an
import statement, names shadowed by a test parameter, `getattr` dispatch, helpers that a test
calls, fixtures and `conftest.py`, and network access inside subprocesses, native extensions, or
the code under test are outside its coverage.
It cannot distinguish loopback from remote addresses, so a test that binds or connects locally
needs the marker too. Non-network APIs such as `urllib.parse` are not reported.

`typescript-stack` applies to TypeScript repositories. The approved Node.js is the release that
`fleet/policy/tools-lock.toml` pins. `fleet/policy/typescript-tools.toml` records the newest stable pnpm release in
the approved major (including `next-12` when it leads `latest`), and `pins refresh` updates it. The rule checks
runtime pins offline, requires `tsrs` 0.23.0 or newer built as TypeScript 7 or newer, strict
type checking, Oxlint 1.92 or newer with type-aware linting from that `tsrs` package, and Vitest 5
or Node test commands (including Node suite launchers).
A direct `oxlint-tsgolint` dependency is a finding. It also
removes Deno configuration and npm, Bun, or Vite+ script commands. Apps also use Effect 4. Frontend
apps use Vite 8 and Solid 2. An app counts as a frontend when it depends on a UI framework
(React or Solid) or contains JSX sources; a plain Vite bundle of vanilla TypeScript does not.
Nested package manifests are inspected, and a pnpm workspace coordinator without its own TypeScript
source or configuration is checked as a package authority rather than a TypeScript package.
A nested directory with its own `package.json` and `pnpm-workspace.yaml` is a separate pnpm project
and keeps its own `pnpm-lock.yaml`.
The package check script can call Oxlint and `tsrs --noEmit` directly or invoke their scripts.

`fleet/policy/frontend-toolchain.toml` owns the tested frontend package versions for its
listed repositories. The rule checks existing direct dependency, dev-dependency, and optional
dependency declarations in every inspected manifest against those exact pins. It does not
require unused tools or constrain published library peer ranges. Upgrade coupled packages
together, verify frozen installs, type checks, lint, production builds and applicable browser
tests, then update the policy and consumers. Cloudflare SDK/runtime packages remain a separate
compatibility group. Existing Node tests and project-specific build configurations remain valid.
`audit-upgrades` excludes these approved packages from independent latest-version checks and
pnpm upgrades; the frontend policy check owns their alignment.

Rust dependency choices and bans are owned by `fleet/dependency-roles.toml` and the
[audit rules](audit.md), not an additional `rust-deps` rule.

`rust-collections` bans `std::collections::BTreeMap` and `std::collections::BTreeSet` in
first-party Rust source. It reports every usage with its file, line, and column. Use a hash
collection instead: `rustc-hash` 2.x for small integer-heavy maps and sets, `rapidhash::fast`
for general-purpose performance, and `foldhash::fast` when using `hashbrown` without a
compelling reason to override its default. Hash collections are unordered, so code that
depends on sorted iteration must sort explicitly. The rule skips repositories tagged `fork`,
`fixtures` directories and paths excluded from the Cargo workspace, ignores comments and string literals, and has no
fixer because the replacement and ordering behavior are per-site decisions.

`licensing` compares each repository with `fleet/policy/licensing.toml`, the record of the
terms each repository states. It is report-only and has no fixer, because a licence grant is
an owner decision. [Licensing](licensing.md#the-licensing-rule) lists its checks and the schema, and describes the
separate check of [released artifacts](licensing.md#the-released-artifact-check).

`conventional-commits` requires Conventional Commit subjects (`type[(scope)][!]: description`
with one of `feat`, `fix`, `perf`, `refactor`, `docs`, `test`, `build`, `ci`, `chore`, `revert`)
on open pull requests; drafts are skipped and overlong subjects warn. It is lint-only with no
fixer: rename the PR explicitly. It needs the network, so it is excluded from offline checks.

`audit-upgrades` reports locked direct dependencies that lag their registry's latest stable
release as fixable findings. It resolves against the repository's configured Cargo source, npm
registry, and default Python index, so a version the mirror does not carry is not reported;
repositories without an override use the public registries. Its check refreshes the shared audit
cache over the network, so it
is excluded from offline checks. Its fixer runs the native upgraders (`uv lock --upgrade`,
per-project `pnpm update --latest`, recursive in a pnpm workspace, `cargo update`, `go get -u ./...` plus `go mod tidy`) in a
disposable copy and returns the changed lockfiles and manifests as its file plan. For Cargo it
updates simple caret requirements to admit newer incompatible releases before running `cargo update`.
Explicit pins, ranges, conflicting pins, incompatible Rust versions and
[known breaking releases](audit.md#fixes) stay manual.

`registry-sources` requires non-fork repositories to resolve Cargo, npm/pnpm, and Python
dependencies from the private `stuff` registry. `fleet/registries.toml` also allows the Sentry work npm
proxy. The catalog exempts `stuff` itself so it can be rebuilt when its registry is unavailable.
`fleet/registries.toml` owns the approved URLs, including the artifact mirror and the
[Alpine package repository](#alpine-package-repository) under it,
and the `enforce` switch; the fleet is migrated, so `enforce = true` and the rule checks, per project directory holding a
lockfile (and the root `package.json` or `pyproject.toml`), that the configuration is present in that
directory or an ancestor: `.cargo/config.toml` replacing `crates-io` with the approved sparse
source (Cargo merges the files and prefers the nearest one, and the rule follows `replace-with` to
its end), `.npmrc` with `registry=` set to the stuff registry or the allowed work proxy and no other registry key (and no
`registry` or `registries` in `pnpm-workspace.yaml`), and a `default = true` uv index at the approved
URL in `pyproject.toml` or `uv.toml`. It also scans lockfiles. `Cargo.lock` keeps crates.io source
ids under replacement, so those are accepted along with `cargo.source` and `cargo.native`; other
registries are findings. pnpm and npm lock
tarball URLs must start with the stuff registry or the allowed work proxy, and `uv.lock` registry sources must equal the
approved index. Git sources are findings unless the repository's catalog override ignores
`registry-sources:git:NAME` with an `ignore_reason`; a `path` or `link` source outside the
repository is ignored the same way with `registry-sources:path:NAME`. Path, `link:`, `file:`, and workspace sources
are allowed while they stay inside the repository. Unapproved registry sources are reported once
per lockfile and source, listing the first packages.

An offline Cargo fixture can use a catalog override `registry-sources:vendored:DIR` with an
`ignore_reason`. DIR is the exact repository-relative directory holding its lockfile. The local
`.cargo/config.toml` must replace `crates-io` with `vendored` and set that source's directory to
`vendor`; unreadable or conflicting inherited configuration remains a finding. Lockfile source
audits still apply.

`laputa-rustix` prefers `laputa-rustix`, the laputa-systems fork of `rustix` with
Windows support removed, over the crates.io `rustix` crate. It reports a direct
dependency on `rustix` in tracked `Cargo.toml` files and rewrites its version requirement into
an inline table carrying `package = "laputa-rustix", registry = "mycrates"` plus the version.
The dependency key stays the same so `rustix::` paths in dependent code remain unchanged, but
the manifest gains a `mycrates` registry source. The fixer composes the `[registries.mycrates]`
alias into the root `.cargo/config.toml` and keeps every table the file already has: an existing
`[source.crates-io]` stays as the repository wrote it, whatever it replaces crates.io with. Only a
configuration without `[source.crates-io]` also gains the replacement with the approved `stuff`
mirror, reusing an approved `[source.stuff]`, and only in a repository the registry policy covers;
a fork keeps resolving crates.io upstream. The fixer fails instead of writing a configuration that
does not parse or that changes an existing key, when `[source.stuff]` points elsewhere, and when
the repository uses the legacy `.cargo/config`, which Cargo reads instead of `config.toml`. Dependencies that rename a different package, that point
at a `path` or `git` source, and fixtures, snapshots, vendored trees, and the
`workspace.exclude` subtrees are left alone, as is anything that already resolves to
`laputa-rustix`. The fixer rewrites the manifest and refreshes each affected
`Cargo.lock` with `cargo metadata` in a disposable copy. Planning fails if resolution fails,
a directory is unreadable, or the copy encounters a special file or an absolute, unresolved
or escaping symlink. `stuff` itself is exempt (it builds against crates.io),
and publication runs in the [rustix fork](https://github.com/laputa-systems/rustix).
For an independently published crate that cannot use the fleet registry, a catalog override
`laputa-rustix:manifest:PATH` excludes only that repository-relative `Cargo.toml` from the
dependency substitution; malformed or unreadable manifests still report operational errors.

The fixer adds the missing configuration and leaves every other finding manual. It writes
`.cargo/config.toml` at the repository root (Cargo merges parent configuration), `registry=` into
each npm project's `.npmrc` (npm and pnpm read only the project's own file), and, per uv project, the
default `[[tool.uv.index]]` plus `[tool.uv] environments` for darwin and linux, then runs `uv lock` in
a disposable copy so `uv.lock` records the stuff index. Windows-only packages leave the lock because
`environments` excludes Windows, and stuff publishes macOS and Linux wheels only. A file that already
sets a different cargo source, npm registry, or uv index fails the fixer and needs a manual edit.

Before proposing a root Cargo source change, the fixer checks locked crates.io
versions against upstream packages in the Cargo mirror catalog. A version in
the alternate registry cannot satisfy a crates.io dependency. Missing versions
or unreadable coverage stop the plan. The catalog check covers locked versions.
Verify actual resolution and the repository's build before merging.

`audit-upgrades` skips private repositories and forks, including when explicitly selected for fixes.
It resolves npm scopes and named Cargo registries using the repository configuration.

`audit-vuln` and dependency enrichment exclude RustSec informational advisories after fetching their OSV details.
A failed detail lookup fails the check. Run `deps enrich` to refresh older dashboard cache entries.

# Owner decision advisory

The `owner-gate` repomod rule reports informational findings, including in strict lint.
It checks unchecked items in `TODO.md`, `AGENTS.md`, `docs/roadmap.md`, and
`docs/handoff.md` for a small set of explicit owner approval or decision phrases and
for `decision:STUF-235/limits`-shaped references. Historical, archived, completed,
and resolved sections are skipped. Local records are JSON objects in
`work/decisions/*.json` with an `id`; duplicate IDs, duplicate active references,
invalid records, absent local references and active references with answer history
are reported for review. An absent local reference can belong to another repository;
answer history does not establish the current decision. The usr work resolver owns
that determination. Findings do not include source text or decision IDs.

This conservative scan does not inspect arbitrary prose, code comments, other handoff
paths, remote sources, or structured catalog fields. It is not an owner-decision census
or an authorization check.
