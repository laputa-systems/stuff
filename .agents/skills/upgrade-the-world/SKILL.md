---
name: upgrade-the-world
description: "Use for /upgrade-the-world: upgrade the fleet in dependency order, from qualified foundations and upstream refreshes through every affected consumer, including maintained forks; loop until each planned action is completed, blocked or held, and file hard blockers as deferred tickets."
disable-model-invocation: true
---

# Upgrade the world

Invoking this skill approves the run. Without asking, you may:
- open qualification and consumer pull requests
- land pull requests whose plan gates pass
- release through `fleet-release`
- approve qualified pins
- publish mirror updates

It does not approve the following, which still need the owner:
- a history rewrite outside an explicit `history = "rewrite"` tracking policy
- a change to the pinned Rust nightly
- catalog tag edits
- skipping a test

Apply [investment tiers](../../../docs/fleet.md#investment-tiers) before
creating work. Routine upgrades cover Tier 1. Include a Tier 2 dependency
only for a named consumer need and stop at its acceptance test. Preserve
frozen inputs for comparison without scheduling upgrades or filing follow-ups
against Tier 3 or 4. A maintained consumer owns replacement or promotion.

Run every command from the repository root of the canonical stuff checkout's main worktree. Stop before starting if `repomod/` or `fleet/` has uncommitted changes: `fix` runs the working tree's rules against the live catalog, and planning reads the working tree's policy. Read [upgrade planning](../../../docs/upgrades.md) first; it defines the manifest, the plan, the milestones and the evidence rules this procedure follows.

## Scope

**In scope:**
- **Dependency upgrades:** what each repository already depends on, including major versions, lockfiles, vulnerabilities an upgrade clears, and approved pins in `fleet/policy/`.
- **Owned foundations:** toolchains, build tools, libraries and images, and propagation of their new outputs to every affected consumer.
- **Upstream refreshes:** for maintained forks and release-source build repositories, following each repository's `tracking` policy in `fleet/upgrades.toml`. The catalog's `fork` tag does not decide this.

**Out of scope:**
- **Private repositories,** unless named with `--repo`.
- **Porting:** replacing or adding a dependency, and acting on `audit-banned`, `audit-registry` or the dashboard's Choices page. Adopting an owned producer is a separate owned-tools change, not an upgrade.
- **Held inputs:** the planner reports `[[holds]]` from the manifest, including the Rust nightly. Do not run the `rust-toolchain` fixer.
- **Catalog data:** catalog tags, `ignore` entries and `fleet/dependency-roles.toml`.

Read each repository's `AGENTS.md` and the code around a dependency before moving it. Skip an upgrade with a named reason when the repository has a real reason to stay put. Examples: a commented pin, an MSRV or platform floor, a version a sibling must match, or a major release that removes something the repository relies on.

## 1. Baseline

Run the `fleet-green` skill. Its survey writes `.work/tmp/fleet-green/status.json` and `.work/tmp/fleet-green/baseline.json`, and its report separates current-tip failures from historical failures, pending, missing and unavailable validation, conflicting pull requests and exemptions. None of pending, missing, unavailable or unreported counts as green.

Baseline repair is its own phase. When a failure blocks a prerequisite or required canary you need:
1. Repair it through the `green` skill as an ordinary red-CI fix, not as part of an upgrade.
2. Report it separately.
3. Rerun the survey.

Never describe the starting baseline as green when repairs were needed. Leave unrelated failures alone; the plan lists them under unrelated baseline failures, and they do not block independent work.

## 2. Plan

```sh
mkdir -p .work/tmp/upgrades
fleet/repomod deps snapshot
fleet/repomod upgrades validate
fleet/repomod upgrades plan --baseline .work/tmp/fleet-green/baseline.json --discover --json > .work/tmp/upgrades/plan.json
fleet/repomod upgrades plan --baseline .work/tmp/fleet-green/baseline.json --discover
fleet/repomod lint --rule audit-upgrades --rule audit-vuln --json > .work/tmp/upgrades/leaf.json
```

Commit and push a changed inventory as `chore(deps): ...` before planning against it. A validation error stops the run until the manifest or the evidence it names is corrected. Use `--repo OWNER/REPO` to scope the run and `upgrades explain --producer P --consumer C` to justify any ordering you act on.

Read the plan:
- **Targets** are concrete revisions. Do not substitute "latest" during the run.
- **Eligible actions** run now.
- **Waiting actions** wait on named prerequisites.
- **Blocked and held actions** carry their reasons.

Pins are not refreshed and approved up front. `fleet/repomod pins refresh --check` only discovers candidate pin targets; a pin is approved after its candidate qualifies.

## 3. Research

Every `refresh`, `bootstrap` and foundational `upgrade` needs an assessment before broad propagation. Ordinary leaf updates get a concise one. Read the official release notes, migration guides, advisories and upstream changes across the whole version interval, including minor and patch releases of compilers, libc, runtimes, crypto and widely used build tools. Then cover:
- API and ABI changes, defaults, platform requirements, compiler and runtime changes, deprecations, and known regressions.
- Effects on local patches and consumers, and the migrations required.
- Improvements relevant to this fleet, and workarounds the upstream change makes obsolete.
- The tests or measurements that prove correct adoption.

Give each change a disposition: `migrated`, `adopted`, `already-covered`, `not-applicable` with a reason, or `deferred` with a blocker. Record the assessment as the action's `researched` evidence. Passing old tests does not replace a required migration. Adopt improvements only where they serve the upgrade, not as unrelated rewrites.

## 4. Execute eligible actions

Before starting or resuming an action, follow [check for existing work](../../../docs/fleet.md#check-for-existing-work) in the affected repositories.

Run at most `concurrency` actions from the plan at a time, in separate lanes routed through `orchestrate`. A lane gets:
- a self-contained brief with the action JSON
- the scope and judgment rules above
- the repository's `AGENTS.md` pointers
- a detached worktree under that repository's `.work/wt/`, on an `upgrade-the-world/<short-name>` branch from the default tip; add `.work/` to `.git/info/exclude` first

Lanes never touch the canonical checkout, never use a `repomod/fix/*` branch, never weaken a test that is not wrong, and never write tickets. They report each milestone's evidence to the parent, which records it in `.work/tmp/upgrades/evidence.json`.

### Refresh (upstream sync)

Follow the action's `tracking` strategy:
1. **Prepare.** Fetch the upstream, verify it is the recorded `upstream`, and record the old merge base, the target upstream SHA, the original maintained tip and the candidate.
   - `fast-forward`: only when the fork has no maintained commits.
   - `merge`: merge the target upstream SHA and preserve history.
   - `rebase`: replay the patch stack.
   - `release-source`: update the locked source input and adapt the local patches.
2. **Compare.** Run `git range-diff` between the old and new patch series. Account for each local patch as retained, adapted, upstreamed or obsolete, with evidence.
3. **Test.** Run the relevant upstream tests and the fork's own regression tests. A conflict-free rebase proves nothing about behavior.
4. **Publish.**
   - `rebase` with `history = "rewrite"`: create the recovery ref at the old tip first, then push with `--force-with-lease=<branch>:<old tip>`.
   - Without rewrite permission: publish through an upstream merge.
   - A PR "rebase merge" does not install a rebased history.
   - Repositories whose instructions forbid pull requests, such as ghostty, get a prepared branch for the owner to apply.
5. **Leave upstream code alone.** Do not apply fleet formatting or dependency rewrites to it.

### Upgrade, rebuild and bootstrap

1. **Prepare the source.** Make the code and configuration migrations from the assessment.
2. **Build the candidate** with explicit inputs: the prerequisites' qualified artifacts, recorded by digest. Record per-target artifact digests. For a `bootstrap` action, follow its stages: build with the retained seed, then self-host or qualify, and only then replace the seed.
3. **Validate the producer** at the candidate revision.
4. **Run the canaries.** Run every required canary in an isolated consumer worktree with a temporary candidate lock or a scoped policy overlay, never a global approval. Record:
   - the consumer revision and temporary pin
   - the command and execution mode
   - the selection proof: an install receipt, provenance, or resolved path plus executable hash, whose `artifact_sha256` is the candidate's

   Putting a directory on `PATH` is not proof. A launcher that ignores `PATH`, such as big-pile-of-zig's `./zig`, needs the candidate substituted into its own lock. Choose canaries that cover the producer's supported platforms; completion still accounts for every affected consumer.
5. **Open the qualification pull request** with `fix --no-auto-merge` or `gh pr create` without auto-merge. Inspect a reused pull request and do not adopt unrelated work.
6. **Land the change.** Before landing, regenerate the baseline and run the evidence check:

   ```sh
   fleet/repomod status --refresh --json > .work/tmp/fleet-green/status.json
   fleet/repomod upgrades baseline --status .work/tmp/fleet-green/status.json > .work/tmp/fleet-green/baseline.json
   fleet/repomod upgrades check --plan .work/tmp/upgrades/plan.json --evidence .work/tmp/upgrades/evidence.json --baseline .work/tmp/fleet-green/baseline.json
   ```

   Merge only at the checked PR head, with a rebase or merge commit. Wait for default-branch CI.
7. **Publish** through the `fleet-release` skill's release step; this skill keeps no second release procedure.
8. **Verify the publication:** required assets, checksums, manifests, target coverage and visibility. A green workflow, a tag or a version string is not publication. If the published bytes differ from the qualified candidate, rerun every required canary against the published digest and record it under `published-verified`.
9. **Promote** by the repository's `promotion` policy:
   - `tools-lock`: approve in `fleet/policy/tools-lock.toml`, then `fix --rule tools-lock --no-auto-merge` for the affected consumers.
   - `buildlib`: `fleet/policy/buildlib.toml` and the `buildlib-usage` flow.
   - `owned-tools-image`: `sh fleet/xsh xsh/repomod/owned_tools_image_cli.xsh --write` and the image publication in the fleet docs.
   - `git-pin`: consumer pull requests.
   - `registry`: `stuff publish`.

   Keep the previous approved pins and artifacts for recovery.

### Propagate

When every prerequisite has reached `published-verified`:
1. Update the consumer's pins together with its own leaf upgrades from `.work/tmp/upgrades/leaf.json`.
2. Validate with the commands CI runs and check that the consumer selects the new artifact.
3. Land at the exact PR head and wait for default-branch CI.
4. Verify releases and `~/usr` installs where the consumer ships them.

## 5. Failures, resume and rollback

**When a foundation fails**
- Its descendants are blocked. Keep running the independent eligible actions.
- Repair a failing owned tool in its producer and requalify; never add an upstream fallback to make a consumer green.

**Revalidation**
- Revalidate the baseline and run `upgrades check` before every merge, publication or pin approval.
- A moved head, a changed upstream ref, a changed policy or inventory fingerprint, a changed pin or a changed digest invalidates the affected qualification. When the check reports stale inputs, replan.

**Resume**
- Treat the evidence file as a cache: reconcile each record with its GitHub run, commit or release before trusting it.
- Never repeat a publication that `published-verified` already records.
- Never merge a pull request whose head differs from the qualified head.

**Rollback**
- Restoring the previous approved pin rolls back a tool.
- Name any consumer where it does not: a data or schema migration, a published package version, or a service whose state the new binary already changed.

## Exit condition

Stop when every plan action is `completed`, `blocked` with evidence, `held`, or `skipped` with a reason, and no pull request from this run is open. A round that completes no milestone, clears no blocker and files no ticket ends the run. An item without progress after three rounds is a hard blocker.

## File hard blockers as deferred tickets

A hard blocker is in-scope work that cannot finish in this run:
- an unpublished, yanked or broken target
- a vulnerability without a clean upgrade
- missing credentials or settings
- a product decision
- a qualification that keeps failing
- three rounds without progress

Only the parent files tickets, after the lanes report:
- Follow the `todo` skill, in the affected repository, extending a matching ticket rather than adding another.
- Name the blocked action, the evidence, and the condition that unblocks it. Name `upgrade-the-world` in its recommendation.
- Commit tickets on an `upgrade-the-world/todos` branch in a worktree, open a pull request and merge it when green.
- At the start of a run, retry each open `upgrade-the-world` ticket once. Close a ticket when its blocker clears, with the revision and the check that proved it.

## Finish

1. Run `fleet/repomod deps snapshot`, then commit and push the inventory.
2. Run `fleet/repomod deps enrich --refresh` so `make deps` shows the result.
3. Report per action: its status, the evidence links, and the reason for each blocked, held or skipped action. Report baseline repairs separately, and list registry publications, promoted pins and anything still outdated.
