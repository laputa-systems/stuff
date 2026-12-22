# Fleet licensing and distribution

Owner-approved direction (2026-12-22): minimize downstream liability while retaining conventional open-source licensing. Apache-2.0 for new independently owned work; preserve existing grants and upstream terms. No LLC or IP transfer. No automatic relicensing.

The [policy inventory](../fleet/policy/licensing.toml) records confirmed or declared terms, not provenance clearance. It is not yet consumed by Repomod. Unlisted projects require inventory, not automatic Apache licensing.

## Release and review contract

- Verify copyright authority, employment and invention assignment obligations, contributor grants, and provenance of ports, vendored code, patches, fixtures, generated code, firmware, fonts and datasets. Hold affected grants/releases when unresolved.
- Keep standard license texts, upstream attribution, modified-file notices where required, and per-file terms. Reconcile manifests and README. Adopt SPDX and REUSE incrementally without stamping unknown ownership.
- For each distributed binary, image, package and mirror, inventory actual shipped components, including statically linked libraries. Verify license compatibility, notice delivery, corresponding source and any relinking obligations. Produce a reproducible artifact-level SPDX SBOM; a lockfile is not proof of artifact closure.
- No contractual support, security-update, compatibility, availability or fitness guarantees. Document destructive operations, unqualified platforms, security assumptions and proof scope. No safety certification claims; downstream users independently evaluate fitness. Notices must not change license terms or exclude nonwaivable liability.
- Employment/IP clearance particularly matters for Stats, Niceforge and Tinysentry. Do not treat owner approval as proof of third-party permission.

## Implementation sequence

1. Inventory all Tier 1 and Tier 2 repositories from catalog.toml, including private and mixed-license trees. Record actual paths, declared expressions, upstream pins and unresolved provenance. Review proposed license PRs and preserve existing grants.
2. Register a read-only licensing rule in xsh/repomod/rule.xsh using the existing Finding and tag contracts. Validate the policy schema and SPDX expressions, standard text presence, manifest conflicts and missing scope documentation. Missing/unreadable inputs are operational findings. No fixer for license grants. Unit tests: mixed license, missing text, invalid expression, nested exception, unknown project, unreadable file, existing upstream grant. Report only until baseline is reviewed.
3. Add release-specific inventory and notice/SBOM verification in the existing release-gate path; verify actual archive/OCI contents, not only repository metadata. Fail closed for unresolved distribution obligations once each producer is qualified. Test positive and negative controls for GPL/LGPL, permissive notices, static linking and source availability. Do not pretend automated checks settle legal compatibility.
4. Roll out verified rules to Tier 1, then Tier 2; track explicit exceptions with reason, owner and reassessment. No blanket relicensing, no new dependency stack or separate orchestration system.

Acceptance: every scoped repo has a disposition; every release has a component-level compliance record; no unknowns silently pass; existing license notices preserved. Record tests and remaining legal questions.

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
