---
name: fleet-cleanup
description: "Deep-clean every repository under ~/repos on each persistent host by proving worktree integration, stale-scratch age, and live consumers before removing anything, and by reporting a kept reason for everything retained."
---

# Fleet Cleanup

Use for an explicit deep clean of `~/repos` across the persistent hosts the
coordinator uses (normally the Mac and Threadripper). Ignore ephemeral hosts.
For a single-campaign pressure sweep, Drive-staged artifacts, and container
engines, follow the `cleanup` skill instead; this skill is the fleet-wide
procedure and assumes its safety rules.

An explicit owner request runs regardless of disk pressure. A proactive sweep
still needs `agent-disk-pressure status` below 16 GiB on the measured volume.
Never delete blindly: the owner rule is that untracked material older than two
weeks with no live consumer is confidently disposable, and everything else
needs positive proof.

## 1. Inventory every host before deleting anything

For each host, over the existing authenticated SSH route when remote:

- Record `hostname`, `date`, and `df -Pk ~/repos` before touching anything.
- Discover candidates: every directory under `~/repos`, plus one nesting level
  under owner directories such as `laputa-systems/` and `joshuarli/` when
  present. Treat each `.git`-bearing directory as a repository; record
  non-Git stubs and loose files separately.
- For each repository record: branch and HEAD, last-commit time, upstream
  ahead/behind, tracked-dirty count, untracked count, origin URL, and the size
  of `target/`, `.out/`, `node_modules/`, `.zig-cache/`, `build/`, `dist/`,
  and `.work/` (with `wt/` and `tmp/` split out).
- List secondary worktrees with `git worktree list --porcelain`. For each one
  record branch or detached HEAD, last-commit time, tracked-dirty and
  untracked counts, directory size, and whether it exists.
- Build the live set from process working directories: `/proc/<pid>/cwd` on
  Linux, `lsof -a -u <user> -d cwd -F n` on macOS (note the `n<path>` lines).
  A clean Git status is not evidence of inactivity.
- Read the campaign records (fleet catalog standings and pauses, roadmap
  status, typed tickets) before classifying. Paused campaigns, scoped holds,
  and dirty or local-only checkouts are retained, listed for the owner, and
  never removed in this procedure.
- Account for the whole tree cheaply. A single `du -sh ~/repos` can take
  minutes on a busy host and competes with live builds; sizing candidate
  directories per repository is enough. Tolerate `du` failures from
  permission-denied subtrees instead of aborting the inventory.

## 2. Classify worktrees with dry-run verdicts

Once per repository, `git fetch -q origin`, resolve the default branch from
`refs/remotes/origin/HEAD`, then dry-run every secondary worktree from the
surviving integration checkout:

```sh
worktree-retire --dry-run --into origin/<default> <worktree>
```

Bucket the verdicts; sizes come from the inventory:

| Verdict | Meaning | Action |
|---|---|---|
| would-retire | Integrated into the fetched default | Retire in step 3 |
| discard-ignored | Integrated; only ignored files block | Review the ignored list, then retire with `--discard-ignored` |
| not integrated | Commits absent from the default (squash or edit may still explain it) | Keep checkout; strip build output only |
| submodule standalone repo | Removal could destroy the submodule repository | Keep checkout; strip build output only |
| cannot be deleted by uid | Root- or other-owned files inside | Keep until step 3's sudo pass or the owner fixes ownership |
| active bridge lease | Another session still claims the lane | Keep; report the lease file |
| dirty / untracked | Uncommitted or untracked work present | Keep entirely |
| live | A process working directory is inside it | Keep entirely |
| recent (< 1 day) | Changed within the last day | Keep entirely |
| missing directory | Registration exists, directory is gone | Prune candidacy in step 3 |

Do not interpret "not integrated" as "never accepted": multi-commit squashes
defeat ancestry checks. Never waive the tool's guard to save space, and never
use `git worktree remove --force` or `rm` on a registered worktree.

## 3. Execute in tiers, rechecking at the moment of deletion

