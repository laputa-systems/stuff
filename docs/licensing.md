# Fleet licensing and distribution

Owner-approved direction (2026-12-22): minimize downstream liability while retaining conventional open-source licensing. Apache-2.0 for new independently owned work; preserve existing grants and upstream terms. No LLC or IP transfer. No automatic relicensing.

The [policy inventory](../fleet/policy/licensing.toml) records confirmed or declared terms, not provenance clearance. The report-only `licensing` rule compares checkouts with it ([below](#the-licensing-rule)), and a report-only check compares [released artifacts](#the-released-artifact-check) with it. Unlisted projects require inventory, not automatic Apache licensing.

## Release and review contract

- Verify copyright authority, employment and invention assignment obligations, contributor grants, and provenance of ports, vendored code, patches, fixtures, generated code, firmware, fonts and datasets. Hold affected grants/releases when unresolved.
- Keep standard license texts, upstream attribution, modified-file notices where required, and per-file terms. Reconcile manifests and README. Adopt SPDX and REUSE incrementally without stamping unknown ownership.
- For each distributed binary, image, package and mirror, inventory actual shipped components, including statically linked libraries. Verify license compatibility, notice delivery, corresponding source and any relinking obligations. Produce a reproducible artifact-level SPDX SBOM; a lockfile is not proof of artifact closure.
- No contractual support, security-update, compatibility, availability or fitness guarantees. Document destructive operations, unqualified platforms, security assumptions and proof scope. No safety certification claims; downstream users independently evaluate fitness. Notices must not change license terms or exclude nonwaivable liability.
- Employment/IP clearance particularly matters for Stats, Niceforge and Tinysentry. Do not treat owner approval as proof of third-party permission.

## Implementation sequence

1. Inventory all Tier 1 and Tier 2 repositories from catalog.toml, including private and mixed-license trees. Record actual paths, declared expressions, upstream pins and unresolved provenance. Review proposed license PRs and preserve existing grants.
2. Register a read-only licensing rule in xsh/repomod/rule.xsh using the existing Finding and tag contracts. Validate the policy schema and SPDX expressions, standard text presence, manifest conflicts and missing scope documentation. Missing/unreadable inputs are operational findings. No fixer for license grants. Unit tests: mixed license, missing text, invalid expression, nested exception, unknown project, unreadable file, existing upstream grant. Report only until baseline is reviewed.
3. Add release-specific inventory and notice/SBOM verification in the existing release-gate path; verify actual archive/OCI contents, not only repository metadata. Fail closed for unresolved distribution obligations once each producer is qualified. Test positive and negative controls for GPL/LGPL, permissive notices, static linking and source availability. Do not pretend automated checks settle legal compatibility. The [released-artifact check](#the-released-artifact-check) is the first slice: it reports, no producer is qualified, and no release workflow calls it yet.
4. Roll out verified rules to Tier 1, then Tier 2; track explicit exceptions with reason, owner and reassessment. No blanket relicensing, no new dependency stack or separate orchestration system.

Acceptance: every scoped repo has a disposition; every release has a component-level compliance record; no unknowns silently pass; existing license notices preserved. Record tests and remaining legal questions.

## The licensing rule

`fleet/repomod lint --rule licensing` compares each checkout with [the inventory](../fleet/policy/licensing.toml). It is report-only: every finding about a repository is `info` and does not fail lint. An unreadable file, a manifest that does not parse or a bad policy file is an operational error. It has no fixer and never writes or proposes a grant. It reads git-tracked files only.

It reports:

- a tier 1 or 2 repository with no entry;
- the entry's `unresolved` sentence;
- a licence in the root expression with no standard text in a root `LICENSE*`, `LICENCE*` or `COPYING*` file, or a root file it does not recognise when one is missing;
- a declared scope with no tracked file, or with no licence file at or above it below the root while the root lacks its texts;
- a `Cargo.toml`, `package.json` or `pyproject.toml` licence that differs from the deepest scope containing it, else the root (manifests under `tests/`, `fixtures/` and `testdata/` are skipped, and an absent field is not reported);
- a recognised licence text outside the root expression that no scope covers, once per highest directory;
- scope paths that root `LICENSING.md`, `NOTICE` and `README.md` do not mention, once per repository.

It does not check the licence texts inside a declared scope, or per-file headers. [The released-artifact check](#the-released-artifact-check) covers what a release contains.

The rule reads git-tracked paths and follows tracked symlinks; a symlinked policy file is rejected.

### Inventory schema

```toml
version = 2

[projects."owner/name"]
license = "MIT OR Apache-2.0"   # what the root grant covers; omit without one root grant
upstream = "owner/name"         # a fork whose upstream grant is kept
unresolved = "What is not known or not granted yet."
scopes = [
  { path = "vendor/x", license = "BSD-3-Clause" },
]
enforce_release_notices = false # true makes the released-artifact check fail for this repository
```

An entry needs `license`, `scopes` or `unresolved`. A scope `path` is a repository-relative file or directory without globs, and the deepest scope wins. Expressions are SPDX with `AND`, `OR`, `WITH`, parentheses and `LicenseRef-*`; the accepted IDs are listed in `xsh/repomod/licensing.xsh`.

### Adding a repository

1. Read its root licence files, `LICENSING.md`, `NOTICE`, `README.md`, manifests and vendored trees.
2. Record only terms the repository itself states. Do not infer one; write what is missing in `unresolved`.
3. Add one scope per component under other terms. Scope a vendored directory as a whole only if one expression covers it.
4. Run `fleet/repomod lint --rule licensing --repo owner/name` and correct the inventory until each finding is true of the repository.

### Findings at the first baseline (2026-12-22)

Each count is one finding, from the default branch of every tier 1 and tier 2 repository. No findings: ctrs, ish, kache, buildlib, chromium-build, forge, fx, mdevd-rs, rustix, rustls, boxes, gdrive, sc4, arm64emu-user, big-pile-of-xsh, vault, xmcp.

| Repository | Unresolved | Root text | Scope text | Manifest | Undeclared | Scope docs |
| --- | --: | --: | --: | --: | --: | --: |
| bctl |  |  | 1 |  |  | 1 |
| big-pile-of-zig | 1 |  |  |  |  | 1 |
| crabc |  |  |  | 1 |  | 1 |
| ghostty | 1 |  |  |  | 2 |  |
| usr |  |  |  | 1 |  | 1 |
| asterinas |  |  |  |  |  | 1 |
| gluon | 1 |  | 3 |  |  | 1 |
| graviola |  |  |  |  |  | 1 |
| laputa |  |  | 2 |  |  | 1 |
| manganese | 1 |  | 6 |  | 1 | 1 |
| node-build |  |  |  |  |  | 1 |
| python-build | 1 |  | 30 |  | 2 | 1 |
| rattle | 1 |  |  |  | 71 | 1 |
| stuff |  |  |  |  |  | 1 |
| tinyland | 1 |  |  |  |  |  |
| webpki |  |  |  |  |  | 1 |
| xsh |  |  |  |  |  | 1 |
| aincrad2 | 1 |  |  |  |  | 1 |
| extensions | 1 |  |  |  |  |  |
| img | 1 |  | 4 |  |  | 1 |
| niceforge | 1 |  | 1 |  |  | 1 |
| play | 1 |  |  |  |  | 1 |
| stats | 1 |  |  | 2 |  |  |
| xts | 1 |  |  |  |  | 1 |

Most of the rattle findings are dual-licensed `third_party` directories whose combination its notices were not read as stating. The python-build scope findings are Rust overlay modules that declare `PSF-2.0` or `MIT` with no text beside them.

## The released-artifact check

`scripts/release_notices_cli.xsh` downloads every asset of a repository's newest published release, opens it without running anything from it, and reports what the bytes lack:

```sh
XSH_MODULE_PATH=xsh:xsh/repomod sh fleet/xsh scripts/release_notices_cli.xsh owner/name... [--tag TAG] [--assets DIR] [--json]
```

`--assets DIR` checks local files or OCI layouts before they are published. Findings are `info` unless the inventory entry sets `enforce_release_notices = true`; no entry does. An asset that cannot be read, a blob that does not match its digest or a bad policy file is always an operational error. The exit status is 1 for any error. A finding that starts with "unknown" is something the check could not determine, and it fails under enforcement like the others.

It opens tar and zip archives, bare native files, and OCI image layouts with their layers applied in order, so a notice that a later layer deletes counts as missing. It reports:

- no licence or notice file in the artifact, naming any the release carries beside it;
- a licence of the root grant, or of an inventory scope whose files or component are in the artifact, with no standard text;
- a library or Rust crate found in a native file that no licence or notice file names. Libraries are found by strings they compile in (musl, the Rust standard library, OpenSSL, zlib, zstd, bzip2, mimalloc, Expat, ncurses, FFmpeg, BusyBox, Linux). Crates come from `cargo auditable` data if present, else from registry paths left in the binary;
- GPL, LGPL, AGPL or MPL evidence with neither a source offer file in the artifact nor a source archive in the release;
- an SPDX 2.3 or 3.0 JSON SBOM that does not parse, does not name the artifact's digest or members, or omits a component found in it; or that no SBOM ships;
- as unknown: inventory scopes the contents neither show nor exclude, native files without a complete component list, packed members and assets it cannot open, and a repository without an entry or root grant.

### What the newest releases lack (2026-12-23)

Each count is a number of artifacts. "Unnamed" means no licence or notice file in the artifact or beside it in the release names the component; the crate column is the artifact with the most. The last column counts artifacts whose contents do not settle which inventory scopes they include.

| Repository | Artifacts | No notice file | No root text | Unnamed libraries | Unnamed crates | Scopes unknown |
| --- | --: | --: | --: | --- | --- | --: |
| bctl | 4 | 4 | 4 | Rust std, bzip2, musl, zstd | 81 of 81 | 4 |
| big-pile-of-zig | 1 | 1 |  | musl, zstd |  | 1 |
| crabc | 2 | 2 | 2 | Rust std, mimalloc |  | 2 |
| ctrs | 12 | 10 | 10 | Rust std, musl, zstd | 33 of 33 |  |
| gdrive | 4 | 3 | 3 | Rust std, musl | 17 of 17 |  |
| ghostty | 4 | 3 | 3 | Rust std, musl, zlib | 7 of 7 |  |
| img | 4 |  |  | Rust std, musl | 22 of 22 | 4 |
| ish | 3 | 3 | 3 | musl | 6 of 6 |  |
| kache | 6 | 6 | 6 | musl, zstd | 21 of 21 |  |
| play | 2 |  |  | Rust std | 29 of 29 | 2 |
| stats | 5 | 3 | 3 | Rust std, musl | 18 of 18 |  |
| usr | 3 |  | 3 |  | 1 of 5 | 3 |
| buildlib | 1 | 1 | 1 |  |  |  |
| chromium-build | 1 | 1 | 1 | zstd |  |  |
| forge | 2 |  |  | Rust std, musl, zstd | 27 of 27 |  |
| fx | 3 |  |  |  |  |  |
| gluon | 2 |  |  | musl | 8 of 8 | 2 |
| node-build | 3 |  |  | Rust std |  | 3 |
| python-build | 6 |  |  |  | 5 of 24 | 6 |
| rattle | 1 |  |  |  |  | 1 |
| stuff | 3 | 3 |  | Rust std, musl | 35 of 35 | 3 |
| vault | 3 | 3 | 3 | musl |  |  |
| xmcp | 1 |  |  |  |  |  |
| xsh | 13 | 13 | 13 | mimalloc, zstd |  | 13 |

No release ships an SBOM, and no native file carries a complete component list, so every artifact with native code has undetermined components. The other findings are:

- play ships FFmpeg's LGPL libraries with no source offer and no source archive in the release. Its inventory entry, like those of big-pile-of-zig and gluon, has no root grant to check.
- stuff publishes bare binaries. `LICENSE` and `NOTICE` are separate release assets, so a binary downloaded alone has neither.
- img's source archive includes four `codecs/*-sys` scopes without their licence texts.
- Both `ctrs-guest-aarch64` archives are unreadable: they hold a GNU sparse `data.img`, which XSH's archive reader reports as corrupt. They also hold a kernel image, so their source information is unchecked.
- ghostty's `.dmg` and two stats scripts are not formats the check opens.

### What the check cannot show

- An empty report is not a compliance finding. The check says nothing about licence compatibility, relinking or whether a source archive matches the binary.
- A library outside the list above is not detected, and neither is one whose strings were removed: xsh's static binaries lack musl's message table, so their libc is not reported. Crate lists read from paths are partial.
- A component counts as named when a notice file mentions it; the check does not confirm that its full terms are there.
- For chromium-build, node-build and python-build the root grant covers build machinery, so a missing root text may not concern what they ship.
- It does not read `cargo auditable` data in Mach-O files, Alpine package databases, Go module lists, nested archives, per-file SPDX tags, CycloneDX or tag-value SBOMs, or attestations.
- No surveyed release has an OCI image; image reading is proved only by the tests.

## Initial repository disposition (2026-12-22)

All 27 explicit Tier 1 catalog entries were checked for root license files. This is not a file-level provenance review.

| Repository | Disposition |
| --- | --- |
| laputa | [#104](https://github.com/laputa-systems/laputa/pull/104), original code Apache-2.0 proposal |
| xsh | [#1059](https://github.com/laputa-systems/xsh/pull/1059), retain MIT |
| crabc | [#65](https://github.com/joshuarli/crabc/pull/65), complete existing dual declaration |
| forge | [#53](https://github.com/laputa-systems/forge/pull/53), retain dual terms |
| buildlib | [#144](https://github.com/laputa-systems/buildlib/pull/144), retain Apache-2.0 |
| stuff | retain Apache-2.0; this policy |
| tinyland | [#45](https://github.com/laputa-systems/tinyland/pull/45), compositor-only proposal; preserve seatd MIT |
| gluon | [#120](https://github.com/laputa-systems/gluon/pull/120), mixed terms |
| bctl | [#140](https://github.com/joshuarli/bctl/pull/140), complete declared MIT; preserve Reactor |
| ctrs | [#138](https://github.com/joshuarli/ctrs/pull/138), complete declared Apache-2.0 |
| manganese | [#12](https://github.com/laputa-systems/manganese/pull/12), original-code proposal |
| usr | [#299](https://github.com/joshuarli/usr/pull/299), scoped original tooling proposal |
| chromium-build | [#87](https://github.com/laputa-systems/chromium-build/pull/87), build machinery only |
| node-build | [#154](https://github.com/laputa-systems/node-build/pull/154), build machinery only |
| python-build | [#63](https://github.com/laputa-systems/python-build/pull/63), build machinery only |
| big-pile-of-zig | [#112](https://github.com/joshuarli/big-pile-of-zig/pull/112), component terms |
| ish | [#114](https://github.com/joshuarli/ish/pull/114), retain existing license |
| kache | [#340](https://github.com/joshuarli/kache/pull/340), retain existing license |
| asterinas | retain MPL-2.0 and exceptions |
| fx, rattle, ghostty, mdevd-rs, rustls, webpki, rustix, graviola | root license material present; preserve, verify exact upstream terms and downstream notice/source obligations; no new grant proposed |

Selected Tier 2 and related projects: [vault #79](https://github.com/laputa-systems/vault/pull/79), [xts #33](https://github.com/laputa-systems/xts/pull/33), [boxes #25](https://github.com/joshuarli/boxes/pull/25), [niceforge #31](https://github.com/joshuarli/niceforge/pull/31), [stats #127](https://github.com/joshuarli/stats/pull/127), [xmcp #15](https://github.com/laputa-systems/xmcp/pull/15), [big-pile-of-xsh #13](https://github.com/laputa-systems/big-pile-of-xsh/pull/13), [gdrive #15](https://github.com/joshuarli/gdrive/pull/15), [tinysentry #1](https://github.com/joshuarli/tinysentry/pull/1). ARM64emu-user retains its upstream Apache-2.0 and NOTICE. Inventory remaining Tier 2 repositories in the first implementation step.

Owner approval is recorded for the campaign and PR approach, not a representation of third-party copyright authority. Draft grant PRs remain reviewable until the provenance checklist is satisfied. No default branches have been changed by this campaign.
