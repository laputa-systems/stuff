##! Command pages shared by the native dispatcher and the complete reference.

use version

## Help for `repomod status`.
export const status_page = r"""
  usage: repomod status [--repo REPO] [--tag TAG] [--checkout PATH]
                        [--include-private] [--offline] [--dirty] [--failed]
                        [--refresh] [--details] [--json]

  show CI, release, local, upstream, and pull request status

    --repo REPO        owner/repository to select (repeatable) (default: [])
    --tag TAG          catalog tag to select (repeatable) (default: [])
    --checkout PATH    evaluate this Git work tree instead of the canonical
                       checkout (requires exactly one --repo) (default: None)
    --include-private  include private repositories; a repository named with
                       --repo is always included (default: False)
    --offline          use cached data without network requests (default: False)
    --dirty            only checkouts with local changes (default: False)
    --failed           only failures (default: False)
    --refresh          refresh cached data (default: False)
    --details          show failed CI checks (default: False)
    --json             write structured JSON to stdout (default: False)
    Examples:
      repomod status --offline
  """

## Help for `repomod lint`.
export const lint_page = r"""
  usage: repomod lint [--repo REPO] [--owner OWNER] [--tag TAG] [--checkout PATH]
                      [--include-private] [--rule RULE] [--workers WORKERS]
                      [--json] [--strict]

  check declarative repository policies
  By default, inspect unpaused Tier 1 repositories. --repo permits inspection
  of any managed tier, including repositories on hold.

    --rule RULE        policy rule to select (repeatable) (default: [])
    --workers WORKERS  maximum concurrent operations (default: 16)
    --strict           treat warnings as violations (default: False)
    Shared options: --repo, --tag, --checkout, --include-private, --json

    Examples:
      repomod lint --repo laputa-systems/stuff --strict
  """

## Help for `repomod fix`.
export const fix_page = r"""
  usage: repomod fix [--repo REPO] [--tag TAG] [--dry-run] [--owner OWNER]
                     [--rule RULE] [--workers WORKERS] [--no-mirror]
                     [--no-auto-merge] [--max-pull-requests N]
                     [REPO ...]

  sync selected checkouts, repair policy violations, and open pull requests
  By default, repair unpaused Tier 1 repositories. Name a Tier 2 repository
  with --repo for bounded work; Tier 3, Tier 4 and holds are excluded.

    --dry-run             check native fix selection without modifying checkouts
                          (default: False)
    --owner OWNER         select a repository owner (native dry-run only)
                          (default: [])
    REPO                  select repositories (native dry-run only) (default:
                          None)
    --rule RULE           policy rule to select (repeatable); compile-cache
                          requires explicit selection (default: [])
    --workers WORKERS     maximum concurrent operations (default: 4)
    --no-mirror           skip publishing missing upgrade targets to stuff
                          before audit-upgrades and python-standard (default:
                          False)
    --no-auto-merge       open or update pull requests without auto-merge,
                          disabling it on a reused pull request (default: False)
    --max-pull-requests N
                          leave at most N repomod fix pull requests open across
                          the catalog (1 to 8); branches past the cap stay local
                          and fail the run until a later run publishes them
                          (default: 8)
    Shared options: --repo, --tag

    Examples:
      repomod fix --repo laputa-systems/stuff --rule owned-tool-support
  """

## Help for `repomod sync`.
export const sync_page = r"""
  usage: repomod sync [--dry-run] [--keep-archived] [--json] [--workers WORKERS]

  clone or safely fast-forward catalogued checkouts
  By default, sync unpaused Tier 1 and Tier 2 repositories. Use
  repomod checkouts OWNER/REPO for an explicit on-demand sync.

    --dry-run        report planned changes without applying them (default: False)
    --keep-archived  never remove an archived checkout or edit the catalog
                     (default: False)
    --json           write one JSON document to stdout (default: False)
    Shared options: --workers

    Examples:
      repomod sync --dry-run
  """

## Help for `repomod pins`.
export const pins_page = r"""
  usage: repomod pins {refresh} ...

  refresh approved action, tool, and toolchain pins

    Examples:
      repomod pins refresh --check
  """

## Help for `repomod pins refresh`.
export const pins_refresh_page = r"""
  usage: repomod pins refresh [--check]
                              [--only {actions,python,typescript,musl}]

  refresh pin files from their upstream sources

    --check               report drift without writing (default: False)
    --only {actions,python,typescript,musl}
                          pin group to refresh (default: None)
    Examples:
      repomod pins refresh --only actions --check
  """

