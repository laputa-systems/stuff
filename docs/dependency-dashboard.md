# Fleet dashboard

`make deps` opens the fleet's engineering dashboard: what Laputa is becoming, where the
campaigns stand, what blocks them, which owned replacements still have an incumbent to retire,
and the dependency and maintenance work beside them. It reads the fleet's own records and
stores nothing of its own.

`repomod deps render` writes the site. It works offline once generated. Generation
reads the catalog, strategy documents, tracked inventories, Git history and enrichment cache, and
consults GitHub visibility, cached for an hour. `--status` also fetches live repository status and
the facts `fleet ready` uses. Without it the pages say readiness was not observed and call no
campaign ready. The default output
is `.work/dependencies/dashboard/`, which is disposable and not tracked.

```sh
fleet/repomod deps render
open .work/dependencies/dashboard/index.html
```

The `open` command is for macOS; on Linux, open that file in your browser.

For a local server, `make deps` syncs the checkouts, re-snapshots the tracked inventory
(committing any changes under `fleet/dependencies/v1/`, `fleet/loc/v1/` and `fleet/languages/v1/`), renders the dashboard with live status,
and serves it at `http://127.0.0.1:8765` with `srv`; use `make deps PORT=9000` for another
port.

`make preview` renders the dashboard from its canonical preview dataset and serves it, with no sync,
network, or live status. The dataset in `tests/fixtures/dashboard/` is a frozen slice of the real
fleet: the inventory and line counts of 18 public repositories, the enrichment entries they
reference, their status as last collected, a small fleet of its own (`fleet/`, `docs/` and
`fleet.json`: catalog, policies, CI and language inventories, and observations), an earlier snapshot scripted in
`xsh/repomod/dependency_preview.xsh` for the Changes page, and a fixed render time.
`fleet_preview_test.xsh` renders it twice and checks that both runs match, that the
fixture's private repository and campaign appear in no file, and that every internal link resolves.
Run `sh fleet/xsht test xsh/repomod/preview_golden_test.xsh` to check page titles, headings, navigation,
change details and the default Lines selection against `tests/fixtures/dashboard/golden.json`.
`make bench TIER=change` also checks every page byte for byte. After an intended change,
review the rendered diff before updating the fixture and digests in `xsh/ci/suite.xsh`. `sh fleet/xsh xsh/repomod/preview_freeze_cli.xsh` rebuilds the
dataset from the current fleet. `make preview-check` renders the same dataset and checks every page in
agent-browser at 390 and 1440 px: no horizontal page overflow, no empty state beside matching
rows, no panel title over its meta, and no clipped heading or link.

`deps render` and `make preview` never sync, commit, or write outside their output directory and
the cache. Only the `make deps` recipe syncs checkouts and commits inventory snapshots, before it renders.
`--root` names where the inventory is; strategy documents, policy and history always come from the repository
that holds the selected catalog.

Private repositories are left out of every page, count, and change list by default. Pages say that
something is left out, never how much. A repository whose visibility GitHub doesn't confirm counts
as private. A campaign appears only when every repository it names is visible. Text from the catalog, the
roadmap, policy files and Git history has other catalogued names replaced before rendering, in full and as short
names, and a hidden prerequisite reads "a prerequisite not shown". A short name that is an ordinary word or under
four letters is replaced only in code marks, so keep private work out of public documents too. CI totals are added up from the visible repositories; the
snapshot's own fleet total is never read. Use `make deps PRIVATE=1`, or `deps render --include-private`, to include
private repositories. Repositories the catalog no longer manages, including those marked `IGNORE`, are left out of
the dependency pages as well. Their inventory files remain until the next unfiltered `deps snapshot` deletes
them. With `--repo` or `--tag`, dependency pages, package search, counts, changes, and status include only the selected
reportable repositories; the fleet pages still cover every public one. Explicit `--repo` selection includes that repository even when it is private.

The site needs no runtime data fetch, CDN, or web font, and works from `file://`. XSH prepares
the pages and data. Explore renders its graph with the vendored Sigma.js and Graphology bundle
described below; the other pages use static markup and browser filters.

The pages use the CSS-only mode of `@laputa-systems/ui-dashboard`. `xsh/repomod/dependency_ui.xsh`
owns the `ui-*` markup. `assets/app.css` holds only what the library lacks, built from `--ui-*`
tokens.

## Pages

The sidebar has five groups: Fleet, Engineering, Dependencies, Maintenance and Inventory. A page shows
something only when it tells you what to change or decide.

### Where each fact comes from

