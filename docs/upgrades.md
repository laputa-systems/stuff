# Fleet upgrade planning

`repomod upgrades` orders fleet upgrades from foundations to consumers and checks the evidence that lets a consumer adopt a new foundation. It plans and checks. Execution stays with `fix`, `release`, the `green` skill and the [`upgrade-the-world`](../.agents/skills/upgrade-the-world/SKILL.md) skill.

## Sources of truth

| Information | Authority |
| --- | --- |
| Repository identity and management scope | `fleet/catalog.toml` |
| Observed dependencies, versions and artifact identities | Committed manifests and locks, read into `fleet/dependencies/v1/` |
| Owned producers, approved releases and tool pins | `fleet/policy/owned-tools.toml`, `tools-lock.toml`, `buildlib.toml`, `owned-tools-image.toml` |
| Tracking strategy, components, supplemental edges, canaries, bootstrap seeds, holds, overrides, rollouts | `fleet/upgrades.toml` |
| Waves, prerequisites, affected consumers, eligible and blocked actions | Generated plan (`upgrades plan`) |
| Default-branch heads and CI state | Generated baseline (`upgrades baseline`) from `repomod status --json` |
| Results of completed actions | GitHub runs, commits, releases and artifact digests; the evidence file only references them |

`fleet/upgrades.toml` holds only what the other inputs cannot supply. It refers to catalog repositories and policy entries, and never copies versions, hashes or producer mappings.

## Manifest

The manifest is versioned (`version = 1`). It rejects unknown fields, unknown catalog repositories, unsupported versions, ambiguous products and malformed values, and names the offending key path in each diagnostic.

- `[defaults]` sets `concurrency` (execution lanes, default 1) and `foundational_consumers` (a producer with at least this many transitive consumers is foundational, default 5).
- `[components."OWNER/REPO".NAME]` splits a repository into nodes. `paths` attributes consumer inputs by path prefix; `products` and `images` attribute provided outputs. Component paths must not overlap. Unmatched inputs stay on the repository node.
- `[repos."OWNER/REPO"]` holds:
  - `critical`: foundational regardless of consumer count.
  - `promotion`: how an approved output reaches consumers. One of `tools-lock`, `buildlib`, `owned-tools-image`, `registry`, `git-pin`, `installer` or `none`.
  - `tracking`: the upstream strategy. `strategy` is `fast-forward`, `merge`, `rebase`, `release-source`, `vendored` or `hold`. Set `upstream` and `reason`. `release-source` and `vendored` also need `lock` and, optionally, `input`. `history = "rewrite"` is allowed only with `rebase` and requires `recovery_ref`.
  - `canaries`: consumers that must pass against a candidate before promotion, optionally limited to `platforms`.
  - `alternative_validation`: what qualifies a repository whose CI is exempt.
- `[[edges]]` declares a relationship that no lock records. It needs `kind`, `reason` and `evidence = { path, contains }`, which is checked against the consumer's inventoried commit.
- `[[bootstrap]]` names the nodes of a cycle it explains, the retained `seed`, and the `qualification` that must pass before the seed is replaced.
- `[[holds]]` stops an upgrade of a whole repository or of one `input`, with `reason`, `reassess` and an optional `expires` date.
- `[[overrides]]` removes one observed edge. It records the `input_blob` it was written against.
- `[[rollouts]]` orders service deployment when compatibility requires it. Build order alone never implies rollout order.

### Conflicts and staleness

Source evidence outranks the manifest. Validation fails when any of these holds:
- A declared edge's evidence no longer contains its text.
- An override's input blob changed, or its edge no longer exists.
- A hold's input is no longer consumed.
- A hold expired.
- A tracking upstream contradicts `owned-tools.toml`.
- A tracking `input` is missing from the committed lock.
- The graph has a cycle that no `[[bootstrap]]` entry names exactly, or an entry names nodes that are not a cycle.

A declaration that duplicates an observed edge is reported as redundant.

## Graph

