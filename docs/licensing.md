# Fleet licensing and distribution

Owner-approved direction (2026-12-22): minimize downstream liability while retaining conventional open-source licensing. Apache-2.0 for new independently owned work; preserve existing grants and upstream terms. No LLC or IP transfer. No automatic relicensing.

The [policy inventory](../fleet/policy/licensing.toml) records confirmed or declared terms, not provenance clearance. The report-only `licensing` rule compares checkouts with it ([below](#the-licensing-rule)), and a report-only check compares [released artifacts](#the-released-artifact-check) with it. Unlisted projects require inventory, not automatic Apache licensing.

## Fleet audit target

The owner set two goals on 2026-12-27. Use Apache-2.0 for independently owned
software and eliminate third-party copyleft throughout the stack. Include
library and file-level copyleft such as LGPL and MPL. Audit the applications,
build and bootstrap tools, test references, mirrors, images, firmware and kernel.
Record where each dependency is used and which consumers depend on it.

**Audit only.** Report the largest blockers alongside the full inventory. Keep
existing checks and release obligations in force. This audit authorizes no
new rejection rule, license change, dependency removal or release action.
Separate original code from upstream code even in a fleet fork. For each
dependency record the exact version, revision or digest, the declared terms,
the selected terms if established and the supporting evidence. An alternative
like zstd's BSD option needs evidence of the choice. Retain every obligation
in a conjunction and record exceptions explicitly. Report unknown terms,
missing projects and incomplete dependency inventories separately.

The [policy inventory](../fleet/policy/licensing.toml) identifies several
obstacles to that goal.

- Check Play's shipped FFmpeg libraries against the exact corresponding source,
  build instructions and delivery path. Play and Manganese also vendor Symphonia
  under MPL-2.0.
- [OSTD](https://github.com/laputa-systems/asterinas/blob/9c4f3b373f50a6223c03491a3b8eca7e51e01da5/ostd/Cargo.toml#L8)
  inherits the [Asterinas workspace's MPL-2.0 license](https://github.com/laputa-systems/asterinas/blob/9c4f3b373f50a6223c03491a3b8eca7e51e01da5/Cargo.toml#L154).
  Replacing Linux with that stack
  alone would leave file-level copyleft. Include bctl's GPL/LGPL libkrunfw
  in the guest inventory.
- Check the [OpenSC4 imports](https://github.com/joshuarli/sc4/blob/d9ae06113c9ed8375775c048422f2d14f31cddb2/PROVENANCE.md)
  separately from original work. Confirm contributor rights for existing
  grants such as XSH's MIT license before proposing Apache-2.0.

## Release and review contract

- Verify copyright authority, employment and invention assignment obligations, contributor grants, and provenance of ports, vendored code, patches, fixtures, generated code, firmware, fonts and datasets. Hold affected grants/releases when unresolved.
- Keep standard license texts, upstream attribution, modified-file notices where required, and per-file terms. Reconcile manifests and README. Adopt SPDX and REUSE incrementally without stamping unknown ownership.
- For each distributed binary, image, package and mirror, inventory actual shipped components, including statically linked libraries. Verify license compatibility, notice delivery, corresponding source and any relinking obligations. Produce a reproducible artifact-level SPDX SBOM; a lockfile is not proof of artifact closure.
- No contractual support, security-update, compatibility, availability or fitness guarantees. Document destructive operations, unqualified platforms, security assumptions and proof scope. No safety certification claims; downstream users independently evaluate fitness. Notices must not change license terms or exclude nonwaivable liability.
- Employment/IP clearance particularly matters for Stats, Niceforge and Tinysentry. Do not treat owner approval as proof of third-party permission.

## Implementation sequence

1. Inventory all Tier 1 and Tier 2 repositories from catalog.toml, including private and mixed-license trees. Record actual paths, declared expressions, upstream pins and unresolved provenance. Review proposed license PRs and preserve existing grants.
2. Register a read-only licensing rule in xsh/repomod/rule.xsh using the existing Finding and tag contracts. Validate the policy schema and SPDX expressions, standard text presence, manifest conflicts and missing scope documentation. Missing/unreadable inputs are operational findings. No fixer for license grants. Unit tests: mixed license, missing text, invalid expression, nested exception, unknown project, unreadable file, existing upstream grant. Report only until baseline is reviewed.
3. Add release-specific inventory and notice/SBOM verification in the existing release-gate path; verify actual archive/OCI contents, not only repository metadata. Fail closed for unresolved distribution obligations once each producer is qualified. Test positive and negative controls for GPL/LGPL, permissive notices, static linking and source availability. Do not pretend automated checks settle legal compatibility. The [released-artifact check](#the-released-artifact-check) is the first slice: it reports, and no release workflow calls it yet. The [release bundle](#the-release-bundle) is the producer side.
4. Roll out verified rules to Tier 1, then Tier 2; track explicit exceptions with reason, owner and reassessment. No blanket relicensing, no new dependency stack or separate orchestration system.

Acceptance: every scoped repo has a disposition; every release has a component-level compliance record; no unknowns silently pass; existing license notices preserved. Record tests and remaining legal questions.

## Dashboard evidence

Open **Licenses** in `make deps` to see the largest recorded blockers and
the complete inventory for the selected repositories. The report joins
`fleet/policy/licensing.toml` to visible repositories and subtrees. A non-fork
root with other terms needs a grant check. Fork status alone cannot establish
ownership. Missing grants, unresolved dependencies and incomplete inventory
are separate gaps. Reach measures recorded consumers. It cannot establish
linkage, redistribution, severity or the effort to replace a component.

Each dependency instance retains its source identity. Only exact external
crates.io package versions can match `fleet/policy/cargo-licenses.json`.
Expand **Cargo.toml** to see the SHA-256 of the normalized manifest used for
the declaration. This digest covers the manifest alone. Other registries,
ecosystems, license-file-only manifests and absent declarations remain
unresolved until they have evidence. Consult the release check separately
for shipped content and actual selections.

For recognized SPDX expressions, `AND` keeps both obligations. `OR` and
Cargo's legacy slash prefer a permissive candidate, then a branch needing
review, then copyleft. Ties use lexical order. A candidate records no
selection. A GPL declaration with an exception retains both the flag and
the exception. Unsupported expressions remain unresolved.

Rendering reads only committed licensing inputs. To propose additional evidence
offline, supply an unpacked public crates.io source directory explicitly.

```sh
mkdir -p .work/tmp
fleet/xsh xsh/repomod/license_snapshot.xsh -- \
  "$HOME/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f" > .work/tmp/cargo-licenses.json
diff -u fleet/policy/cargo-licenses.json .work/tmp/cargo-licenses.json
```

Review the source and diff before replacing the tracked file. The importer
keeps existing evidence when a cache is partial, verifies package identity,
rejects conflicting manifests and sorts keys. Never redirect into its input.
Review any affected [preview digests](dependency-dashboard.md) with the change.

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

`--assets DIR` checks local files or OCI layouts before they are published. Findings are `info` unless the inventory entry sets `enforce_release_notices = true`; only kache's does. An asset that cannot be read, a blob that does not match its digest or a bad policy file is always an operational error. The exit status is 1 for any error. A finding that starts with "unknown" is something the check could not determine, and it fails under enforcement like the others.

It opens tar and zip archives, bare native files, and OCI image layouts with their layers applied in order, so a notice that a later layer deletes counts as missing. It reports:

- no licence or notice file in the artifact, naming any the release carries beside it;
- a licence of the root grant, or of an inventory scope whose files or component are in the artifact, with no standard text;
- a library or Rust crate found in a native file that no licence or notice file names. Libraries are found by strings they compile in (musl, the Rust standard library, OpenSSL, zlib, zstd, bzip2, mimalloc, Expat, ncurses, FFmpeg, BusyBox, Linux). Crates come from `cargo auditable` data if present, else from registry paths left in the binary;
- GPL, LGPL, AGPL or MPL evidence with neither a source offer file in the artifact nor a source archive in the release;
- an SPDX 2.3 or 3.0 JSON SBOM that does not parse, does not name the artifact's digest or members, or omits a component found in it; or that no SBOM ships. A package it lists that neither the contents nor a notice file names is a note, which never fails;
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

## The release bundle

`scripts/release-bundle` gives a released Rust binary the files it must travel with. For each `NAME=FILE` it writes `OUTPUT/NAME/`:

| File | Holds |
| --- | --- |
| `NAME` | the binary |
| `LICENSE`, `NOTICE`, … | the licence and notice files at the root of the released repository, byte for byte |
| `THIRD-PARTY-NOTICES.txt` | every component with its declared licence and the texts its own source carries; a text that several share is printed once |
| `NAME.spdx.json` | an SPDX 2.3 SBOM: the SHA-256 of the binary and of each file above, and every component with its version, purl, declared licence and locked checksum |

It runs after the build, in the same environment and with the same package, target and features, so it reads the crate sources that cargo has already unpacked. The same inputs give the same bytes. It never writes or infers a grant: it copies texts and records what authors declare, and `licenseConcluded` stays `NOASSERTION`.

### What counts as a component

- Crates: `cargo tree --edges normal,no-proc-macro` for the package, target and features, so build, development and macro crates are left out. The list belongs to the package; one of several binaries built from it may link fewer.
- The Rust standard library: its in-tree copyright section and licence texts from the toolchain, and the crates it links, resolved from the `rust-src` component. `--std-features` must repeat what `-Z build-std-features` was given.
- musl, for a Linux target: the version is read from the `libc.a` that `--libc` names. With the fleet's clang that is `clang -print-file-name=libc.a`, not `/usr/lib/libc.a`. The start files can come from the toolchain's own older musl; musl's licence lets them go without its notice, and they are not listed.
- LLVM libunwind, when the binary contains it. The binary does not record its version.
- C code that a crate bundles, from the policy below.
- On macOS, nothing for the system libraries: the binary loads them and the release does not ship them.

### What stops it

The exit status is 1, every problem is named and nothing is written when:

- a crate has no licence text, or none that is recognised for its declared licence;
- a crate has native code and the policy does not say what it is. In a crate from a registry that is any C, C++ or assembly file or a `links` key; in a local or git crate, a `links` key or a build dependency on `cc`, `cmake` or `nasm-rs`;
- one name and version comes from two sources, so its text is ambiguous;
- `libc.a` is not exactly one musl release that the policy lists.

[`fleet/policy/release-components.toml`](../fleet/policy/release-components.toml) holds the answers. Quote a component's own source; do not write a text for it.

```toml
[musl]
"1.2.6" = "notices/musl-1.2.6.txt"        # the COPYRIGHT file of that release

[crates.blake3]
own_native = true                         # any native code in it is its own, under its own licence

[crates.x-sys]
omit = [{ path = "x/COPYING", reason = "…" }]  # a text that does not apply; the reason is printed

[[crates.x-sys.bundles]]                  # a component whose source the crate carries
name = "x"
license = "MIT"
version_file = "x/x.h"                    # with `version`, a pattern whose first group is the version
version = 'X_VERSION "([0-9.]+)"'
texts = ["x/LICENSE"]                     # or quotes = [{ file, first, last }], a passage of a source file

[crates.y]
reviewed = { version = "1.2.0", reason = "…" }  # accepted without a recognised text, for this version only
```

A `reviewed` entry ships the crate with the reason in place of a text. It needs the owner's decision and does not settle the licence.

### Archives and bare binaries

An archive holds the whole bundle at its root, and the binary keeps its name there. Installers that extract that one member by name keep working.

A release that publishes bare binaries keeps their names and publishes the other bundle files beside each one. Bootstraps and `usr` download those binaries by exact name, and an added asset breaks none of them. A notice option in each tool was rejected: it would put about 250 KB in every binary, make the notices an input of the build they describe, and need a code change in every tool. Its cost is that a download of the binary alone leaves the notices behind, and the released-artifact check still reports `no-notice` for it, naming the files beside it. No bare producer has adopted this yet.

### Adopting it in a release workflow

1. In the build job, check out `laputa-systems/stuff` at a full commit SHA into `.work/release-notices` with the approved `actions/checkout`.
2. On the runner, run `sh .work/release-notices/scripts/release-bundle --fetch`. It downloads the pinned XSH, for which the build image needs neither curl nor a matching user.
3. After the build, in the same container, run `release-bundle` with the build's package, target and features, the released commit and its commit time (`git log -1 --format=%ct`). `release-bundle --help` lists the options.
4. Upload the output directory. Artifacts lose the executable bit, so restore it before packing, and pack every file of the bundle.
5. Run the [released-artifact check](#the-released-artifact-check) with `--assets` on the result.

kache and ish are the first producers. The generator covers `*-linux-musl` and `*-apple-darwin` binaries.

Run on 2026-12-23 against each producer's default branch for x86-64 Linux (play: arm64 macOS) with default features, it accepted ctrs-init, forge-tool and stuff-server unchanged. It stopped for the others:

| Producer | What it needs first |
| --- | --- |
| stuff, gdrive, stats, bctl | licence files in the published graviola, rustls-graviola and h12tiny crates; stuff also in xsh-codec, bctl in tinyland-remote; entries for signal-hook (stuff) and laputa-fastwebsockets-futures-lite (bctl) |
| ctrs, xsh | entries for the liblzma C code and `bzip2-1.0.6` in the licence list; ctrs also a licence file for xsh-codec; xsh also the graviola and h12tiny files and an entry for walkdir |
| img | entries for its codec libraries and linear-srgb; licence files for five crates |
| vault | licence files for age, age-core and io_tee |
| stats, gluon, play | a grant in the repository itself: none has a text covering its own crates. gluon and play also need entries for signal-hook, and play for rav1d |

crabc's C library and Zig, Python and Node producers are not single Cargo binaries, and this generator does not serve them.

### Before enforcement

kache is enforced since [its first release from the new workflow](https://github.com/joshuarli/kache/releases/tag/release-394de0461aa7b493bc7d77caf8fff823639a9190): the check reports nothing on its four Linux and two macOS archives. Do not set `enforce_release_notices` for ish until:

1. it has published a release from the new workflow, including the macOS archive;
2. the released-artifact check reports no error on that release with the setting enabled.

### Owner decisions (2026-12-23)

- **zstd:** its BSD licence text alone is enough. The bundle leaves out the GPL-2.0 text that zstd also offers.
- **SQLite:** quoting its public-domain statement is enough.
- **Copyright lines:** the licence and notice files of each project are enough. The bundle does not collect copyright lines from individual source files.
- **Installing:** the shared tools image keeps the notices of the tools in it. An install by `usr` drops them.

The generator and the check already follow the first three. For the fourth, the Buildlib release that `docker/owned-tools/` pins keeps the notices of kache and kache-engine under `/opt/laputa/kache/share/licenses/`. The published image has none until its kache pin moves to a release that ships them and the image is published again.

Which licences stats, gluon and play get is still open.

### What the bundle does not do

- It checks that texts are present, not that licences are compatible.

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
| tinyland | [#45](https://github.com/laputa-systems/tinyland/pull/45), compositor; [#53](https://github.com/laputa-systems/tinyland/pull/53), launcher, status bar and `alsa-io` (owner, 2026-12-23); preserve seatd MIT |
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
