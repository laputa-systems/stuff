# Fleet

repomod checks repository policy across the `fleet/catalog.toml` fleet and opens pull requests for safe fixes.

## Mandatory construction stack

Maximum dogfooding is P0. Every eligible first-party workload across all tiers
must use each qualified component by default in local development, agent
worktrees, hosted CI and release builds. No new avoidable incumbent dependency
or silent fallback. Fix deficiencies at the producer and migrate consumers as
soon as their gates pass. Existing debt remains visible until retirement.

| Boundary | Required ordinary path | Evidence from that workload |
|---|---|---|
| Orchestration | XSH | Executed entry point and pinned runtime |
| Toolchain provenance | Buildlib and the Laputa SDK on Linux | Verified compiler, tools, SDK and runtime input digests |
| Rust construction | Freight after graph qualification | Executed graph and compiled and reused units. Keep Cargo for lock resolution and independent comparison until qualified |
| Compile cache | Kache for supported cacheable compilation | Invocation, hit, miss and passthrough counts with reasons |
| Rust code generation | Forge with `FORGE_NO_LLVM_FALLBACK=1` | Actual backend identity and zero fallback, including when using a cache |
| Link | Owned linker, moving to XLD where qualified | Executed linker identity, inputs and final artifact hash |
| Linux runtime | Crabc for eligible native binaries | Pinned sysroot, provider trace and final ELF inspection bound to the same output |

Buildlib schedules non-Rust work directly. Use one compiler wrapper. Forge's
internal cache is transitional debt under FKC-00. Keep macOS on its native ABI.
Keep installed Laputa applications and their shared loader and libc in the
same generation. Preserve static bootstrap, rescue and standalone requirements.
An unqualified route stays blocked or on its recorded incumbent pending review.
Qualification never waives platform, security, reproducibility or release gates.

