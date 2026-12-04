# Repomod mutation testing

The repomod mutation check replays the checkout refusal, upstream fetch,
workflow matrix, snapshot entry, fixer publication and checkout path
decisions on a committed snapshot. Changes to repomod tests or settings
select all six protected functions. A production edit confined to one of those functions
selects that function; other edits select the full supported file. The
production selection runs alongside the protected functions when the change
includes a test edit. A deletion or rename cannot drop the protected scope. A
Python production file without a witness, an unclassified path, an empty
inventory or an incomplete result fails. Every timeout fails. The driver
checks exact bytes before and after a function in both revisions, so edits to
decorators or surrounding code keep the full-file selection.

## Running it

With the locked Python environment and mutmut 3.8.1 installed, run
`BASE=origin/main make repomod-mutants`. Set `REPOMOD_MUTATION_SHARD` to
`removal`, `upstream`, `matrix`, `snapshot-entries`, `fix-publish` or
`checkout-path` to run one shard. `uv run --no-sync python tests/repomod/mutation_gate.py BASE --plan`
lists the committed selection.

The command archives the tested revision under `.work/tmp` and rejects links
in the archive. A full local run shares a 600-second budget; each hosted shard
has its own. The runner terminates the subprocess group on timeout or handled
cancellation and reaps it before removing the snapshot.

The hosted workflow (`.github/workflows/repomod-mutation-trial.yml`) runs all
six shards on Linux ARM64 and macOS only for pull requests from or into the
`ci/deslop-repomod-mutation` branch. It is not registered for retention.

## Checkout path decisions

The `checkout-path` shard protects `repository_path` in `repomod/catalog.py`,
the one function every command uses to turn a catalogued repository into a
checkout directory. Its decisions are the personal-owner layout (matched
without regard to case), refusal of a symlink in any path component (named by
its first occurrence, dangling links included), refusal of a path that
resolves outside the workspace root, and on macOS the case-collision check
against existing checkouts. The witnesses are in
`tests/repomod/test_checkout_path.py` and build catalogs directly, so a
witness exercises `repository_path` alone. The 27 mutations in the function
are all caught except `strict=None` for `strict=False` in `Path.resolve`,
which is recorded as proven equivalent. That record is keyed by the hash of
all of `repomod/catalog.py`, so any edit to the file requires regenerating it.

The shard does not cover the rest of `repomod/catalog.py`: loading, tag and
ignore validation, `_validate_checkout_collisions` (load-time overlap and
case checks), `find_repository` and the catalog writers. An edit to
`repomod/catalog.py` outside `repository_path` selects the whole file, which
the witnesses do not defend.

Negative controls, each run on a detached commit and not kept: deleting the
macOS collision witness left mutations 19, 20 and 21 surviving and the shard
exited 1; replacing the symlink refusal with `if False` failed the
witnesses during mutmut's stats run and the shard exited 1.

The snapshot and policy decision sets remain unverified, as does whole-file
scope, so the workflow stays unregistered in `fleet/policy/retention.toml`.