| Fact | Record |
| --- | --- |
| Tier, standing, campaigns, evidence, pauses, decisions, eras | `fleet/catalog.toml`, through the same projection as `fleet show` and `fleet ready` |
| Era names, objectives, steps and the current focus | [north star](north-star.md) |
| Cross-repository prerequisites and acceptance | the Sequence table in the [roadmap](roadmap.md#sequence) |
| Layers | the Shape table in the [stack map](stack.md#shape) |
| Relationships between repositories | the graph `repomod upgrades` builds from the inventory and `fleet/upgrades.toml` |
| Replacements, approved releases, exceptions | `owned-substitutes.toml`, `tools-lock.toml` and `upgrades.toml` |
| Languages, entry points, interpreters | `fleet/languages/v1` and `language-policy.toml` |
| CI latency and compute | Latest complete observation in `fleet/ci/v1/index.json`. [Baseline promotion](fleet.md#ci-timings) is separate. |
| Progress | Git history of the catalog and the tracked snapshots; the daily histories in `fleet/loc/v1` for code size |

The documents are read by table heading. A renamed heading or column fails the render and names the
document, so a page never shows an old plan. Modules named `fleet_*.xsh` hold these pages:
`fleet_data.xsh` assembles one typed value that every page draws from.

### Fleet

- **Overview** (`index.html`) answers what the fleet is becoming and what needs a decision: the
  current focus, the six eras, campaign, retirement, XSH, CI and security counts, what would unblock the most, what is built but
  not adopted, tier 1 problems first, recent milestones, and how fresh each source is.
- **Eras** shows each era's objective, repositories, accepted evidence, prerequisites and
  campaigns. Eras are lenses, so a campaign can serve several, and none has a percentage. Steps the
  north star calls prospective stay in a separate panel marked as ambition.
- **Tiers** compares the tiers and lists every repository with standing, state and campaigns as
  separate columns. An archived, ignored or pending repository resolves to tier 4, as in the catalog.
- **Campaigns** answers what is blocked, what would unblock the most, what is ready with nobody on
  it, what is delivered but not adopted, what is held only by a missing observation, and what is
  paused. Each campaign opens to its gates, next action, assignment, observed activity and evidence with exact
  revisions. The prerequisite graph draws the roadmap's Sequence and any campaign that records `requires`, and each campaign says what its prerequisites
  hold back: starting, or reaching a later stage. Readiness is the one `fleet ready` computes.
  The Sequence doesn't record which rows are finished, so chains are shown as order, not as blockers.
- **Stack** places repositories in the stack map's layers and lists what each takes from another, by
  kind: pinned tool, shared library, action, image, bootstrap, test, qualification, or a
  replacement not adopted. Hover traces a repository; selecting one lists its ties. `stack.html#repo=OWNER/NAME` opens one.

### Engineering

- **Migration** leads with eligible orchestration by language, CI blocks and Make
  recipes. Expand a repository to inspect files and commands at their measured
  revision. Stale or unobserved default heads remain visible even when the
  inventory recorded no eligible sources; a zero at an older revision does not
  establish that the current branch has none. The Desktop view uses the recorded
  profile membership. Missing observations cannot establish that a repository
  has retired a runtime.
  The page lists owned replacements by stage, with approved release, adopters, the repositories still on the
  incumbent and accepted exceptions. An incumbent counts as "not seen" only when no
  repository shown still declares it, and as "not detectable" when no rule names a package, manifest entry or action to look for. A Cargo, npm or PyPI incumbent counts only as a direct
  dependency. **Qualified** shows the parity and performance gates recorded in the evidence of campaigns that name the producer.
  The page also shows what still orchestrates the fleet in other languages: interpreted XSH, programs compiled natively, launchers that only fetch or start XSH, and the legacy runtimes orchestration still needs.
  Application code, vendored code, oracles and upstream forks are counted apart and are not migration work.
- **CI** shows the largest shares of daily runner use, then ranks repositories by runner minutes.
  Compare minutes and p90 time to green against the largest values in their respective columns.
  Passing uses a 100% scale. Expand a repository for its slowest job, median, queue, flakes and window.
- **Progress** separates the latest eligible file, line, CI and Make totals
  from historical change among repositories measured in both snapshots.
  Changes to the measurement method can leave a new baseline with no
  comparable history. The page compares snapshots and lists
  campaign changes by the commit that recorded them. A measure without a comparable earlier
  snapshot is listed with the reason. Code size compares the first day of each repository's line-count history with its
  default branch now.

### Dependencies, maintenance and inventory

- **To do** (`todo.html`) starts with open work per repository, then groups each change once:
  **Fix now** for vulnerable packages with a clean upgrade, **Decide** for those without one,
  and **Clear in one pass** for lockfiles, pinned Python tools, fleet migrations, and all upgrades. Forks are left
  out. `dependency_triage.xsh` builds this list. Migrations are direct dependencies the fleet replaces
  rather than bumps: `rustix` (the laputa-systems fork, through `laputa-rustix`) and
  `oxlint-tsgolint` (Oxlint loads tsrs-lint from the `tsrs` package). They appear on To do and
  under **Migrate, don't bump** on Upgrades, never as an upgrade. **Strategic questions** links the
  answers that cut across tiers, such as what tier 1 takes from other people and which owned tools
  have no consumer.
- **Repositories** ranks every owned repository in three panels, Vulnerable, Maintenance and
  Clean, one row each: its open work in words with a bar on one scale, and beside it whatever
  `repomod status` flags with `--status` (CI and workflows, releases, upstreams, pull request
  conflicts, and local checkout state). Within a panel, a repository with failing checks comes
  first. Status text shows commit ids to 12 characters, plain states (`Lint running`,
  `ci failed`), and data ages (`checked 78 min ago`). A dot carries the state, and a pulsing dot
  marks CI or a workflow that was running when the page was rendered. Forks appear only when
  they carry vulnerable versions.
- **World** (`world.html`) shows every package that owned repositories reach, split into yours,
  third-party, and owner unknown. Forks are left out. Yours means a package built inside one of
  your repositories, a package `graph.is_first_party` recognizes, or one whose source repository
  belongs to a catalog owner (`joshuarli`, `laputa-systems`). Owners come from Git and download
  URLs, Go module paths, image names, toolchain names, and the repository and homepage URLs that
  `deps enrich` caches for Cargo, npm, and PyPI packages. A package with none of these stays
  owner unknown rather than being guessed. Bars compare ownership by package and by package
  use. **Mirrored on stuff** compares the Cargo, npm, and PyPI packages in use with the stuff
  catalogs behind `fleet/registries.toml`: on stuff when every version in use is served, versions
  missing when some are not, and not on stuff otherwise. It lists the gaps by repositories
  reached. Other ecosystems and packages built inside your repositories are not counted. A
  treemap groups packages by ecosystem and owner, with area proportional to repositories reached.
  It colors cells by ownership, with lighter cells for transitive-only packages and a red outline
  for vulnerable ones, or, with the toggle, by mirror state. Each cell opens the package. The
  **How much is yours** ecosystem bars are links: each opens a collapsed list of that
  ecosystem's packages, showing the versions in use with their per-version repository counts,
  the owner, the origin, and a per-package deep link to its package section. Reach
  buckets and an owner list, with direct and transitive-only counts, repeat the charted values
  as text. **Direct third-party dependencies** lists each one with its repositories by tier, versions in
  use, mirror state and the option the fleet prefers for that role.
- **Explore** (`explore.html`) is the fleet dependency graph, drawn with Sigma.js on WebGL2.
  The fleet overview groups repositories by owner and shows repositories, packages, and
  aggregate edges to ecosystem clusters — each aggregate sums a repository's edges whose target
  belongs to that ecosystem (direct and transitive counts included); they are not runtime
  linkage or first-party relationships. Selecting a repository focuses its exact, directed
  project → dependency subgraph: direct edges thicker, transitive thinner, and the inspector
  reports inbound/outbound optional, conditional, declared-only, and unknown-resolution edge
  counts plus scope tallies, with the same semantics as the inventory. Colour encodes ecosystem: cargo orange, npm blue, PyPI teal,
  Go yellow, other ecosystems ghost grey; near-black nodes are the repository's projects, and
  node size tracks recorded consumer counts. Coverage errors colour a repository orange.
  The layout is deterministic: aggregate view positions clusters on a fixed grid; focused
  views lay out nodes in BFS layers from the project roots (barycenter-ordered, no physics).
  Positions are stable across selections and filter changes. Controls fit, reset, filter by
  ecosystem and by direct/transitive, and search the visible graph. Escape clears the selection
  and then returns to the fleet overview. The URL carries `repo`, `node`, `ecosystem`, and
  `relation`, so a view is bookmarkable and browser back works. The page explains the graph
  when WebGL2 is unavailable and links to Repositories, World, and Packages instead of showing
  a blank canvas. Aggregates are labelled as aggregate everywhere they appear. With JavaScript
  disabled, the page links to the same three destinations and the graph never loads.
- **Repository pages** (`repos/OWNER/REPO/index.html`) hold the repository's status with
  `--status`, then **In the fleet**: its role, tier, eras, plan, campaigns, blockers, what it builds on,
  what uses it and what it still owes. Below that is one **To do here** panel with every item in that repository, most urgent kind
  first (security, coverage with a link to the file, migrations, role conflicts, version drift,
  upgrades), each kind in compact columns. Weight and Code panels follow; Code draws the
  repository's languages with the Lines colours.
- **Security** has one card per owned repository listing its vulnerable packages. A latest
  release counts as a clean upgrade only when it is newer than the vulnerable version and has no
  advisories of its own. Forks with vulnerable versions sit in a collapsed panel.
- **Upgrades** (`outdated.html`) lists every upgrade, most repositories first, with the versions
  in use, the latest release and the repositories, in a filterable list; the panel header counts
  them by ecosystem. Upgrades are not classified by version component, because packages do not
  reliably follow semver. Needs `repomod deps enrich`. A direct dependency the fleet replaces
  appears under **Migrate, don't bump** instead of as a release bump, and is left out of the
  upgrade counts.
- **Alignment** lists version drift, one row per package, most repositories off target first,
  leaving out repositories that an upgrade to the latest release already moves. Those appear on
  Upgrades. Each row gives the target first, with a green dot, then every other version with the
  repositories to move.
  The target is the approved pin, else the newest of the upstream release and versions in use,
  else the most common ref for tags and commits. Stale release metadata never recommends a downgrade.
  Rows state when the latest release is unconfirmed. Docker images prefer the newest versioned
  tag over the most common tag and are compared by tag and digest combined
  (a bare name counts as `latest`). Alpine (apk) packages follow their base image and are left
  out.
- **Choices** lists roles where a repository must change, one row per role: the preferred option
  with how many repositories use it, then each other option, marked other or banned, with the
  repositories to move and the packages that pull it in. Compliant repositories, accepted exceptions, and settled roles are
  not listed.
- **Weight** (`weight.html`) shows which owned repositories carry the most third-party code, so you
  can choose where to slim and which dependency to drop. **By repository** draws one bar per
  repository, on one scale, largest first, with the value in text at the bar's end. Each bar stacks
  one segment per language: npm blue, Cargo vermillion, PyPI green, Go orange, and Other gray. A repository with
  no packages for the current selection has no bar: one muted line under the chart names them, and
  the table view still lists every repository. Each repository opens its direct dependencies by what
  removing one frees, then its heaviest packages: name, version, size, registry, and whether it is
  direct or transitive. **By dependency** ranks direct dependencies across repositories by the same
  measure, the top 30 shown. Removing a direct dependency frees it and the packages only it reaches.
  Bars are colored by the dependency's language; the part another counted
  direct dependency also reaches is drawn as a hatched segment of the same hue, and a package that is
  itself declared directly is never freed by removing another. Your own direct packages hold what
  they reach. Each repository keeps its 12 largest dependencies per language and filter
  combination. **Duplicate versions** lists repositories that build two versions of one package. A package counts once per repository however many lockfiles, targets, or projects
  list its version, and packages the World page classifies as yours are left out. Sizes come from
  `deps enrich`, and the page says so when none are cached.
  The sizes are not one unit, and the page states each measure: npm unpacked (installed) size,
  the compressed Cargo `.crate` archive, and a PyPI wheel download (macOS arm64, else Linux, else
  pure Python) or the sdist when there is no wheel. Go and other ecosystems report no size and
  count as size unknown. One filter row above the chart scopes everything below it:
  - **Languages**: TypeScript/JavaScript (npm), Rust (Cargo), Python (PyPI), Go, and Other, all on
    by default. Go and Other only add to the size-unknown counts.
  - **npm platform**: macOS arm64 (default), Linux x64 (musl), Linux arm64 (musl), or All platforms
    (upper bound). Lockfiles list every platform's optional binaries, such as esbuild's, which npm
    never installs on a given target. A package is left out for a platform when every edge reaching
    it is optional and its `os`, `cpu`, or `libc` lists, cached by `deps enrich`, exclude the
    platform under npm's rules: each list names the allowed values, and `!x` forbids `x`; `libc` is
    checked only on Linux. A package with any non-optional edge always counts, and platforms do not
    affect other ecosystems. All platforms counts everything, so it is an upper bound.
  - **Include dev dependencies**, off by default. A package is dev-only when no direct dependency
    with a non-dev scope reaches it. The scopes treated as dev are `dev`, `test`, `build`, and `ci`.
    Lockfiles record the transitive edges of a dev tool as `runtime`, so the page follows
    transitive edges from each direct dependency instead of reading the scope of the edge into a
    package. A package reached from both kinds of dependency counts as runtime. The inventory uses
    `dev` for npm and PyPI dev groups, and `dev` and `build` for Cargo.

  XSH precomputes totals for every platform and scope, and the browser only switches between
  them, recomputing totals, bar lengths, order, the collapsed line, and package lists. The choice
  is written to the URL hash: `weight.html#lang=npm` opens TypeScript/JavaScript only,
  `#lang=npm&platform=linux-x64-musl&dev=1` adds a platform and dev dependencies, and
  `#repo=joshuarli/pi-build` opens that repository's row. Without JavaScript the page shows the
  default: every language, macOS arm64, no dev dependencies. A table view repeats the numbers.
  Each repository page links its per-language totals, for that default, to this page.
- **Coverage** has one card per fixable issue kind with the action and the repositories. Its
  **Source risk** panel has one row per kind and lists every git source, unpinned action, floating image, missing lock,
  unpinned artifact, and vendored tree, with the repositories that use it. Known limits, such as
  formats with no parser, are counts. In forks, only checkout problems count.
- **Changes** compares with `HEAD~1` of `data/`. **Needs a look** lists downgrades, changes
  whose versions cannot be ordered, source changes, and new issues; **Every change** lists each
  changed repository with every version upgraded, downgraded, added or removed, source changes,
  and new and resolved issues. The header counts each kind. It says `no baseline` when the
  previous revision has no inventory.
- **Packages** counts packages per ecosystem. Fleet-local packages are `local`; toolchains,
  downloads, system packages, service bindings, and git dependencies each have their own
  ecosystem. Search (`/`) finds any package.
  `packages.html#pkg=pkg:cargo/serde` deep-links to its versions and consumers.
- **Licenses** (`licenses.html`) ranks copyleft declarations by the number of
  distinct visible repositories that use them. Repository roots and subtrees
  count once each. Search the complete tables by name, license, scope or consumer.
  Package links open the versions and dependency paths. The page uses the same
  repository selection as Packages. The tier filter narrows rows, while totals
  describe the rendered selection. See [evidence and limits](licensing.md#dashboard-evidence).
- **Convergence** (`convergence.html`) connects direct provider choices to
  [consumer gates, artifact evidence and comparable history](#convergence).
- **Lines** (`lines.html`) counts lines of code by language, from
  `fleet/loc/v1`, which `repomod loc snapshot` writes for each selected
  catalogued repository. It counts the commit `origin/HEAD` names with `loc revisions --no-config`, which reads Git
  objects and judges each tree by the `.gitattributes` files in it, so a count depends only on the tree and the `loc`
  version: not on a checkout's branch, local edits or configuration. Docs (Markdown and other prose) and data and config (JSON,
  YAML, TOML, lockfiles and similar) are counted apart from code. **Laputa Desktop** opens by default. **Laputa Server** and **Full fleet** switch the
  selection. Tiers narrow the selection further. The current snapshot shows the exact total,
  leading languages and repository sizes. Forks have separate links and contribute no lines to that total.

  [Profile membership](../fleet/laputa-closures.json) comes from Laputa PM. The dashboard
  links each profile at its recorded revision and flags a different line snapshot revision.
  [The extractor](../tools/laputa-closures.xsh) resolves x86-64 runtime dependencies including
  runtime-only edges and the kernel for `qemu-workstation` and `qemu-maintained`. It attributes
  package sources to their GitHub repositories, the OS to Laputa and the seed runtime to XSH.
  It excludes build-only dependencies and does not expand vendors inside release archives.
  To refresh from a clean Laputa checkout with its pinned `vmlib` prepared, run
  `XSH_MODULE_PATH="$PWD/../laputa" sh fleet/xsh tools/laputa-closures.xsh "$PWD/../laputa" > .work/tmp/closures.json && jaq . .work/tmp/closures.json > fleet/laputa-closures.json`.
  Review the change alongside the profile edit. Rendering uses the checked-in data offline.
  It counts entire
  repositories at snapshot time, including tests. It cannot tell which lines shipped in a binary
  or measure upstream packages outside the fleet. Experimental alternatives such as
  `big-pile-of-zig` appear only in **Full fleet**.
  **Code over time** charts daily code lines from the first of the month three months back. A day stands for the default
  branch at 00:00 UTC: the newest commit on its first-parent history with an earlier commit date. The chart covers
  tier 1 to 3 repositories and splits them by tier, language or repository. The page's tier filter, a language and a
  repository narrow it, and the address keeps the choice. Forks are off by default; **Show forks** adds them as one hatched band that is
  never part of the fleet's own total. A repository with a day that could not be counted is named and left out rather
  than drawn as zero. The render puts only the visible repositories' counts into `assets/lines-data.js`.

  A row's `history.steps` has one line for each day the tree changed, with its code lines by language. No step at or before
  a date means the repository had no commit yet; a step whose `code` is null, with the `error`, could not be counted
  because the checkout is shallow or a file could not be fetched. One `git log` per repository picks the commits, and a
  partial clone fetches the files that all of them lack in one request, which only adds objects. A tree already recorded
  under the same `loc` version and counting options is never counted again. The options are in the row's `counting`. `make deps` refreshes this and the language snapshot alongside the dependency inventory; the committed
  files record each repository's commit and `loc` version, and re-running against an unchanged
  tree writes nothing.

Charts use status colors only where color means severity, and one hue or emphasis elsewhere; weight.html and
lines.html are the exceptions, coloring marks by language, tier or repository with colorblind-safe Okabe-Ito hues. The library's categorical
series colors fail the normal-vision separation check. Hovering a mark shows
its value, and every charted value also appears as text.

## Convergence

### Distribution independence

Open `convergence.html#distribution` to compare visible repositories,
including forks. Each row shows inventory coverage and the recorded input
revision. Expand the counts to follow packages to their evidence. Counts
use distinct components within a repository, so two versions of one APK
count once. Other packages cover apt, brew, dnf and pacman. Library lookups
cover other system dependencies. Images count distinct components across
build stages, tests and owned mirrors. Tags can share a component, while
digest or registry qualifiers can distinguish components. Commands count
distinct recorded names across shell surfaces. Use the repository link to
inspect them.

Zero means no declaration was captured. The graph cannot establish a
production image's ancestry, actual host tool or library use, or isolation.
Keep bootstrap and reference inputs visible until workload evidence
supports a scoped exception. [Promotion requires runtime evidence](roadmap.md#campaign-distribution-independence).

### Provider choices

Expand a provider to see the repository, package version, scope and source
locations. Follow a package to its callers. The [role table](../fleet/dependency-roles.toml)
matches declarations, including local Cargo names. A provider name describes
a candidate. Read the actual source before treating a Git pin, registry
package or vendored tree as the canonical release. A fleet registry may host
a third-party mirror. The inventory cannot establish independent authorship.

The top counts use selected non-fork repositories, including partial inventories.
Package identity combines ecosystem and normalized name for Cargo, npm and
PyPI. External counts exclude first-party flags and local workspace and
path references. Known versions count once per identity and version.
Direct uses count a repository and component once. Command references count
unowned inventory flags per repository and command, including tests. They
cannot show which executables ran in production.

The Changes baseline is the previous commit or the scripted preview.
Provider trends pair only complete inventories and apply today's roles to
both. Older fleet-wide comparisons use the Progress page's historical
cohorts. A disappearance needs separate proof that the incumbent is gone.
Run the opt-in regression check from the root against a trusted Git revision
with a tracked inventory, after refreshing the candidate snapshots.

```sh
fleet/xsh xsh/repomod/convergence_check.xsh -- origin/main
```

The check fails on newly observed nonpreferred repository, role, option and
scope combinations, a missing recorded baseline file or lost completeness
in a paired repository. It includes partial evidence, skips fork snapshots
and respects role exceptions. A complement qualifies only when the same
repository also declares the preferred option. A libc-only declaration
needs review of the ABI boundary. It does not prove a musl dependency.
Review every new
exception against a named compatibility, bootstrap, oracle, security or
performance constraint and record the condition for revisiting it.
The check cannot detect unrecorded use, copied source or competing backends
behind one provider. It does not impose a license or release gate.

[Qualification targets](../fleet/policy/convergence.toml) describe intended
trials. Show only visible consumer and producer pairs. Keep the owning
campaign's approval and pause decisions in force. The artifact records
identify historical executables by revision, target and SHA-256. Cite the
inspection or build evidence for each. Leave runtime and crypto unknown
without output-bound proof. A static ELF alone cannot identify its runtime.
For Linux provider observations the build class, provider revision, sysroot
digest and producer job identify the exact build. The inventory comparison
marks only revision equality. To reproduce the XSH release observation,
download the four raw Linux binaries with `gh release download`, check SHA-256
against each target's `verify-crabc-link` line in its linked job, compare
`dev/crabc.lock` at that revision, and inspect each ELF for machine, type,
interpreter and dynamic dependencies. Do not infer compiler or cache use.
Policy loading checks the target against the fleet platform pairs, validates
the evidence fields and rejects unknown provider labels even for filtered
rows. Consumer acceptance, exceptions and retirement require review by
the owning project. This check does not authorize a provider switch.

To replay one Linux XSH observation, use a separate directory for each
native job. Acquire the evidence independently of the candidate checkout.
Save the GitHub Actions job response as `job.json`, its complete timestamped
log as `native.log`, and `dev/crabc.lock` from the job's exact revision as
`crabc.lock`. Put the downloaded executables there as `xsh` and `xsht`.
Use the job artifacts for a dry run and published binaries for a release.

```sh
sh fleet/xsh xsh/repomod/convergence_check.xsh -- origin/main --xsh-links DIR
```

The optional check binds both observed digests to the same successful job,
build class, source revision, target, Crabc pin and linker records with
positive archive member counts. It trusts the supplied job evidence.
It cannot authenticate the workflow, establish native runner identity,
or replace ELF inspection. A dry run remains a CI observation.

## Curated roles

`fleet/dependency-roles.toml` is curated user data. Each table is a role with an `ecosystem`, an
optional `preferred` option, optional `complements`, and `options` mapping each option to the
package names that mean a repository uses it. A complement is an option that may be used
alongside the preferred one, such as `libc` next to `rustix` for calls rustix does not cover;
it is flagged only in repositories that lack the preferred option. `exceptions` maps a
repository to the reason it keeps a non-preferred option; Choices lists it with that reason
instead of flagging it. The preferred option may be an empty list, which stands for the
standard library (`stdlib = []`): it is never in use itself, so every repository that declares
any other option of the role is off preferred, and repositories that declare none are not
counted. `ban` maps an option to `exact` or `prefix`; the audit fails
repositories that depend on a banned option's crates (see [audit](audit.md)).

Repositories tagged `fork` keep upstream's dependency choices. Outdated, Alignment,
Choices, and To do leave them out; Security and Repositories list them separately with
their vulnerable versions. A package may belong to one option per role. Only direct
declarations count. `repomod deps report` lists the repositories that mix options.

## Interaction

- Dotted links on section headings are permalinks. Repository pages link to GitHub, issues,
  pull requests and Actions. Hover or focus ⓘ for explanations. Click a campaign ID or package
  link to preview the generated record in a dialog. Escape and outside clicks close it.
  The dialog reads the corresponding static page on demand. Modified clicks and cross-page
  links opened from the filesystem keep normal navigation.
- Long lists show up to 12 matches initially. Search covers collapsed rows. **Show more** expands
  the matches and **Show fewer** restores the compact view. Shaded integer cells compare counts
  against the largest count in their column.
- The default tier selection shows Tier 1 and 2. Opt into Tier 3 or 4 for inspection. Reset restores the default. The choice is in the URL
  (`?tier=1,2`), carries across links, and says how many rows match and how many name no
  repository. The Lines page recalculates its headline counts. Other pages keep totals across tiers.
- `/` focuses search. Search matches pages, repositories, campaigns, eras, package names, ecosystems, and PURLs. On Explore, `/` focuses
  the atlas search, which matches repositories and ecosystems in the fleet overview and projects
  and packages inside a focused repository. `Escape` closes the dropdown, then clears the
  selection, then returns to the fleet overview.
- Filter boxes and "Show N more" narrow long lists. Every item stays visible when JavaScript
  does not run.
- On Repositories, `j` and `k` move through the rows, and `Enter` opens the selected repository.
- Copy buttons copy a command or a PURL.
- Below 720 px the navigation is one scrolling row that opens on the current page. Below 560 px
  the World treemap gives way to a note, and Explore puts its inspector, which lists every
  repository as a way into focus mode, above a shorter graph.

## Coverage and zero states

A repository with no dependencies is `complete: zero dependencies`, not blank. An unavailable
or failed checkout is marked separately. Enrichment shows `not checked` or `stale` rather than a
clean zero. Tiles show `—` when registry data is missing. Only a fresh cache entry can say there
are no known vulnerabilities.

## Refreshing

Regenerate after a snapshot, enrichment, or adapter change:

```sh
fleet/repomod deps snapshot
fleet/repomod deps check --strict
fleet/repomod deps enrich
fleet/repomod deps render
```

Enrichment checks public upstream registries for current releases, consulting configured registries
when a package is unavailable upstream. Mirrors can need refreshing before a recommended version
is installable; `audit-upgrades` continues to check the repository's configured registry.

The renderer refuses to replace a directory that lacks its `.repomod-dashboard` marker, so a
mistyped `--output` cannot delete unrelated files.

## Source and verification

The browser scripts under `repomod/dependencies/assets/` are TypeScript sources
(`app.ts`, `search.ts`, `weight.ts`, `stack.ts` and `lines.ts`, each loaded only by its own page, and `atlas.ts`,
the Explore view controller). The adjacent `browser.d.ts` declares the globals they share
(`DEPS_INDEX`, `searchDeps`, `depsWeight`, `DEPS_ATLAS`, `AtlasVendor`, `fleetIndex`, `fleetStack`, `fleetLines`). The committed
`.js` files beside them are the build artifacts emitted from those sources by
`make ts-assets`; edit the `.ts` sources and commit both together. The Explore
page loads `assets/atlas.js`, `assets/atlas.css`, a generated
`assets/atlas-data.js` (the filtered fleet projected to the graph format at render time;
regenerate by re-rendering), and `assets/vendor/atlas.vendor.js`, a minified IIFE of pinned MIT
packages built by `tools/ts-assets` with esbuild. Its pins, license texts, sha256, and rebuild
steps live in [VENDORED.md](../repomod/dependencies/assets/vendor/VENDORED.md). Rendering needs
no Node install; rebuilding the bundle or running `make ts-assets` does.
The renderer copies the pinned library's base `styles.css` and `tokens.css` and the `layout.css`
and `data.css` family sheets from `crates/stuff-catalog/assets/ui-dashboard/`, refreshed from the
pinned `@laputa-systems/ui-dashboard` in `crates/stuff-worker/package.json` by `make catalog-css`.
`make deps` syncs the checkouts and re-snapshots the inventory, line counts and languages
(committing any changes) before it renders; it does not run Node. The language snapshot needs the pinned
ast-grep on `PATH`. A checkout that fails to sync is reported and the rest carry on.

## Budgets and verification

The dashboard-byte target is 10 MB and the initial overview-render target is 1.5 seconds
([inventory budgets](dependency-inventory.md#budgets-and-residual-limits)); these are targets,
not current measurements. Measure the generated fleet and browser load when validating them.

A past fleet snapshot (62 visible of 64 repositories, 726 projects, 3,084 components,
4,284 instances, 22,338 edges) produced 75 pages totalling about 14.2 MB, or 74 pages and
12.3 MB before Explore; `assets/atlas-data.js` was 1.4 MB, the vendor bundle 0.45 MB, and the
atlas controller and stylesheet 50 KB together. Warm render was about 2.0 s (render only).
On December 26, 2026 the public fleet produced 112 pages and 31.7 MB, against 104 pages and 29.7 MB
before the fleet pages; Packages alone is 17.1 MB. The overview's load does not pay for the atlas on other pages. Both snapshot sizes exceeded
the 10 MB target; only dropping or moving dashboard output would close the gap.

The browser checks use agent-browser at 1440×900 and 390×844. They verify no console errors, no
horizontal page overflow, search for `serde`, the `#pkg=pkg:cargo/serde` route, a back link
on every repository page, and the Explore flows (fleet overview, repository focus, selection,
filters, back navigation, mobile layout). Screenshots are written under `.work/dependencies/shots/`. Tables
wider than a narrow viewport scroll inside their own container; the page itself must not
overflow. Measured on the fleet view with real data: 60 fps steady pan/zoom (p95 frame
interval 17.4 ms, max 17.5 ms), a 61 ms worst-case main-thread task entering the largest
repository's focus (2,484 transitive edges), and no long tasks switching views. Synthetic
stress scenes (see the campaign notes) show the renderer holding 60 fps at ~10k edges and
degrading to ~85–110 ms interaction frames at ~50k edges, far beyond any real repository.

## Measuring the render

The [`make deps` recipe](../Makefile) updates and commits the tracked snapshots, then renders
and serves the dashboard. The render reads the tracked inventory and collects live repository
status. `xsh/ci/deps_perf_cli.xsh` measures warm-cache behavior and an isolated cold run.

```sh
make bench              # live phase breakdown, cold and warm, 3 runs each
make bench-cli          # native `repomod deps render --status` excluding bootstrap
make bench RUNS=1
make bench-list         # list isolated workloads
make bench-check        # dry selection and preflight (default: edit)
make bench TIER=edit
make bench TIER=change WORKLOAD=preview-render
```

The isolated workloads use the pinned XSH launcher and the tracked preview fixture.
Put the matching `xsht` on PATH for the selection tests. `TIER` sets the maximum level
(`edit`, `change`, `scenario`, `full`), and `WORKLOAD` restricts that set to one name.
Full runs require `ALLOW_FULL=1`. The selection workload refuses a zero-test run.
Preview rendering checks the exact set and bytes of 41 pages plus the golden fixture
digest. After an intentional rendering change, verify the content against the fixture
before updating the digests in `xsh/ci/suite.xsh`. Resource measurements include child
interpreter startup. A single sample establishes that the workload ran.

`warm` uses the real cache directory, as `make deps` does. `cold` points `XDG_CACHE_HOME` at a
scratch directory under `.work/tmp/` and clears it before each run, so it measures the first run
after the caches expire. The phase report measures the same render path. It separates catalog
and inventory loading, visibility filtering and graph construction, status queries, and final
rendering (including changes and enrichment). Concurrent status queries share one measurement.
