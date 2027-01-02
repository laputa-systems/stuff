# repoctl: declarative GitHub control plane

Owner direction, 2026-12-30: deduplicate repository-settings tooling, centralize it, and establish an ideal modern GitHub configuration for the entire fleet. This is the design and acceptance contract; the fleet catalog and owning work records remain the only execution queue. Coordinate with fleet-executable-policy and sequence-ci4, without restarting either or changing project holds.

## Ownership and non-goals

Stuff owns repoctl, its typed policy, and the sole effective desired-state resolver. Use the existing fleet/catalog.toml repository identities, tiers, tags, exclusions and dispositions; extend the existing schema only when necessary. Repository-specific settings live in fleet/policy/github/ keyed by catalog identity, not in another repository list. If usr is outside the ordinary fleet enrollment, consume its existing catalog identity and explicit governance enrollment without changing its standing. Preserve archived, upstream-mirror, fork, independent-development, private and ignored boundaries. Discovery of an uncataloged repository is a report, never implicit enrollment. Do not expose private names in public catalog, PRs, CI or reports; use a restricted overlay with the same schema and an explicit authority boundary only where necessary.

Implement XSH under xsh/repoctl/ with a pinned fleet launcher. repomod remains the source-tree reconciler; repoctl owns remote GitHub settings. iac owns controller infrastructure, not another GitHub policy engine. usr exposes a thin command/integration, not a second implementation. Keep the model provider-neutral where practical for Niceforge contract parity, but do not block GitHub delivery on Niceforge. No Terraform, Pulumi, third-party settings bot, database, daemon or new language runtime.

Before designing, inventory actual implementations and callers across Stuff, usr, gh, iac, Buildlib, github-actions-report and all enrolled repositories: GitHub REST/GraphQL clients, github-protection, repomod, CI campaign, pr-watch, green, optimize-ci, action locks, repository bootstrap, manual scripts and org-level policy. Inspect source at pinned revisions, not search hits alone. Reuse the best existing implementations; extract one shared XSH GitHub foundation from the current code after comparison (transport, typed responses, paging, rate limits, errors, read/write classification). Pick one versioned location and publish/pin through existing fleet mechanisms; no parallel client or circular bootstrap. gh remains a general CLI, not a second policy writer. Move consumers in bounded PRs and delete superseded policy code and duplicate settings declarations after parity; demonstrate actual old paths are gone, not merely unused in a demo. Reuse existing github-protection effective-rule reporting and fleet-policy required gate.

## Early merge queue qualification

Run `fleet/repoctl settings OWNER/REPO` to see gaps in the evidence for
merge queues and required checks. The `stuff.repoctl.settings-evidence.v1`
report includes the same read-only observation as `observe`. It identifies
missing effective rules, queue parameters by ruleset ID, and gaps in classic
protection or check data. A successful classic protection response with
absent or null checks leaves a gap because the observer cannot distinguish
those cases. An empty list says nothing about other settings, plan
entitlements, compliance with desired policy or authority to make changes.

The typed outcome classifier in `xsh/repoctl/outcomes.xsh` is a standalone
building block, not a live queue observer or integration client. Its caller
must supply a complete observation tied to the pull request head, retain
request history, and independently qualify the head and authority before
submitting. An ambiguous request remains under observation when no entry is
visible; an entry seen earlier and then absent is reported removed. Checks
are interpreted only for the current combined SHA. A passing group is not a
merged pull request. Incomplete observations are unavailable, and a changed
head is stale even when the pull request is reported merged. The classifier
does not fetch observations, persist request history, or perform queue writes.
Client integration and live queue qualification remain open under STUF-320.