## Help for `repomod musl`.
export const musl_page = r"""
  usage: repomod musl {build} ...

  build the canonical musl toolchain image

    Examples:
      repomod musl build --platform linux/arm64
  """

## Help for `repomod musl build`.
export const musl_build_page = r"""
  usage: repomod musl build --platform {linux/amd64,linux/arm64}
                            [--output PATH]

  build a local OCI layout

    --platform {linux/amd64,linux/arm64}
                          target image platform (required)
    --output PATH         OCI layout output directory (default: .work/oci/musl)
    Examples:
      repomod musl build --platform linux/arm64 --output .work/oci/musl
  """

## Help for `repomod push`.
export const push_page = r"""
  usage: repomod push [--repo REPO] [--tag TAG] [--workers WORKERS]

  push checked-out branches that are ahead of their origin upstream
  Defaults to unpaused Tier 1; --repo may name an unpaused Tier 2 repository.

    Shared options: --repo, --tag, --workers

    Examples:
      repomod push --repo laputa-systems/stuff
  """

## Help for `repomod merge`.
export const merge_page = r"""
  usage: repomod merge [--repo REPO] [--tag TAG] [--workers N] [--dry-run]
                       [--workers WORKERS]

  merge open pull requests from repomod fix branches
  Defaults to unpaused Tier 1; --repo may name an unpaused Tier 2 repository.

    Shared options: --repo, --tag, --dry-run, --workers

    Examples:
      repomod merge --repo laputa-systems/stuff --dry-run
  """

## Help for `repomod release`.
export const release_page = r"""
  usage: repomod release [--repo REPO] [--tag TAG] [--dry-run] [--json]
                         [--owner OWNER] [--propagate] [--consumer OWNER/REPO]
                         [--workers WORKERS] [--no-mirror] [--no-auto-merge]
                         [REPO ...]

  trigger release builds for the current default-branch HEAD and poll until green; without --repo/--tag, target releases at least 10 commits behind
  Dispatch defaults to unpaused Tier 1; --repo may name an unpaused Tier 2
  producer. Propagation uses the same rule for consumers and --consumer.

    --dry-run             check selected repositories without dispatching
                          releases (default: False)
    --json                write structured dry-run output to stdout (default:
                          False)
    --owner OWNER         select a repository owner (dry-run only) (default: [])
    REPO                  select repositories (dry-run only) (default: None)
    --propagate           after a green release, open pull requests moving every
                          consumer's pins of it to the release; Ctrl-C lets
                          running consumer fixes finish and starts no others
                          (default: False)
    --consumer OWNER/REPO
                          limit --propagate to this consumer; repeatable
                          (default: [])
    --no-mirror           skip publishing released crates.io versions to stuff
                          before --propagate (default: False)
    --no-auto-merge       open or update --propagate pull requests without auto-
                          merge (default: False)
    Shared options: --repo, --tag, --workers

    Examples:
      repomod release
      repomod release --repo laputa-systems/stuff
      repomod release --repo laputa-systems/ptytest --propagate
  """

## Help for `repomod gc`.
export const gc_page = r"""
  usage: repomod gc [--dry-run] [--force] [--workers WORKERS]

  remove checkouts the catalog no longer references

    --force  also consider dirty or non-default-branch checkouts (default:
             False)
    Shared options: --dry-run, --workers

    Examples:
      repomod gc --dry-run
  """

## Help for `repomod clean`.
export const clean_page = r"""
  usage: repomod clean [--repo REPO] [--tag TAG] [--dry-run]
                       [--workers WORKERS]

  remove known generated build directories from clean catalogued checkouts
  Defaults to unpaused Tier 1; --repo may name an unpaused Tier 2 repository.

    Shared options: --repo, --tag, --dry-run, --workers

    Examples:
      repomod clean --dry-run
      repomod clean --tag rust
  """

## Help for `repomod discover`.
export const discover_page = r"""
  usage: repomod discover [--owner OWNER] [--json]

  sync catalogued entries with GitHub, removing archived repositories and adding new ones to pending

    --owner OWNER  GitHub owner to discover (repeatable) (default: [])
    Shared options: --json

    Examples:
      repomod discover --owner joshuarli --json
  """