Edges point from provider to consumer. Kinds: `build`, `runtime`, `test`, `bootstrap` and `distribution` order the plan. `canary` and `upstream` never do, so they cannot create a cycle or an execution lane for an external repository.

- **Observed edges** come from the inventory:
  - Owned-artifact locks: `tools.lock.json`, `sources.lock.json`, bootstrap `python.lock`, `setup-dev.lock`.
  - GitHub release and codeload URLs.
  - Git and action references.
  - Owned OCI images.
  - Registry packages. These count only when the producer is catalogued, not a fork, and tagged for that registry. Owned wheels from the stuff PyPI registry also count.
- **Declared edges** come from the manifest.
- **Substitution opportunities** (an upstream package that `owned-substitutes.toml` maps to an owned producer) are listed separately and are never consumption.
- **Mirrored packages** are distribution availability, not source ownership.
- **Lock roles:**
  - `reference` inputs are dropped.
  - `bootstrap-oracle` inputs become `bootstrap` edges.
  - Test and dev scopes become `test` edges.
- **Conditions:** each edge keeps its target conditions, and `--platform` drops relationships that do not apply.

Coverage accounts for every catalog entry as `covered`, `partial`, `excluded` (IGNORE), `held`, `missing`, `failed` or `unavailable`. The last three block ordering through that repository. A fork without a tracking policy is reported as unresolved.

Strongly connected components are reported with the edges that form them. A cycle is accepted only when a `[[bootstrap]]` entry names exactly its nodes; its actions then carry four stages:
1. Retain the seed.
2. Build the candidate with the seed.
3. Self-host or qualify consumers.
4. Replace the seed only after qualification passes.

An unexplained cycle blocks every action in it.

## Commands

Run from the repository root. Planning reads captured inputs only; it never fetches, executes repository code, publishes, merges or changes a checkout.

```sh
fleet/repomod upgrades validate [--json]
fleet/repomod upgrades graph [--platform TRIPLE] [--json]
fleet/repomod status --json --include-private > .work/tmp/fleet-green/status.json
fleet/repomod upgrades baseline --status .work/tmp/fleet-green/status.json > .work/tmp/fleet-green/baseline.json
fleet/repomod upgrades plan --baseline .work/tmp/fleet-green/baseline.json --discover [--repo OWNER/REPO] [--target NODE=REV] [--platform TRIPLE] [--json]
fleet/repomod upgrades explain --producer OWNER/REPO --consumer OWNER/REPO[#COMPONENT] [--json]
fleet/repomod upgrades check --plan PLAN.json --evidence EVIDENCE.json [--baseline BASELINE.json] [--json]
```

**Exit codes**
- `validate`, `graph`, `check`: 0 means valid inputs, 1 means invalid manifest, graph or evidence.
- `plan`: 0 means some action can proceed or there is nothing to do, 1 means invalid inputs or every action is blocked.
- `explain`: 1 when no relationship exists.
- All commands: 2 means a usage error.

**Targets**
- `--target` requires a commit SHA or exact version; `latest` and branch names are rejected.
- `--discover` adds three kinds of target:
  - Producers whose observed default-branch head differs from every revision their consumers pin.
  - Image components whose consumers pin a digest other than the approved one in `fleet/policy/owned-tools-image.toml`; the target is that digest. Unpinned tags are not counted.
  - Forks with a `fast-forward`, `merge` or `rebase` policy that are behind upstream; the target is the upstream SHA.

**Plan identity**
- The plan identifier hashes the inventory, policy, baseline and target fingerprints. Volatile metadata is excluded.
- The inventory fingerprint covers each repository's dependency-input fingerprint, not its commit. An inventory commit may stay older than the CI head when the inputs are unchanged.

### Baseline states

`upgrades baseline` classifies `repomod status --json`. Take the status with `--include-private`: a canary such as `joshuarli/bt` is private, and without an entry it blocks its producer.
- `green`: passed on the current tip.
- `failing`: failed on the current tip.
- `historical-failure`: failed on an older commit; the tip is unvalidated.
- `stale`: the CI result is for an older commit.
- `pending`: a check is still running.
- `missing`: no CI result, or the run on the current tip was cancelled.
- `unavailable`: CI data could not be read.
- `exempt`: catalogued CI exemption.

