# Linux CI verification

The existing Stuff `lint` job on `ubuntu-26.04-arm` checks out XSH
`e60163ca5089894c8401657dc70e9d30424f1e51`, then runs
`cargo build --release --locked -p xsh -p xsht --bin xsh --bin xsht` without
a target override. [The earlier successful main job, built at XSH `30a551d1`,](https://github.com/laputa-systems/stuff/actions/runs/48865312245/job/150266874619)
completed the build and XSH fleet conformance on that runner; the new pin is qualified by its own CI run. Its artifacts
list is empty. Use its native Linux ARM64 release binaries in the same job.

## Exact-pin verification

These steps follow **Build pinned XSH and XSHT** in the `lint` job. The usr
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
the absence of dispatch authority. The
[main run at `d0674912`](https://github.com/laputa-systems/stuff/actions/runs/48872979425/job/150294126427#step:11:1)
passed this replay on Stuff's exact ARM64 pin.

## Acceptance receipt

On a successful Stuff `main` push, the existing job retains one
`work-pilot-acceptance/1` JSON file for 30 days. Its artifact name includes the
run ID and attempt. The receipt binds the checkout and workflow revision, clean declared scope,
gate, pinned runtime and usr fixture inputs, executable
digests, and SHA-256 of both verified reports. The outer `sha256` hashes the
compact, sorted-key JSON payload as UTF-8, with no trailing newline.

The offline `acceptance.check` seam validates the payload and an expected
source, run ID and attempt. A future trusted reader must first authenticate
the repo, workflow and selected successful job step, cross-check the inputs,
and verify the downloaded artifact bytes against GitHub's artifact digest.
Missing, expired or stale artifacts leave evidence unverified. The digest
can bind a receipt at acceptance while the artifact is retained. Expiry
removes that verification path. Compact acceptance still requires a real
trusted run to upload the receipt and an independent reader to verify it.

Run the disposable receipt controls with
`xsht test xsh/work-pilot/acceptance_test.xsh`.

## Local proof

On Linux x86-64, run the same regressions with the byte-verified
`5cafd2c0ba162a51e526c248c71a4af969303784` XSH and XSHT release and the same
usr checkout. This mode is a standalone proof.

```sh
sh xsh/work-pilot/verify_linux.sh --usr-proof "$USR_BIN_DIR" "$USR_CHECKOUT"
```

The Linux x86-64 proof passed all 14 focused tests and both raw replays
with network calls blocked. Exact-pin mode rejected this x86-64 host.
