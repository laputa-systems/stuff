# Native fleet port

Run from the Stuff repository root with XSH and XSHT from
`release-439ecf3d859f6cd6bc04fb7d629fa773d35cf8a8` on `PATH`:

```sh
xsh xsh/fleet/cli.xsh validate --json
xsh xsh/fleet/cli.xsh brief --freshness offline
xsh xsh/fleet/cli.xsh ready --freshness offline --owner laputa-systems --json
xsh xsh/fleet/cli.xsh show --freshness offline --limit 10 --json
xsht test xsh/
uv run --group dev pytest tests/repomod/test_fleet_xsh.py
```

`api` reads the same v1 JSON requests as [Python fleet](../../docs/fleet.md#fleet-v1-json-interface).
Use `--catalog PATH` after the command or set `REPOMOD_CATALOG` for an isolated catalog.
For a snapshot, check `sources` even on exit 0; incomplete observations are not evidence
that a repository or campaign has no work. Exit 1 means a local catalog or write error,
2 means the request needs correction, and 3 means re-read intent before planning a new change.

The installed `fleet` command uses XSH by default, with intentional rollback
via `REPOMOD_FLEET_ENGINE=python`.
XSH reads local Git status and the existing status caches. Online snapshots use the GitHub
API for repository metadata, open pull requests, and reviewed sources. A metadata cache miss
or `refresh` fetches metadata using `GH_TOKEN` or `GITHUB_TOKEN`, or the `gh` login when neither
is set and `GITHUB_API_URL` is unset; `offline` does not call GitHub. Metadata and open pull requests are read through GitHub GraphQL first. When
a GraphQL batch is refused, fails, or returns an invalid response, the same repositories are
read through the REST API instead, as in Claude Cloud sessions, which refuse GraphQL.
`repomod status` observes CI, releases, and upstreams live; the `fleet` snapshot still reads
them from its caches. Git reachability observations are not yet ported. Native `apply`
takes the same catalog-directory lock as the Python mutators and writes changes atomically,
preserving comments on retained TOML entries.

`qualify.xsh RUNTIME OUTPUT` checks `brief`, `show` and `ready` offline from one runtime; the
[Python-free Linux qualification](../../docs/fleet.md#python-free-linux-qualification) runs it
in a container without Python.