Run `fleet/repoctl observe laputa-systems/stuff` from the checkout root.
This read-only command resolves a managed catalog name to the current GitHub
repository ID and default branch. Its JSON separates effective merge queue
and status check rules by ruleset source, including inherited rules, from
classic protection. Match check names and source App IDs together.
For each queue rule, compare `settings` with the trial proposal. The
[GitHub rules API](https://docs.github.com/en/rest/repos/rules) calls the
per-entry passing requirement `ALLGREEN`. A queue with null settings
establishes membership of the rule in the effective set only. Missing
parameters supply no defaults. Incomplete or inconsistent parameters
fail the observation. The observer sorts checks by context and App identity
and rejects repeated evidence for the same rule type in a ruleset.
It reads repository metadata again after collecting rules and protection.
A changed repository ID, name, owner, default branch, visibility, fork or
archive status invalidates the observation. These reads cannot detect a
change followed by a reversal or guarantee an atomic policy snapshot.

`rules_status` and `protection_status` are independent. A null effective
list means the rules could not be read. An empty list means the endpoint
returned no relevant rules. A null classic result with status 404 leaves
classic protection unverified. Neither implies permission to enqueue or
change settings. Public organization ownership is only an eligibility
signal. Private entitlement, administrative permissions, workflow coverage
and check timing require separate verification.

Qualify GitHub merge queues alongside the read-only inventory. Stuff is the
first canary. XSH, Buildlib, Forge and Laputa each need their own evidence.
Keep personal repositories such as joshuarli/usr on their existing qualified
integration path. Recheck eligibility, effective rules, inherited workflows,
required contexts and their source Apps on the actual default branch.
An empty ruleset response alone proves none of these.

Run CI and lint on `merge_group.checks_requested`. Check out the combined
head and use the group's base SHA for the trusted policy and gate. Run the
full suite until change filtering has independent combined-diff evidence.
Exercise stacked, light, mixed and failing changes. Reject a missing or
mismatched base or head. A group run must never count as release evidence.

### Disposable trial

On 2027-01-01 the [isolated queue](https://github.com/laputa-systems/repoctl-canary/blob/98596b202a99552a76d1c0b550dc27907fdebd62/README.md)
required `queue-contract` from GitHub Actions (App 15368). It used merge commits,
three concurrent builds, groups of one to five, zero batching delay and
`ALLGREEN`. The check ran policy from the event base against the combined SHA.

All three PR checks passed. The [first member](https://github.com/laputa-systems/repoctl-canary/actions/runs/53062243956)
then failed deliberately in the queue. GitHub evicted it for `failed_checks`
and rebuilt both successors. The [ordinary change](https://github.com/laputa-systems/repoctl-canary/actions/runs/53062393325)
and [documentation change](https://github.com/laputa-systems/repoctl-canary/actions/runs/53062394797)
merged at their tested SHAs. No release was produced. After rollback, repository
settings, Actions permissions, rulesets and effective rules matched the initial
observations. The temporary branches and workflow were removed.

The five group runs took 10, 11, 44, 45 and 49 seconds including runner wait.
The three failed runs each included a 35-second delay. The nearest-rank p99
was 49 seconds. Neither this sample nor the five-minute trial timeout sizes
a production queue. Measure each target's required checks on combined heads,
preserve its history and approval rules, and obtain separate authority before
changing its settings.

### Stuff PR timing baseline

On 2026-12-31 at 03:50 UTC the first two pages of
`repos/laputa-systems/stuff/actions/workflows/ci.yml/runs?event=pull_request&per_page=100`
contained 200 distinct runs, from 51997345550 through 52895737948.
For each successful first attempt take `updated_at - created_at` in
seconds, sort ascending and use rank `ceil(n × p)` starting at one.
The 136 qualifying attempts had a median of 966 seconds, a
[p99 of 7,283 seconds](https://github.com/laputa-systems/stuff/actions/runs/52589984832)
and a maximum of 7,579 seconds. Exclusions were 54 cancellations, seven
failures, two unfinished runs and one successful retry. Later reruns and
completions can change the sample.

This measures elapsed workflow time including admission delays. In the
p99 run the required fleet-policy job waited 27m 5s then ran for 32s.
The aggregate gate finished one second before the final workflow update.
Measure actual combined revisions and each required context separately
before setting a timeout. These PR figures cannot establish queue latency
or runner consumption.

Share the queue state with green, pr-watch, the XSH gh client and CI cost
reporting. Bind enqueue to a qualified head. Observe entry identity, group
SHA, removals, rebuilds, cancellation and terminal PR state. Reconcile an
ambiguous response before retrying. Never update a queued branch or bypass
the queue. Only a confirmed merge of the admitted PR counts as integration.
Compare latency, rework and runner-seconds with the current baseline.

## Read-only plan

`fleet/repoctl plan OWNER/REPO` compares `fleet/policy/github/settings.json` and the
catalog with the effective GitHub rules. It only reads. `--human` prints text instead of
the `stuff.repoctl.plan.v2` JSON. `--policy FILE` selects another policy and
`--catalog FILE` selects another catalog. Without `--catalog`, the CLI uses
`REPOMOD_CATALOG` if set, or the production catalog. The `fleet/repoctl`
launcher currently sets `REPOMOD_CATALOG` to the production catalog, so pass
`--catalog` explicitly for the canary.

The policy file declares Stuff alone: an effective merge queue and the `fleet-policy`
check from GitHub Actions App 15368. It is a proposal and grants no authority to change
production. A repository it does not name is reported as unspecified.

- **Identity.** The policy records the numeric repository ID, so a deleted, recreated or
  renamed repository is refused.
- **Checks.** A required check matches on its name and App ID, in a ruleset or in classic
  protection. A missing App ID is unknown, and so is a check that is absent while classic
  protection cannot be read.
- **Gaps.** Queue parameters without a declared value, unobserved settings, classic
  protection that cannot be read, catalog pauses and recorded exceptions stay visible.
  A merge queue on a personal repository is unsupported.
- **Evidence.** The report carries digests of the policy, the catalog and the observation,
  and the time it expires. Its typed `changes` list names at most one create, update or
  delete of the repository ruleset named `repoctl`. It is empty when the ruleset matches.
  A required queue without desired parameters has a gap and no change.

`--snapshot FILE` replays a saved observation offline. The file holds
`schema: "stuff.repoctl.snapshot.v1"`, `captured_at` and `expires_at` in Unix milliseconds,
and the `observation` object of an earlier plan. Snapshots from the future, past their
expiry, valid for more than 15 minutes or for another repository ID are refused. Nothing
authenticates the file. Snapshots without an owned-ruleset observation cannot authorize
an apply.

| Exit | Meaning |
| --- | --- |
| 0 | everything matches and nothing is missing; no report reaches this yet, because each lists settings the plan does not read |
| 1 | drift |
| 2 | a gap or an unknown |
| 3 | invalid input |
| 4 | unsupported, reported ahead of the others |

## Apply a verified plan

Stuff is reserved: repoctl refuses to change its settings, even if another policy file
tries to allow it. The disposable `laputa-systems/repoctl-canary` is the only repository
this apply implementation may change. A policy file grants no production authorization.
Use an owner-operated, narrowly scoped administrative credential in `REPOCTL_ADMIN_TOKEN`.
The ordinary GitHub client and its read credentials still do all observations. Never put
the administrative token on a command line or in a plan.

On the authorized controller, first review the JSON produced by:

```sh
fleet/repoctl plan laputa-systems/repoctl-canary \
  --catalog xsh/repoctl/canary/catalog.toml \
  --policy xsh/repoctl/canary/settings.json > canary-plan.json
```

Drift normally gives plan exit 1; gaps give exit 2. After review, apply the same files:

```sh
fleet/repoctl apply laputa-systems/repoctl-canary --plan canary-plan.json \
  --catalog xsh/repoctl/canary/catalog.toml \
  --policy xsh/repoctl/canary/settings.json
```

Apply holds a fleet cache lock for the repository ID on this host, checks the production
reservation and reads the current catalog, policy and GitHub state again. Invocations
using different cache roots or hosts are not serialized; avoid concurrent operators.
The plan digest check and final re-observation detect concurrent changes visible before
the final read, but do not prevent simultaneous writes after both clients have read.
It refuses an unset token,
reserved policy, malformed or expired plan, wrong schema or identity, changed file or
observation digest, changed operations, catalog hold, archived or unmanaged repository,
or foreign or duplicate `repoctl` rulesets. A ruleset is foreign if it has a different
target, bypass actors, other conditions or unmanaged rules. The owned ruleset targets
`~DEFAULT_BRANCH`, is active and has no bypass actors. Other rulesets, inherited rules
and classic protection are never changed.

Immediately before the single write, apply observes again. It does not blindly retry a
write, even after a lost response. It reads the owned and effective rules after any
response. The `stuff.repoctl.receipt.v1` JSON gives the operation, policy and catalog
paths, before and after observation digests, HTTP status if available, and outcome:
`applied`, `unchanged`, or `unresolved`. Exit 0 requires zero drift in the managed
ruleset and a matching effective readback. An unchanged rejected write or unresolved
read exits nonzero. A successful plan cannot be applied twice: its old observation is
stale. Make a fresh plan to verify there are no further changes. These reads cannot form
an atomic snapshot or detect a change that is reversed between observations.

To roll the disposable trial back, review a fresh plan made with
`--policy xsh/repoctl/canary/empty.json` and the same canary `--catalog`. Apply that
new plan with those same arguments. It deletes only the owned ruleset. Read back and
make another plan; it should have no changes. This rollback does not remove inherited
rules, classic protection or rulesets owned by someone else.

On 2027-01-02 this ran end to end on the canary. The first apply created ruleset
`31083520`, and a fresh plan found no change left. A second apply of the same plan was
refused. The rollback plan deleted that ruleset, and the last plan found no change left
either. An apply against `laputa-systems/stuff` was refused as reserved.

## Desired state

A deterministic typed policy resolver combines the global baseline, explicitly selected capability/profile, inherited organization policy, existing catalog classification, and narrow per-repository overrides. Disallow ambiguous precedence, unknown keys, unmanaged-to-managed transitions by accident, or unspecified fields being treated as false. Separate desired values from effective observation; distinguish managed, inherited, unsupported, inaccessible, held, unmanaged, drifted and unknown. Exceptions have scope, reason, evidence, owner decision when needed, review date and removal condition. Stable repository IDs detect rename/transfer/recreation. Never equate absent, redacted or 403/404 with disabled.

Initial recommended baseline (policy proposal, not authority to change settings):
- First-party active repositories: PR-based changes to actual default branch (no rename), squash merge, linear history, auto-merge and branch cleanup; disable merge and rebase methods once consumer/history compatibility is proved. Squash title/message convention follows fleet commit policy. Preserve explicit upstream/fork merge needs. No default-branch force pushes or deletion. Keep issues/releases as used; disable unused wiki/projects/discussions only after checking actual use. Preserve visibility, licensing, existing issues/labels and collaborators; never infer archival from inactivity.
- Prefer modern branch/tag rulesets over classic branch protection. Observe effective union and inherited rules; never remove a classic rule until equivalent enforcement is verified on the remote. Target default branch dynamically and protect versioned release tags. Require real stable aggregate CI and fleet-policy checks, with source App identity where supported. No fake green or advisory-as-required. Ensure docs/ticket-only PRs and merge_group events still emit required checks; expensive jobs may skip only with existing approved coverage rules. Never require a nonexistent context or blanket owner review for every bot PR: preserve existing approval floors, use scoped independent review/owner gates for policy, credentials, release/deploy and other critical paths. Evaluate CODEOWNERS, signed commits and conversation resolution on real agent, fork, release and emergency paths before enforcing; no self-approval shortcut.
- Merge queue is the preferred candidate for busy eligible organization repositories, not a fleet-wide toggle. Qualify merge_group triggers, action locks, required gate names, stacked PRs, queue cancellation/retry, concurrency and release triggers; compare p50/p90 merge latency, runner minutes and failures against current auto-merge/up-to-date strategy. For unsupported or low-traffic repositories keep ordinary auto-merge with a tested freshness policy. No extra required jobs just to exercise a feature.
- GitHub Actions: minimum read-only default token, explicit per-job permissions, no default Actions PR approval, allowlisted owned/approved dependencies, pin actions and reusable workflows to immutable revisions or use verified GitHub-native locked dependencies. Reuse existing gh actions-lock; qualify native Require lockfile and full-length SHA policies without breaking pinned Buildlib or release workflows. Constrain fork PR permissions and approval, keep untrusted builds away from deployment credentials and persistent privileged runners. Use OIDC for supported deployments, narrow environment and workflow trust, short-lived credentials; review runner groups, concurrency, timeouts, artifact/log retention, budgets and execution protection where useful. Do not break existing scoped release automations. No automatic paid-feature activation or runner provisioning.
- Release publishers: evaluate immutable releases, draft-then-publish with all assets attached, versioned immutable tags, digest-bound provenance/attestation, SBOM where appropriate and verification by real downstream consumers. Do not freeze moving channels or overwrite-in-place flows until migrated. Preserve existing cryptographic verification; don't replace it with a badge. Scope artifact attestation and release rules to applicable publishers and entitled accounts.
- Security: dependency graph, Dependabot alerts and security fixes where supported, secret scanning and push protection where available, code scanning and dependency-review for meaningful covered languages; keep version bump automation compatible with existing pinned fleet upgrade ownership, no PR flood or unsupervised major upgrades. Enable enforcement only when the scanner actually runs and its results are attributable. Prefer proven low-cost controls; paid GitHub Advanced Security/Code Quality, additional seat plans and new billing require an owner decision. Never persist secret values; secret references/presence, deploy keys, App installations, environments and access metadata are restricted. Secret rotation/access/visibility/transfer/deletion are explicit owner actions, not normal drift fixes.
- For laputa-systems prefer organization rulesets and custom properties projected from catalog when entitled; do not maintain properties as a competing source. For personal repositories and unsupported features, render equivalent per-repo policy when possible; explicitly show gaps otherwise. Evaluate native ruleset required workflows, evaluate mode, workflow execution protection, repository property targeting, organization PR limits, rule insights/audit logs and GitHub-native policy features against actual plan, API coverage and fleet utility. Do not restrict agent throughput with PR limits by default.
- Metadata/lifecycle: labels with actual workflows, descriptions/topics/homepage, features, environments/variables, and repository creation/adoption templates as typed resources. Never prune unowned labels, branches, hooks, secrets or rulesets. Archive only declared owner-authorized repositories, after dependency and release-consumer census and handoff; deletion, unarchive, visibility/rename/transfer and access changes are separate explicit decisions.

## Modern feature review

Seed capability registry from current primary documentation (reviewed 2026-12-30); these are candidates, not a claim of entitlement:
- https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets
- https://docs.github.com/en/organizations/managing-organization-settings/creating-rulesets-for-repositories-in-your-organization
- https://docs.github.com/en/organizations/managing-organization-settings/managing-custom-properties-for-repositories-in-your-organization
- https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue
- https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository
- https://docs.github.com/en/actions/how-tos/administer/control-workflow-execution
- https://docs.github.com/en/code-security/how-tos/secure-your-supply-chain/establish-provenance-and-integrity/prevent-release-changes
- https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations
- https://docs.github.com/en/actions/reference/security/oidc
- https://github.blog/changelog/2026-08-06-set-pull-request-limits-at-the-organization-level/

Refresh GitHub.com changelog and REST/OpenAPI documentation from the last 12 months during execution; pin supported API version after compatibility tests (investigate 2026-03-10, don't silently bump existing consumers), record feature availability, endpoint read/write parity, entitlement/cost, benefit, limitations, migration and decision. Include native action dependency lock enforcement, immutable releases and latest native ruleset/security controls, not only legacy branch protection. Rejected or deferred features need a concrete reason. Add an inexpensive periodic read-only capability/drift review to existing fleet controller scheduling, not a new service. No browser/UI automation for unsupported APIs unless an owner-only manual action is explicitly documented.

## Contract and safe execution

Commands: discover, import (proposal only), validate, observe, plan, check, explain, apply --plan, and doctor. Human and versioned JSON output from the same typed result; deterministic ordering and exit distinctions for drift, unknown, unsupported and invalid. Offline validate/plan replay from snapshots, live check read-only; no admin token for read path. Import sanitized normalized settings with evidence and provenance, never silently make current drift policy. Plans bind policy commit/digest, observed remote identity and digest, actor scope, expiry, intended changes and operation class; redact secret data. Reobserve immediately before each mutation; reject stale, missing, inherited or ambiguous state, foreign resources and changed owner approval. Per-resource writer lock, bounded batch size, stable operation identities, rate budget, retry only safe reads/idempotent writes or reobserve uncertain responses. Record partial results, recover by reobservation rather than replaying blind writes. Rollback is a fresh reviewed inverse plan where reversible; never describe an irreversible operation as rollbackable.

Separate read credentials from administrative authority; normal agents and PR CI may observe or validate, never possess standing admin secrets. Prefer narrowly scoped GitHub App installation where available, or narrowly scoped owner-operated credentials on the trusted controller. No default bypass actors, broad personal token or automatic protection weakening. Existing owner decisions and holds remain binding; this document authorizes planning/implementation, not protected-settings mutations, access changes, spending or production activation. Use existing authenticated owner decision workflow (or explicit owner execution if not implemented) for protected live changes; do not treat a pushed commit/unsigned proposal as approval. Controller checks may report and propose fixes automatically, never grant themselves write authority. Preserve break-glass recovery separately and test it with an owner-controlled disposable setup.

## Delivery and completion gates

The coordinator must create/update real typed tickets using the current Stuff work schema and reserve disjoint scopes in the existing fleet queue. The following are acceptance milestones, not a second status tracker:
1. Baseline/ownership: pin Stuff, usr, iac, gh and XSH revisions; enumerate every catalog identity and authorized GitHub repository across both namespaces (including inaccessible and ignored); report coverage by tier, class, visibility and resource. Map every legacy reader/writer/credential and actual remote protection, settings, Actions and release capabilities; reconcile existing fleet-executable-policy tickets rather than duplicate. Sanitize public evidence. Deliver typed capability and desired-state schema, migration/retirement map and policy proposal with owner decisions.
2. Shared foundations: compare existing clients, select and publish one XSH foundation with fixture tests for pagination, API versions, retries, limits, errors, unknown fields, inherited rules and credential handling; migrate existing readers with byte/semantic parity. Reuse model in green/pr-watch/ci-campaign and github-protection; pin real consumers. No unneeded SDK or wrapper.
3. Read/plan: implement catalog resolver, observe/import/validate/plan/check/explain, deterministic normalized snapshots, API entitlement probes and stable evidence. Test policy inheritance, exception expiry, stable IDs, rename, partial access, unknown fields, external rules, dry-run no writes, stale plans and replay. Integrate static policy with repomod/fleet-policy and a read-only fleet drift report; compare real baseline to proposed profile.
4. Reconcile: implement only explicitly managed resources, effect isolation, per-scope locking, authorized plan verification, fail-closed partial results, idempotence and safe recovery. Model HTTP failures, stale plan, concurrent manual change, crash/restart and lost response. With approved disposable repository/credentials, show a real drift -> plan -> apply -> reobserve -> empty plan, a denied invalid mutation, recovery and a rollback where reversible. Verify rules are actually enforced by failing/passing PRs, no bypass or credential exposure; do not weaken judges.
5. Modernize canaries: one eligible busy org repo, one low-volume/personal repo, one release publisher, one fork/mirror and one held or unsupported case (last two read-only unless authorized). Obtain explicit approval for production effects. Exercise queue and non-queue paths, action lock migration, release workflow/consumer, security checks and owner recovery; compare latency, runner-minutes, cost and breakage to baseline. Prove required gates on PR, docs/ticket-only change, failing check and merge_group where applicable. Stage rollout through tiers without overriding independent Lab projects/holds.
6. Converge and operate: complete eligible fleet batches with evidence for each managed resource and explicit residuals. Move all legacy administrative writers behind repoctl or retire them; no duplicate policy/client/registry or shadow write path. Test generated views, installed CLI on supported macOS arm64 and Linux musl, pinned consumer integration, restricted reports and scheduled read-only controller drift. Update canonical docs/AGENTS links and operator recovery runbook; close the campaign only after zero unapproved drift, complete coverage accounting, accepted canary evidence, independently checked source deletion and owner-gated residuals accurately tracked.

Parallelize baseline/client comparison, feature/entitlement research, schema fixtures and workflow/release compatibility; coordinator owns interface decisions, integration and approvals. Critical path: inventory + schema -> read-only plan -> disposable write proof -> owner-approved canaries -> staged rollout -> legacy removal. No waiting on owner for independent work. Use pinned fleet XSH/XSHT, Buildlib and mandatory construction rules, native tests and hosted CI; do not claim remote success from mocks. Keep only one canonical work queue and compact evidence, not daily historical Markdown logs.