Only `green` qualifies, plus `exempt` when the manifest declares `alternative_validation`. Conflicting pull requests block the repository's actions. A failure outside an action's prerequisites and canaries is listed as an unrelated failure and does not block it.

### Actions

The action kind depends on the node:
- `upgrade`: the target is a producer.
- `refresh`: an upstream sync; the action carries the tracking strategy.
- `bootstrap`: the node is a member of an explained cycle.
- `rebuild`: an affected intermediate producer.
- `propagate`: a leaf consumer.

Status is `eligible`, `waiting` (on prerequisites), `blocked` (with reasons) or `held`. A blocked provider blocks its descendants; independent actions stay eligible.

`upgrade`, `refresh`, `bootstrap` and `rebuild` actions pass through nine milestones:
1. researched
2. source-prepared
3. candidate-built
4. producer-validated
5. canaries-passed
6. landed
7. published-verified
8. pins-promoted
9. consumers-verified

`propagate` actions pass through four: source-prepared, validated, landed, consumers-verified. A consumer's action becomes eligible when every prerequisite has reached `published-verified`.

## Evidence

The evidence file is a cache under `.work/tmp/upgrades/`. Each record points at authoritative GitHub runs, commits and releases, and a resumed run reconciles against them before repeating publication or merging. The file looks like this:

```json
{"schema": 1, "plan": "<plan id>", "records": [
  {"action": "upgrade:laputa-systems/python-build", "milestone": "canaries-passed", "result": "passed",
   "command": "make test", "url": "https://github.com/.../actions/runs/...",
   "consumer": {"repository": "joshuarli/loc", "revision": "<consumer head>"},
   "selection": {"method": "install-receipt", "path": "/work/candidate/bin/python3",
                 "artifact_sha256": "<candidate archive digest>"}}]}
```

`upgrades check` enforces these rules:
- **Order:** milestones are reached in order, and a failed result stops the action.
- **Assessment:** the `researched` record needs `current`, `proposed`, `sources` and `changes`. Each change has one disposition:
  - `migrated`, `adopted` or `already-covered`.
  - `not-applicable`, with a `reason`.
  - `deferred`, with a `blocker`.

  The agent judges the content; repomod checks only the structure and the link to the target.
- **Candidate:** `candidate-built` must come from the planned revision or upstream SHA and record per-target digests.
- **Canaries:** `canaries-passed` needs a record for every required canary. Each record proves selection through an `install-receipt`, `provenance` or `resolved-path` with `executable_sha256`. The `artifact_sha256` must be the candidate's. The check rejects:
  - A `PATH` lookup.
  - A system path.
  - A previously pinned digest.
  - A consumer whose head moved since the baseline.
- **Publication:** `published-verified` must cover every qualified target. If the published bytes differ from the candidate, every required canary reruns against the published digest, recorded under the same milestone.
- **Fingerprints:** a change to the inventory or policy fingerprint marks the whole plan stale.

## Upstream sync

The tracking strategy comes from `fleet/upgrades.toml`, not from the catalog's `fork` tag. Build repositories that package upstream releases use `release-source`.

**Preparing a refresh**
- Work on an isolated branch.
- Record:
  - the verified upstream
  - the old merge base
  - the target upstream SHA
  - the original maintained tip
  - the resulting candidate
- Compare the old and new patch series with `git range-diff`, and account for each local patch as retained, adapted, upstreamed or obsolete.
- A conflict-free rebase is not proof of behavior: run upstream and local regression tests.

**Publishing**
- `merge` and `fast-forward` preserve published history.
- `rebase` with `history = "rewrite"` requires a recovery ref at the old tip and a force push with an expected-old-SHA lease.
- A PR "rebase merge" does not install a rebased fork history.
- Fleet formatting and dependency rewrites never apply to upstream code.

## Release hand-off

