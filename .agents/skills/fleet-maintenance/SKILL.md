---
name: fleet-maintenance
description: Sweep the Stuff fleet for stale GitHub issues and TODOs, small repairs, outdated docs and repomod refresh PRs. Use for cross-repository housekeeping. For one repository use gardening or docs-refresh directly.
---

# Maintain the fleet

Run from Stuff’s clean canonical main checkout. Follow [fleet authority](../../../docs/fleet.md#fleet-authority-start-here)
and the [Fleet Creed](../../../docs/charter.md). Keep a requested audit read-only.
A sweep grants no extra merge, release, deployment or campaign authority.

## Build one queue

Default sweeps cover Tier 1 only. Intersect every candidate list with
`fleet/fleet show --tier 1 --inventory managed --freshness offline --json`.
A named Tier 2 consumer request needs its own scope, acceptance and stopping
condition. Exclude Tier 3 and 4 even when their CI is red. Never open issues
or perform upkeep for them as part of a sweep.

1. Run `fleet/fleet brief`, `fleet/fleet prs` and `fleet/fleet ready`. Record missing
   sources. Check drafts, claims, assignments and holds before picking work.
   Reuse matching PRs. Separate red default branches from red topic branches.
   For a fork, compare failing job names, runner targets and dependencies with
   the [platform floor](../../../docs/platform-floor.md) and the workflows
   selected by repomod. Track inherited jobs on excluded platforms under
   workflow convergence. Check for release dependencies before retiring jobs.
   Preserve required checks and supported coverage.
   Before an action batch, run `fleet/repomod pins refresh --only actions --check`.
   If a proposed pin goes backwards, compare the upstream release and its
   commit with the policy. Resolve stale pins in Stuff before rolling out
   consumers. Keep each subaction under its repository's single lock entry.
   Check the concurrency group against the release gate before changing
   workflow settings. Several upstream jobs can start releases for the same
   commit. Preserve serialization and cancellation behavior.
   When a batch hits the eight-PR cap, retain the local branch. Rerun the
   same selection for the held repository when capacity returns and verify
   that the published head matches the reviewed commit.
   Recheck after merge. A release during CI can make a second refresh
   differ. Compare the changed entry with the release time and commit.
   An approved inline SHA already passes. A raw action plan may still offer
   a tag and lock conversion, so check the rule before proposing that change.
   Before dispatch, review `fleet/fleet changes --as HARNESS:HOST:SESSION`.
   If a capped feed is incomplete, keep the errors and repeat the read for
   the intended repositories by name. Acknowledge only a complete reviewed
   read with the same selection and `--ack AS_OF`.
2. Check checkout availability within that allowlist using `fleet/repomod sync --keep-archived --dry-run --json`
   (`repositories[].repository`). Restrict it to the requested scope. Check failures.
   For authorized catalog-wide sync run `fleet/repomod sync --keep-archived --json`.
   Compare the resulting names with the preview. A `fetched` checkout can
   still contain unrelated work. Verify its published default in a clean
   worktree with `lint --repo OWNER/REPO --checkout PATH`.
   Sync has no repo selector. For a narrow pass verify the target’s default
   head directly. The fix command syncs its selection.
3. Compare two inventories. Preview `fleet/fleet todo sync --all --json` (or repeat
   `--repo` for a subset). Independently search open GitHub issues by catalog owner,
   oldest updated first. Intersect **both** results with the allowlist by full
   repository name. The mirror preview includes unmanaged repos. Split capped searches
   by repo or date. Include issues without a TODO label. Match ticket IDs against
   the published backlog and inspect duplicates, skipped repos and stale refs.
   Count label matches separately from confirmed mirrors. Check upstream drafts
   against the submission goal even when the fork already contains the patch.
4. Keep successful plans even when another repo fails. For stale refs fetch the
   default branch from the verified origin. For a missing blob in a partial clone
   read `work/tickets/` (or `TODO.md` where a repository still has one) at the reported revision. Retry only affected repos
   and replace their earlier results. Count invalid backlogs, disabled issues and
   absent files separately. Check the parser error against the published file.
5. Run `fleet/repomod lint --json` with the same scope. For the whole managed
   fleet add `--include-private`. Default lint skips private repositories.
   When the installed checkers lag their published fixes, use a clean worktree
   at the verified producer revision. Set `REPOMOD_MDTOOL` to the absolute
   executable and put that revision's workflow-lint first on PATH.
   Save the JSON even on exit 1 (violations) or 2 (operational failures).
   Count `kind == "operational"` separately and keep the other findings.
   Lint emits findings only. Use the sync selection as the denominator and
   verify coverage before counting a missing row as clean. Group findings
   by rule and producer. Review existing fixes first. Rank verified obsolete records,
   small independent fixes and broken instructions ahead of speculative cleanup.

## Work through eligible repositories

Read and apply the installed usr skills under `~/.agents/skills/` (source in
`~/usr/dotfiles/base/.agents/skills/`). Pass each one the repository, current
default SHA, selected items, excluded work and allowed writes.

- Use usr's [gardening skill](https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/skills/gardening/SKILL.md)
  in garden mode. Claim selected issues and PRs through
  [fleet claim](../../../docs/fleet.md#claiming-issues-and-pull-requests).
  After integration preview the repository’s mirror again. A single closure can
  share a plan with new issues and edits. Apply only a fully reviewed,
  authorized plan from the canonical host. Verify the resulting issue states.
- Use usr's [docs-refresh skill](https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/skills/docs-refresh/SKILL.md)
  for the affected docs and discovered drift in each
  selected repo. Keep whole-repo refreshes explicit. Record blocked evaluations.
- For a new mechanical refresh, check default CI, overlap and free PR slots.
  Preview `fleet/repomod fix --repo OWNER/REPO --rule RULE --dry-run`. This checks
  selection only. Review the fixer and inputs before publishing. For PR-only work
  use the same selection without `--dry-run`, with `--no-mirror --no-auto-merge`.
  The latter disables auto-merge on reused PRs. Skip existing branches unless
  authorized to update them. Verify the remote diff, checks and PR URL. Recheck
  the rule on the PR head. The canonical default can still report the old finding.
  After merge compare the published tree with the reviewed head and check CI
  at the merge SHA. On a disposable checkout of that tree, replay the selected
  repair through `apply.apply` and require no commit, error or changed path.
  A raw planner can normalize an already valid pin that the rule accepts.
  A selection preview never exercises repair.
- Before substituting a registry dependency, check where each crate publishes.
  A local package build can succeed with dependencies the destination rejects.
  Scope any justified exception to the published manifest and test its siblings.
- For source changes, check every affected lock against the destination.
  Include nested projects and workspace members outside the selected test.
  Verify locked installation with the repository's approved tools. Record
  missing versions in the registry backlog and keep independent repairs moving.
- When a requirement changes, check which workspace owns each edited manifest.
  Run locked checks for independently locked projects, including excluded
  workspace directories. Review lock changes outside the affected ecosystem.
- Review concurrency before applying workflow settings. Watchers that create
  incidents and jobs that publish for one revision can require serialization
  even when their triggers differ. Preserve the existing writer boundary.
- Run the affected Docker recipe. An assignment after the image name becomes
  the executable unless a shell or `env` handles it. Pass variables with
  `docker run -e` before the image and keep the original warning policy.

Recheck the queue after each batch. Continue while independent safe work remains.
Report coverage, verified changes, links, pending checks and the specific evidence
or permission each deferred group needs. Keep private findings out of public PRs.
When a real case changes a decision, replay it against the improved skill. Keep
selection and cross-repo lessons here and local lessons in the owning usr skill.