## Help for `repomod deps`.
export const deps_page = r"""
  usage: repomod deps
                      {snapshot,check,why,report,ownership,diff,enrich,mirror,apks,render} ...

  inventory the dependency inputs of catalogued repositories

    Examples:
      repomod deps report
  """

## Help for `repomod deps snapshot`.
export const deps_snapshot_page = r"""
  usage: repomod deps snapshot [--repo REPO] [--tag TAG] [--workers WORKERS]
                               [--strict]

  read the origin/HEAD tree of each selected checkout and write fleet/dependencies/v1

    --strict  exit 1 when a selected repository is failed or unavailable
              (default: False)
    Shared options: --repo, --tag, --workers

    Examples:
      repomod deps snapshot --repo laputa-systems/stuff
  """

## Help for `repomod deps check`.
export const deps_check_page = r"""
  usage: repomod deps check [--repo REPO] [--tag TAG] [--strict]

  regenerate the inventory in memory and list files that differ from fleet/dependencies/v1

    Shared options: --repo, --tag, --strict

    Examples:
      repomod deps check --strict
  """

## Help for `repomod deps why`.
export const deps_why_page = r"""
  usage: repomod deps why [--repo REPO] [--tag TAG] [--include-private]
                          [--max-paths MAX_PATHS] [--json]
                          package

  read the inventory and print every simple path from each selected project to the matching package instances

    package               name, ecosystem:name, or either with @version
    --max-paths MAX_PATHS
                          maximum dependency paths to show (default: 20)
    Shared options: --repo, --tag, --include-private, --json

    Examples:
      repomod deps why cargo:serde --max-paths 10
  """

## Help for `repomod deps report`.
export const deps_report_page = r"""
  usage: repomod deps report [--repo REPO] [--tag TAG] [--include-private]
                             [--json]

  read the inventory and print composition, concentration, divergence, source risk, scope, first-party, and freshness analyses

    Shared options: --repo, --tag, --include-private, --json

    Examples:
      repomod deps report --json
  """

## Help for `repomod deps ownership`.
export const deps_ownership_page = r"""
  usage: repomod deps ownership [--repo REPO] [--tag TAG] [--include-private]
                                [--json]

  read the inventory and policy files and classify every component as owned, mirrored, substitutable, or upstream, per ecosystem and per repository

    Shared options: --repo, --tag, --include-private, --json

    Examples:
      repomod deps ownership --json
  """

## Help for `repomod deps diff`.
export const deps_diff_page = r"""
  usage: repomod deps diff [--from REV] [--to REV] [--json]

  read fleet/dependencies/v1 at two revisions and list added, removed, and changed repositories, instances, versions, sources, and issues

    --from REV  base Git revision (default: None)
    --to REV    comparison Git revision (default: None)
    Shared options: --json

    Examples:
      repomod deps diff --from HEAD~1 --to HEAD --json
  """

## Help for `repomod deps enrich`.
export const deps_enrich_page = r"""
  usage: repomod deps enrich [--refresh] [--offline] [--json]

  read the inventory and query upstream registries and OSV for resolved Cargo, Python, npm, and Go components; write ~/.cache/repomod/deps-enrichment.json

    Shared options: --refresh, --offline, --json

    Examples:
      repomod deps enrich --offline
  """

## Help for `repomod deps mirror`.
export const deps_mirror_page = r"""
  usage: repomod deps mirror [--repo REPO] [--tag TAG] [--workers WORKERS]
                             [--dry-run]

  relock each selected repository against crates.io, npm, and PyPI in a disposable copy, then publish through stuff every version its current or upgraded lockfiles need that stuff does not serve; skips private repositories, forks, and repositories that ignore audit-upgrades
  Defaults to unpaused Tier 1; --repo may name an unpaused Tier 2 repository.

    --workers WORKERS  maximum concurrent operations (default: 8)
    --dry-run          list what is missing without publishing (default: False)
    Shared options: --repo, --tag

    Examples:
      repomod deps mirror --repo laputa-systems/stuff --dry-run
  """

