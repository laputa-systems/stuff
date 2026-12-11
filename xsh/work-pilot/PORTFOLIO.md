# Work portfolio pilot

`views.json` defines reusable named presets. A preset has an `id`, one of
`ready`, `blocked`, or `campaign` as its `kind`, and optional exact `repo`
and `campaign` filters. Pass `--definitions PATH` to read another local
`work-view-definitions/1` file. An explicit repository filter requires a
snapshot for that repository.

The ready and blocked views return the reader's ticket rows, including status,
reason codes, and affected refs. The blocked view includes `not-eligible`
rows. The campaign view counts observed ticket readiness and lifecycle by
repository and campaign ID. V1 carries neither campaign disposition nor
accepted completion, so `disposition` and `accepted_count` are null. A paused
ticket's reason remains visible in the blocked view. A campaign with zero
observed tickets has no row.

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
`dispatch_authorized: false`. V1 stamps only the primary snapshot, so an
external prerequisite in a ready row may have been resolved against different
bytes than the dependency snapshot in the manifest.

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

Run `xsht test xsh/work-pilot/portfolio_test.xsh` and
`xsht test xsh/work-pilot/projection_test.xsh` with the usr-pinned XSHT.
Stuff's exact CI runtime qualification remains pending.
