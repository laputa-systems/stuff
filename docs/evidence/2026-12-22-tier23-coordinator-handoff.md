# Tier 2/3 coordinator handoff — 2026-12-22

For the successor coordinator. The owner designated the coordinator for Tier 3, then
expanded the scope to Tier 2 on 2026-12-22, and granted full decision authority
("youre the coordinator, you decide. dont need me."). Work the backlog down without
gating on the owner. Merge PRs when CI is green.

## Hands-off lanes

- `big-pile-of-xsh` and `xmcp` are the owner's agents' lane. No coordinator lane there.
- lab (`~/repos/lab`, joshuarli/lab) is a consumer, not a fleet repo: it builds the
  pinned laputa-systems/omlx fork (`bin/build-omlx`) and serves fx subagents from it.
  omlx is heavily used; only its STUF-226 slice is parked (see below).

## Done and merged (this session)

STUF-226 path filtering (pattern spec below), each with the fail-closed aggregator fix
where noted:

- hickory-dns #15 + #16 (aggregator checkout fix)
- expat-parity #12 (including aggregator fix; macOS runner abandonment is infra flake)
- slsk #30 + #31 (aggregator fail-closed fix)
- aeneas #9 — completes the original four STUF-226 repos
- img #64 (joshuarli/img)
- ctrs #139 (joshuarli/ctrs) — evidence-gate filter mode, see below
- arm64emu-user #41 — both ci.yml and corpus.yml

STUF-233 XSH mutation lane (closed in stuff TODO.md; acceptance = `repomod lint`
reports no mutation-lane finding for buildlib/ffmpeg-build/pi-build, verified on main):

- stuff #520 — retention.xsh accepts `SHARD=xsh` (run assignment or step env) and the
  pinned buildlib/setup step; parity golden updated for the new finding message
- buildlib #147 — `scripts/xsh_mutants.xsh` (7 release_gate refusals, 7/7 killed),
  `SHARD=xsh` dispatch in `make mutants-diff`, gate classifies the runner as
  configuration (it failed closed as "unclassified" before that fix)
- ffmpeg-build #121 — `scripts/xsh_mutants.xsh`, step-env BASE/SHARD job
- pi-build #80 — `tools/xsh_mutants.xsh`, step-env BASE/SHARD job