## Help for `repomod deps apks`.
export const deps_apks_page = r"""
  usage: repomod deps apks [--write]

  scan the tracked JSON, TOML and KIND NAME URL SIZE SHA256 line locks and *.sha256 lists of REPOSITORY/ARCH/PACKAGE.apk paths of every catalog checkout for Alpine CDN APKs pinned by SHA-256 and compare them with the generated block of mirror/manifest.toml; then scan Dockerfiles, shell scripts, Makefiles and workflows of non-fork checkouts, and those in forks that name the stuff Alpine repository, for apk add name=version pins, add them and the musl lock's packages to mirror/alpine.toml with their dependency closure resolved by apk in the approved Alpine image (requires docker), and move entries Alpine retired to the stuff repository's copy; exit 1 when either file is stale unless --write rewrites it

    --write  rewrite the generated block of mirror/manifest.toml and
             mirror/alpine.toml (default: False)
    Examples:
      repomod deps apks
      repomod deps apks --write
  """

## Help for `repomod deps render`.
export const deps_render_page = r"""
  usage: repomod deps render [--output OUTPUT] [--repo REPO] [--tag TAG]
                             [--include-private] [--status]

  read the inventory and enrichment cache and write a static dashboard under .work/dependencies/dashboard

    --output OUTPUT  output directory (default .work/dependencies/dashboard)
                     (default: None)
    --status         also read live CI, release, upstream, pull request, and
                     checkout status (default: False)
    Shared options: --repo, --tag, --include-private

    Examples:
      repomod deps render --output .work/dependencies/dashboard
  """

## Help for `repomod loc`.
export const loc_page = r"""
  usage: repomod loc {snapshot} ...

  count lines of code in catalogued repositories with loc

    Examples:
      repomod loc snapshot --repo laputa-systems/stuff
  """

## Help for `repomod loc snapshot`.
export const loc_snapshot_page = r"""
  usage: repomod loc snapshot [--repo REPO] [--tag TAG] [--workers WORKERS]
                              [--strict]

  count each selected repository's default branch now and at the start of every day since the first of the month three months back, and write the counts under fleet/loc/v1; a tree already counted is not counted again, and a partial clone fetches the files it lacks in one request; requires a loc with the revisions command on PATH (see ~/repos/loc)

    Shared options: --repo, --tag, --workers, --strict

    Examples:
      repomod loc snapshot --repo laputa-systems/stuff --strict
  """

## Help for `repomod languages`.
export const languages_page = r"""
  usage: repomod languages {snapshot,summary} ...

  inventory first-party scripting languages, roles and the entry points XSH can still replace

    Examples:
      repomod languages summary
  """

## Help for `repomod languages snapshot`.
export const languages_snapshot_page = r"""
  usage: repomod languages snapshot [--repo REPO] [--tag TAG] [--workers WORKERS]
                                    [--strict]

  classify the first-party files of each selected repository's default-branch commit by language and role, list the remaining eligible executables, CI run blocks and Make recipes and the interpreters they need, and write fleet/languages/v1; classification uses fleet/policy/language-policy.toml; requires the pinned ast-grep on PATH

    Shared options: --repo, --tag, --workers, --strict

    Examples:
      repomod languages snapshot --repo laputa-systems/stuff --strict
  """

## Help for `repomod languages summary`.
export const languages_summary_page = r"""
  usage: repomod languages summary [--repo REPO] [--tag TAG] [--all] [--json]

  summarize fleet/languages/v1 by repository, most remaining eligible work first

    --repo REPO  owner/repository to select (repeatable) (default: [])
    --tag TAG    catalog tag to select (repeatable) (default: [])
    --all        include repositories with no remaining eligible work (default: False)
    --json       write the selected rows as JSON (default: False)
    Examples:
      repomod languages summary --tag xsh
  """

## Help for `repomod tools`.
export const tools_page = r"""
  usage: repomod tools {which,coverage,substitute} ...

  resolve owned commands to their maintained repositories

    Examples:
      repomod tools which stuff
  """

## Help for `repomod tools which`.
export const tools_which_page = r"""
  usage: repomod tools which [--json] COMMAND

  resolve a command to its producer, checkout, and installed executable without running it

    COMMAND  executable name or path (required)
    Shared options: --json

    Examples:
      repomod tools which stuff --json
  """

## Help for `repomod tools coverage`.
export const tools_coverage_page = r"""
  usage: repomod tools coverage [--json]

  account for every owned repository's help and support coverage

    Shared options: --json

    Examples:
      repomod tools coverage --json
  """

