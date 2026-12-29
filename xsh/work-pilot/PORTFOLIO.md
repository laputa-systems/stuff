# Work portfolio pilot

`views.json` defines reusable named presets. A preset has an `id`, one of
`triage`, `ready`, `blocked`, or `campaign` as its `kind`, and optional exact `repo`
and `campaign` filters. Pass `--definitions PATH` to read another local
`work-view-definitions/1` file. An explicit repository filter requires a
snapshot for that repository.

The ready and blocked views return the reader's ticket rows, including status,
reason codes, and affected refs. The blocked view includes `not-eligible`
rows. Triage lists the v2 rows with the reader's `untriaged` reason. A report
with only v1 input retains its original view keys. Ready and Blocked retain
standalone rows, including explicit nulls. The campaign view counts observed
tickets with a named campaign by repository and campaign ID. The envelope
carries neither campaign disposition nor accepted completion, so
`disposition` and `accepted_count` are null. A paused ticket's reason remains
visible in the blocked view. A campaign with zero observed tickets has no row.

Exit 0 means the declared snapshots were verified against the manifest.
Exit 1 means incomplete coverage. Exit 2 means invalid input or an invalid
query view. In both error cases the report has `views: null`, a structured
`errors` list, and no query packet.

## Inspect one result

Use the [locked XSH and actual usr snapshot replay](README.md#replay-the-usr-readers-snapshot)
to create `$scratch/manifest.json`. In the Stuff checkout, select the first
ticket by repository and ticket ID from the named ready view.

```sh
XSH_PREPARED_CACHE=off "$WORK_XSH" xsh/work-pilot/portfolio_cli.xsh \
    "$scratch/manifest.json" --query-packet ready > "$scratch/portfolio.json"
ticket=$(jq -er '.query_packet.ticket.ref | select(.repo == "fixture/usr") | .id' \
    "$scratch/portfolio.json")
(
    cd "$USR_CHECKOUT" &&
    WORK_XSH="$WORK_XSH" tools/work/work show "$ticket" tools/work/fixtures
)
```

The mixed fixture selects `WRK-1`. `work show` supplies scope, gate definitions,
prerequisites, and any cited evidence. Its evidence list is empty for this
open ticket. To inspect historical evidence, follow the accepted `WRK-6`
prerequisite shown by `work show WRK-7`.

The selected packet is for inspection. Every report sets
`dispatch_authorized: false`. Both snapshot versions stamp only the primary project, so an
external prerequisite in a ready row may have been resolved against different
bytes than the dependency snapshot in the manifest.

The Git-backed `replay_cli.xsh` resolves all selected repositories together and
binds packets to their exact commits, catalog bytes, snapshots and reader. It
emits a dependent query packet only when every transitive prerequisite has an
independently locked acceptance. The current lock covers Stuff STUF-292; an
unregistered or altered receipt suppresses dependent packets. Readiness and
blocker reasons still come from the usr resolver. A prior report must reproduce
exactly against the current clean checkouts. These packets grant no dispatch or
acceptance authority. Raw snapshot inspection remains available above.

## Replay compact snapshots

Use the same verified XSH release as in the [v1 replay](README.md#replay-the-usr-readers-snapshot).
Run from the Stuff root. The checked-in input is an inert wire fixture. To
replay a pinned usr v2 emitter, capture its stdout in a file and set
`COMPACT_SNAPSHOT` to that file. Only the manifest is generated from the
envelope. The snapshot itself is copied byte for byte.

```sh
set -eu
source_snapshot=${COMPACT_SNAPSHOT:-xsh/work-pilot/fixtures/compact/snapshot.json}
scratch=$(mktemp -d)
cp "$source_snapshot" "$scratch/snapshot.json"
cmp "$source_snapshot" "$scratch/snapshot.json"
jq -c '{projects:[{repo, revision, file:"snapshot.json"}]}' \
    "$scratch/snapshot.json" > "$scratch/manifest.json"
XSH_PREPARED_CACHE=off "$WORK_XSH" xsh/work-pilot/portfolio_cli.xsh \
    "$scratch/manifest.json" --query-packet ready
```

The inert fixture puts title-only `CP-1` in Triage and selects standalone
`CP-2` for inspection. `transport` is the only named campaign. The generated
manifest above is for wire replay. An independent expected revision is needed
to check freshness against an external expectation. Changing the manifest
revision or removing the scratch snapshot makes the command exit 1 with
no views or packet.

### Cross-repository v2 evidence

The [usr producer recipe](https://github.com/joshuarli/usr/blob/861ae6b7ecca226b0763070b88682b7322a8670d/tools/work/compact/README.md#replay)
and the corrected shadow regenerated both raw snapshots on Linux using
XSH `5cafd2c0`. The Stuff consumer at `da11afaa947877cc5f70aa65c734ef54c1f35d1f`
read that stdout unchanged. Both raw snapshots matched the producer's
committed bytes. Two independent offline runs also produced identical Stuff
reports.

| Snapshot | Expected revision from the source pin | Ready and Triage results | Report / query packet bytes |
| --- | --- | --- | ---: |
| Standalone | `306751c454af5f2898e980921de7a5a0f657aff8` | `WRK-1` ready with null campaign and priority. “A title is enough” in Triage. | 1,612 / 313 |
| Corrected XSH shadow | `f4656e8e74c97c3d517bb743f34314e5a8d1ee91` | Five ready tickets in `xsh-structural-performance`, with an empty Triage view. | 2,954 / 410 |

For this gate, use the table's expected revisions in the manifests rather
than copying them from the emitted envelopes. A wrong revision or a missing
snapshot exited 1 with no views or packet for each input. Both successful
reports kept dispatch unauthorized. Byte counts include the trailing newline,
with the packet measured as compact JSON. Getting scope required one report
file and no follow-up reads of pilot inputs. Stuff's exact CI runtime
`30a551d1` remains unverified.

## Replay the prepared-cache shadow

Run the [usr shadow recipe](https://github.com/joshuarli/usr/blob/250509a03c952c6541e16e5031810f09ae3b7ec8/tools/work/shadow/README.md#replay)
in a new scratch directory with its pinned reader and source inputs. Exit 1
from that driver is the expected cutover hold. Feed its two manifests directly
to the portfolio pilot. `SHADOW_OUTPUT` is the replay driver's output directory.

```sh
for arm in proposed corrected; do
    XSH_PREPARED_CACHE=off "$WORK_XSH" xsh/work-pilot/portfolio_cli.xsh \
        "$SHADOW_OUTPUT/$arm/manifest.json" --query-packet ready
done
```

The proposed arm shows five dependency blockers and no query packet. The
corrected arm shows five ready tickets and selects `XSH-233` for inspection.
The shadow's ownership reservations and shipping gates remain with the
owning campaign.

Run `xsht test xsh/work-pilot/compact_test.xsh`,
`xsht test xsh/work-pilot/portfolio_test.xsh`, and
`xsht test xsh/work-pilot/projection_test.xsh` with the usr-pinned XSHT.
Stuff's exact CI runtime qualification remains pending.

See [Linux CI verification](CI.md) for the focused verification entry point and
the proposed reuse of the existing lint job's XSH build.
