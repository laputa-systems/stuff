# Repomod mutation testing

`make repomod-mutants` runs ten targeted changes against a disposable archive of `HEAD`.
Set `REPOMOD_MUTATION_SHARD` to run one decision. The trial workflow runs all ten in one job
on Linux arm64 and one on macOS. It uses the XSH and XSHT pair in `fleet/xsh-runtime.toml`.

| Shard | Change that must fail a native assertion |
| --- | --- |
| `matrix` | Treat an absent matrix axis as satisfying an exclusion |
| `snapshot-entries` | Reuse a previous commit across a state change |
| `fix-publish` | Reverse the remote default branch comparison |
| `checkout-path` | Match the personal owner case-sensitively |
| `catalog-load` | Accept duplicate repository tags |
| `policy-selection` | Accept a bare name shared by two repositories |
| `lint-ignored` | Run a rule that the repository ignores against its checkout |
| `lint-remote-ignored` | Ask GitHub about a rule that the repository ignores |
| `fix-ignored` | Run a fixer that the repository ignores |
| `fix-rebuild-ignored` | Keep an earlier fix commit after the repository ignores its rule |

Each run requires exactly one source match and one passing witness before changing the
copy. Only an assertion failure in that same test counts as detection. A skipped or missing
test, syntax error, timeout or surviving change fails the trial. This covers ten specific
regressions. It provides no mutation score for other expressions or files.

The hosted workflow runs only for pull requests from or into the
`ci/deslop-repomod-mutation` branch. All ten decisions passed there on 2026-12-26, in 32 seconds
on Linux arm64 and 70 seconds on macOS. It is not registered in `fleet/policy/retention.toml`,
because that file lists lanes that block every change, and this one runs only from its own branch.

An earlier trial ran mutmut against the retired Python implementation. Its decision sets, negative
controls and equivalent mutants are in this file at commit `050a7fc0`.