## Help for `repomod tools substitute`.
export const tools_substitute_page = r"""
  usage: repomod tools substitute [--json] NAME

  Read fleet/policy/owned-substitutes.toml and print the owned producer that replaces NAME as tab-separated PRODUCER, KIND, and MATCHED fields.

    NAME  upstream package, action, URL, or label to look up (required)
    Shared options: --json

    Examples:
      repomod tools substitute ninja-build --json
  """

## Help for `repomod upgrades`.
export const upgrades_page = r"""
  usage: repomod upgrades {validate,graph,plan,explain,baseline,check,mirror-check} ...

  plan dependency-ordered fleet upgrades and check their qualification evidence

    Examples:
      repomod upgrades validate
      repomod upgrades plan --baseline .work/tmp/fleet-green/baseline.json --discover
  """

## Help for `repomod upgrades validate`.
export const upgrades_validate_page = r"""
  usage: repomod upgrades validate [--manifest PATH] [--json]

  validate fleet/upgrades.toml against the catalog, inventory and policy

    --manifest PATH  upgrade manifest (default fleet/upgrades.toml) (default:
                     None)
    Shared options: --json

    Examples:
      repomod upgrades validate --json
  """

## Help for `repomod upgrades graph`.
export const upgrades_graph_page = r"""
  usage: repomod upgrades graph [--manifest PATH] [--platform PLATFORM]
                                [--json]

  print provider-to-consumer relationships, waves, cycles and coverage

    --platform PLATFORM  keep only relationships that apply to this target
                         triple (default: None)
    Shared options: --manifest, --json

    Examples:
      repomod upgrades graph --json --platform aarch64-apple-darwin
  """

## Help for `repomod upgrades plan`.
export const upgrades_plan_page = r"""
  usage: repomod upgrades plan [--manifest PATH] [--baseline PATH]
                               [--target NODE=REV] [--discover] [--repo REPO]
                               [--platform PLATFORM] [--json]

  Compute actions, waves, prerequisites, canaries and blockers for the selected targets. Reads the inventory, policy, manifest and a captured baseline; never fetches, executes, publishes or merges. Exit 0 when a plan was produced and some action can proceed, 1 when inputs are invalid or every action is blocked.

    --baseline PATH    baseline JSON from `repomod upgrades baseline` (default:
                       None)
    --target NODE=REV  producer node and concrete revision (repeatable)
                       (default: [])
    --discover         add producers ahead of their consumers' pins and forks
                       behind upstream (default: False)
    --repo REPO        keep only targets in this owner/repository (repeatable)
                       (default: [])
    Shared options: --manifest, --platform, --json

    Examples:
      repomod upgrades plan --baseline .work/tmp/fleet-green/baseline.json --discover --json
      repomod upgrades plan --target laputa-systems/python-build=<sha> --baseline PATH
  """

## Help for `repomod upgrades explain`.
export const upgrades_explain_page = r"""
  usage: repomod upgrades explain [--manifest PATH] --producer OWNER/REPO
                                  --consumer OWNER/REPO [--json]

  show the evidence that orders a producer before a consumer

    --producer OWNER/REPO
                          producer node (required)
    --consumer OWNER/REPO
                          consumer node (required)
    Shared options: --manifest, --json

    Examples:
      repomod upgrades explain --producer laputa-systems/python-build --consumer laputa-systems/stuff
  """

## Help for `repomod upgrades mirror-check`.
export const upgrades_mirror_check_page = r"""
  usage: repomod upgrades mirror-check --stage PATH --pins PATH

  verify captured consumer packed-artifact digests against a staged mirror
  catalog and its actual files before changing the current generation

    --stage PATH  immutable staged directory containing catalog.json and files
    --pins PATH   nonempty JSON array: consumer, revision, source, file, sha256
    Checks only supplied pins from reviewed consumer source revisions. No network,
    publication or generation change.

    Examples:
      repomod upgrades mirror-check --stage .work/mirror-stage --pins .work/consumer-pins.json
  """

## Help for `repomod upgrades baseline`.
export const upgrades_baseline_page = r"""
  usage: repomod upgrades baseline --status PATH

  classify a captured `repomod status --json` into an upgrade baseline

    --status PATH  status JSON file (required)
    Examples:
      repomod upgrades baseline --status .work/tmp/fleet-green/status.json
  """