Also merged: gdrive GDRV-2/GDRV-3 (#14), vault #77 (verification-only, no release),
zstd-rs STUF-156 (#17), extensions EXT-26 code side (#52: ledger defaults to
`$DL_ROOT/x/discovery/<project>/finds.jsonl`, synthetic fixture, real ledgers
gitignored).

## STUF-226 pattern (copy this)

Per repo, checked-in stdlib Python in `.github/scripts/`:

- `path_filter.py` — `classify(base, head)`: code=true unless every changed file is
  documentation (`.md`, `LICENSE*`, `.gitignore`); any lookup failure, empty diff, or
  bogus/zero base fails closed to true. `main()` reads BASE_SHA/HEAD_SHA/EVENT_NAME
  env; schedule/workflow_dispatch always true.
- `check_needs.py` — aggregator verdict: pass only when every need is `success` or
  `skipped`; failure/cancelled/abandoned/unknown fails. (Lesson from expat: macOS
  jobs can report `abandoned` in needs context; an aggregator that only checks
  "not failure" passes broken runs.)
- `workflow_scripts_test.py` — 5 tests (3 classify, 2 needs); run it in the changes
  job. Scenarios proven per repo: docs-only → false, source → true, real-history
  commits classified directly.

Workflow shape: triggers stay unrestricted. A `changes` job (checkout with
fetch-depth 0, filter step, script-test step) outputs `code`; each build job gets
`needs: changes` + `if: needs.changes.outputs.code == 'true'`; an `all` aggregator
(`if: always()`, needs changes + every gated job) runs check_needs.py over
`toJSON(needs)`. Jobs with internal needs keep them and add `changes` (cascade skip
also works). Use step `env:` for BASE/SHARD-style values, never inline
`VAR=${{ ... }}` assignments in run lines — repomod's tokenized step check rejects
them, which is how the first fx/pi jobs failed lint.

Variant: ctrs's evidence job is its aggregator. `check-ci-evidence.xsh` reads the
filter's `CODE` env (passed by the evidence job): `CODE=false` requires every
awaited build job `skipped` and `changes` successful; `CODE=true` keeps the
every-job-succeeded rule; anything else fails the gate. Tests:
`tests/ci/check_ci_evidence_test.xsh` via `make test-ci` (16 cases).

Reference implementations: `~/repos/slsk/.github/scripts/` (canonical copies),
`~/repos/ctrs/.github/workflows/scripts/check-ci-evidence.xsh` (evidence variant).

## In flight: fx#15 (the one open PR)

- laputa-systems/fx #15 (`fix/path-filter-ci`): changes job + gate on checks,
  zig_mode, build, e2e + `all` aggregator. Implemented and locally proven
  (5 script tests, real-history classification, workflow-lint clean).
- Blocked: fx main is red on two pre-existing zig_mode unit tests —
  `core.cli.cli_ask.test.stream-events error exits emit result line...` and
  `acp.jsonrpc.test.an error code that ACP defines...`. Main's last runs
  (2026-12-17, 2026-12-22) all failed before this PR's branch existed. The PR
  comment records this. Do not merge onto red main and do not fix fx product
  tests from this lane; they belong to the carry lane.
- Unblock step: when a main CI run concludes success, rerun fx#15's failed jobs
  (`gh run rerun <run> --repo laputa-systems/fx --failed`; the run id is on the
  PR checks page), then merge when green and update TODO.md STUF-226.

## STUF-225 state

- `fleet/repomod ci refresh` ran twice (second attempt resumed the first's
  dataset). The successor terminated it at 110/115 repos after ~9h wall: the
  collector is GitHub-rate-limit bound (3128s pauses to hold a 1500 reserve) and
  a live repo's pagination shifting mid-fetch aborts it with "rerun the backfill".
- `ci snapshot` was then run on the partial dataset and committed
  (`fleet/ci/v1/index.json`, window 2026-12-16..23, 106 measured repos).
  Missing, unmeasured: laputa-systems/xts, zig-build, zlib-rs, zstd-rs, zzz.
- Fresh numbers are in TODO.md STUF-225: 27 critical jobs >8m at p90 (xsh 67.8,
  aeneas nix 62.8, fx e2e 60.3, big-pile-of-zig 49.9, xmcp 49.2, arm64emu-user
  corpus 48.4, ...). Queueing still dominates time-to-green (hickory-dns 79.5m
  p90 with 62.2m queued). To refresh properly: rerun `fleet/repomod ci refresh`
  (it resumes into the same dataset under `.work/ci-report/data/`), then
  `ci snapshot` and `ci rank`.

## Ticket counts (2026-12-22)

P2+P3 headers (`### PREFIX-n · P# ·`) across the 84 tier 2/3 repos of the Dec 20
compliance snapshot: **257 total — 32 P2 + 225 P3** (tier 2: 14 P2 + 61 P3 = 75;
tier 3: 18 P2 + 164 P3 = 182). Counted from TODO.md in the 57 repos that have one;
27 repos (omlx, aeneas, hickory-dns, expat-parity, zzz, xmcp, ...) track work in
roadmaps without P2/P3 headers and are not counted. Stuff itself (tier 1) holds
23 more P2+P3 in its TODO.md. Concentrations: tm 41 P3, play 29, stats 13,
shck 11, crabtables 11.

STUF-226 candidate queue from the fresh rank is exhausted except fx#15 (above)
and omlx: aincrad2, cmake-build, asterinas, tm, ccache, zzz, tansu, gluon,
laputa, oxish, crabtables, swift-bylaws are all single-job shapes the ticket
leaves unfiltered (checked 2026-12-22). omlx is multi-job but every job runs on
hosted macOS runners (macos-15/macos-26), which cancelled whole unchanged-main
runs on 2026-12-21/22 (same SHA 659a348 passed 2026-12-20); revisit when the
pools are reliable, using the pattern above (`test` matrix + `mac-app-build`
roots, schedule/dispatch already force code=true in the filter script).

## Parked items (known, do not rediscover)

- EXT-26 history purge: the code side merged (#52), but the extensions repo's git
  history still contains 4 real discovery records. The coordinator deferred the
  purge explicitly; it needs a history rewrite decision, recorded as deferred.
- GDRV-4 (gdrive): compile-cache fixer no-ops (no buildlib setup anchor) and the
  owned-command leg needs a buildlib `gh` tool that does not exist. Parked on
  that tool landing in buildlib.
- Vault release: #77 merged verification-only; the release itself stays blocked
  per the vault roadmap.

## Infra lessons (2026-12-22 fleet state)

- Hosted runners are unreliable today: xcode-27 jobs cancel with zero steps after
  ~15m queued (ctrs macOS needed three attempts); ubuntu-24.04 long jobs get
  cancelled mid-run at ~28m (arm64emu-user build-test/clang). `gh run rerun
  <id> --failed` is the remedy; aggregators correctly report these as failures
  until a rerun lands. Log blobs for cancelled jobs often 404 — diagnose from
  job records (conclusion, runner_name, step count), not logs.
- buildlib PRs #143/#146/#147 got no workflow runs created at all (pushes and a
  close/reopen produced none while sibling branches ran). #147 merged on local
  proof instead: gate tests 16/16, ruff clean, `make mutants-xsh` 7/7 killed
  pre- and post-merge, mutation-lane lint clean. That precedent (hickory-dns
  merged the same way) is the fallback when CI creation itself is broken;
  otherwise merge only on green.
- Duplicate push+PR runs for one SHA can both survive despite the concurrency
  group (arm64emu-user #41); rerun the stale run's failed jobs to align the
  rollup.

## Checkout layout and commands

- Catalog workspace root is `~/repos`. laputa-systems repos live under
  `~/repos/laputa-systems/<name>/`; joshuarli repos are flattened to
  `~/repos/<name>/` (img, slsk, ctrs, gdrive, lab). Stuff's canonical checkout
  is this repo; run fleet commands from its root.
- Lint: `sh fleet/repomod lint --repo <owner/name>` (repeatable; note
  joshuarli/pi-build, not laputa-systems). CI data: `sh fleet/repomod ci
  snapshot|rank`. Retention tests:
  `sh fleet/xsht test xsh/repomod/retention_test.xsh` (parity test needs ruff:
  prefix `PATH="$PWD/.venv/bin:$PATH"`).
- Instabox: the free plan holds one shared `work` box with other sessions
  active. Lane directories exist at `/data/workspace/{hickory-dns,expat-parity,slsk,aeneas,extensions-src}`;
  reuse a directory there, never delete or repurpose the box.

## Immediate next steps for the successor

1. Watch fx main; when green, rerun fx#15 failed jobs, merge, update TODO.md.
2. When hosted macOS pools stabilize, do omlx STUF-226 with the pattern above.
3. Rerun `ci refresh` to completion when API budget allows (it resumes), then
   `ci snapshot`/`ci rank` and refresh STUF-225 evidence (zzz is currently
   unmeasured and was 12.8m in the December snapshot).
4. Work the 257 P2+P3 tickets rank-first (tm's 41 P3s are the largest block),
   verifying each ticket against live state before acting — several Dec tickets
   were already stale when audited this session.
5. EXT-26 purge and GDRV-4 only when their blockers clear (above).
