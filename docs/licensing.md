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
