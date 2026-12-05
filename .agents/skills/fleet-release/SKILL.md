---
name: fleet-release
description: Run and supervise the repomod fleet release, repair failures, install fresh releases through ~/usr, and roll newly released owned tools through buildlib consumer pins.
---

# Fleet release

Use the canonical main checkout of `~/repos/laputa-systems/stuff`. Read `AGENTS.md`, `docs/fleet.md` (Release, Fix, Merge and Acquiring owned tools), and `docs/fleet-design.md`. Keep the checkout clean and preserve work in other checkouts. Run `uv run repomod sync` first and account for its errors before using an affected checkout.

Before starting or resuming work on a selected repository, follow
[check for existing work](../../../docs/fleet.md#check-for-existing-work).

## Release and recover

1. Run `uv run repomod release` and retain its output throughout the run. Without selectors it uses the release-age threshold. Keep a ledger of selected repositories, expected default-branch SHAs, run URLs and terminal outcomes. If supervising several repositories, check failed and blocked rows while independent releases run.
2. Inspect the exact default-branch CI and release runs with `gh run list` and `gh run view` including failed-job logs. Retry a demonstrated transient failure on the same revision. For a deterministic failure, follow the affected repository's instructions, fix the cause, verify it, and land the focused change. Wait for green CI on the new default-branch tip. Sync that checkout and run `uv run repomod release --repo OWNER/REPO` for each unresolved target. Explicit selectors bypass release age. Verify the run SHA after dispatch and carry skipped repositories forward with their reason.
3. Confirm each successful release is published at the expected tag and includes its intended assets and checksum evidence. Workflow success and an existing tag are intermediate results until publication is verified.

Use one watcher per active release and avoid polling the same run from multiple commands. For independent CI gates, group checks by repository and use a minute-scale interval. If GitHub returns a rate limit, check the reset with `gh api rate_limit` and stop authenticated polling until then. Rebuild the ledger from the recorded run URLs before restarting any watchers.

## Repin and install

1. Map newly published assets to their tool names through `fleet/policy/owned-tools.toml`, `fleet/policy/tools-lock.toml`, and the existing consumer locks. Use buildlib's lock command with an explicit release tag to resolve artifact names and digests. Check compatibility with the target and layout of every affected consumer. Approve corresponding entries in `fleet/policy/tools-lock.toml`, using the buildlib artifact policy and `buildlib-usage` flow for the buildlib wheel itself. Keep the update scoped to verified outputs of this release run.
2. Once the policy update is in the clean canonical checkout, run `uv run repomod release --repo OWNER/REPO --propagate` to move every consumer pin of the producer, or the documented `tools-lock` fixer to move tool pins alone. Inspect the proposed changes and watch CI at the exact PR heads. Land scoped passing changes within the release request's authority, preserving other work. Where a repin affects a release in this run, qualify the new input in the consumer and use its resulting green revision for release when applicable. If a new tool fails in a consumer, repair the producer, verify its replacement release, and repeat the affected pin. Record any tool whose published assets cannot serve its existing consumers.
3. Read `~/usr/docs/sync.md` and map successful releases to their supported installer tasks. From `~/usr` run `sh sync tools NAME ...` for the affected tasks. For installer tasks backed by a lock, use the verified new lock from the consumer update while preserving unrelated local edits. Check the resolved executable or managed tree and its receipt, revision or digest against the expected release, and run a smoke command. Record a released tool without a host asset or supported installer as an explicit installation gap.

Keep working through independent releases, repairs, repins and installs until each has a verified outcome or a specific external blocker. Report successful publications, installed revisions, and consumer checks, along with the run or evidence and unblock condition for each outstanding item.