`repomod release --repo OWNER/REPO --propagate` moves every catalogued consumer's pins of a producer to its new release. It opens the changes as pull requests through the `fix` flow, which covers the plan's `pins-promoted` milestone for the forms below. Private consumers are included; `--consumer OWNER/REPO` (repeatable) limits the hand-off to the named consumers.

```sh
fleet/repomod release --repo laputa-systems/ptytest --propagate
fleet/repomod release --repo laputa-systems/gluon --propagate --consumer laputa-systems/tm --no-auto-merge
```

**Which release is handed off**
- A producer with a release workflow hands off once its `release-<sha>` at the default-branch head exists or has passed. A failed, blocked or errored release is not handed off, and the command exits 1.
- A producer without a release workflow, such as a crate or a git-pinned library, hands off its default-branch head after the green-CI gate that guards dispatch.
- A producer with tools approved in `fleet/policy/tools-lock.toml` hands off the approved `release-<sha>`. When that differs from the head, the command says so; approve the new release there and run it again.

**Pin forms**

| Form | File | Moves to |
| --- | --- | --- |
| Registry requirement in a dependency, `workspace.dependencies`, target or patch table | `Cargo.toml` | The newest release on the dependency's registry: crates.io, or the index of its `registry` alias. The operator and precision stay: `"0.4"` becomes `"0.5"` and `"=0.4.0"` becomes `"=0.5.1"`. |
| Git `rev` pin | `Cargo.toml` | The released commit. |
| Locked producer package | `Cargo.lock` | The same target, through `cargo update --package SOURCE#NAME@VERSION --precise TARGET` in a disposable copy. When the resolver names a conflicting crate, that crate is unlocked once and the update retried. |
| GitHub release asset under `releases/download/release-<sha>/` | `sources.lock.json`, at any depth | The same-shaped asset of the new release, with its `url`, `sha256` and `size`, the release tag and commit fields, and the `version` taken from the asset name. |
| `codeload.github.com` source archive at a commit | `sources.lock.json` | The released commit, the archive's `sha256`, and the version at that commit of the crate the entry names. |
| Tool entry | `tools.lock.json`, `.github/tools.lock.json`, `tools/sync/tools.lock.json` | The approved entry, for the producer's own tools only. |

A crates.io requirement counts only when the producer is catalogued with `crates-io` and is not a fork, so an upstream crate with the same name is never moved.

**Registries.** Before fixing, the command publishes the crates.io versions it targets, with their dependency closure, to the stuff mirror through `stuff publish cargo`. `--no-mirror` skips that step. Held versions are reported and not published. It then drops the cached latest versions of the producer's crates on the stuff mirror and native registry, so `audit-upgrades` sees the release at once.

**Failures.** The hand-off leaves a consumer unchanged and exits 1 rather than guess when:
- the new release has no asset, or several, shaped like the pinned one;
- an entry pins `sha512`, or a `size` for a source archive, which release metadata cannot verify;
- the pinned `version` is not part of the asset name;
- a requirement is a range such as `>=0.4, <0.6` or `*`;
- a lock file would not keep its layout;
- Cargo still fails to resolve after unlocking the conflicting crate.

Each consumer gets one commit, `build(deps): adopt NAME SHA12`, on its repomod fix branch, checked against every policy rule like any other fix. `--workers` bounds the concurrency and `--no-auto-merge` leaves the pull requests for review.

The hand-off does not move branch git pins, vendored copies, submodules, action or image digests, npm or PyPI pins, or release tags outside the `release-<sha>` series. Those keep their own fixers or stay manual. It does not bump or tag the producer.

## Maintenance

- Add a canary for every new foundational producer; otherwise the planner blocks its upgrade.
- Add a `[[bootstrap]]` entry only for a cycle you have traced. `upgrades graph` prints its edges.
- Prefer fixing an extraction gap in the inventory over a supplemental edge. When a relationship really is dynamic, as with zig-build's run-time LLVM revision, declare it with evidence.
- Holds need a reassessment condition; an `expires` date makes validation fail when it lapses.