## Help for `repomod upgrades check`.
export const upgrades_check_page = r"""
  usage: repomod upgrades check [--manifest PATH] --plan PATH --evidence PATH
                                [--baseline PATH] [--json]

  validate qualification evidence against a plan and report the next eligible actions

    --plan PATH      plan JSON (required)
    --evidence PATH  evidence JSON (required)
    --baseline PATH  fresh baseline to revalidate heads against (default: None)
    Shared options: --manifest, --json

    Examples:
      repomod upgrades check --plan PLAN --evidence EVIDENCE --baseline BASELINE
  """

## Help for `repomod ci`.
export const ci_page = r"""
  usage: repomod ci {refresh,rank,steps,snapshot,check} ...

  collect, rank and snapshot fleet CI timings

    Examples:
      repomod ci refresh
      repomod ci rank --limit 20
  """

## Help for `repomod ci refresh`.
export const ci_refresh_page = r"""
  usage: repomod ci refresh [--days DAYS] [--html]

  Run the owned github-actions-report collector into a new dataset under .work/ci-report/data covering the last DAYS days through today.

    --days DAYS  days of history to collect (default: 7)
    --html       also build the offline HTML report (default: False)
    Examples:
      repomod ci refresh --html
      repomod ci refresh --days 30
  """

## Help for `repomod ci rank`.
export const ci_rank_page = r"""
  usage: repomod ci rank [--data PATH] [--days DAYS] [--limit LIMIT] [--json]

  Time-to-green is a green commit's earliest run creation to latest completion, for default-branch pushes and separately for pull-request heads; a commit is green when every workflow's latest attempt succeeded. A commit is flaky when a workflow failed an attempt and a later attempt on the same SHA succeeded; flake rate is reported and breaks time-to-green ties. A repository with fewer than 5 default-branch commits in the window is measured over the last 30 days of collected runs. The critical job is the slowest job of a default-branch commit.

    --data PATH    dataset directory (default: newest) (default: None)
    --days DAYS    rank only the last DAYS days of the dataset (default: None)
    --limit LIMIT  show only the slowest N repositories (default: None)
    Shared options: --json

    Examples:
      repomod ci rank --limit 20
      repomod ci rank --json
  """

## Help for `repomod ci steps`.
export const ci_steps_page = r"""
  usage: repomod ci steps [--data PATH] [--days DAYS] --repo OWNER/REPO
                          [--json]

  fetch step timings of a repository's latest critical-path job

    --repo OWNER/REPO  repository (required)
    Shared options: --data, --days, --json

    Examples:
      repomod ci steps --repo joshuarli/kache
  """

## Help for `repomod ci snapshot`.
export const ci_snapshot_page = r"""
  usage: repomod ci snapshot [--data PATH] [--days DAYS]

  write the latest observation to fleet/ci/v1/index.json without advancing baseline.json

    Shared options: --data, --days

    Examples:
      repomod ci snapshot
  """

## Help for `repomod ci check`.
export const ci_check_page = r"""
  usage: repomod ci check --baseline PATH [--data PATH |
                          --current-snapshot PATH] [--acknowledge-queueing]

  Compare a dataset or public snapshot with a committed baseline. A sufficient repository fails when its default-branch time-to-green p90 rises by more than the larger of 20% or 2 minutes. A rise is reported as a flake regression instead when it is no larger than the increase in flake rate applied to the baseline p90, because added rerun wait explains it. Repositories absent from either side, or without a sufficient default-branch sample or p90, are skipped with a reason. A regression whose repository queue p90 rose by at least half of its time-to-green rise is reported as explained by queueing and still fails unless --acknowledge-queueing is given.

    --baseline PATH       committed CI snapshot (required)
    --current-snapshot PATH
                          current public CI snapshot (default: None)
    --acknowledge-queueing
                          exit 0 for regressions explained by queueing; they are
                          still reported (default: False)
    Shared options: --data

    Examples:
      repomod ci check --baseline fleet/ci/v1/baseline.json --current-snapshot fleet/ci/v1/index.json
  """

## Help for `repomod topics`.
export const topics_page = r"""
  usage: repomod topics {diff,apply} ...

  compare or replace GitHub repository topics

    Examples:
      repomod topics diff --repo laputa-systems/stuff
  """

## Help for `repomod topics diff`.
export const topics_diff_page = r"""
  usage: repomod topics diff [--repo REPO] [--tag TAG] [--workers WORKERS]

  compare repository topics

    Shared options: --repo, --tag, --workers

    Examples:
      repomod topics diff --repo laputa-systems/stuff
  """

