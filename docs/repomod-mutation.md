# Repomod mutation testing

`make repomod-mutants` runs six targeted changes against a disposable archive of `HEAD`.
Set `REPOMOD_MUTATION_SHARD` to run one decision. The trial workflow retains the same
branch filter and platform matrix. It uses the XSH and XSHT pair in `fleet/xsh-runtime.toml`.

| Shard | Change that must fail a native assertion |
| --- | --- |
| `matrix` | Treat an absent matrix axis as satisfying an exclusion |
| `snapshot-entries` | Reuse a previous commit across a state change |
| `fix-publish` | Reverse the remote default branch comparison |
| `checkout-path` | Match the personal owner case-sensitively |
| `catalog-load` | Accept duplicate repository tags |
| `policy-selection` | Accept a bare name shared by two repositories |

Each run requires exactly one source match and one passing witness before changing the
copy. Only an assertion failure in that same test counts as detection. A skipped or missing
test, syntax error, timeout or surviving change fails the trial. This covers six specific
regressions. It provides no mutation score for other expressions or files.

## Historical Python trial

Reproduce the earlier generated mutants at `e7ade4b2` with the Python implementation.
The repomod mutation check replayed six decision sets on a committed
snapshot covering workflow matrix, snapshot entry,
fixer publication, checkout path, catalog loading and policy selection. Each
set is a shard with its own witness tests. Changes to repomod tests or
settings select every shard. A production edit confined to the protected
functions of a file selects the shards whose functions changed; any other
edit to a file with a shard selects the full file for every shard of that
file. The production selection runs alongside the protected functions when
the change includes a test edit. A deletion or rename cannot drop the
protected scope. A Python production file without a witness, an unclassified
path, an empty inventory or an incomplete result fails. Every timeout fails.
The driver compares the exact bytes between, before and after the protected
functions of a file in both revisions, so edits to decorators, function order
or surrounding code keep the full-file selection.

### Running the historical trial

With the locked Python environment and mutmut 3.8.1 installed, run
`BASE=origin/main make repomod-mutants`. Set `REPOMOD_MUTATION_SHARD` to
`matrix`, `snapshot-entries`, `fix-publish`,
`checkout-path`, `catalog-load` or `policy-selection` to run one shard. `uv run --no-sync python tests/repomod/mutation_gate.py BASE --plan`
lists the committed selection.

The command archives the tested revision under `.work/tmp` and rejects links
in the archive. A full local run shares a 600-second budget; each hosted shard
has its own. The runner terminates the subprocess group on timeout or handled
cancellation and reaps it before removing the snapshot.

The hosted workflow (`.github/workflows/repomod-mutation-trial.yml`) runs all
six shards on Linux ARM64 and macOS only for pull requests from or into the
`ci/deslop-repomod-mutation` branch. It is not registered for retention.

The native sync tests in `tests/repomod/test_repomod_xsh.py` exercise checkout
removal refusals and upstream fetching against disposable repositories. The
Python mutation tool cannot mutate XSH.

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

The shard covers `repository_path` only; the load-time decisions are in the
next section. The catalog writers and the helpers around them remain
unprotected. An edit to `repomod/catalog.py` outside the protected functions
selects the whole file, which the witnesses do not defend.

Negative controls, each run on a detached commit and not kept: deleting the
macOS collision witness left mutations 19, 20 and 21 surviving and the shard
exited 1; replacing the symlink refusal with `if False` failed the
witnesses during mutmut's stats run and the shard exited 1.

## Catalog loading decisions

The `catalog-load` shard protects `load_catalog`,
`_validate_checkout_collisions` and `find_repository` in
`repomod/catalog.py`, with witnesses in `tests/repomod/test_catalog_load.py`.
`load_catalog` decides whether a catalog is usable: document keys, version
1 to 3, the workspace table, owner and repository identifiers, duplicate
owners and repositories ignoring case, tag shape, unknown and duplicate tags,
the fork pairing, `IGNORE` and pending entries, the primary-tag requirement,
override keys and their version gate, the autofix reason, every ignored-rule
family (named by its own message) with its reason, result ordering and the
environment default. `_validate_checkout_collisions` decides case collisions,
checkouts nested inside one another and, on macOS, collisions with existing
directories, including the first-variant naming and the stop at a missing
level. `find_repository` decides qualified and bare lookups, ambiguity and
the checkout-only scope. Messages are asserted exactly, so a mutated message
is a surviving mutant.

The witnesses call `_validate_checkout_collisions` directly for the case
collision that `load_catalog` rejects earlier, and force the iteration order
of the ignored-rule set so a valid prefixed code cannot hide a malformed one
by luck of string hashing.

Of 500 mutations, 490 are caught and 10 are recorded as proven equivalent:

- `.get(part.casefold(), [])` with a `None` or absent default, and
  `.get("autofix", True)` with a `None` or absent default (4 mutations): the
  results are only tested for truthiness or `is False`.
- The duplicate-identifier check on the combined `owner/name` key and the
  `ids` dictionary behind it (3 mutations): owners are unique ignoring case,
  names are unique ignoring case under an owner, and identifiers are ASCII
  without `/`, so a combined key cannot repeat and the dictionary values are
  never read.
- `cast(None, ...)` (1 mutation), a typing no-op at run time.
- `read_text(encoding=None)` and `encoding="UTF-8"` (2 mutations): Python
  3.15 defaults to UTF-8, and the codec alias is the same.

The record is keyed by the hash of `repomod/catalog.py`, as for
`checkout-path`.

## Policy selection decisions

The `policy-selection` shard protects `selected_rules`,
`validate_ignored_rules` and `filter_repositories` in `repomod/policy.py`,
with witnesses in `tests/repomod/test_policy_selection.py`. The witnesses
replace the rule registry with fakes where order and membership matter and
read the real registry once to pin the five remote rule ids. They decide
registry order for named rules, unknown rule ids, the `--local-only` set,
which ignored codes count as known (a rule id, an `mdtool:` code and each
prefixed family, with a malformed form of each refused), the sorted list of
unknown codes and the first offending repository, and name, owner-qualified
name and tag filtering. All 71 mutations are caught; none is recorded as
equivalent. The ignored-rule filtering inside `lint_repositories` and
`fix` is not covered.

## Gate selection

`tests/repomod/test_mutation_gate.py` runs the selection rules against a
temporary Git repository: an edit inside one function selects its shard, an
edit between or outside the functions, a decorator, a removal or a reorder
selects the whole file for every shard of that file, and every committed
shard names a real witness file and real functions.

## Negative controls for the later shards

Each control ran on a detached commit and was not kept. Deleting the
`test_empty_ignore_is_refused` and `test_macos_first_of_several_case_variants_is_named`
witnesses left mutations 354, 355 and 358 of `load_catalog` surviving and the
`catalog-load` shard exited 1. Replacing the duplicate-tag check
(`if len(set(tags)) != len(tags):`) with `if False:` failed the witnesses
during mutmut's stats run and the shard exited 1. Deleting the two witnesses
that list several unknown rule ids and codes left mutations 6, 8, 9, 10 and 11
of `selected_rules` and 26 of `validate_ignored_rules` surviving and the
`policy-selection` shard exited 1. Removing `audit-vuln` from the
`--local-only` exclusions failed the witnesses and the shard exited 1.

The snapshot decisions beyond `entries` and whole-file scope remain
unverified, so the workflow stays unregistered in
`fleet/policy/retention.toml`.
