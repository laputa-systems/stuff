# Linux CI verification

The Stuff `lint` job on `ubuntu-26.04-arm` downloads the Linux ARM64 archive
from the XSH release in [the runtime manifest](../../fleet/xsh-runtime.toml) and checks it
against the pinned digest from the release's `SHA256SUMS` before extraction.

## Exact-pin verification

These steps follow **Install pinned XSH release** in the `lint` job. The usr
checkout supplies two pinned JSON fixtures. The verifier uses the extracted
release binaries and makes no network calls of its own.

```yaml
- uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
  with:
    repository: joshuarli/usr
    ref: 861ae6b7ecca226b0763070b88682b7322a8670d
    path: .work/work-pilot-usr
    persist-credentials: false
- name: Verify the read-only work pilot
  run: sh xsh/work-pilot/verify_linux.sh --ci .work/xsh-release .work/work-pilot-usr
```

The verifier checks runner and workflow identity, native ELF machine, and
the individual pinned SHA-256 digests of the XSH and XSHT release binaries.
It records both binary digests for the acceptance receipt.

The verifier checks the usr pin and raw fixture digests, then runs a focused
type check, lints the full fleet and Worker module graph for unused exports,
and runs the three pilot test suites. It also runs the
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

The offline `acceptance.check` seam validates the payload against an expected
source, run ID, attempt and independently verified locked inputs. The
`check_acceptance.xsh` CLI reads those values from a separate JSON object with
`run` and `inputs`; it does not authenticate them itself. A trusted reader must first authenticate
the repo, workflow and selected successful job step, cross-check the inputs,
and verify the downloaded artifact bytes against GitHub's artifact digest.
Missing, expired or stale artifacts leave evidence unverified. The digest
can bind a receipt at acceptance while the artifact is retained. Expiry
removes that verification path. The real artifact replay and its limits are
recorded in [work tracking](../../docs/work-tracking.md#everyday-workflow-proof).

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