Account by repository, target, build class and workload. Report observed
eligible execution over all eligible execution, with unknown and excluded work
shown separately. No percentage while the denominator is incomplete. A lock
entry, installed tool, shadow build or benchmark alone earns no adoption credit.
An exception requires the precise workload, demonstrated blocker, producer
ticket, removal condition and owner-approved review point. Restrict lasting
exceptions to genuine boundaries such as bootstrap cycles, independent
oracles and unsupported platform ABIs. A missing release dry run is work to
do. See the [delivery queue](roadmap.md#p0-mandatory-fleet-adoption).

## Fleet authority: start here

If you are coordinating the fleet (including Ada, the persistent coordinating Bot):

1. Get one compound snapshot: `fleet/fleet brief` for a compact overview, or
   `fleet/fleet show --json` for the full catalog ledger and observations. Then
   run `fleet/fleet prs` and merge or repair what
   [open pull requests](#open-pull-requests) are waiting on before you start more work.
2. Pick one bounded eligible task. Use `fleet/fleet ready` to inspect reasons
   and check assignment, overlapping work, dependencies, and environment. Claim
   its issue or pull request ([claiming](#claiming-issues-and-pull-requests)). A
   continuous repository can take a concrete fix without a campaign; an idle
   demand-driven repository does not invite speculative work.
3. Read the owning repository's instructions and linked milestone plan. Check
   for existing work; unknown liveness is not evidence that work is unstaffed.
4. Execute through an already authorized workflow. A ledger entry never grants
   authority to publish, deploy, restart services, dispatch work, or widen a scope.
5. Verify and record one meaningful outcome or changed next step, with its
   evidence. Keep private assignments and planning in a controlled source; Stuff
   source files are public. Do not put private data here and rely on output filtering.

Intent lives in `fleet/catalog.toml`. Management inclusion comes from the
tags; archival is separate. Repository policies and linked campaigns describe
portfolio intent; owning repositories retain detailed plans and acceptance
procedures. Unknown policies stay unclassified. The curated portfolio does
not discover new campaigns automatically. A public assignment keeps the
campaign visible in the brief's `staffed` list and out of `ready`; it does
not establish that the assignee is currently running.
Merged, qualified, published, adopted, and accepted are separate evidence stages.

### Investment tiers

Repository policy optionally declares an integer `tier` (1–4). This is an
investment and dispatch partition, not a campaign priority or authorization.
Unassigned, ignored, pending and recorded archived repositories default to 4.
Existing standing, pause, assignment, prerequisite, claim, review, and
deployment restrictions remain authoritative.

| Tier | Purpose | Dispatch posture |
| --- | --- | --- |
| 1 | Immediate strategic universe and load-bearing partners | Existing strategic coordinator; no secondary swarm |
| 2 | Active secondary projects | Bounded backlog, qualification, bug fixes and compliance |
| 3 | Independent projects and stewardship | Routine maintenance; independent development under project-local authorization |
| 4 | Dormant, excluded, or awaiting classification | No autonomous work |

Tier 3 is an investment and fleet dispatch classification, not a project
maturity or development-intensity ceiling. A Tier 3 project may be heavily WIP,
under active independent development, or maintenance-only. Independent owners
and explicitly authorized project agents may pursue substantial features,
refactors, research, and project-local campaigns without promoting the project
to Tier 2 or diverting the Tier 1 coordinator. Keep the owning repository's
roadmap and acceptance criteria authoritative.

Routine Tier 3 fleet maintenance remains demand-driven: red CI, a lint or
policy finding, a security advisory, an upstream release a consumer needs, or
a broken consumer. Fix it narrowly, verify it on its native platform, integrate
where authorized, and stop. Tier membership alone does not authorize a
maintenance swarm to initiate or take over independent feature work, groom
unassigned backlogs, or widen scope. Respect explicit holds, standing policies,
existing assignments and claims. A repo-local roadmap need not become a
fleet-dispatched campaign; use the existing campaign and authorization
mechanisms when central coordination is explicitly requested.

```sh
fleet/fleet brief --tier 2 --tier 3 --freshness offline --json
fleet/fleet show --tier 2 --tier 3 --inventory managed --freshness offline --json
fleet/fleet ready --tier 2 --tier 3
fleet/fleet prs --tier 2 --tier 3
```

Tier filters are a union; they intersect other selectors. Tier-scoped campaign
views omit campaigns that span outside the selected repositories. Tier 4 is
inventory-only for dispatch purposes. Use the repository IDs from the filtered
inventory as an explicit allowlist when calling repomod or claiming issues;
those commands retain their existing authorization model. Re-read the catalog
before each claim and reject work outside the current allowlist. Never treat
tier membership or readiness as permission to resume a paused campaign or
to publish or deploy. Untiered calls preserve their prior scope.

The JSON snapshot selector accepts `"tiers": [2, 3]`. Changes to repository
tier use the existing revision-checked policy apply operation.

### Fleet v1 JSON interface

`fleet api` reads exactly one JSON object on stdin and emits one JSON object
on stdout. Diagnostics go to stderr. Exit codes: 0 for a response (including
partial read coverage), 1 for local catalog/I/O failure, 2 for an invalid
request, and 3 for a stale intent revision.

```sh
printf '%s\n' '{"schema":"stuff.fleet.request.v1","op":"snapshot","select":{"inventory":"all"},"views":["brief","repositories","campaigns","ready","blockers","conflicts","status"],"freshness":"offline"}' |
  fleet/fleet api
fleet/fleet show laputa-systems/python-build --freshness offline --json
fleet/fleet validate
```

Selection defaults to all catalogued repositories, including pending and
ignored. Optional ID, owner and tag filters intersect; IDs and owners are
case-insensitive, tags are exact. `inventory` also accepts `managed`,
`ignored`, `pending`, and `archived`; the last means recorded archival.
A selected campaign can span repositories outside the filter. Status
only evaluates selected fleet-managed, nonarchived repositories. The
`dependencies` and `upgrades` views reuse the tracked inventory and
declared upgrade component IDs; use `repomod upgrades plan` for full plans.

Each list result contains `items`, `total`, and nullable `next_offset`.
`limit` (optional, positive) and `offset` (default zero) apply to each
list independently after computation, without changing the brief totals.
There is no implicit truncation of list results.
`cached` (default) reuses fresh metadata and revision-matching status caches;
`refresh` requests new remote observations; `offline` makes no network calls.
The observation window is distinct from `as_of`; old observations do not
become fresh when rendered. A snapshot is not globally atomic. Some facets
are incomplete (for example, more than 20 open PRs, inaccessible GitHub
records, missing environments, or sources not yet adopted). Reviewed
reconciliation records live on each campaign and retain source references
and revisions. `campaign_reconciliation` is complete
when every selected catalogued campaign has reviewed sources and none has
an unresolved coverage reason. A reviewed disagreement still appears in
`conflicts`; complete coverage does not mean all sources agree or that
untracked campaigns were discovered.
`campaign_source_freshness` compares the reviewed and current GitHub
file contents for branch-linked roadmap/evidence files (at whole-file
granularity), and revisions for linked PRs, workflow runs and release tags.
Changed sources appear on the campaign as `source_drift` and require review
before new work. They are not semantic conflicts. Unreadable or unsupported
sources, and remote sources not checked offline, leave freshness incomplete.
`brief`, `ready` and `show` end their text output with an `incomplete:` line that names such sources.

The `environment` source probes the current machine, including accessible
DRI render devices, Linux `br_netfilter`, a native desktop session, or an
attached Android device. Run the campaign's actual qualification gate separately.
`open_prs` reuses the status query, including drafts, and matches against
linked PR URLs or exact ticket IDs in campaign scope, objective or next action.
`agent_work` reads the local usr bridge's campaign list and uses exact
ticket IDs from live owned jobs; it does not expose private session details.
These are positive observations only. No match (or missing coverage) does
not establish unassigned work. Check for overlap before execution.

Repository `metadata_state` distinguishes API observations, Git-only
reachability, access errors, explicit management exclusions and unknowns.
The bounded read-only Git probe can report a default-branch head when the
API cannot confirm archival; it cannot infer archival, visibility or
deletion. A missing or inaccessible remote never removes a catalog entry.
`repomod status --json` still emits its legacy bare list.

Apply replaces only the named records. Copy the revision from `fleet validate
--json` or a snapshot:

```json
{
  "schema": "stuff.fleet.request.v1",
  "op": "apply",
  "expected_intent_revision": "sha256:<current revision>",
  "changes": [
    {"kind": "policy", "id": "laputa-systems/gluon", "desired": {"standing": "continuous"}}
  ]
}
```

An existing repository can use kind `repository` with a complete `tags`
array. A policy uses `standing`, an optional scoped `pause`, and an optional
`management_exclusion` with a reason and source. For `IGNORE` repositories,
that decision keeps the record visible but skips GitHub metadata and planning
observations. It does not mark the repository archived or pause its work.
A campaign requires an ID, repository IDs, scope, objective, disposition and plan.
An active campaign also needs `next`; a pause needs scope, reason, source
and resume condition. An active campaign cannot carry an unresolved pause.
To resume, remove the pause and record a new `decision` with the reason and
source of the authorization in the same change. Optional campaign fields include priority (1–100),
public assignment, environment, prerequisites (`requires`), `eras`, and evidence
references. `requires` is a table that says what each prerequisite campaign holds back:
`{ start = [...], qualified = [...], adopted = [...], accepted = [...] }`. A prerequisite is met when its
campaign is completed and accepted. Only an unmet `start` prerequisite makes the campaign not ready; the
others are reported in `waits` while its work goes on. A campaign can't be accepted before any of its
prerequisites. Record only a relationship that an approved roadmap or an owner decision states.
Evidence at stage `qualified` or `accepted` may carry `gate = "parity"` or `gate = "performance"` to
name the comparison with the replaced reference that passed. `eras` lists the [north star eras](north-star.md#six-eras-of-the-fleet) (1–6) that the
[roadmap framing](roadmap.md#strategic-era-framing) names the work under. It authorizes nothing and
doesn't affect readiness; leave it out when the roadmap makes no such claim. Closed records require decision provenance; accepted outcomes
require accepted evidence. Omitted optional fields (not JSON null) are absent.
Timestamp fields use timezone-qualified strings. Keep historical records by
changing disposition, not by deleting IDs.

The semantic revision covers tags, exemptions, archival records, policies
and campaigns, not observation caches, workspace paths, or Stuff's Git HEAD.
One cooperating-writer lock and atomic file replacement protect a local
generation; separate worktrees reconcile through Git. Invalid or stale batches
write nothing. Reapplying current intent is a no-op. Apply makes no external
mutations.

### XSH compatibility

From the repository root, `fleet/repomod upgrades validate --json` runs the
upgrade planner directly on the pinned XSH runtime. All six `upgrades`
operations are available through this entry without Python or uv.

`fleet/fleet` runs `validate`, `brief`, `ready`, `show`,
both `fleet api` operations (`snapshot` and `apply`),
[`prs`](#open-pull-requests), [`changes`](#fleet-changes),
[`claim`](#claiming-issues-and-pull-requests) and `todo sync` in XSH. It rejects
`REPOMOD_FLEET_ENGINE=python` before performing any operation.

When an online snapshot cannot establish archive status through the public GitHub API,
it also probes Git HEAD with prompts disabled. A readable HEAD supplies a revision only.
The `git.availability` source cannot establish archive status or deletion. Offline snapshots
and custom API origins skip the Git probe.

Native `apply` takes the catalog directory lock shared with other writers and atomically
replaces the catalog while preserving comments on retained entries.

`fleet` and `repomod` run XSH with the release pinned in
[`fleet/xsh-runtime.toml`](../fleet/xsh-runtime.toml), never an `xsh` from `PATH`. The first XSH
command downloads the host's asset (x86-64 or arm64 Linux, or arm64 macOS) from the public XSH
release to `repomod/xsh/<sha256>/xsh` under `${XDG_CACHE_HOME:-~/.cache}`, or to `<sha256>/xsh`
under `REPOMOD_XSH_CACHE` when that is set. The launcher checks the cached file's size and SHA-256
when it first appears and records the file's inode, size, mode and change time in `xsh.verified`
beside it. A later run hashes the file again only when those differ, and downloads it again if the
check fails. A failed download or check, or any other host, stops the command.
The standalone launchers never retry in Python. CI installs the same release through
`xsh/work-pilot/verify_linux.sh`, and a test holds the two pins equal.

Use `fleet/repomod --help` for the full command list. The standalone launcher rejects
`REPOMOD_ENGINE=python` before it acquires the runtime.

| Command | Native operations |
| --- | --- |
| `upgrades` | `validate`, `graph`, `plan`, `explain`, `baseline`, `check`, including manifests with TOML hold dates |
| `status` | All invocations: live and cached observations, text and `--json` output, `--details`, and `--checkout` |
| `tools` | `substitute`, `which` (text and `--json`) and `coverage` (text and `--json`) |
| `topics` | `diff` and `apply`, including `--repo`, `--tag` and `--workers` |
| `loc` | `snapshot`, including filtered retention, stale file pruning and `--strict` |
| `gc` | Unreferenced checkout collection including `--dry-run`, `--force` and `--workers` |
| `clean` | Generated artifact removal with `--dry-run`, repository and tag filters and checkout locks |
| `discover` | All invocations. Add pending repositories and record confirmed archives under the catalog lock. |
| `merge` | All invocations. Skip drafts and rebase matching same-repository fix branches at their listed head commits. |
| `musl` | Local OCI builds for `linux/amd64` and `linux/arm64` with the checked-in toolchain lock. Decoder diagnostics use XSH wording. |
| `ci` | Refresh, rank, steps, snapshot and check. Refresh invokes the owned GitHub Actions report collector with Node. |
| `push` | All invocations. Push the checked commit to the matching origin branch under the checkout lock. |
| `pins` | `refresh` for all groups or `--only actions\|python\|typescript\|musl`, including `--check` |
| `sync` | All invocations: clone, fetch, fast-forward, upstream remotes, archived-checkout removal and recording the archival, `--dry-run`, and `--workers` |
| `lint` | All catalog rules, explicit rule selections and validated `--checkout` overrides. `--workers` bounds repository checks. |
| `deps` | All operations, including mirror publication and Alpine manifest updates |
| `fix` | All 29 repair plans, detached checks, publication leases and the fleet pull request cap. `--dry-run` validates selection only. |
| `release` | Dispatch, stale-release selection, polling and `--propagate` for explicit producers. Producers without a workflow require green CI on the exact revision. |

Package release checks read `policy/release-policy.toml` beside the launcher catalog.
Cargo workspace member patterns must be relative and may not contain `..`.
The npm workspace scan skips directory cycles and links outside the checkout.

`build-locks` rejects duplicate JSON keys and unpaired surrogate escapes in lock files.
`typescript-stack` rejects duplicate keys in package manifests before attempting edits.

`registry-sources` and `python-standard` check metadata without Python or uv. Repairs
that refresh a Python lock need uv. They copy the project into scratch, refuse
absolute links and links that resolve outside the checkout, and return the resulting
file contents as a plan. Pass the same `--ignore` entries to `rule check` and
`rule plan` for dependency-specific exceptions.

Rules and fixers never take Cargo, uv or Ruff from `PATH`. Cargo comes from rustup's copy of the nightly
the `rust-toolchain` rule approves; if it is missing, the fixer names the `rustup toolchain install`
command to run. uv and Ruff come from the wheels `uv.lock` pins: the first use downloads the one for this
host, checks its SHA-256 and keeps it in the repomod cache. `REPOMOD_CARGO`, `REPOMOD_UV` and
`REPOMOD_RUFF` each name another executable to use instead. pnpm and Go still come from `PATH`.

`platform-support` reads `platforms.toml` beside the launcher catalog under `policy/`.
Use XSH regular expressions for `excluded_runners`. Unsupported constructs such as
lookaround or backreferences produce an operational finding.

`no-formatters` opens policy files without following symlinks. Files above the 16 MiB
regular-file read limit produce operational findings.

`shell-portability` uses the pinned ast-grep scanner and XSH regular expressions.
Policy patterns using lookaround or backreferences produce an operational finding.

XSH reads GitHub metadata, open pull requests, and the release preflight's CI rollup
through GraphQL first. When GraphQL is refused or does not answer, it reads the same facts
through the REST API, for example in Claude Cloud sessions, which allow only REST.

`status` reads Actions runs, releases, tags and comparisons through REST, and default-branch
check results only through GraphQL, so where GraphQL is refused those rows report a CI error.
`release` gates dispatch on those same check results, so there it dispatches nothing; only
`release --dry-run` reads the rollup over REST.
Status caches of github.com are under `${XDG_CACHE_HOME:-~/.cache}/repomod/`. What any other
`GITHUB_API_URL` reported is under `forges/<hash>/` there, one directory per API base, because
repository names repeat across forges. For github.com, XSH takes the token from `GH_TOKEN` or `GITHUB_TOKEN`; without either
it asks `gh` for its github.com login, but only when `GITHUB_API_URL` is unset. Any other
`GITHUB_API_URL` host gets only `GH_ENTERPRISE_TOKEN` or `GITHUB_ENTERPRISE_TOKEN`, as in `gh`.
A base ending in `/api/v3` sends GraphQL to `/api/graphql` on the same host.
Every XSH command refuses to send a token to a plain-HTTP `GITHUB_API_URL` unless its host is
`127.0.0.1`, `[::1]` or `localhost`. A request that is redirected to another host does not carry the token there.
With a custom `GITHUB_API_URL`, a checkout's `origin` is valid when it is a github.com remote or names
that host as `https://HOST/OWNER/REPO`, `ssh://[git@]HOST[:PORT]/OWNER/REPO` or `git@HOST:OWNER/REPO`.
Niceforge Core's `ssh://git@HOST:PORT/SLUG.git` names a slug that its `forge.json` maps to an
`OWNER/REPO` and can differ from it, so it is never guessed from the host or the slug. The clone URLs the
forge reports for each repository (`ssh_url`, and `clone_url` where it has one, from `GET /repos/OWNER/REPO`)
are listed in `${XDG_CONFIG_HOME:-~/.config}/repomod/forge-remotes.toml`, one table per API base:

```toml
[forge."https://forge.example/api/v3"]
"Example/Demo" = ["ssh://git@forge.example:2222/demo.git"]
```

Beyond the path forms above, a remote is valid only when it equals one of the URLs listed for that exact
`OWNER/REPO`. A URL that is unlisted, has another port or user, or a lookalike host, belongs to another repository, or is listed for
two repositories is refused, and the reason is the checkout's `local_error`. A file that cannot be read or
decoded is reported as that reason, and `gc` fails rather than guess. The file is read only for a forge, never for github.com,
and the check makes no request, so offline reads still validate. `sync` clones, and the fleet Git probe reads,
the first URL listed for a repository, and each reports an error for one that is not listed. `fix` and `push` publish
through the checkout's `origin`, so they need it valid by the same rule.

`sync` runs up to `--workers` repositories at once, in groups of twice that number. It
reports progress and results after each group, in name order.

The `conventional-commits` check uses one batched pull request observation during lint.
The local rule has no title input. The title check uses that snapshot. Drafts are skipped and incomplete observations produce operational findings.

The workflow interface exposes `rule workflows` with a JSON request on standard input.
The request includes `operation` (`files`, `lint` or `validate`), `checkout`,
`repository`, `fork` and a `changed` path list. The first two operations return
selected paths and findings. Validation returns blocking errors, including errors
from affected workflows when the action lock changes. The native `gha-syntax`
rule verifies action pins and transitive local action lock coverage. It plans
repairs with `gh actions-lock` in a disposable Git worktree and checks the
result before returning a file plan.

The conformance fixture in `tests/repomod/fleet-conformance.json` freezes intent,
observations, request and time. Replay it with `sh fleet/xsht test xsh/fleet/`.


### Python-free Linux qualification

Exercise the direct XSH CLI and the cold and warm standalone launchers. Track Linux x86-64 and arm64 separately. Start with the
pinned release's static executable, check its digest before execution, and record
producer, revision, target and digest. `xsh/fleet/qualify.xsh RUNTIME OUTPUT`,
run from a frozen checkout root with `REPOMOD_ROOT` naming a frozen workspace,
performs steps 1 and 2.

1. Run the frozen `tests/repomod/fleet-conformance.json` request through
   `xsh/fleet/conformance_driver.xsh`. Check brief, ready IDs, and blocker
   codes and references. A changed reason must fail even when counts match.
2. On a separate frozen scratch checkout, run native `brief`, `show` and
   `ready` via `xsh/fleet/cli.xsh`, with both empty and known observation
   caches. Require exact outputs/exits, no mutation, and an offline warm repeat.
3. Observe exec and network behavior at the process boundary. Do not count the
   run as Python-free if it invoked Python, uv, an installer, or a downloader;
   do not count it as offline if network access was not prevented or observed.

Linux x86-64 has a native receipt, below. Linux arm64 is pending: the release
publishes an arm64 executable, but no arm64 host has run the gate. The receipt
proves offline reads of synthetic observation caches. It does not establish live
liveness or readiness.

#### x86-64 receipt, 2026-12-14

| Input | Value |
| --- | --- |
| Stuff revision | `3b6825cadd45cd9fcf54ba8d61898f6d1020ccc2` |
| XSH producer | `laputa-systems/xsh` release `release-439ecf3d859f6cd6bc04fb7d629fa773d35cf8a8` |
| Target | `x86_64-linux-musl`, static, 31,393,232 bytes |
| SHA-256 | `3d19fbd5fed823e9cc2b2b8abf39b3c8774d1784c218ce02d374e4040fd4bc2b` |
| Container image | Alpine 3.24.2 plus `git` 2.54.1 and `strace` 6.19 |

The container held no core archive: these reads load none. Run from the root of a
Stuff checkout that contains the revision:

```sh
set -eu
revision=3b6825cadd45cd9fcf54ba8d61898f6d1020ccc2
mkdir -p .work/tmp
q=$(mktemp -d "$PWD/.work/tmp/pyfree.XXXXXX")
release=release-439ecf3d859f6cd6bc04fb7d629fa773d35cf8a8
runtime=xsh-$release-x86_64-linux-musl
mkdir "$q/artifact" "$q/image" "$q/out" "$q/workspace"

curl -fsSL -o "$q/artifact/$runtime" "https://github.com/laputa-systems/xsh/releases/download/$release/$runtime"
echo "3d19fbd5fed823e9cc2b2b8abf39b3c8774d1784c218ce02d374e4040fd4bc2b  $q/artifact/$runtime" | sha256sum -c
chmod +x "$q/artifact/$runtime"

printf '%s\n' 'FROM alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6' \
  'RUN apk add --no-cache git strace' > "$q/image/Dockerfile"
docker build -q -t stuff-pyfree:local "$q/image"

git clone -q --no-hardlinks . "$q/checkout"
git -C "$q/checkout" checkout -q --detach "$revision"

repo=$q/workspace/laputa-systems/stuff
mkdir -p "$repo"
git -C "$repo" init -q -b main
printf '# TODO\n\n- one open item\n' > "$repo/TODO.md"
git -C "$repo" add TODO.md
GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z \
  git -C "$repo" -c user.name=qualify -c user.email=qualify@example.invalid commit -qm fixture
git -C "$repo" remote add origin https://github.com/laputa-systems/stuff.git
printf 'uncommitted\n' > "$repo/dirty.txt"

docker run --rm --network none --cap-add SYS_PTRACE --user "$(id -u):$(id -g)" \
  -v "$q/checkout:/q/checkout:ro" -v "$q/workspace:/q/workspace:ro" \
  -v "$q/artifact/$runtime:/q/xsh:ro" -v "$q/out:/q/out" \
  -e REPOMOD_ROOT=/q/workspace -e HOME=/q/out -w /q/checkout stuff-pyfree:local sh -c '
    for tool in python3 python uv pip; do ! command -v "$tool" || exit 1; done
    echo "no python3, python, uv or pip on PATH"
    ip -o link | cut -d: -f2
    git --version
    strace -V | head -1
    strace -f -qq -e trace=execve,execveat,connect -o /q/out/trace /q/xsh xsh/fleet/qualify.xsh /q/xsh /q/out/run'
echo "exit $?"

echo "programs executed:"
sed -nE 's/.*execve(at)?\("([^"]+)".*/\2/p' "$q/out/trace" | sort | uniq -c
echo "connect calls: $(grep -c 'connect(' "$q/out/trace" || true)"
git -C "$q/checkout" status --porcelain | wc -l
git -C "$repo" status --porcelain
```

Output, without the digest check's path line and the image ID:

```text
no python3, python, uv or pip on PATH
 lo
git version 2.54.1
strace -- version 6.19
conformance: brief, ready IDs and blocker codes and references match
negative control: a changed blocker reference differs
empty-brief.text: exit 0, warm repeat identical, sha256 1495d7b5dd7f8fc62e31d3db544ed07b6f32c3db0f444997846a80fe48b60deb
empty-brief.json: exit 0, warm repeat identical, sha256 3b166feec08614553274a9f64a3725d73567d28ef7a797d40a89b2eade64e848
empty-show.text: exit 0, warm repeat identical, sha256 3238daa6eb0f7dd734e956d22e132d24220db000471a747532e9ec3cac30abcb
empty-show.json: exit 0, warm repeat identical, sha256 cac19296f9a5e73234f373b558b34f4519b805ae686e1cb510f675ea0dc66308
empty-ready.text: exit 0, warm repeat identical, sha256 14a091ebee3c42885ad83fde690b45e2ceed3acd4dea3248ef1e80db1b49c4fa
empty-ready.json: exit 0, warm repeat identical, sha256 d75427962263f64286dc8e558be945fce9a039cddb9c32c5697d7b8f1a2afd39
known-brief.text: exit 0, warm repeat identical, sha256 6c389e2b505143c031e8b361639051f9e8ad9d78e04f8e27fa7cf02f3b6de907
known-brief.json: exit 0, warm repeat identical, sha256 749c91752e42384757f455a44f112efd91ce3e04df2f2fbbe0e0e362f7bdd0a6
known-show.text: exit 0, warm repeat identical, sha256 abf848cad6f8d85cd79d5c5b886a65d65a1f61ec88c7958c0bbc13d0bd5553bf
known-show.json: exit 0, warm repeat identical, sha256 aa7c605eb69187a5abbb7068fff8483e2b670f91d5f7474d6ea730cfbfa5e526
known-ready.text: exit 0, warm repeat identical, sha256 0e6ff1a9eeceff7fd24434f303b0d32de7bdf7bbfb899c1c519499e966838ad6
known-ready.json: exit 0, warm repeat identical, sha256 48d689ff877fa4736541b1e7a73ec3ef47910d7f4f9a1ccb5c51f5efce631f39
observation caches: known head observed, neither cache changed
qualification: passed
exit 0
programs executed:
     27 /q/xsh
     92 /usr/bin/git
connect calls: 0
0
?? dirty.txt
```

The `known-*` digests differ from the `empty-*` ones because the seeded metadata
and CI entry reach each view. The digests are of outputs with observation times, ages and snapshot IDs
replaced, so a repeat at the same revision prints the same values. The workspace
keeps only its own `dirty.txt` change, and the checkout none.

Outside the gate, the Python engine rendered the same twelve reads in a second
container of the same image, with the same checkout, workspace and caches, plus a
read-only CPython 3.15.2 and the locked packages. With the same values replaced,
all twelve outputs were identical.

## Get started

Install Git, curl and sha256sum. The launchers download the pinned XSH release on first use
and verify its size and SHA-256 whenever the cached file changes. For GitHub access, set `GH_TOKEN`
or `GITHUB_TOKEN`, or authenticate with `gh auth login`. Keep usr's lock-aware `workflow-lint`
on `PATH` for GitHub Actions checks. Workflow lockfile fixes also require authenticated
`gh` with the `actions-lock` command. Provide the read-only documentation auditor at
`~/.local/bin/mdtool`.

From the stuff checkout:

```sh
fleet/repomod --help
```

## Catalog and checkouts

`fleet/repomod` and `fleet/repomod -h` print the complete command reference,
including nested command options and an example for each command. Command-specific
help remains available, for example `fleet/repomod deps why -h`. `--version` or `version` prints the
version of `repomod`, `fleet` and `stuff`, followed on a terminal by where each is maintained.

`fleet/catalog.toml` selects repositories and policy tags. Checkouts live under `~/repos` by default.
Set `REPOMOD_ROOT` to use another absolute path. Personal-owner repositories use a flat path.
Other owners use `OWNER/REPO`.

## Discover and add repositories

`repomod discover` compares active GitHub repositories against `fleet/catalog.toml`. In the
v4 catalog it records archival without deleting tags, overrides, or campaign history, adds
new repositories with empty tag arrays, and lists pending repositories and tracked entries
missing from GitHub. It checks every configured owner unless you pass `--owner`.
The command writes the catalog.

```sh
fleet/repomod discover
fleet/repomod discover --owner joshuarli
```

Add tags to a pending entry in its `[repos."owner"]` section to manage it. For example,
change `example = []` to `example = ["tool"]`. Include at least one primary tag. Add `"IGNORE"`
to exclude a repository from management and discovery; other tags can stay for later. See
[tagging semantics](tagging.md) for tag meanings. Then fetch checkouts:

Discovery's JSON output includes `pending`, `uncatalogued`
(entries added in this run), `removed` (entries removed from active inventory by archival),
and `missing`.
If your catalog has a `[pending]` table from an earlier version, move each entry to its
owner's `[repos."owner"]` table and remove the `[pending]` table.
Move entries from an older `[ignored]` table to their owner sections and add `"IGNORE"` to their tags.

```sh
fleet/repomod sync --dry-run
fleet/repomod sync
```

`sync` runs in XSH with the [pinned runtime](#xsh-compatibility). Sync also removes archived checkouts when its removal guard passes, then records archival
separately from their tags. Removal verifies publication of retained refs against live remotes and protects
nonignored untracked files, recovery refs, and shared worktree storage. See the
[removal contract](fleet-design.md#checkout-removal).

An unattended run uses `sync --keep-archived --json`. `--keep-archived` leaves archived checkouts and
the catalog alone. `--json` prints one document: `schema`, `dry_run`, `failed`, and `repositories` with
each `repository`, `action`, `message` and `failed`. The actions are `current`, `updated`, `cloned`,
`fetched` (local work, so the checked out files did not change), `skipped`, `planned`, `removed`,
`untracked` and `failed`. `sh sync hosts repos` in usr runs this on every static host.

To opt a private repository into fleet management, assign its role and language tags and remove
`IGNORE` if present. Use `repomod lint --repo OWNER/REPO` to run its policy checks locally and
`make deps PRIVATE=1` to include managed private repositories in the dashboard. Local checks and
inventory collection use no GitHub Actions minutes. The public `stuff` checkout tracks repository
names, dependency metadata and line counts for managed private repositories.

Tag edits need a separate publish step: `sync` only manages checkouts and never
touches GitHub topics. Preview the difference with `topics diff`, then publish
the catalog tag set with `topics apply`:

```sh
fleet/repomod topics diff --repo joshuarli/stuff
fleet/repomod topics apply --repo joshuarli/stuff
```

When a repository leaves the catalog (for example after a rename), its old
checkout stays on disk. Preview the leftovers with `gc --dry-run`, then remove
them with `gc`. gc keeps every catalogued entry's checkout, including `IGNORE` and pending ones,
and looks only where checkouts live (`~/repos/NAME` and `~/repos/OWNER/NAME`), so a leftover
directory is one row, not one row per file. A directory it cannot read is reported and skipped.
The same [removal contract](fleet-design.md#checkout-removal) applies: `--force`
overrides checkout-state and publication checks and permits stray-file removal, but never
recovery refs, shared worktrees, symlinks, unverified paths, or catalogued origins:

```sh
fleet/repomod gc --dry-run
fleet/repomod gc
```

## Clean build artifacts

`repomod clean` removes well-known generated build directories from catalogued checkouts under
`~/repos`. It uses each repository's language tags to decide which names to inspect, so it never
walks unrelated trees. It only touches catalogued checkouts whose path and `origin` match the
catalog, and it refuses a candidate that is a symlink, a regular file, tracked by Git, a nested
checkout, or outside the checkout. Dirty checkouts are skipped entirely. Candidates are opened by
directory descriptor and rechecked under the repository lock before removal. `--repo`/`--tag`
select repositories and `--dry-run` previews the removals.

| Tag | Directories |
| --- | --- |
| `rust` | `target/` |
| `python` | `.venv/`, `venv/`, `__pycache__/`, `.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/` |
| `javascript`, `typescript` | `node_modules/` |
| `zig` | `.zig-cache/`, `zig-cache/` |
| `swift` | `.build/` |

Python caches are inspected only at the checkout root. A skipped path is reported without
failing; an error, such as a checkout whose origin does not match the catalog, fails the command.

```sh
fleet/repomod clean --dry-run
fleet/repomod clean --tag rust
```

## Check for existing work

After syncing, check live GitHub issues and pull requests before starting or resuming a fleet task.
Search the repositories you plan to change and any producer or upstream repository that owns the
same problem. Start with the ticket ID, dependency, or affected component and check the target
repository's `work/tickets/` (or its `TODO.md` if it still has one) and any active campaign notes for related work.

```sh
gh issue list --repo OWNER/REPO --state open --search 'KEYWORDS'
gh pr list --repo OWNER/REPO --state open --search 'KEYWORDS'
```

Include draft PRs. Open matching records to confirm their scope and status. If the handoff links a
specific issue or PR, view it directly to catch closures and merges since the handoff. Check its
[claim](#claiming-issues-and-pull-requests) and claim it before you work on it. Reuse the
existing record and continue its branch when it is yours to update. If someone else is working on
the same change, coordinate through the existing record. Recheck for overlap before filing an issue
or opening a PR. If GitHub is unavailable, record the check as unverified.

## Claiming issues and pull requests

Every agent signs in as the same GitHub account, so assignees cannot say which agent holds an
issue. Claim an issue or pull request before you work on it. A claim is a best-effort lease. Readers with the same view agree on a winner.
Only the holder renews or releases it, and anyone may take it over once it
is released or has expired past grace. No coordinator takes part. Claims write no Git branches or refs:
the comment holds the lease. The `claimed` label makes it discoverable.

```sh
export GH_TOKEN="$(gh auth token)"
fleet/fleet claim name              # print a name for yourself; keep it
fleet/fleet claim show laputa-systems/stuff#12
fleet/fleet claim acquire laputa-systems/stuff#12 --as NAME --branch feat/x --summary 'what you are doing'
fleet/fleet claim renew laputa-systems/stuff#12 --as NAME
fleet/fleet claim release laputa-systems/stuff#12 --as NAME
fleet/fleet claim list              # every managed catalog repository
fleet/fleet claim gc OWNER/REPO     # delete long-expired comments, clear stale labels
fleet/fleet claim migrate OWNER/REPO --dry-run  # plan the legacy ref conversion
```

A target is `OWNER/REPO#NUMBER`, `OWNER/REPO#TICKET-ID`, or an issue or pull request URL.
For example, `fleet claim show laputa-systems/stuff#STUF-214` resolves the ticket's mirrored
issue. Use the same ticket form for `acquire`, `renew` and `release`. `fleet claim` runs only in XSH,
with the [pinned runtime](#xsh-compatibility), and it reads `GH_TOKEN` or `GITHUB_TOKEN`. `--json` prints the result
for a program; for a single target it carries `result`, `target`, `live`, `claim` and
`mirror_error`.

| Exit | Meaning | What to do |
| --- | --- | --- |
| 0 | Done. `show` found the target free, released, expired or yours. | |
| 1 | Local or API failure. | Stop and reconcile the comment before retrying. |
| 2 | Invalid arguments, including a write without `--as`. | |
| 3 | Another claimant holds it; the output names the holder and expiry. | Stop work on it. |
| 5 | `renew` or `release` found you no longer hold the claim. | Stop work on it. Use `acquire` to try to take it again. |

**Claimant.** `--as <harness>:<host>:<session>` names you, and `acquire`, `renew` and `release`
require it. Nothing is inferred from the environment: subagents and child processes inherit their
parent's session variables, so two workers would share a name and each believe it held the
target. `fleet claim name` prints a new one: the harness, a random identifier stored in
`$XDG_STATE_HOME/stuff/claim-host-id` (default `~/.local/state`) and a random session part.
Give every worker its own, and pass yours on only to a worker that is continuing your work. Never
put a person's name or address in a claimant. `acquire` on your own live winner renews it. Reconcile uncertain writes first.

**Lease.** The default lease is 6 hours and `--lease` accepts up to 24h; `renew` starts a new one
from now. Renew when half of it has passed. Once `expires_at` has passed, do not continue until a
`renew` succeeds. The holder may renew until 150 seconds after `expires_at`; others may take the
claim over only 5 minutes after it. The gap reduces overlap from clock differences. Requests may still be delayed. A comment expired for more than 24 hours is deleted by
`gc`.

### Checking TODO.md

A repository that still keeps its tickets in `TODO.md` checks them with `fleet todo check`, which
uses the owned `todo` CLI. It has nothing to check once the tickets are typed records; the source
policy validates those. A pull
request's lint job checks out the merge with its base, so it sees the tickets as they would land.

Two branches can both file the next free ID, or move one ticket to two places, and still merge
cleanly in Git. When the base has moved since that job ran, check the merge again before landing it.
Run this in any repository's checkout of the branch:

```sh
git fetch origin
sh /path/to/stuff/fleet/fleet todo check --onto origin/main
```

It reads the `TODO.md` that merging `HEAD` into that revision would produce and changes no branch
or file. On a collision keep both tickets: give one a new ID, then raise `Next`.

### Mirroring tickets

A repository's backlog is `work/tickets/`, or `TODO.md` until it is converted. To make its tickets claimable, preview the issues Fleet would
create, update, reopen, relabel or close.

```sh
fleet/fleet todo sync --repo laputa-systems/stuff
fleet/fleet todo sync --all --json
```

Repeat `--repo OWNER/NAME` to select several repositories, or use `--all` for the catalog.
Fleet reads the canonical checkout's local `origin/<default branch>` ref and verifies that it
matches GitHub's branch head before planning any changes. The owned `todo` CLI must be on
`PATH`. Unreadable or invalid backlogs fail the repository. Repositories without a local
checkout, repositories without a backlog, archived repositories, repositories with issues disabled and repositories
that return HTTP 404 from GitHub are skipped.

After reviewing the plan, add `--apply` to write it. Applies that share the repomod cache use
the same lock. An apply exits if another holds the lock. Fleet identifies each mirror by its
case-insensitive `todo` label, ticket marker and trusted issue author. GitHub's issue list can
lag a create, so Fleet records the mirrors it creates in the repomod cache for a day and reads
each one directly while the list does not show it yet, rather than creating it again. The record
is per host, so apply from the canonical host only. If two hosts apply at once, both may create
a mirror for the same ticket. Fleet then reports the duplicate, leaves both issues alone and
refuses to claim that ticket until someone closes the newer issue.

Each current ticket's mirror carries one priority label, `p0` through `p4`, matching the
ticket's `P0` through `P4` priority. Fleet creates missing repository labels in lowercase
and reuses existing labels case-insensitively. The plan reports missing or stale priority
labels under `relabel`. A relabel preserves `claimed` and other labels outside the priority
set. Fleet skips a ticket if its reported priority is invalid. A `P0` ticket requires a
`todo` CLI that accepts `P0` headings.

Fleet reports duplicate mirrors and markers outside the backlog's `Prefix` and leaves those
issues alone. Removing a ticket closes its issue as completed and records the backlog
revision in a comment. Restoring the ticket reopens the issue. Claiming by ticket ID requires
an open mirror. Edit ticket content in the backlog. The issue body links to the ticket on the
default branch. Existing claim comments and labels stay on the issue. Use `--json` to read
per-repository plans and the writes confirmed by GitHub.

### Claim protocol

Prefer the pinned XSH CLI. For GitHub-only agents use the
[connector skill v2](../.agents/skills/fleet-claim/SKILL.md). The required operations
are target resolution, viewer lookup, complete issue comment reads, comment creation
and editing, complete label reads and individual label addition and removal. PRs
use issue comments. Comment deletion belongs to GC and label creation to provisioning.

Provision before admitting workers. Preview `fleet/fleet todo sync --all --claim-label-only`,
review eligibility and errors, then repeat with `--apply` and verify a clean preview.
Use `--repo OWNER/REPO` instead of `--all` for one repository. This path needs no
backlog and writes no issues. Normal TODO sync also provisions the label on managed repositories.
The JSON plan lists missing labels under `create_labels`. A missing label can hide a live claim.

**Record.** One live claim is one comment on the issue or pull request, with the `claimed` label
on that item. The comment's first line is `<!-- stuff-fleet-claim v2 -->`, followed by a human
headline, a fenced JSON block and a collapsed `Claim protocol` summary. The summary spells out the
CLI and `gh api` steps for that item, so an agent that finds the comment can act without this page:

```json
{"schema": "stuff.fleet.claim.v2",
 "claimant": "codex:4f1a9c02d5e6b7a8:0199aa3e5c2b4d10",
 "state": "held",
 "branch": "feat/x",
 "summary": null,
 "acquired_at": "2026-12-14T09:00:00Z",
 "renewed_at": "2026-12-14T09:00:00Z",
 "expires_at": "2026-12-14T15:00:00Z"}
```

Times are RFC 3339 UTC. `state` is `held` or `released`. Older clients can still delete on release. The issue or pull request carries the target, so the record does not repeat
the repository, kind or number. A comment id is server-assigned and monotonic, and it is the
claim's identity.

**Live.** Trust a comment only when GitHub reports its author as `OWNER`, `MEMBER` or
`COLLABORATOR`, or its author matches the authenticated login. Ignore malformed records.
Cap the stored expiry at 24 hours after GitHub's `updated_at` for the comment, or after
`renewed_at` where a read has no `updated_at`, so a claimant whose clock runs ahead cannot
keep a claim live. A held claim stays live until five
minutes after that effective expiry.

**Acquire and races.** List the trusted claim comments on the item. If the lowest-id live
comment belongs to another claimant, exit 3. If it is yours, renew it. Otherwise post a new
claim comment. Try complete reads after successive delays of 0, 100 and 200 ms.
When your ID appears, wait at least 100 ms and confirm with another complete read.
The lowest live ID wins. Logically release your own losing or unconfirmed post by
returned ID. Report the ID if cleanup fails. Only the winner attaches `claimed`
and checks it stuck. A lost create response is ambiguous. Stop, reconcile the
exact record on fresh reads and never blindly repost. A retry with a known live
winner uses the same claimant. Never share a claimant across independent writers.

**Renew.** Recheck the unchanged winning held comment, then PATCH that ID with
new `renewed_at`, `expires_at` and any supplied branch or summary. Verify the
winning edit by rereading and repair a missing label. A missing, released or
displaced claim or a clock at or beyond expiry plus 150 seconds yields
`not_holder` (exit 5). Acquire again at or after expiry plus 300 seconds.

**Release.** Stop work and drain renewals. Refuse another live winner. PATCH
each owned held comment in place with `state: released`, setting both
`renewed_at` and `expires_at` to now, preserving all other fields. Verify the
edits. Recheck for live claims before removing `claimed` and repair it if a
winner appears on the following read. Repeated release returns exit 5. Show
reports a latest released record as released. Reacquisition posts a new ID.

**Listing and garbage collection.** `list`, `gc` and `fleet prs` discover labeled issues and
pull requests with one paginated search per owner and kind, `q=user:OWNER+label:claimed+is:issue`
and the same with `is:pull-request`, because GitHub refuses an app's user token a search that names
no kind. They filter the results to the selected catalog repositories and retry rate-limited pages. `gc` collects
released comments immediately. It deletes held comments at least 24 hours past expiry
and reports newer expired claims as `expired`.
It checks the comments again before removing `claimed` from an item with no live claim.
Unlabeled history stays until a later labeled sweep.

`no claims` and `nothing to collect` mean every selected repository was read. When a search or a
comment read fails, or GitHub leaves items out, `list`, `gc` and `migrate` print what they did
read, end with an `incomplete:` line that counts the repositories and gives the causes, and exit 1.
`--json` then has `"complete": false` and the causes by repository in `errors`. Do not take an
item for free from an incomplete listing. A search cannot report a repository that the token may
not see, so check access first where that matters.

**Migration.** `fleet claim migrate [--dry-run]` reads legacy `refs/heads/claims/*` branches
through REST `git/matching-refs`. For a live legacy claim, it keeps an existing live v2 record
for the same claimant, converts a trusted v1 mirror in place, or posts and confirms a new
comment using the acquisition race check. It adds `claimed` before deleting the ref.
A different live v2 holder is a conflict and leaves the ref in place. GraphQL `updateRefs`
names the ref's sha as `beforeOid` so a ref that moved after the read is left alone.
`--dry-run` prints the plan without writes.

**Remaining race model.** GitHub assigns monotonic ids, so readers with the same visible live
comments choose the same winner. Delayed visibility can outlast the confirming read and let
two racers believe they won. Comment edits, comment deletions and label writes are separate
operations. A stale renewal PATCH can overwrite a confirmed release, reviving
the old lower ID. Serialize one writer per identity, including handoffs. A
fresh check narrows the race. The eight operations provide no compare-and-set.
The recovery fixture shows a delayed PATCH winning even after both readers
observed release. If another writer may still be running, do not hand off the
identity or send a release. Stop, drain pending requests and reconcile first.
If that cannot be established, abandon the identity and observe expiry plus
grace on fresh reads before competing again. Stop on loss or uncertainty. Never rely on a lease alone for an irreversible operation.
Delayed visibility can also defeat label repair. A mirror error leaves comment
authority intact. A subsequent renewal repairs a missing label.

**Connector qualification.** Pin Stuff and the platform/tool version. Exercise
[the vectors](../xsh/fleet/claim_vectors.json) and
[transport scenarios](../xsh/fleet/claims_transport_test.xsh) offline first.
Use an explicitly authorized, disposable issue and PR in a test repository
with the label provisioned. Never use active tickets. Seed enough harmless
comments to force pagination and verify all numeric IDs and metadata against
native reads. With distinct names, race native against connector and then two
connector sessions. Record IDs, visible winners, timestamps, and label state
without credentials. Check show from both, renew in place, release without
deletion, refuse stale renewal and reacquire with a new ID. Interrupt a session
and verify recovery without a second post. Verify both reject partial reads
and stop on lost ownership. Release all test leases, check the label is gone,
and have the owner retire the test items. Admit only the tested combination
after all checks pass. Loopback results alone qualify no provider.

**Using REST by hand.** Set `repo=OWNER/REPO` and `number` to the issue or pull request number.
Fetch your login with `gh api user --jq .login` and read all comment pages.

```sh
gh api --paginate "repos/$repo/issues/$number/comments?per_page=100"
```

Apply the author, JSON and live checks above. Use the smallest live `id` to decide whether to
stop, renew or post. Put the complete marker, headline and JSON block in `claim.md`. For a
new claim, save the returned id and re-list with the retry and confirmation procedure above.
If you lose or cannot confirm the post, PATCH the returned ID to released as below.

```sh
gh api -X POST "repos/$repo/issues/$number/comments" -F body=@claim.md --jq .id
```

For renewal, set `id` to your winning live comment. Preserve `acquired_at` and update the
lease fields in `claim.md`.

```sh
gh api -X PATCH "repos/$repo/issues/comments/$id" -F body=@claim.md
gh api --paginate "repos/$repo/issues/$number/labels?per_page=100"
```

After winning or finding a missing label during renewal, attach the provisioned
label and check the item labels again.

```sh
gh api -X POST "repos/$repo/issues/$number/labels" -f 'labels[]=claimed'
```

For release, use the same PATCH with the released body. Confirm by re-listing.
Check for a winner before and after removing the label and repair as above.

```sh
gh api -X DELETE "repos/$repo/issues/$number/labels/claimed"
```

## Open pull requests

A lane can finish, leave its pull request green, and stop. `fleet prs` lists every open pull
request in the managed, unarchived catalog repositories with what each one needs next, so none
waits unnoticed. It only reads: it never merges, comments or changes a claim.

```sh
fleet/fleet prs                          # every managed repository
fleet/fleet prs laputa-systems/stuff     # or --owner and --tag, as for fleet brief
fleet/fleet prs --stale-hours 6 --json
```

Each row has the CI result of the head commit (`green`, `red`, `pending`, `none`, or `unknown`
when it could not be read), mergeability, draft state, age, time since the last push, the claim,
and these reasons. Rows are listed by their first reason, in this order:

| Reason | When | What to do |
| --- | --- | --- |
| `ready_to_merge` | Outside the queue, CI green, mergeable with a CLEAN state, not a draft | Review current gates and enqueue where required. |
| `needs_base_merge` | Outside the queue and conflicting with its base | Resolve the conflict after checking fresh queue membership. |
| `needs_fix` | Outside the queue with CI red | Fix the branch. |
| `claim_expired` | Its claim is held but past expiry and grace | Take it over or ask the holder. |
| `unchecked` | No checks ran, mergeable, not a draft | Verify it locally; [private repositories](#private-repositories-merge-without-hosted-ci) merge this way. |
| `stale` | No push for 24 hours, or `--stale-hours` | Find out whether anyone is still on it. |
| `queued` | GitHub reports an active merge queue entry | Observe the entry. Leave the branch unchanged and confirm the terminal PR state. |
| `queue_unknown` | Queue membership unread, including REST fallback | Refresh through GraphQL before suggesting a merge or a base update. |

The reader checks a successful GitHub rollup against its counts of check
runs and commit statuses. A rerun in progress keeps the row pending.
Incomplete counts and skipped-only results cannot establish success.

The nullable `queued` field reports membership at observation time. A false
value says nothing about whether the base requires a queue. A cached row
never authorizes a write. Verify the current head, rules and entry before acting.

The claim is the one on the pull request. Without one, it is a claim on an issue whose
`--branch` is the pull request's head branch in the same repository. GitHub no longer reports
when a commit was pushed, so the push time comes from repository activity; when that cannot be
read, the row shows the head commit's date as `committed`.

`fleet brief` adds a `pull_requests` line that counts `open` rows and each reason, with
`incomplete` for repositories that could not be fully read. It uses 24 hours for `stale` and
follows its own `--freshness`; offline with nothing cached, it has no line.

Observations of github.com are cached in `${XDG_CACHE_HOME:-~/.cache}/repomod/fleet-prs-v1.json`. `cached`, the
default, reads GitHub for observations older than five minutes, `refresh` for all of them, and
`offline` never does. A repository whose pull requests cannot be listed keeps its last
observation. One that was read only in part (claims, checks, mergeability or push time) shows the
new rows without caching them. Both are listed under `errors` (stderr in text output), so exit 0
does not mean the list is complete. At
most 50 open pull requests per repository are read. Exit 1 means a catalog error and exit 2 a
refused request or API origin.

Text output ends with an `incomplete:` line when any repository was not fully read. A row whose
claim could not be read says `claim unread`, never `unclaimed`.

`--json` prints `stuff.fleet.pulls.v1`: `as_of`, `stale_hours`, `repositories` (in scope),
`observed` (with an observation), `counts`, `errors` by repository, and `pulls`. A null `claim`
means unclaimed only when `claim_unread` is false.

## Fleet changes

A coordinator cannot see what other agents changed since it last looked. `fleet changes` is a
read-only delta feed of external fleet activity: pull requests and issues opened, merged,
closed or marked ready; one default-branch commit range per repository touching coordination
files (`docs/roadmap.md`, `TODO.md`, `AGENTS.md`, `ROADMAP.md`, `docs/**/roadmap*.md`,
`work/tickets/`, `work/decisions/`); releases published; and claims acquired, taken over, released or expired. It never writes
GitHub or the catalog.

```sh
fleet/fleet changes --as NAME                  # read everything since the cursor, or 24 hours
fleet/fleet changes --as NAME --check          # gate before dispatch
fleet/fleet changes --as NAME --json
fleet/fleet changes --as NAME --since 2026-12-14T00:00:00Z laputa-systems/stuff
fleet/fleet changes --as NAME --ack AS_OF      # acknowledge a reviewed pending read
```

The selection is the same as `fleet prs`: the managed, unarchived catalog repositories, narrowed
by positional repositories, `--owner` or `--tag`. `--as` is required and uses the
[claimant format](#claiming-issues-and-pull-requests). Each read writes a pending record at
`${XDG_STATE_HOME:-~/.local/state}/stuff/fleet-changes/<claimant>.pending.json` with the read's
`as_of`, `since` (its window start), scope, completeness, repository heads and claim comment
baseline; a read never advances the cursor. Review the rendered read, then run
`fleet changes --as NAME --ack AS_OF` with that exact printed `as_of` and the same filter. `--ack`
does no GitHub read and writes the cursor atomically only when the pending record has that
`as_of`, the same canonical filter, no errors, and a window start no later than the stored
cursor's `as_of`. Otherwise it refuses with exit 4 and changes nothing.
A storage conflict with a different claimant or a newer cursor returns exit 1
without overwriting the stored observation. Repeating an identical acknowledgement
succeeds. Serialize reads and acknowledgements for a claimant. The timestamp
has second precision and cannot distinguish concurrent reads. The cursor at
`${XDG_STATE_HOME:-~/.local/state}/stuff/fleet-changes/<claimant>.json` holds
`{schema, claimant, scope, as_of, heads: {repo: sha}, claims: {subject: [ClaimMark]}}` with
cursor schema `stuff.fleet.changes-cursor.v3`. A v2 cursor retains its window, filter and
heads and starts with an empty claims baseline. A read that starts
after the cursor cannot be acknowledged over the unread interval.

`--since RFC3339` overrides the window for a read only (any RFC 3339 offset is accepted) and is
refused with `--ack` as a flag. Without a cursor or `--since`, the window is the last 24 hours. A
cursor whose stored filter differs from the current selection is not borrowed for the read
window: reads and `--check` use the 24 hour default and report a note (`notes` in JSON, stderr
in text). `--ack` still compares the pending window start against that stored cursor's `as_of`
and refuses a window that starts after it; recover by deleting the cursor, or by passing
`--since` no later than the old cursor's `as_of`. The settling margin is 120 seconds: `as_of` is
the earliest GitHub `Date` response header across the read's state batches minus 120 seconds
(local time when GitHub omits the header) and the half-open window is `(since, as_of]`. Search
uses `updated:>=since` and every classification timestamp is filtered into that window.

A stale or unusable cursor is recovered by deleting `<claimant>.json` and
`<claimant>.pending.json`; the next read starts a fresh 24-hour window, records the current
heads as its baseline and makes no compare calls. Use this for formats older than v2. To keep an acknowledged
interval when the stored cursor's scope differs, pass `--since` no later than the old cursor's
`as_of` instead of deleting it.

Each read costs one batched GraphQL state query per 20 selected repositories (head, latest 10
releases, and issues and pull requests labeled `claimed` with their first 100 claim comments),
one search per owner and kind (paginated by 100; GitHub returns the first 1000 results of a search, so
a larger one continues with another search from the oldest update returned; fewer results than GitHub
counts, or `incomplete_results`, is an owner error), one batched GraphQL ready-timeline query per 20 pull
request search matches, and one REST compare call only for repositories whose default-branch head
differs from the cursor's stored head. A measured pass over 98 repositories took 13 API calls and about 7.5 seconds. The common path batches claim comments. An item with more than 100 comments or a malformed
claim marker is read through paginated REST. Baselining a repository with no stored head makes
no compare call. A compare names only the first 300 files, so for a longer one the coordination files
come from the trees of both commits (at most four more REST reads); a tree that can't be read whole is
an error for that repository and produces no partial event. Commit totals come from `total_commits`, so a long range whose returned commit
list is capped is still reported with its full count and timestamped at the read's `as_of`
rather than the last returned commit. A non-`ahead` compare is reported as
`default_branch_rewritten`, not an error. The newest releases by creation time are filtered
by publication time. When the 10 newest don't reach back to the start of the window, the older ones are
read too, 100 to a query. GitHub orders releases by creation time, which follows the tag commit
rather than publish time; the feed assumes releases are published in creation order and can
miss a release created for an older commit that is published inside the window. If the older
releases can't be read, releases for that repository are an error rather than a silent truncation.
A busy window can use up GitHub's 30 searches a minute; the read then waits for the next minute.

Claim events come from claim comments on labeled items. `claim_acquired` and
`claim_taken_over` use the comment's `created_at`; a takeover is inferred when the baseline or a
still-present older comment by another claimant was expired before that time. `claim_expired`
comes from `expires_at`. A release is inferred from the cursor baseline: a baseline claim comment
that is released, missing from the new read, or whose item no longer carries the `claimed` label, is
reported as `claim_released` at the read's `as_of`, because GitHub records no deletion time. A
claim acquired and released between two reads leaves no trace and is not observable. A label
removed without releasing looks the same as a release; a takeover whose expired predecessor is
neither in the baseline nor still present is reported as an acquisition. A repository with more than 100
labeled issues or pull requests, open or closed, takes one more query for each further 100. Comment reads apply the same trust and expiry rules as
`fleet claim`.

Text output is grouped by repository, newest first, with a one-line count header. Errors are
listed per repository in `errors` (stderr in text output); as with `fleet prs`, exit 0 on a
read does not mean the read was complete.

| Exit | Meaning | What to do |
| --- | --- | --- |
| 0 | Report, possibly with incomplete observations; or `--ack` succeeded. | Inspect `errors`/stderr before relying on completeness. |
| 1 | Local, catalog, cursor or API failure; or `--check` saw any repository error. | Retry or repair local state. |
| 2 | Invalid usage, claimant, `--since`, or conflicting flags such as `--since --ack`. | Correct the request. |
| 4 | `--ack` refused: no pending read, wrong `as_of`, different scope, a window starting after the cursor, or incomplete pending read. | Read again and review the exact printed `as_of`. |
| 10 | `--check` found unacknowledged changes and no errors. | Read the feed, then `--ack AS_OF` after review. |

`--json` prints `stuff.fleet.changes.v1`: `as_of`, `since`, `cursor` (`before` and `after`,
both the stored cursor time on reads), `repositories` in scope, `counts` by kind, `errors` by
repository, `changes`, and `notes`. Each change row has `{repository, kind, time, ref, title,
url}`; commit rows (`kind: "commits"`) also carry `count` and `coordination_files`, and use
`ref: "old..new"`. Other kinds are `pr_opened`, `pr_merged`, `pr_closed`, `pr_ready`,
`issue_opened`, `issue_closed`, `release`, `default_branch_rewritten`, `claim_acquired`,
`claim_taken_over`, `claim_released` and `claim_expired`. `ref` is `#NUMBER` for issues,
pull requests and claims, the commit range for `commits`, the commit range for a rewritten
branch, or the release tag. `fleet changes` is XSH-only and has no Python engine.

## Status and lint

`repomod status` shows only what needs attention: repositories with local Git work, CI or workflow
failures, conflicting pull requests, forks behind their upstream, or 10 or more commits since the last
successful release (latest published GitHub Release, or newest version tag when the
repository has no releases). Passing repositories and passing workflow entries are omitted.
Workflow results come from the newest 100 runs, and in a repository whose newest 100 don't reach back
eight days also from its scheduled runs of those days, so a failed weekly check stays visible.
`--json` still reports every selected repository. Checkouts are read four at a time. One that Git
can't describe, or not within 5 seconds, reads "not observed", with its local counts null in JSON, and
the rest are still reported. `status --offline` reads cached CI, upstream,
and release data without network calls. `--failed` narrows the report to CI failures, conflicting
pull requests, and forks behind their upstream. Repositories tagged `exempt-ci` keep their true
`ci_state` in JSON but do not surface CI failures in the text report or `--failed`; see
[tagging semantics](tagging.md).

```sh
fleet/repomod status --offline
fleet/repomod status --failed
```

`repomod lint` reports policy findings. Use `--tag` or `--repo`
to select repositories. See [tagging semantics](tagging.md) for catalog tag meanings.

`lint` and `status` accept `--checkout PATH` with exactly one `--repo` to evaluate a Git worktree
(for example a fix branch) instead of the canonical checkout, so a fix can be verified before it is
fast-forwarded. The path must be a real directory with no symlink components, a Git work tree
whose `origin` matches the catalogued repository. It is only read.

```sh
fleet/repomod lint --repo acme/tool --checkout .work/wt/fix
```

Shared shell must run unchanged on macOS, glibc Linux, and Alpine. The `shell-portability`
lint rule enforces the owner's portability standard mechanically: it rejects the standard's
nonportable commands and options (and the GNU regex escapes in `sed`/`grep`) in workflow
`run:` steps, Makefile recipes, shell scripts, and Dockerfile `RUN` lines, honors its
platform-named path exemptions, and names the portable replacement in each finding. See
[policy development](policy-development.md#shell-portability).

## Shared in-process foundations

Owner direction, 2026-12-14: **do not spawn a helper for an operation this
process can perform through an existing API.** This applies to new and
changed first-party paths across the fleet, including automation and tests.
Use XSH primitives for scripting and Rust standard-library or fleet Rustix
APIs for OS operations. Prefer existing in-process libraries for compression,
archives, parsing and checksums. Fix shared gaps at their producer. Switching
from a shell to a direct spawn, or wrapping the executable in a library,
does not eliminate the dependency.

For first-party Rust, prefer the existing fleet Rustix API to a direct
`libc` call when it preserves the contract on every supported target. Use
borrowed/owned descriptor types, typed flags, IDs, and errno instead of
adding local unsafe wrappers. Use std where its behavior actually matches.
Do not mechanically remove libc crate dependencies or force a Rustix
backend switch: an unwrapped ABI, arbitrary raw descriptor, post-fork or
async-signal-safe operation, custom ioctl, or platform-specific behavior
may still require an explicit libc boundary. Record why it stays. A libc
call in an independent test oracle is not product migration debt.

For example, signal or probe a process group with Rustix rather than invoking
`kill`. [Stuff's native musl canary](https://github.com/laputa-systems/stuff/actions/runs/49444077328)
proved why this matters: BusyBox sent the signal but rejected the argument
separator, so the old cleanup path returned before sending SIGKILL.

Process boundaries remain appropriate for executing a requested program or compiler, security or
privilege isolation, independent compatibility oracles, and documented bootstrap requirements.
Record a retained helper's purpose and the condition for replacing it in the consumer's existing
roadmap or dependency evidence. An executable already being on PATH is not a justification.
When a command is required, [owned tools first](#owned-tools-first) still applies.

For Rust archive and compression operations, converge on XSH's existing `xsh-archive` and
`xsh-root` machinery and codec choices. Reuse narrow libraries with thin consumer adapters; do not
pull in the XSH interpreter or launch its CLI. Keep codecs and extraction mechanics separable so
consumers only acquire what they need. Preserve streaming, resource limits, error behavior and
cancellation. Archive format, link, overwrite, ownership and OCI-layer policies remain with the
consumer. Existing in-process C codec bindings can support the first migrations; actual native
backends must be recorded, and a consumer's stricter Rust-only contract still applies.

Qualify shared Unicode/Intl work around ICU4X through owned Node/V8 and Manganese.
Use native libraries and explicit adapters, preserve each consumer's
observable behavior, and pin its Unicode/CLDR/timezone data. Shared generation machinery may
produce different data profiles for different frozen consumers. ICU4X is not an ICU4C ABI drop-in.

Shared DNS uses an owned fork of Hickory DNS, made fleet-compliant before consumer promotion.
Keep the protocol core independent of its runtime adapter; use Smolith for fleet asynchronous
I/O and scheduling, with no mandatory Tokio runtime. Apply the supported platform set, pinned
owned toolchain, fork-owned test/lint workflows and upstream tracking policy. Enabled TLS and
DNSSEC paths must use the owned Graviola stack; enable only capabilities a consumer needs.
XSH and ctrs are the first consumers, followed by an explicit Smolith resolver integration.
Share protocol mechanisms while preserving container, host and application resolution policy.
This does not authorize a new mandatory daemon, libc resolver replacement or guest DNS in Manganese.

Rust Expat is the selected XML replacement direction for owned Python and then CMake. Qualify
one owned implementation behind the required Expat C API, including static musl integration,
incremental parsing, callbacks, error positions and resource limits. Upstream donor test claims
do not establish fleet compatibility. Keep Manganese's existing XML choices and scope intact.

Scope decisions are binding until the owner changes them:

- [xgit](https://github.com/laputa-systems/xgit/blob/main/docs/roadmap.md)
  owns the Rust Git engine and its conformance suite. Keep git-build behind
  XSH's typed Git interface through the production gate and owner decision.
  No separate engine in callers or independent Cargo/gitoxide migration.
- [xsqlite](https://github.com/laputa-systems/xsqlite/blob/main/docs/roadmap.md)
  owns the native XSH engine experiment. Qualify it separately from the typed
  SQLite API. Keep incumbents through consumer replay, recovery, durability,
  compatibility and performance gates. Turso stays contained within Manganese.
- Follow [fleet convergence](roadmap.md#campaign-fleet-convergence) for
  Crabc, Rustix and Graviola. Keep the static musl release gate in place
  during qualification. A new provider needs a qualified artifact, a real
  consumer and evidence of the incumbent's removal before retirement counts.
- Prefer Rust `regex-lite` for matching where its semantics suffice. Leave ripgrep's engine
  choices and release features alone; this campaign does not fork or replace PCRE2.

Qualify a migration through a real consumer, prove which implementation it selected, and remove
the replaced backend or helper. Test relevant operations without the retired executable and
observe process creation where it establishes the claim. Compare wall time, output/storage size
and peak memory on that workload. A facade retaining every old implementation is not closure.
Keep buildlib's standard-library-only Python boundary, Stuff's independent bootstrap and each
consumer's supported platforms intact.

This is an architecture and review requirement. Existing repomod rules enforce their documented
scopes; there is no automatic library-substitution or subprocess ban introduced here. The
[shared foundation campaign](roadmap.md#campaign-shared-in-process-foundations) owns the rollout
and its acceptance evidence.

### Explicit SIMD in Rust

Prefer [Fearless SIMD](https://github.com/linebender/fearless_simd) for new
explicit SIMD in fleet-owned Rust when a profile identifies a hot kernel and
it competes with the best implementation on the consumer's supported CPUs.
Use the core API directly. Keep competitive scalar, autovectorized and
architecture-specific paths. Avoid a fleet wrapper and leave specialized
libraries in charge of their own kernels.

Start with the dependency-free core. Pin the exact release through the
consumer's Cargo lock and [registry workflow](PUBLISHING.md), or record the
full revision and license in its existing vendor inventory. [Play's
witness](https://github.com/joshuarli/play/blob/01146a6535846eafc268b5f1d5910af0fadfc5e1/docs/fearless-simd-verdict.md)
uses [1.3.0](https://github.com/linebender/fearless_simd/tree/2ac6acdd13efb7689a6e80049a4933516a57ec20)
as a test dependency. Its production deblocker stays autovectorized.

Write each kernel body so it compiles inside a target-feature context: one
arithmetic definition expanded into per-level `#[target_feature]` kernels, by
a local `macro_rules!` stamp or Fearless SIMD's optional `#[simd]` macro.
Composing a generic `S: Simd` function through `dispatch!` compiles every
vector operation to an out-of-line call on x86-64. [Play's x86-64
addendum](https://github.com/joshuarli/play/blob/9c3fde5118d1c67336ba53b8c27f0eac08272334/docs/fearless-simd-verdict.md#x86-64-qualification-addendum-2026-12-16-play-78-leg-1)
measured 1096 ns for that form against 18.3 ns for the stamped kernel, with
autovectorized scalar at 28.5 ns, and the same code was fast on aarch64. A
compile-time dependency alone is no reason to reject `#[simd]`: adopt it when
it removes the stamping boilerplate and produces equivalent code. Confirm by
disassembly that the hot loop makes no SIMD calls, and qualify on native
x86-64 and aarch64; a win on one architecture says nothing about the other.

Check dispatch independently and compare every output lane with a scalar
oracle, including tails, masks, saturation and narrowing boundaries. Inspect
the generated code and consume the full output in timed runs. Compare both
the kernel and the real workload. Record CPU features, compiler, profile and
fallback paths. Qualify LLVM and strict Forge separately on native targets.
Reduce discrepancies to executable compiler tests before changing consumers.

## Fleet platform policy

The [platform floor](platform-floor.md) applies to managed projects unless
their recorded dispositions say otherwise. The platform rule consumes
[`fleet/policy/platforms.toml`](../fleet/policy/platforms.toml); this repository
owns both the policy and its fleet-specific qualifications.

### Emulation on Linux hosts

Three uses of foreign-architecture emulation are treated differently:

- **Release builds and qualification are native.** A Linux release artifact is built on a host of its own architecture, and arm64 qualification runs on arm64 hardware. Emulated results never stand in for either: emulation hides weak memory ordering, timing and performance.
- **Explicit userspace emulation is allowed for development.** On a Linux host, running a foreign binary by naming the emulator (`qemu-aarch64 ./prog`, or a candidate translator invoked the same way) is fine for functional tests and debugging. Its results are development evidence only.
- **Transparent binfmt registration is prohibited.** Linux hosts never register binfmt_misc handlers for qemu or any other emulator, so no build, container or test can run a foreign binary without naming the emulator.

macOS hosts may use Rosetta or their container VM's emulation for development, under the same native rule for releases.

## Owned tools first

For managed projects, use this fleet policy together with the generic
owned-tool maintenance procedure. Establish producer ownership with
[owned-tool lookup](#owned-tools) and use the existing pinned acquisition
path. Verify the installed engine before attributing a container issue:
on hosts configured to use ctrs, consult [its compatibility contract](https://github.com/joshuarli/ctrs/blob/main/docs/compatibility.md)
and fix confirmed gaps in ctrs rather than silently swapping engines.

For third-party defects that actually block a managed consumer, follow the
authorized fork workflow: prefer a maintained fork in `laputa-systems`
at the consumer's exact upstream baseline, prove the fix, and update only
that consumer's pin if authorized. Leave a self-contained upstream draft
in the owned fork; external posting still requires the owner's specific
consent. Respect the [license requirements](#third-party-code-licenses).

The fleet is one system. When a repository needs a tool that an owned producer supplies, it uses
the producer's release, not the upstream package, distribution package or setup action. A
consumer that meets a missing feature or a bug files or fixes it in the producer (see the usr
owned-tool procedure linked from `fleet/policy/owned-tools.toml`); it does not fall back to the
upstream build. Each consumer is then also a test of the producer, and a fix lands once for every
repository.

<!-- generated: owned-substitutes -->

| Upstream tool | Owned producer |
| --- | --- |
| Meson, Ninja | `laputa-systems/gluon` |
| FFmpeg runtime and libraries | `laputa-systems/ffmpeg-build` |
| CMake | `laputa-systems/cmake-build` |
| Zig toolchain | `laputa-systems/zig-build` |
| Clang and LLVM toolchains | `laputa-systems/llvm-prebuilt-musl` |
| Node.js | `laputa-systems/node-build` |
| CPython | `laputa-systems/python-build` |
| Git | `laputa-systems/git-build` |
| OpenSSH | `laputa-systems/ssh-build` |
| ripgrep | `laputa-systems/rg` |
| fd | `laputa-systems/fd` |
| jaq | `laputa-systems/jaq` |
| mold | `joshuarli/mold` |
| ShellCheck | `joshuarli/shck` |
| sccache, ccache | `joshuarli/kache` |
| pytest-xdist | `joshuarli/pytest-parallel` |
| criterion, divan | `laputa-systems/rustybench` |

<!-- end generated -->

The producer list in `fleet/policy/owned-tools.toml` is authoritative; the table above is generated
from `fleet/policy/owned-substitutes.toml` by `sh fleet/xsh xsh/repomod/substitution_docs_cli.xsh --write-docs`.
`repomod tools substitute NAME` prints the owned producer for an upstream package, action, URL, or
label. A consumer keeps the upstream tool only for a stated reason: the producer publishes
no release for the consumer's platform, the consumer is an effectively upstream fork whose
inherited build must stay unchanged, or the substitution is deferred until a named producer gap
is fixed. Record that reason next to the install and file the producer gap in the producer's
backlog. A producer's own repository may install the upstream tool it reproduces, for example
as a parity oracle or build reference; the rule does not report that. Build repositories acquire owned tools the same way they acquire other inputs; see
[build repositories](build-repos.md#owned-toolchain-inputs).

The `owned-tool-substitution` repomod rule enforces this table. It reads
`fleet/policy/owned-substitutes.toml`, which maps each producer to the distribution packages
(`apk`, `apt`, `brew`, `dnf`, `pacman`), setup actions (`actions/setup-node`,
`actions/setup-python`, and `astral-sh/setup-uv` when it provides Python), download URLs and
dependency-manifest names it replaces, and scans `.github/workflows`, Dockerfiles, Makefiles,
`scripts/`, `docker/` and `flake.nix` plus `Cargo.toml`, `pyproject.toml`, `package.json`,
`requirements*.txt` and `.cargo/config.toml`. Manifest ecosystems are `cargo`, `pypi` and `npm`;
the rule also flags `pip install`, `uv add`, `uv pip install` and `cargo install` commands and
`RUSTC_WRAPPER`/`rustc-wrapper` assignments. It also flags compiler settings that name gcc
(`CC`, `CXX`, `HOSTCC`, `HOSTCXX` or `CMAKE_C[XX]_COMPILER` set to `gcc`, `g++` or a
triple-prefixed or versioned form) and `.cargo/config.toml` `linker` entries that name gcc,
attributing them to the producer whose packages list `gcc`; the generic `cc` and `c++` names are
not flagged, because they resolve to whatever compiler the environment provides. An unexempted upstream install is a blocking finding that names the producer to use
instead and points at buildlib's setup action and `buildlib.tools`. To exempt a repository,
add `[exempt."owner/repo".producers."producer/id"]` entries with a `reason` drawn from the
grounds above and a `reassess` condition; an exemption that matches no finding is itself a
finding. Each shipped exemption names its producer gap in a ticket.

### Third-party code licenses

Treat third-party code without a license grant as all rights reserved. The
fleet may read the code, study its design, and write independent
implementations of its ideas. Copying, vendoring, forking and modifying, or
shipping binaries built from the code requires the author to add a license
or confirm one in writing. Get the owner's consent for that project before
asking the author for a license or posting elsewhere outside the owner's
namespaces. [GitHub's repository licensing guide](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/licensing-a-repository)
describes the default rights.

An explicit license in author-supplied package metadata, such as the
[`license` field in `Cargo.toml`](https://doc.rust-lang.org/cargo/reference/manifest.html#the-license-and-license-file-fields),
counts as a grant for the code it covers even when there is no license file.
A maintained fork should carry a matching `LICENSE` file and retain the
original copyright notices. Check separately any companion code outside
the package's declared scope.

### Acquiring owned tools

A consumer pins the owned tools it needs in a `tools.lock.json` and installs them with buildlib.
`python -m buildlib tools lock TOOL --tag release-<sha>` adds or replaces an entry with each
target's asset name, size and SHA-256. In GitHub Actions, add one step:

```yaml
- uses: laputa-systems/buildlib/setup@e17359d523dcc5eaa2639e675b98c40b3a17294d # v0.5.0
  with:
    tools: gluon cmake
```

The action reads `tools.lock.json` (input `lock`), restores a cache keyed by exactly those pins,
installs whatever is missing, and puts each tool's bin directory on `PATH`; its `cache-hit` output
reports a restore. Outside Actions, run `python -m buildlib tools install TOOL... --lock
tools.lock.json` through the vendored `bootstrap/buildlib-run` shim, which needs no installed
Python. Both paths verify size and SHA-256 before extraction and need no other tool. The tool
names, layouts and cache format are in buildlib's
[tools reference](https://github.com/laputa-systems/buildlib/blob/main/docs/tools.md); the action
pin lives in `fleet/policy/actions.toml`. The `buildlib-usage` rule holds the `setup`,
`kache-restore` and `kache-save` steps of a tools-locked repository to that one pin, and its fixer
moves all three together.

An Alpine stage moves its C builds to the owned clang by dropping `gcc` (and `build-base`'s
compiler) and linking `cc` to `/opt/laputa/bin/clang`: the owned llvm links with its own musl crt
objects, compiler-rt builtins and `ld.lld`, so it needs only `musl-dev`'s headers. Rust host
proc-macros still link `-lgcc_s`, so a Rust stage keeps Alpine's `libgcc` runtime and adds the
`/usr/lib/libgcc_s.so -> libgcc_s.so.1` symlink that gcc's package used to provide
(joshuarli/loc#39). C++ needs no `g++`: the owned `clang++` defaults to its own libc++ and
libunwind, including exceptions, threads and `-static`.

Owned node replaces `actions/setup-node` only where the job needs no npm and loads no native
addon in-process. node-build ships no npm or Corepack, so pnpm comes from `pnpm/action-setup`
(which also caches the store); list both libcs in `pnpm-workspace.yaml`
(`supportedArchitectures: libc: [glibc, musl]`) so native packages that spawn an executable find
theirs. On glibc runners the musl node cannot load napi-rs addons such as rolldown's and
oxlint's, because their loaders read the host libc and pick GNU bindings (node-build NODE-6), so
vite, vitest and oxlint jobs keep setup-node under an exemption. Those jobs install the -gnu
bindings, which the npm mirror acquires only for the packages in the `[[npm_glibc]]` allowlist of
`fleet/policy/platforms.toml` (each with its consumers, reason and reassess condition; see the
[platform floor](platform-floor.md)). A native package that is not listed has no glibc variant on
the mirror, so list it there, with a reason, before a glibc job depends on it.

A uv-based workflow acquires the owned interpreter by setting `UV_PYTHON_DOWNLOADS: never` and
`UV_PYTHON_PREFERENCE: only-system` at workflow level and adding the
`laputa-systems/buildlib/setup` step with `tools: cpython` before `astral-sh/setup-uv`, dropping
`uv python install`. `never` blocks uv's managed downloads outright, and `only-system` stops uv
preferring an existing managed interpreter, so uv resolves the interpreter buildlib installed.
The `owned-tool-substitution` fixer performs this rewrite for the uniform `setup-uv` +
`uv python install` shape and writes `.github/tools.lock.json`. For Dockerfiles it rewrites
Alpine stages instead: `fleet/policy/owned-tools-image.toml` carries a `[packages.apk]`
map from each upstream apk package the image replaces to the image tool that provides it
(`git`→`git`, `ripgrep`→`rg`, `openssh-client`/`openssh-keygen`→`ssh`, `meson`/`ninja`/`ninja-build`/`samurai`→`gluon`,
`clang`/`lld`/`llvm` and versioned `clangNN`/`lldNN`/`llvmNN`→`llvm`, `ffmpeg`→`ffmpeg-runtime`,
`ccache`/`sccache`→`kache`, and so on). python3/py3-*, `build-base`, `gcc`, `g++`, `musl-dev` and anything with a `-dev`
or `-doc` suffix are deliberately unmapped, because the image's cpython ships no venv or pip
and the compiler packages carry headers and libc dev files the image does not publish. kache
does not answer to the `ccache` or `sccache` command names, so a stage that invokes either must
also switch its compiler launcher or `RUSTC_WRAPPER` to `kache`; the fixer moves only the
package. On an Alpine-based stage the fixer removes the mapped packages from `apk add` lines (keeping the
other arguments and version pins), drops a RUN instruction or `&&`/`;`-chained apk command
that becomes empty, and inserts the image `COPY --from=<reference>@<digest>` and
`ENV PATH=$PATH:/opt/laputa/bin` lines once per touched stage. A COPY from the image at any
digest other than the approved one is a fixable finding in every stage, so publishing a new image
and repinning `fleet/policy/owned-tools-image.toml` moves every consumer. The image directory goes after the base image's PATH: removed packages leave no system
copy, so their commands resolve to the image, while packages the stage keeps (such as python3)
are not shadowed by the image's builds. The rule reports an `ENV PATH=/opt/laputa/bin:$PATH`
line as a fixable finding and the fixer rewrites it to the appended form. apt-based stages, non-Alpine bases, and RUN shapes the parser cannot rewrite safely
stay manual findings.

`fleet/policy/tools-lock.toml` approves one release per tool, in the same shape as a
`tools.lock.json` entry. The [`tools-lock` rule](../xsh/repomod/tools_lock.xsh) checks consumer
locks, including the dev-host installer lock in usr. After a producer release, approve it and run
`fleet/repomod fix --rule tools-lock` to open the bump pull requests. The buildlib wheel itself
is approved in `fleet/policy/buildlib.toml` and moved by
[`buildlib-usage`'s fixer](build-repos.md#enforcement).

#### The owned-tools image

`docker/owned-tools/` builds a tools-only image that any fleet Dockerfile can copy from instead
of `apk add`/`apt install`ing upstream git (with HTTPS), Python, CMake, Meson/Ninja, LLVM, mold, FFmpeg, fd, ripgrep,
jaq, kache (in place of ccache and sccache), the OpenSSH client suite (`ssh`) or the oxish server binaries (`oxish`). Its fetch stage runs on the fleet Alpine root, which ships no OpenSSL, and installs the tools listed in
`fleet/policy/owned-tools-image.toml`, at the releases `fleet/policy/tools-lock.toml` approves,
through the vendored `buildlib-tasks` launcher, `docker/owned-tools/install-tool.xsh` and
`docker/owned-tools/tools.lock.json`; the published
stage is `scratch` plus `/opt/laputa` only. `sh fleet/xsh xsh/repomod/owned_tools_image_cli.xsh --write`
regenerates the lock and the `bootstrap/` copies from fleet policy, and its check mode fails when
either drifts. A listed tool's musl asset must need nothing beyond musl libc and the libraries it bundles.
The policy lists `kache` only: `buildlib tools install kache` also installs `kache-engine` from the
same release into `/opt/laputa/kache/`, where kache finds it beside its resolved frontend, so the
generated lock carries both entries. The image does not carry a pip/venv-capable cpython (python-build
excludes them by product decision) or any Python minor besides 3.15; STUF-128 tracks these. oxish-server
is a pre-production SSH server, so `openssh-server` stays unmapped.

A consumer Dockerfile copies the tree and puts its bin directory on `PATH`. The
`[packages.apk]` table in `fleet/policy/owned-tools-image.toml` names which upstream apk
package each image tool replaces; the `owned-tool-substitution` fixer uses it to move those
installs onto the image automatically:

```dockerfile
COPY --from=oci.17166969.xyz/owned-tools@<digest> /opt/laputa /opt/laputa
ENV PATH=$PATH:/opt/laputa/bin
```

`/opt/laputa/bin` holds one symlink per program into `/opt/laputa/<tool>/`. The musl-dynamic
cpython needs the image's musl loader: Alpine bases already ship it, and glibc bases get it from
the distribution `musl` package.

The build's `stack-smoke` stage gates publication. It starts from the approved musl toolchain
image (`[image]` in `fleet/policy/musl-toolchain.toml`), deletes that image's own LLVM, mold and
git, and mounts the candidate `/opt/laputa` read-only. `stack-smoke.sh` commits the
`stack-smoke/` crate with the candidate's git and builds and tests it in two worktrees through the
candidate's kache, with its clang compiling zstd's C library through the `cc` crate and driving
mold as the linker; Cargo fetches the locked crates from the stuff mirror. The script fails unless
the first build stored its Rust and C compiles in an empty cache, the second build restored every
unit except the `cli` integration test (whose compile embeds its worktree's binary path), and the
binary's `.comment` section names the candidate's mold and clang. The published stage copies
`/opt/laputa` from the smoke stage, so a tree that fails the smoke cannot be built, published or
approved. Each platform's build runs the smoke for that platform. To qualify an already published
image, run the stage against its digest on each platform:

```sh
docker buildx build --platform linux/arm64 --target stack-smoke \
  --build-arg TOOLS_TREE=oci.17166969.xyz/owned-tools@<digest> docker/owned-tools
```

To rebuild and publish, build each platform natively into its own OCI layout
(`docker buildx build --platform linux/<arch> --provenance=false --sbom=false -o
type=oci,dest=<dir>,tar=false`). Build linux/amd64 on an amd64 Linux host; its fetch stage dies with
SIGILL under Rosetta on Apple Silicon. Build linux/arm64 on an arm64 host, such as a Mac's arm64
Docker VM. Linux hosts never build or qualify a release under emulation (see [emulation on Linux hosts](#emulation-on-linux-hosts)). Join the two manifests
under one image index, publish with `stuff publish oci --layout <dir> --repository owned-tools --tag
<tag>`, and record the index digest in `fleet/policy/owned-tools-image.toml`. `stuff publish oci --layout` publishes only
the graph of one `index.json` entry (the one whose `org.opencontainers.image.ref.name` matches
`--tag`, else the first), so the layout's `index.json` must hold a single descriptor for that image
index; listing both platform manifests directly in `index.json` publishes one platform.

The campaign closed on 2026-11-26 with `repomod lint --rule owned-tool-substitution --rule buildlib-usage` clean across the catalog. Upstream installs that remain are recorded in `fleet/policy/owned-substitutes.toml` as reasoned exemptions; the open producer ticket is STUF-128 (missing tools in the owned-tools image). Removing an exemption requires closing the linked gap first; do not drop one to make the lint pass.

## Owned tools

`repomod tools which COMMAND` resolves an installed command to its maintained repository without
running it. It reads the catalog, `fleet/policy/owned-tools.toml`, `PATH`, and the consumer's
install evidence, and checks the canonical checkout's `origin`. It writes nothing and makes no
network request. `--json` returns the repository, upstream, owned source forks, backlog and
procedure links, checkout, and executable.

The executable's `evidence` says what associates the file on `PATH` with the producer:

| Evidence | Established by |
| --- | --- |
| `source-link` | The managed launcher is a symlink to a tracked file in a Git work tree whose `origin` is the producer |
| `installer-manifest` | usr's `install_manifest` (schema 1) fingerprint still matches the launcher and, for a symlinked launcher, the recorded file or directory that contains its target |
| `install-record` | The command's `record` lists a sha256 (`<digest>  <command>` after the first line) that matches the resolved file |

`revision` is reported separately and is `null` when unknown: the work tree's `HEAD` for an
unmodified source link, or a `release-<sha>` read from the install record. A record value, a
`releases` directory name, or a record without a matching digest is not evidence.

Exit 0 means `status` is `owned`: the checkout is present and the executable is `verified`.
Otherwise `status` is one of:

| Status | Meaning |
| --- | --- |
| `unknown` | No owned producer declares the command |
| `ambiguous` | More than one producer declares it |
| `missing-checkout`, `uncatalogued` | The producer has no checkout at its catalog path, or no catalog entry |
| `origin-mismatch` | The checkout's `origin` is not the producer |
| `not-installed` | The command is not on `PATH` |
| `shadowed` | An unmanaged executable precedes the managed launcher |
| `unverified` | No evidence associates the executable with the producer; `detail` says why |
| `upstream-install` | Verified, but usr installs the upstream build, not the owned fork |

`repomod tools coverage` lists every owned repository as `implemented`, `gap`, `not-applicable`,
`missing`, or `error`, and exits 1 until all are implemented or not applicable. `--json` returns the
same rows with their commands. The installer inventory comes from a static scan of the JSON pins and
XSH sources in the producer's `installer` directory (`xsh/repomod/installer_sources.xsh`). See
[owned-tool support](policy-development.md#owned-tool-support).

`tests/repomod/tools-golden.json` freezes the output (exit code, stdout and stderr) of
`which` and `coverage` from the retired Python implementation, except the installer scenarios, which
follow the XSH scan. The original scenario definitions are available at
`d671b53d:tests/repomod/tools_scenarios.py`.

The [owned-tool CLI standard](https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/standards/design-cli.md#owned-tools)
requires the maintainer footer in primary help and terminal version output.
Version output sent to scripts or structured consumers keeps its machine
format. The fleet policy records the source and tests for the footer.

```sh
fleet/repomod tools which kache --json
fleet/repomod tools coverage
```

If XSH is unavailable, inspect `fleet/policy/owned-tools.toml` directly or use
a separate checkout of `d671b53d` for the former standalone Python lookup.
Keep recovery separate from the operating checkout.

## Fix

`repomod fix` syncs the selected repositories, repairs policy violations, and opens a pull
request per repository. Each successful fixer gets one local commit on a `repomod/fix/*` branch,
which is pushed and opened (or reused) as a pull request.
Use `--rule` to select fixers and `--repo`/`--tag` to select repositories.

```sh
fleet/repomod fix --rule audit-upgrades
```

Fix fetches Stuff’s default branch and refuses to run if local rules or policy inputs
differ, including untracked files. It lists the paths that differ.
See [the checked paths](../xsh/repomod/fix_push.xsh). Merge the policy PR and sync
before rolling it out to consumers.

A run leaves at most 8 repomod fix pull requests open across the catalog, counting the ones already
open, so one rollout cannot queue CI in every repository at once. The count covers open repomod fix
pull requests in catalog repositories that are neither tagged `IGNORE` nor archived; a pull request
left open in an archived or uncatalogued repository runs no CI and holds no slot. `--max-pull-requests N` lowers
the cap; it cannot raise it. Branches past the cap stay local, each repository reports
`held at the pull request cap`, and the run exits 1. To roll a fix out to more repositories,
merge or close the open fix pull requests (`repomod merge` merges green ones) and rerun the same
`repomod fix` command: it publishes the held branches in repository name order until the cap
is reached again. Repeat until the run exits 0.

See [policy development](policy-development.md) for rule behavior. Report problems in the
[Stuff issue tracker](https://github.com/laputa-systems/stuff/issues).

See [GitHub Actions integration](policy-development.md#github-actions-lockfiles) for
validation, catalog approval, and lockfile fixes.

## Pins

`repomod pins refresh` updates the approved pin files from their upstream sources:
`fleet/policy/actions.toml`, `fleet/policy/python-tools.toml`, `fleet/policy/typescript-tools.toml`, and `fleet/policy/musl-toolchain.toml`.
`typescript-tools.toml` holds only pnpm: the approved Node.js is the release `fleet/policy/tools-lock.toml` pins.
`--only` restricts the run to `actions`, `python`, `typescript`, or `musl`. `--check`
fetches and compares without writing, prints the files that would change, and exits 1 on
drift; a failed fetch or malformed source exits 2 and writes nothing. Pin bumps that select
a new toolchain version, such as LLVM, mold, or rustup, are manual, checksum-verified edits.
`repomod lint --rule linux-musl-toolchain` enforces the lock across the conventional Rust
builders, tansu, and the bespoke musl builder adapters.

```sh
fleet/repomod pins refresh
fleet/repomod pins refresh --check
fleet/repomod pins refresh --only musl
```

## TypeScript 7.1 toolchain

The fleet follows the [usr TypeScript standard](https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/standards/typescript.md) for first-party TypeScript that remains an application, library, or SDK responsibility. The 2026-12-18 baseline is TypeScript 7.1 and stable [tsrs 7.1.0](https://github.com/oxc-project/tsrs/tree/v7.1.0) or a verified later 7.1 patch. Oxlint uses tsrs-lint from the same package; retain a separate strict tsrs compiler gate. This does not reopen TypeScript scripting that is being retired in favor of XSH.

For consumer upgrades, first enumerate existing TypeScript workspaces and their exact pins using the dependency inventory. Use the normal dependency upgrade and mirror flow to acquire the pinned package and native optional dependencies for the fleet platform floor (Linux x64 musl, Linux arm64 musl, macOS arm64). Verify registry readback, frozen pnpm installation, the actual compiler version, all relevant typecheck configurations, type-aware lint coverage and existing tests before promoting each consumer. Keep macOS verification separate from mandatory Linux CI. Preserve the known-good pin if publication or qualification is blocked; record the specific blocker. No unrelated Node, pnpm, framework, runtime-target, or CI changes are implied. Paused repositories stay paused; fold this work into normal dependency maintenance and respect the existing CI-first priority.

## Pinned Alpine packages

Alpine v3.24 keeps only the newest revision of each package, so an `apk add name=version` pin
breaks when Alpine rebuilds the package. Fleet builds install pinned packages from the signed stuff
Alpine repository, which keeps every version it has served. Its packages are listed in
`mirror/alpine.toml`, and `stuff publish mirror` publishes them
([publication](PUBLISHING.md#publish-the-alpine-repository)).

A Dockerfile stage installs the stuff public key, then names both repositories on each pinned
`apk add`:

```dockerfile
FROM alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6
ADD --checksum=sha256:720a05ea4b6dbac75d19bb8fd9540e5083a429f0023aeb2bb08f19f97a1eb8dd https://mirror.17166969.xyz/current/alpine/keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub
RUN apk add --no-cache \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/main \
    --repository=https://mirror.17166969.xyz/current/alpine/v3.24/community \
    make=4.4.1-r4
```

The `--repository` flags add the stuff repository to Alpine's own for that command, so unpinned
packages still come from Alpine. apk verifies the stuff index with the installed key and each
package against the index. The `alpine-apk-repository` rule reports pins the repository does not
serve, and its fixer applies this pattern to Dockerfiles. Shell scripts and workflows are migrated
by hand ([rule](policy-development.md#alpine-package-repository)).

`repomod deps apks` collects the pins. Exact-byte pins in these tracked files become
verbatim entries in `mirror/manifest.toml`:

- JSON locks, and `*.lock` files whose rows read `KIND NAME URL SIZE SHA256`
- TOML files with `url` and `sha256` pairs, or with a `[repository]` `base_url` and digests by
  filename in `[archive_roster]` or `[[packages]]`
- `*.sha256` lists whose paths read `REPOSITORY/ARCH/PACKAGE.apk`, taken from the branch of
  `mirror/alpine.toml`, or `BRANCH/REPOSITORY/ARCH/PACKAGE.apk`, such as
  `v3.20/main/x86_64/bash-5.2.26-r0.apk`

A lock or TOML file that names Alpine's CDN in any other form stops the scan, and so does a bad row in
such a `*.sha256` list. A list whose paths omit the architecture is not read. Versioned
`apk add` pins in the non-fork checkouts' tracked Dockerfiles, shell scripts, Makefiles, and
workflows, together with the musl lock's package table, become `mirror/alpine.toml` entries for both
architectures. In a fork, only files that name the stuff Alpine repository count, so upstream's own
pins stay out. For each pin and architecture that is
not yet served, `--write` runs `apk add --simulate` into an empty root in the approved Alpine image
through Docker, against upstream Alpine and the published repository. The resulting plan is the
pin's dependency closure. The fill runs apk out of process because the closure must be the plan
apk computes for consumers; an in-process resolver can replace it only once it reproduces apk's
plans, including providers, `install_if` and conflicts, for every pin. apk pads its plan
counter, so the parser accepts `( 1/17)` and rejects a plan whose line count differs from apk's
total. New packages are downloaded from upstream Alpine and pinned by SHA-256. Entries are never
removed. When Alpine retires an entry's version, `--write` points the entry at the repository's
own copy. A pin that upstream Alpine no longer serves and the repository never captured is
reported as lost, with the files that pin it; that build is already broken and must be repinned.
Publish after writing:

```sh
fleet/repomod deps apks
fleet/repomod deps apks --write
stuff publish mirror
```

## Canonical musl image

`docker/musl/Dockerfile` builds the shared musl toolchain image. `repomod musl build`
validates its build arguments and package pins against `fleet/policy/musl-toolchain.toml`, builds one
platform with the lock's values, and allows up to an hour to produce its local OCI layout. It prints the layout's
manifest digest and has no push path. Publishing uses Docker Buildx separately; see
[publication and migration](policy-development.md#publication-and-migration).

```sh
fleet/repomod musl build --platform linux/amd64 --output .work/oci/musl
```

The `alpine` build stage retains the pinned Alpine package database and trusted distribution keys.
It builds apk, libcurl, GNU Wget and Cargo's Git transport with the owned Graviola/Rustls
providers. GNU coreutils keeps its own digest implementations. The builder uses
`ca-certificates-bundle` for public roots. Wget's libcurl transport is built with NTLM disabled:
NTLM requires legacy MD4 and DES operations, Graviola does not provide those operations, and the
fleet's owned Git transport already excludes NTLM. Keeping it would require Nettle as another
cryptographic provider in the image; an NTLM peer is rejected rather than silently using one.
Each architecture carries a signed APK index and its four locally built packages under
`/usr/share/apk/fleet`. Each image build generates its signing key in an intermediate step.
Only the public key enters the image. `apk fix --no-network laputa-coreutils` can restore a
damaged utility from that repository. To exercise signature rejection and offline repair on a
disposable container, run `docker run --rm -i --network none IMAGE sh < tests/musl/package-repair.sh`.
Rustup downloads toolchains with the owned Graviola Rustls provider. Its deprecated curl and
native-TLS backend selections return an error. Rebuild the image to update Rustup itself.
Cargo is rebuilt from the commit shipped in the pinned nightly. It uses the image’s Graviola
libcurl for HTTP and the Graviola static libgit2/libssh2 provider closure for Git and SSH.
Run `cargo -Vv` to inspect the release, source revision and libcurl backend.

The image also carries cmake and bubblewrap. `clang` links no unwinder and `clang++` links the
packaged static libunwind, which libc++abi's exception support needs. `/usr/lib/libgcc_s.so` serves
host proc macros for every nightly rustup installs, not only the image's default.

## Dependency inventory

`repomod deps` keeps a deterministic, Git-tracked inventory of every catalogued repository's
dependency inputs in `fleet/dependencies/v1`. It records projects, package instances, edges, and
typed coverage issues for Cargo, uv, pnpm/npm, Go, Swift, Zig, GitHub Actions, containers,
toolchains, submodules, CMake, Wrangler, and vendored trees. `snapshot`, `enrich`, and `render`
write; the other commands do not change the tracked inventory. `enrich` queries registries and
OSV and writes a local cache. `why`, `report`, and `render` also consult GitHub visibility, which
may use the network; `render --status` adds live repository status.

```sh
fleet/repomod deps snapshot
fleet/repomod deps check --strict
fleet/repomod deps why tokio
fleet/repomod deps report
fleet/repomod deps diff --from HEAD~1
fleet/repomod deps enrich
fleet/repomod deps render
```

Install the dashboard's pinned CSS package once with `pnpm install --frozen-lockfile`;
`make deps` serves the local dashboard — see [fleet dashboard](dependency-dashboard.md).

See [dependency inventory](dependency-inventory.md) for the data layout, coverage kinds,
update flow, and limits. Open `.work/dependencies/dashboard/index.html` in your browser;
see [fleet dashboard](dependency-dashboard.md). The repo-local
[`upgrade-the-world`](../.agents/skills/upgrade-the-world/SKILL.md) skill upgrades the fleet in
dependency order, including maintained forks, from the plan described in
[upgrade planning](upgrades.md).

## Language inventory and legacy scripting

XSH is the sole first-party scripting and orchestration language; POSIX sh only acquires and
execs the pinned XSH runtime. `repomod languages snapshot` records, for every catalogued
repository's committed `origin/HEAD` tree, which Python, TypeScript, JavaScript, shell and Make
files and entry points are still eligible for XSH. It writes `fleet/languages/v1` (an
`index.json` and one `repos/OWNER/NAME.json` row each, the layout of `fleet/loc/v1`). It does not
touch worktrees or refs; in a partial clone it fetches the few blobs it must read, which only adds
objects. A row is `incomplete`, with its `problems` listed, when a workflow, composite action or
Makefile could not be read (its blob is missing, over a mebibyte or not UTF-8) or does not parse.

```sh
fleet/repomod languages snapshot            # whole catalog; --repo, --tag, --workers
fleet/repomod languages summary             # repositories with remaining work; --all, --json
```

Files get a language from the extension or shebang and a suggested role from simple path
heuristics: orchestration (eligible), application, vendored, independent test oracle, bootstrap,
config or build. Bootstrap is narrow: POSIX sh that acquires and verifies the pinned XSH runtime and
execs XSH (`xsh`, `xsh-run` or a repo launcher of it), names no other interpreter and execs nothing
else. A shell launcher that execs Python, such as `buildlib-run`, is orchestration with a Python
dependency. Eligible entry points are orchestration files plus CI `run:` blocks (workflows and
`.github/actions/*/action.yml`) and Make recipes that call an interpreter, a package runner of one,
or a first-party script, or inline more than one command; recipes that delegate to the XSH
launchers, or that build files without running a script, are not. Interpreter dependencies come from
command surfaces, shebangs and shell `exec` of an interpreter. `fleet/policy/language-policy.toml`
holds the override table (`[[exception]]` with repository, path glob, role and reason) and the
migrated surfaces. A row also lists where a tracked command builds an XSH
program natively (`cargo dev native PROGRAM.xsh`) as `compiled`, and its totals name the `legacy_runtimes`
that orchestration and bootstrap files need. `make deps` refreshes and commits the snapshot; `sync` alone does not.
It does not inventory Dockerfile `RUN` lines, `package.json` scripts or git hooks as entry points.

The `legacy-scripting` rule warns, and fails closed, when a migrated surface (`[[migrated]]`:
repository, path globs, a `baseline` commit and a reason) gains scripting. A new Python, TypeScript,
JavaScript or shell file is reported wherever it lives unless the policy declares a role for it other
than orchestration (an application, vendored, oracle or config `[[exception]]`) or it is the narrow
bootstrap above; the path heuristics never excuse it. A CI run block or Make recipe that runs a script
or inlines shell logic is new unless the baseline has the same normalized commands in the same file,
compared as a multiset, so a replaced or edited block is reported at its own line. A workflow or
Makefile the baseline could not read is reported as an operational warning and not compared. The
baseline is the commit at which the surface's remaining scripting was accepted; set it to `""` once a
surface is fully ported, and move it forward only after the new scripting is ported or declared.
Stuff, xsh, usr, laputa and buildlib are migrated, and so are Niceforge's scripts, workflows and
Makefile. Its application remains in TypeScript pending separate
[XWeb qualification](roadmap.md#fleet-restart-2026-12-27).

## CI timings

`fleet/repomod ci refresh` runs the owned
[github-actions-report](https://github.com/joshuarli/github-actions-report) collector from its
catalogued checkout, or from `CI_REPORT_REPO` when that is set. It writes a new dataset under
`.work/ci-report/data/fleet-SINCE-UNTIL` covering the last 7 days through today (`--days N` widens it) for every
catalogued repository. The collector also fetches the 30 days before that range, so a 7-day
dataset already holds the runs for the 30-day fallback below. `--html` also builds the offline
report, and `make ci-report` does both and serves the report. The collector pauses when 1,500
GitHub API requests remain. The datasets and the report contain private repository names, so keep
them local.

Use the saved dataset to rank CI or write a snapshot. Step timings need a live GitHub request.
- `fleet/repomod ci rank [--limit N] [--days N] [--json]` ranks repositories by the 90th
  percentile of default-branch time-to-green, with flake rate breaking ties.
  - Default-branch pushes and pull-request head commits are measured separately.
  - A commit is green when every workflow's latest successful or failed attempt on it succeeded.
    Cancelled runs are ignored.
  - A commit is flaky when one workflow on it failed an attempt and a later attempt on the same
    SHA succeeded. The collector reads prior attempts when GitHub reports a rerun.
  - The success rate is green commits over measured commits, and the flake rate is flaky commits
    over measured commits.
  - A pull request commit's wait runs from its first workflow run to its verdict when everything
    passed (`pr-p50`, `pr-p90`), and to its first failed job when something failed (`fail-p50`).
    The verdict is the last workflow's completion. In a workflow with a job named `ci result` that
    job is the verdict, so jobs that finish after it do not count.
  - Time-to-green covers green commits only. It runs from the commit's earliest workflow run
    creation to its latest completion.
  - A repository with fewer than 5 default-branch commits in the window is measured over the last
    30 days of collected runs instead. It is marked `*` when even that leaves it short.
    Short repositories rank last.
  - The critical job is a default-branch commit's slowest job; the reported one is the job that is
    most often slowest.
  - Queue time (job creation to start) and runner minutes (all branches) are reported
    separately.
- `fleet/repomod ci steps --repo OWNER/REPO` fetches step timings for the latest critical-path
  job, one GitHub API call.
- `fleet/repomod ci snapshot` writes the dashboard observation to `fleet/ci/v1/index.json`.
  Verify collector completion and public coverage before committing the observation.
  Keep regressions visible. The CI job reports them against the base branch's accepted
  `fleet/ci/v1/baseline.json`. It rejects malformed observations.
  - For promotion, run `fleet/repomod ci check --baseline fleet/ci/v1/baseline.json --current-snapshot fleet/ci/v1/index.json`.
    Only after qualification, copy the observation byte for byte to `baseline.json`.
    The job rejects a different file or a regression against the previous baseline.
    Publishing an observation alone never moves the baseline.
  - Check each repository's `window_days` before comparing totals. The fleet sum can
    combine seven-day and fallback windows. Runner minutes cover all observed jobs,
    including failed attempts. Dividing by green PR and default-branch commits is a
    workload proxy that can count a change in both contexts.
  - It names every public repository in the dataset, including those with too few commits
    (`"sufficient": false`). Each repository's `default_branch` carries its flaky commit count and
    flake rate.
  - Its `fleet` totals cover every repository, private ones included, without naming them:
    - Repository count, and how many have enough commits.
    - Runner minutes.
    - Medians, across repositories with enough commits, of default-branch time-to-green and
      success rate.
    - The median pull-request time-to-green, across repositories with at least 5 pull-request
      commits.
  - Visibility comes from the collector's dataset; a repository without a recorded `public`
    visibility is treated as private.
- `fleet/repomod ci check --baseline PATH` compares a committed snapshot (schema 3)
  with the newest dataset. Use `--data PATH` to select a saved dataset or
  `--current-snapshot PATH` to compare two public snapshots without access to the dataset.
  The check exits non-zero when a sufficient repository's
  default-branch time-to-green p90 rises by more than the larger of 20% or 2 minutes. Exactly 20%
  or 2 minutes is allowed.
  - It prints baseline, current and delta per repository. Repositories absent from the baseline or
    the dataset, insufficient on either side, or without a p90 are skipped with a reason.
  - A rise beyond the threshold is reported as a flake regression, not a failure, when it is no
    larger than `(current flake rate - baseline flake rate) * baseline p90`: the added flaky share
    at the baseline tail cost is enough to explain it, so the repository needs a flake fix rather
    than a speed fix. A larger rise still fails, even when the flake rate also rose.
  - A failing rise is reported as `regressed, explained by queueing`, with the baseline and
    current queue p90, when the repository's queue p90 (job creation to start, default-branch
    commits) rose by at least half of the time-to-green rise. Hosted-runner queueing then
    dominates it, so it says nothing about the repository's own CI. It still fails the check;
    `--acknowledge-queueing` accepts these rows, keeps them in the output, and still fails on
    every other regression. Snapshots without `queue_p90_seconds` never explain a rise this way.

## Push

`repomod push` pushes each selected checkout's current branch when it is ahead of
its origin upstream. It reports `pushed`, skips clean or non-pushable checkouts
with a reason, and fails loudly without rewriting remote history when the remote
has moved. Use `--repo`/`--tag` to select repositories.

```sh
fleet/repomod push
```

## Merge

`repomod merge` merges open pull requests whose head branch is a `repomod/fix/*` branch, which is
how `fix` identifies its pull requests. It pins each merge to the head commit listed before the
merge, so a branch that moves is rejected instead of merging unreviewed commits. Drafts are
skipped and merge failures are reported; both leave the pull request open. `--dry-run` lists what
would merge. The command reports listing progress and a final summary, including when no pull
requests are found. Use `--repo`/`--tag` to select repositories.

`merge` judges the exact head SHA, never an earlier one, and skips the pull request with a reason
unless all of these hold:

- Every check run, commit status and `pull_request` workflow run on the head has completed, and none
  failed. Runs that end before creating a check, such as a startup failure, count.
- At least one check passed. A head with no checks, or with only skipped ones, is not qualified.
- For public consumers enrolled in the dedicated fleet-policy workflow, the
  single successful GitHub Actions check must belong to the latest successful
  pull request run of that workflow on the same head. This binds the path and
  check suite for repomod merges. It does not authenticate the file contents
  or govern merges made outside repomod.
- Every expected workflow ran on the head and succeeded. A workflow in the head's tree is expected
  when its `pull_request` trigger always fires for that base and at least one of its jobs has no
  `if`. Path, branch and event-type filters or a condition on every job make a workflow optional, so
  its absence or skip is allowed. Workflows disabled in GitHub are not expected.
- GitHub reports the pull request open, rebaseable onto its base and not blocked by branch rules.

`--dry-run` applies the same checks, so "would merge" means the merge would be attempted now. The
gate does not judge whether a repository's workflows test enough; `gha-test-workflow` covers that.
For a private repository whose hosted CI cannot run, merge by hand with `gh pr merge` on
[recorded local gates](#private-repositories-merge-without-hosted-ci).

[Stuff `main`](https://github.com/laputa-systems/stuff/rules/30736231) and
[XSH `master`](https://github.com/laputa-systems/xsh/rules/30736236) require
`fleet-policy` from GitHub Actions, including for direct pushes. Push a topic
branch and open a pull request. Update it against the current base and wait
for the [policy check](policy-development.md#fleet-policy) before merging.

```sh
fleet/repomod merge --dry-run
fleet/repomod merge
```

### Private repositories merge without hosted CI

GitHub Actions does not run on the owner's private `joshuarli` repositories. Jobs fail before
they start, with the annotation "recent account payments have failed or your spending limit needs
to be increased". These repositories stay private; never make one public to get CI. Do not block
a private repository's pull request on hosted CI. Run the repository's own gates locally or on a
suitable host, record the commands and results in the pull request body, and merge with a merge
commit. A failed check carrying the billing annotation is not a test result. Public repositories
keep their CI gates, except graviola.

`laputa-systems/graviola` is public but has no hosted CI. GitHub has started no workflow there since
2026-12-22, although the API reports Actions and every workflow as enabled, and the owner cannot get
it restored through GitHub Support. Merge its pull requests the same way: run `make lint` and
`make test` on arm64 and on x86_64 Linux and record the results
([graviola's AGENTS.md](https://github.com/laputa-systems/graviola/blob/main/AGENTS.md) has the
details). Reopening a pull request, pushing a new commit and opening an empty pull request all
started nothing. If a run ever starts, remove this exception there and here.

## Release

Ordinary pull-request and push CI must not wait for `xcode-27`. macOS checks are opt-in before
release and required before release publication, on the exact commit being released. Stuff's CI
workflow can be dispatched for the macOS checks; its release workflow runs them as a required gate.
`repomod release` currently includes manually dispatched check runs in its commit-wide CI rollup,
so a pending or failed opt-in run can still block dispatch even when ordinary CI passed.

`repomod release` dispatches a recognized release or prerelease workflow on each selected
repository's default branch and polls its run. With no `--repo`/`--tag`, it targets only
repositories whose latest release is at least 10 commits behind the default branch, including
diverged releases — the release age `status` reports — and prints the selection to stderr.
`--repo`/`--tag` select explicitly and bypass that filter, so an up-to-date repository can be
released on demand. It reuses a matching existing run and skips repositories without a dispatchable
workflow that uses a `release-<sha>` tag. Before dispatch it requires freshly fetched CI on the default branch tip to be green;
a failed, pending, absent, or stale result is reported as `blocked` and the command exits nonzero.
The release workflow may run required platform checks before publishing. A published `release-<sha>`
already at the observed head is reported as present. This command writes to GitHub and may publish
release artifacts:

```sh
fleet/repomod release
fleet/repomod release --repo acme/tool
```

`--propagate` then opens pull requests that move every consumer's pins of a green release: Cargo
requirements, git revisions and locks, `sources.lock.json` release assets and source archives, and
approved `tools.lock.json` entries. See [release hand-off](upgrades.md#release-hand-off).

### Cut the release by hand when hosted CI stalls

Hosted CI is a convenience, not a gate on shipping. If a needed release has not published within
about an hour for a reason that is not a defect, cut it by hand instead of waiting longer. This
applies to every repository. Qualifying reasons include queued or unavailable runners, a
preflight that cannot see green CI because the default branch moves faster than CI finishes,
billing failures, and slow hosted macOS scheduling. A failing test, build or validation step is a
defect: fix it rather than working around it.

1. Pick a commit on the default branch that has passed its gates. That means green CI on that exact
   commit, or, for a private repository, local gates recorded as for a merge. It need not be the
   current tip.
2. Follow the repository's own release workflow step by step, with the same build commands,
   flags, environment, packaging, validation and checksums. The assets, their names, the
   `release-<sha>` tag and the prerelease setting must match what the workflow would have
   published, so consumers cannot tell the difference.
3. Build each target on an owned host for that platform, under the usual host rules. Linux hosts
   build their own architecture; see [emulation on Linux hosts](#emulation-on-linux-hosts). The
   [static musl gate](policy-development.md#static-musl-for-owned-linux-builds) still applies to
   Linux artifacts.
4. Create the tag on the chosen commit, then publish with
   `gh release create <tag> <assets> --prerelease --verify-tag`, or with whatever release mode the
   workflow uses.
5. In the release notes, record the hosts and commands and every workflow step you skipped,
   with the evidence that covers it, such as the CI run that already ran the same suite on the
   commit. Do not also dispatch the hosted workflow for the same commit.

## Dependency upgrades

The `audit-upgrades` rule reports locked direct dependencies that lag their registry.
`repomod fix --rule audit-upgrades` puts the upgrades up as pull requests.
Upgrades that need manifest edits stay manual. See [dependency audit](audit.md)
for rule behavior.

The stuff registries serve only versions that some lockfile asked for, so a new upstream release
is invisible to `audit-upgrades` until it is mirrored. `repomod deps mirror` closes that loop: it
relocks each selected repository against crates.io, npm, and PyPI in a disposable copy, compares
the current and upgraded lockfiles and the approved Python tool pins with the stuff catalogs, and
publishes what is missing through `stuff publish cargo --lockfile`, `stuff publish npm --lockfile`,
and `stuff publish pypi`. It reads only the lockfiles Git sees in a checkout, tracked or untracked
but not ignored, so a host's ignored scratch, such as an upstream tree a build extracted, never
enters the plan. A `uv.lock` whose top-level `requires-python` admits no CPython 3.15 release,
the fleet's Python floor, such as a comparator locked `==3.13.*` or `<3.15`, is skipped: nothing
it locks is mirrored, and the plan lists it under `uv.lock skipped` with its path and specifier. A
lock with no `requires-python` is mirrored, and one whose `requires-python` is not a valid
specifier set fails its repository. It then waits until the catalogs list the new versions and drops the
cached latest versions it resolved from stuff. It mirrors the ecosystems a repository resolves
from stuff, and those still on the public registries that `registry-sources` will move to stuff;
an ecosystem on another registry, or in a repository exempt from `registry-sources`, is left
alone. Tarball URLs on the stuff registry are dropped from the disposable pnpm lockfile before
the upstream relock, since pnpm rejects URLs npm's metadata does not publish, and the
`@laputa-systems` scope is pinned to the stuff registry in its `.npmrc`, since first-party
packages such as `@laputa-systems/ui-dashboard` exist only there; the checkout is never changed.
A `Cargo.lock` crates.io package without a `checksum` cannot be verified, so stuff would reject
the whole lockfile. The mirror publishes the lock's other packages from a copy holding only the
checksummed entries and lists the left-out ones in the plan; they are never published. A repository whose `package.json` pins `packageManager: pnpm@X` also gets
`@pnpm/exe@X` and its platform packages mirrored, because an older pnpm switches to the pin by
fetching `@pnpm/exe` and no lockfile records it. Private repositories, forks, and repositories
that ignore `audit-upgrades` are skipped. A version that no publish can serve, such as a PyPI
release with neither an sdist nor a wheel for the fleet's CPython, is held in
`fleet/policy/mirror-holds.toml` (`[[cargo]]`, `[[npm]]` or `[[pypi]]` with `name`, `version` and
`reason`): the mirror never tries to publish it and lists it under `held, not published` with its
reason instead of counting it as missing. A hold names one exact version, so a newer locked
release is tried again; delete the hold once its reason no longer applies.
`--dry-run` lists what is missing without publishing. The command writes to the stuff
R2 buckets, so the `stuff` CLI on `PATH` must be able to publish
(see [publishing](PUBLISHING.md)).

`repomod fix` runs the mirror first whenever `audit-upgrades` or `python-standard` is among its
fixers, so one command upgrades to the newest upstream releases. A mirror failure is reported and
makes the command exit 1, but the fixers still run against what stuff serves. Pass `--no-mirror`
to skip it.

```sh
fleet/repomod deps mirror --dry-run
fleet/repomod fix --rule audit-upgrades
```

## Quality standard

These source rules apply to first-party Rust, Python and TypeScript repositories and to
the maintained changes in `fork-diverged` forks. Managed forks also follow the fleet CI
standard. Use the usr `deslop` skill for source conformance and see the
[policy rules](policy-development.md#other-policy-rules).

Apply `test-pyramid`, `bench-pyramid`, `test-audit`, and `typing-audit` to the maintained
code of every managed repository. A conformance assessment records the applicable native
commands, behavioral evidence, and open gaps for that repository.

- **Every managed repository exposes a Change test command.** The root Makefile
  defines `make test` (`make-test-target`), including for local-only verification.
- **CI runs the tests.** A pull-request workflow runs `make test` or `make test-ci`
  (`gha-test-workflow`), and the repository's adopted strict typing settings stay on
  (`strict-typing-profile`).
- **Forks own their CI.** Keep a fork-owned PR test and lint gate, with pinned actions,
  read-only GitHub permissions, `persist-credentials: false`, and the fleet shell and
  concurrency settings. Retire inherited
  workflows when importing upstream changes. Review changes in `.github/workflows`,
  including files that share a name with upstream. Check that existing required job
  names still resolve before merging. Keep fork-owned releases and platform builds.
- **Mutation guards a small critical scope.** Blocking mutation covers only an important
  contract: archive admission, cache integrity, atomic publication, success and failure
  reporting, cleanup, or an authorization decision (`mutants-diff-lane`). A survivor fails unless
  the repository's mutation config lists it with a reason, and weakening a protecting test
  reopens that scope. A new or wider mutation trial gets 10 aggregate runner-minutes unless it
  names an unresolved important behavior first. Broad sweeps are advisory. Coverage is measured
  and reported, never gated.
- **Tests stay cheap.** A change may raise warm `make test` time by at most 20% or 30 seconds,
  whichever is larger.
- **Test tiers and assertions have evidence.** Use `test-pyramid` to keep `make test` a bounded
  Change gate and to keep Full workloads manual. Use `test-audit` to trace tests to the failures
  they catch and prove any replacement detects those failures before deleting coverage.
- **Types describe runtime values.** Use `typing-audit` on the contracts under change. A tightening
  must eliminate an unchecked assumption or demonstrate a bad program that the checker now rejects.
- **Performance does not regress.** Perf-sensitive repositories (fastermod, lz, loc, e, ish, and
  any repository that declares a workload) gate refactors on the declared workload's path with
  at least five interleaved baseline and candidate pairs of the shipped profile. On a quiet host a
  median regression larger than the observed spread and 2% blocks the change; on a busy host use
  the busy-host rules in usr's `performance.md`. Benchmarks follow the `bench-pyramid` skill, and
  only the owner runs the Full tier.
- **Dead-code tools and strict settings join on evidence.** A dead-code tool joins `make lint`
  only when the repository is clean under it with at most five allowlisted entries, each with a
  reason. A strict typing setting joins the fleet profile only after it rejected a real defect
  or removed an escape hatch, at no more than one suppression per 5k lines.
- **Removals of live behavior are the owner's.** Behavior-preserving cuts land on their own.
  Removing a CLI flag, public API, compatibility path or format is filed as a `Needs owner ·`
  ticket in the repository's backlog.
- **Library changes run their consumers.** A change to a published or consumed library (smolith,
  ptytest, hi-lite, rustybench, laputa-ui-dashboard, buildlib, pytest-parallel) also runs its
  known consumers' tests against the candidate; `repomod deps` finds them.
- **Shared build tooling** follows [build repositories](build-repos.md#shared-build-tooling-across-the-fleet).

The mutation, coverage, and strict-profile guarantees are registered per repository in
`fleet/policy/retention.toml` and checked as described in
[policy development](policy-development.md#other-policy-rules).
