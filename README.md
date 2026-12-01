# stuff vacation scratch archive, 2026-11-30

This orphan branch holds the only hand-written items from the repo's `.work/` that were not
already in tracked docs when the owner put the repository on vacation on 2026-11-30.

- `branches-retired.md` lists every local branch except `main` that existed at the start, its
  deleted tip SHA, and why removal was safe. `stuf-147` was merged to `main` first
  (`85e9167c73a`).
- `managed-cleanup-20261119.md` is the deslop-era managed-checkout cleanup inventory. The deslop
  campaign closed on 2026-11-21; the file is kept here because its campaign tree was retired from
  `main`.

Not archived, on purpose:

- `.work/obs/` held live-host captures (Caddyfile, Corefile, OpenRC units, identity state). They
  contain credential-like strings, so they were not hashed into this branch. Their conclusions are
  recorded in `docs/roadmap.md` (Native host campaign) and `docs/native-host.md`.
- `.work/tmp/`, `.work/linux/`, `.work/ci-report/`, and `.work/worker-bridge/` were scratch,
  build output, or collector state, regenerable by the commands in `docs/roadmap.md` Status,
  `docs/development.md`, and `scripts/setup-dev`.

Resume from `docs/roadmap.md` Status on `main`.
