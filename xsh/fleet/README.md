# Native fleet port

Run the pinned launchers from the Stuff repository root.

```sh
fleet/fleet validate --json
fleet/fleet brief --freshness offline
fleet/fleet ready --freshness offline --owner laputa-systems --json
fleet/fleet show --freshness offline --limit 10 --json
fleet/fleet claim show laputa-systems/stuff#12
fleet/fleet prs --freshness offline --json
fleet/fleet changes --as NAME --json
fleet/fleet changes --as NAME --ack AS_OF --json
sh fleet/xsht test xsh/fleet/
```

`api` reads [fleet v1 JSON requests](../../docs/fleet.md#fleet-v1-json-interface).
Use `--catalog PATH` after the command for an isolated catalog. Commands that read policy take `policy/`,
`registries.toml` and `dependency-roles.toml` from beside that catalog, so put them there too. The launcher always sets
`REPOMOD_CATALOG` to this checkout's catalog, so setting it yourself has no effect.
For a snapshot, check `sources` even on exit 0; incomplete observations are not evidence
that a repository or campaign has no work. Exit 1 means a local catalog or write error,
2 means the request needs correction, and 3 means re-read intent before planning a new change.

`claim` writes GitHub labels and v2 claim comments; see the
[claim protocol](../../docs/fleet.md#claiming-issues-and-pull-requests). `changes` reads a
delta feed of pull requests, issues, coordination-file commits, releases and claims since a
per-claimant cursor in `${XDG_STATE_HOME:-~/.local/state}/stuff/fleet-changes/`; see
[fleet changes](../../docs/fleet.md#fleet-changes); review a read, then pass its printed
`as_of` to `--ack`. Both run tests over the fake GitHub (`claims_fake_github.xsh`) and skip
where XSH has no Linux sockets.

`ready` lists only selected Tier 1 and objective-bearing Tier 2 repositories in each ready
campaign's `repositories`; the `campaigns` view retains the full original list and adds
`eligible_repositories`. Holds and observations of other eligible participants still block
readiness. New claims reject Tier 3, Tier 4 and repositories absent from the catalog. Tier 2
claims require `--summary` describing the consumer, outcome and stop condition. Existing
claims can still be renewed or released. `todo sync --all` selects Tier 1 only; an explicit
Tier 2 `--repo` requires the same `--summary` to apply, and explicit dry runs remain available
for inspection. The tools check that the summary is nonempty, not whether it substantiates the
stated objective.

The installed `fleet` command rejects `REPOMOD_FLEET_ENGINE=python`. It runs the release pinned in
[`fleet/xsh-runtime.toml`](../../fleet/xsh-runtime.toml), not the `xsh` on `PATH`.
XSH reads local Git status and the existing status caches. Online snapshots use the GitHub
API for repository metadata, open pull requests, and reviewed sources. A metadata cache miss
or `refresh` fetches metadata using `GH_TOKEN` or `GITHUB_TOKEN`, or the `gh` login when neither
is set and `GITHUB_API_URL` is unset (another host takes [its own token](../../docs/fleet.md)); `offline` does not call GitHub. Metadata and open pull requests are read through GitHub GraphQL first. When
a GraphQL batch is refused, fails, or returns an invalid response, the same repositories are
read through the REST API instead, as in Claude Cloud sessions, which refuse GraphQL.
`repomod status` observes CI, releases, and upstreams live; the `fleet` snapshot still reads
them from its caches. When public GitHub metadata is unavailable, online snapshots probe Git HEAD. Native `apply`
takes the same catalog-directory lock as other catalog writers and writes changes atomically,
preserving comments on retained TOML entries.

`qualify.xsh RUNTIME OUTPUT` checks `brief`, `show` and `ready` offline from one runtime; the
[Python-free Linux qualification](../../docs/fleet.md#python-free-linux-qualification) runs it
in a container without Python.