Re-establish the live set and re-run every cheap proof immediately before each
removal batch. Other agents are working concurrently; a unit that was old and
idle at scan time can be live by deletion time. Skip anything that fails a
recheck and report it as kept.

Tier A — retire integrated lanes. Run `worktree-retire` for real (with
`--discard-ignored` only for the discard bucket, after eyeballing that the
ignored paths are build output such as `target/`, `.out/`, `.cache/`,
`vmlib/`, or a lane's own `.work/`). The tool's refusals stand, including
leases it only surfaces on the real run.

Tier B — strip build output from kept, clean, idle lanes. Remove root-level
`target/`, `.out/`, `node_modules/`, `.zig-cache/`, `.cache/`, `vmlib/`, and
`build/` (the last only where the project ignores it) when Git ignores the
path and `git ls-files` shows nothing tracked under it. The branch ref
survives in the main repository, so the lane can be recreated and rebuilt.

Tier C — delete stale `.work` scratch units. Units are `.work/<entry>` and
`.work/tmp/<entry>` in main checkouts with nothing newer than the two-week
cutoff, plus the same units inside lanes whose last commit predates the
cutoff. Prove age with a cutoff marker, not name patterns or directory
mtimes: `touch -d @<cutoff> marker`, then `find <unit> -newer marker` must
print nothing. Exclude `wt/`, `worker-bridge/`, any unit that is or contains
a registered worktree (nested lanes hide under `.work/tmp/`), and small
`.work/bin/` tool directories other tooling may invoke. Large young lane
`.work` trees stay even when they dominate disk use.

Tier D — root-owned remnants. Container-built artifacts often leave files
the owner cannot delete (`rm` fails partway and frees the owned portion).
When `sudo -n true` succeeds, remove only the already-approved paths with
`sudo rm -rf`, sizing with `sudo du -sk` first, then retry the blocked
retire. When sudo needs a password, stop and report the path for the owner.
Read-only app bundles may also need `chmod -R u+w` before `rm` will proceed.

Tier E — duplicate clones and registrations, only with proof. Delete a
whole duplicate clone only when it is clean, has no secondary worktrees, no
live process inside it, and its HEAD is an ancestor of its fetched
`origin/<default>` (recloneable, no unique commits). For missing-directory
registrations, `git worktree prune --dry-run -v` first, then prune only
repositories whose dry-run exactly matches the missing set; never prune a
repository whose apparently missing lane still holds a live process.

## 4. Verify and report per host

- Confirm every targeted path is gone; record per-unit sizes from the scans
  and gross freed space by tier. Report `df -Pk <path>` before and after per
  filesystem as the net figure, and say plainly that concurrent fleet writes
  during the sweep make the net a moving target.
- Sanity-check touched main checkouts: `git status --porcelain` should match
  its pre-clean state (deleted units were ignored), and live lanes that were
  present at inventory should still exist and still run.
- Report one table per host: path or category, size, freed or kept, and the
  exact reason for every keep (recent, dirty, untracked, live, leased,
  unmerged, submodule-blocked, local-only commits, paused campaign, archive
  with unique data, duplicate with lanes on both sides, needs sudo).
- Call out anything unresolved for the owner: leases to settle from a
  bridge-capable session, root-owned paths awaiting sudo, broken
  registrations with live remnants, and duplicate clones kept because both
  copies carry lanes.

## Platform pitfalls found the hard way

- BusyBox `find` has no `-printf`; the cutoff-marker plus `-newer` test works
  on BusyBox and BSD `find` alike.
- Capture `find` output as bytes: profile and cache trees contain non-UTF-8
  filenames that crash text-mode decoding.
- `du` exits nonzero on permission-denied subtrees and may still print a
  partial total; decide up front whether to accept partial sizes or re-size
  those units under sudo.
- Parent and child `.work` units double-count if both are scanned; delete
  leaf units only.
- A worktree under `.work/tmp/` can itself be registered, and a lane under
  another lane's `.work/wt/` is refused by `worktree-retire`; classify these
  by hand and default to keeping them.
- Dry-run does not surface bridge leases or root-owned blockers; budget for
  refusals on the real run and report them rather than retrying around them.
