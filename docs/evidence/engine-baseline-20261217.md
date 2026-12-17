# XSH and Python engine baseline, 2026-12-17

A wall-time baseline of the fleet and repomod commands that run on both engines, taken before the
Python retirement ports begin. Compare later runs against it, from the same kind of host.

## Host

A Claude Code cloud container: 4 vCPU x86_64, 16 GiB, Linux 6.18. It is shared and noisy, so
treat a difference under about 20% as noise. Stuff at `22633bb1`, XSH release `a9b1734f` (the pin in
`fleet/xsh-runtime.toml`), Python 3.15.0b4, uv 0.11.32. Five rounds after one warm-up per engine.

## Results

Wall milliseconds: median (fastest–slowest).

| Command | XSH | Python |
| --- | ---: | ---: |
| `fleet validate --json` | 75 (65–118) | 404 (325–410) |
| `fleet brief` | 176 (172–202) | 413 (397–472) |
| `fleet ready --json` | 150 (138–199) | 433 (404–448) |
| `fleet show --limit 10 --json` | 197 (188–201) | 471 (465–487) |
| `repomod upgrades validate` | 6250 (5935–6336) | 2980 (2908–3271) |
| `repomod upgrades graph` | 6564 (6010–6686) | 3116 (2818–3172) |
| `repomod upgrades plan` | 6407 (6370–6597) | 2965 (2819–3141) |

- **Fleet reads:** XSH takes about half the time or less. The Python column includes starting
  `uv run fleet`.
- **Upgrades:** XSH takes about twice as long as Python. Both columns start through
  `uv run repomod`, which costs about 350–420 ms here (`repomod --help`), so the XSH time also
  pays for the Python launcher before the runtime starts. Running
  `xsh xsh/upgrades/cli.xsh validate` directly took about 5.7 s, so most of the gap is in the
  XSH upgrade code, not the launcher.
- **Upgrades, fixed the same day:** the gap was in the XSH inventory load, which read 54,000
  dependency edges field by field and resolved each edge's target again although edges
  outnumber targets more than two to one. It now checks each inventory list against its schema
  in one step, resolves each target once per repository, and shares the substitute matches
  across repositories as Python does. With the same text and JSON output, a rerun gave XSH
  3024, 3311 and 3206 ms for validate, graph and plan, against Python's 3035, 2976 and 2924 ms:
  even within this host's noise.
- **Not covered:** lint, fix, status, sync, deps and release need canonical checkouts or GitHub,
  so they are not in this isolated set. There is no peak memory or process-tree attribution yet
  (STUF-95).

## Rerun

From the Stuff root, with the uv environment synced and the pinned XSH runtime cached (any
`fleet` or `repomod` run caches it):

```sh
xsh xsh/bench/engines.xsh --runs=5
```

It prints this table. Each command runs as a user runs it (`sh fleet/fleet` and
`uv run --offline --no-sync repomod`). HOME and the XDG cache and state directories point at
an empty temporary directory, so no command sees canonical checkouts, observation caches or a
GitHub login, and fleet reads are offline. Engines alternate within each round. Any nonzero exit
fails the run.
