---
name: fleet-green
description: "Use for /fleet-green: survey fleet-wide failing CI with repomod sync and status, investigate each failure with gh, and report an execution plan that separates trivial fixes from work needing owner judgment. Reports only; it does not change repositories or merge."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Fleet green

Produce a decision-ready report on the fleet's red CI and the structured baseline that `upgrade-the-world` requires. Run from the repository root of the canonical stuff checkout's main worktree. `sync` and `status --refresh` update checkouts and the CI cache; everything else is a read. No commits, pushes, pull requests, merges, tag edits, test skips, or tickets in this workflow. Disabling or ignoring a test is a proposal the owner must approve, never an action taken here.

If `repomod/` or `fleet/` has uncommitted changes, stop before syncing: `status` reads the working tree's catalog, so the report would describe a catalog that is not published.

Apply [investment tiers](../../../docs/fleet.md#investment-tiers) to the
repair queue. Report routine repairs for Tier 1 and only the named consumer
requirement for Tier 2. Keep other tiers outside the queue even on red CI.
Preserve the full observation set required by the upgrade baseline.

## 1. Survey

```sh
git status --porcelain repomod fleet
mkdir -p .work/tmp/fleet-green
fleet/repomod sync
fleet/repomod status --refresh --json > .work/tmp/fleet-green/status.json
fleet/repomod upgrades baseline --status .work/tmp/fleet-green/status.json > .work/tmp/fleet-green/baseline.json
```

`baseline.json` is the structured handoff. Per repository it records the observed default-branch SHA, the SHA CI last ran on, each workflow's state and URL, conflicting pull requests, upstream divergence, and one state: `green`, `failing` (current tip), `historical-failure` (an older commit failed and the tip is unvalidated), `stale`, `pending`, `missing`, `unavailable` or `exempt`. Only `green`, and `exempt` with a declared alternative validation, qualify. Producing it is a read; it changes nothing.

`status --json` reports every catalogued public repository. Keep the full JSON. Do not use `--failed` as the CI source: it also includes conflicting pull requests and forks behind upstream, and drops passing workflow entries that are needed to spot superseded red runs.

Collate the attention set with a reason column:

```sh
jaq -r '
  .[]
  | (.workflows // []) as $wf
  | ($wf | any(.state == "failed" or .state == "error" or .state == "timed_out" or .state == "action_required" or .state == "startup_failure")) as $red
  | (if .ci_state == "failed" then "tip-failed"
     elif (.ci_error != null or $wf == []) then "unavailable"
     elif $red then "stale-workflow-red"
     else empty end) as $why
  | [$why, .repository, .ci_state, .ci_sha, .default_branch, (.ci_error // "")] | @tsv
' .work/tmp/fleet-green/status.json | sort > .work/tmp/fleet-green/findings.tsv
jaq -r '.[] | select(.ci_state == "pending") | .repository' .work/tmp/fleet-green/status.json | sort > .work/tmp/fleet-green/pending.txt
```

`tip-failed` is the rollup on the default branch's HEAD. `stale-workflow-red` is a red workflow run on an older commit while the rollup passes; it is a candidate for investigation, not a current failure until its head sha matches the tip. `unavailable` means CI data could not be read and needs its own row.

## 2. Investigate each finding

Read the finding's full object from `status.json`: `workflows[].url`, `ci_sha`, `default_branch`, `ci_error`, `open_prs`. Judge the tip, not history. For each failing workflow URL, take the run id as `${url##*/}` and read the run and its failed steps:

```sh
gh run view <id> -R <owner>/<repo> --json name,headSha,status,conclusion,url,jobs
gh run view <id> -R <owner>/<repo> --log-failed
```

Record the failing job and step names, the run URL, and a short error excerpt: failing command, error lines, exit code. Cap the log to the relevant lines; full logs stay in `gh` and are not copied into files.

If the run's `headSha` differs from the row's `ci_sha`, or the row is `unavailable`, find the tip's runs instead:

```sh
gh run list -R <owner>/<repo> --branch <default_branch> --commit <sha> --limit 10 \
  --json databaseId,name,status,conclusion,headSha,url
gh api repos/<owner>/<repo>/commits/<sha>/check-runs
```

A red run superseded by a later green run on the same sha is not a failure. If no run exists for the tip, say so rather than classifying an older run. For `stale-workflow-red`, check whether the red workflow is required and whether its head sha is the tip; report it as superseded when it is not.

Read `open_prs` entries with `mergeable == "CONFLICTING"` with `gh pr view <n> -R <owner>/<repo> --json number,title,url,headRefName,mergeable,mergeStateStatus` and `gh pr checks <n> -R <owner>/<repo>`. These are pull-request blockers, not default-branch CI; list them separately.

For a possible flake, list the last runs of that workflow and look for the same step failing intermittently. Report it as needing judgment; reruns belong to `green`, which stops after two.

Read the target repository's local `AGENTS.md`, `work/tickets/`, and `docs/roadmap.md` under `~/repos/` only when the log does not explain the failure. Read only. If `gh` is unauthenticated or a log cannot be fetched, record that gap instead of guessing a cause.

## 3. Classify each failure

- **Trivial**: one deterministic cause with a concrete edit, reproducible locally, no product decision, no credential, settings, or branch-protection change, no cross-repo coupling, and no test weakening. Typical cases are a missing generated-file step, tool or pin drift, a lockfile or snapshot mismatch, a lint rule introduced by a tool bump, or a workflow that stopped setting a required variable. Name the exact fix and the narrowest verification command, which is the command CI runs.
- **Needs judgment**: a behavior or design decision, a test asserting superseded behavior, a dependency major with an API break, a security override, registry or release publication, a required-check change, a flake, or a fix that needs credentials or a settings change. State the decision, the options, and the evidence that would settle it.
- **Heavy WIP — temporary skip proposal**: many related failures in a repository under active rewrite, where the failures encode the old design. Propose, never apply: the exact test or file and the narrowest ignore the ecosystem supports, why it is stale, an explicit removal condition (a ticket id or "when <change> lands"), and owner approval. Never disable a whole required check, never delete a test, and do not file the ticket without the owner's go-ahead.

Leave a failure unclassified rather than force it into a bucket when the log does not support a cause.

## 4. Report and execution plan

Save the report to `.work/tmp/fleet-green/report.md` and give the owner the same report in chat:

- Header: survey time, counts by reason, and a note that the report is scratch under `.work/`.
- One table per bucket: repository, check and step, short evidence with run URL, proposed action or named decision, and narrowest verification.
- A separate short list for pending checks, unavailable CI, conflicting pull requests, and dirty checkouts.
- An ordered execution plan: trivial fixes first, one lane per repository, routed to `green` and `orchestrate` only after owner approval; owner decisions next; WIP skip proposals last and behind approval. Name the command or skill for each batch.
- A stop list: what needs an owner answer, a credential, a settings change, or an external publication.

## The test

`baseline.json` exists for the same survey and agrees with the report: every `failing`, `historical-failure`, `pending`, `missing` and `unavailable` repository appears in the report. Every finding in `findings.tsv` has one row in a bucket, with a check or run URL and either a failing step, an explicit "could not fetch", or "superseded" plus its head sha. Trivial rows name a concrete action and a verification command; judgment rows name the decision. Nothing was committed, pushed, merged, or skipped, and pending or unavailable checks are not reported as green.
