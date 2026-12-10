# Native fleet port

Run from the Stuff repository root with the XSH release
`release-087ac3551db12d6e4a313ee863e8dedfe0851216` on `PATH`:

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

Python still owns the installed `fleet` entrypoint. The XSH entrypoint has no Python fallback.
XSH reads local Git status and the existing status caches. Online snapshots use the GitHub
API for repository metadata, open pull requests, and reviewed sources. A metadata cache miss
or `refresh` fetches metadata using `GH_TOKEN` or `GITHUB_TOKEN` if set; `offline` does not
call GitHub. Live CI, release, upstream, and Git reachability observations are not yet
ported. Changing `apply` requests fail closed: the
Python mutators serialize on a lock of the catalog's parent directory, and the pinned XSH
`fs.lock` does not open directories. A second lock file would not serialize against Python.
The pinned TOML codec also does not round-trip comments. Keep Python as the writer until
directory locking and comment-preserving updates are qualified.
