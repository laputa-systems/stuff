# Linux CI verification

The existing Stuff `lint` job on `ubuntu-26.04-arm` checks out XSH
`30a551d1192466e874a650caff8c5e89e2f07189`, then runs
`cargo build --release --locked -p xsh -p xsht --bin xsh --bin xsht` without
a target override. [The successful main job](https://github.com/laputa-systems/stuff/actions/runs/48865312245/job/150266874619)
completed the build and XSH fleet conformance on that runner. Its artifacts
list is empty. Use its native Linux ARM64 release binaries in the same job.

## Proposed wiring

Place these steps immediately after the existing **Build pinned XSH and XSHT**
step in the `lint` job. Keep the existing fleet conformance step. The usr
checkout supplies two pinned JSON fixtures only. The verification uses the
binaries already built in the job and makes no network calls of its own.

```yaml
- uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
  with:
    repository: joshuarli/usr
    ref: 861ae6b7ecca226b0763070b88682b7322a8670d
    path: .work/work-pilot-usr
    persist-credentials: false
- name: Verify the read-only work pilot
  run: sh xsh/work-pilot/verify_linux.sh --ci .work/xsh-source .work/work-pilot-usr
```

The verifier checks the runner and workflow identity, exact clean XSH
checkout, native ELF machine and expected release paths. It logs both binary
SHA-256 digests. Provenance comes from the trusted build step immediately
before verification. A checkout SHA alone does not authenticate a binary
copied from elsewhere. Separate-job reuse would need both retained executable
bytes with verified digests, the source revision, the Rust toolchain and
target, and the producing job and locked release command.

The verifier checks the usr pin and raw fixture digests, then runs focused
XSH check, format, lint, and the three pilot test suites. It also runs the
portfolio CLI twice on each raw v2 snapshot with independently pinned
revisions and checks the byte-stable reports, stale and missing inputs, and
the absence of dispatch authority. The wiring is a review option. It has not
run this replay on Stuff's exact ARM64 pin.

## Local proof

On Linux x86-64, run the same regressions with the byte-verified
`5cafd2c0ba162a51e526c248c71a4af969303784` XSH and XSHT release and the same
usr checkout. This mode is a standalone proof.

```sh
sh xsh/work-pilot/verify_linux.sh --usr-proof "$USR_BIN_DIR" "$USR_CHECKOUT"
```

The Linux x86-64 proof passed all 14 focused tests and both raw replays
with network calls blocked. Exact-pin mode rejected this x86-64 host.