## Help for `repomod topics apply`.
export const topics_apply_page = r"""
  usage: repomod topics apply [--repo REPO] [--tag TAG] [--workers WORKERS]

  replace repository topics
  Defaults to unpaused Tier 1; --repo may name an unpaused Tier 2 repository.

    Shared options: --repo, --tag, --workers

    Examples:
      repomod topics apply --repo laputa-systems/stuff
  """

const introduction = r"""
  usage: repomod [-h]
                 {status,lint,fix,sync,pins,musl,push,merge,release,gc,clean,discover,deps,loc,languages,tools,upgrades,ci,topics} ...

  Inspect and synchronize fleet checkouts, check policy, publish repairs and manage releases.

  Common options:
    -h, --help  show this help message and exit
    --version   print the version; `repomod version` does the same
  """

## All commands, examples and producer contact details.
export const full = introduction
  + "\n\nrepomod status:\n" + status_page
  + "\n\nrepomod lint:\n" + lint_page
  + "\n\nrepomod fix:\n" + fix_page
  + "\n\nrepomod sync:\n" + sync_page
  + "\n\nrepomod pins:\n" + pins_page
  + "\n\nrepomod pins refresh:\n" + pins_refresh_page
  + "\n\nrepomod musl:\n" + musl_page
  + "\n\nrepomod musl build:\n" + musl_build_page
  + "\n\nrepomod push:\n" + push_page
  + "\n\nrepomod merge:\n" + merge_page
  + "\n\nrepomod release:\n" + release_page
  + "\n\nrepomod gc:\n" + gc_page
  + "\n\nrepomod clean:\n" + clean_page
  + "\n\nrepomod discover:\n" + discover_page
  + "\n\nrepomod deps:\n" + deps_page
  + "\n\nrepomod deps snapshot:\n" + deps_snapshot_page
  + "\n\nrepomod deps check:\n" + deps_check_page
  + "\n\nrepomod deps why:\n" + deps_why_page
  + "\n\nrepomod deps report:\n" + deps_report_page
  + "\n\nrepomod deps ownership:\n" + deps_ownership_page
  + "\n\nrepomod deps diff:\n" + deps_diff_page
  + "\n\nrepomod deps enrich:\n" + deps_enrich_page
  + "\n\nrepomod deps mirror:\n" + deps_mirror_page
  + "\n\nrepomod deps apks:\n" + deps_apks_page
  + "\n\nrepomod deps render:\n" + deps_render_page
  + "\n\nrepomod loc:\n" + loc_page
  + "\n\nrepomod loc snapshot:\n" + loc_snapshot_page
  + "\n\nrepomod languages:\n" + languages_page
  + "\n\nrepomod languages snapshot:\n" + languages_snapshot_page
  + "\n\nrepomod languages summary:\n" + languages_summary_page
  + "\n\nrepomod tools:\n" + tools_page
  + "\n\nrepomod tools which:\n" + tools_which_page
  + "\n\nrepomod tools coverage:\n" + tools_coverage_page
  + "\n\nrepomod tools substitute:\n" + tools_substitute_page
  + "\n\nrepomod upgrades:\n" + upgrades_page
  + "\n\nrepomod upgrades validate:\n" + upgrades_validate_page
  + "\n\nrepomod upgrades graph:\n" + upgrades_graph_page
  + "\n\nrepomod upgrades plan:\n" + upgrades_plan_page
  + "\n\nrepomod upgrades explain:\n" + upgrades_explain_page
  + "\n\nrepomod upgrades baseline:\n" + upgrades_baseline_page
  + "\n\nrepomod upgrades mirror-check:\n" + upgrades_mirror_check_page
  + "\n\nrepomod upgrades check:\n" + upgrades_check_page
  + "\n\nrepomod ci:\n" + ci_page
  + "\n\nrepomod ci refresh:\n" + ci_refresh_page
  + "\n\nrepomod ci rank:\n" + ci_rank_page
  + "\n\nrepomod ci steps:\n" + ci_steps_page
  + "\n\nrepomod ci snapshot:\n" + ci_snapshot_page
  + "\n\nrepomod ci check:\n" + ci_check_page
  + "\n\nrepomod topics:\n" + topics_page
  + "\n\nrepomod topics diff:\n" + topics_diff_page
  + "\n\nrepomod topics apply:\n" + topics_apply_page
  + "\n\n" + version.footer
