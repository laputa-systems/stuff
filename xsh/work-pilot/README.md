# Work snapshot projection pilot

See the [portfolio pilot](PORTFOLIO.md) for curated views and a query packet
example using this same projection.

Run from the Stuff repository root with the pinned pilot tools on `PATH`.

```sh
xsh xsh/work-pilot/cli.xsh xsh/work-pilot/fixtures/manifest.json
xsht check xsh/work-pilot/
xsht fmt --check xsh/work-pilot/
xsht lint xsh/work-pilot/
xsht test xsh/work-pilot/projection_test.xsh
```

The manifest declares the complete set of projects for this run. Each entry names
a repository, the expected source revision, and a regular sibling JSON file.
The report checks freshness by exact revision equality. Use the
[shared snapshot contract](../../docs/work-tracking.md#pilot-contract-local-reader-and-fleet-consumer)
for the shape of each project snapshot. The fixtures represent reader output for
two illustrative projects.

The CLI emits one `work-projection-pilot/1` JSON report for either input version.
Packets are query results for inspection. `ready` and `blocked`
are ordered by repository and ticket ID. `blocked` includes reader rows marked
`not-eligible` and keeps their original readiness status and reason objects.
`projects` lists the usable revisions. A complete report emits one packet per
ready ticket, containing the revision and original ticket row.
[`worker-packet.json`](fixtures/worker-packet.json) is the single packet for the
matched fixtures. It carries the scope and named gate IDs for a worker to inspect.

Exit 0 means every declared project was read and validated. Exit 1 means incomplete
project coverage. `errors` identifies each unusable project and the stable input
error code. Exit 2 means the manifest is unusable, including an empty declaration
list. Incomplete reports show the rows available for inspection and emit zero
packets. Repeated project declarations are rejected as a group, independent of
their order.

The focused Linux checks use usr `0d0ee1e9117a619c812ffbb10a556daf56d9739b`
and its XSH release revision `5cafd2c0ba162a51e526c248c71a4af969303784`.
Stuff CI pins `e60163ca5089894c8401657dc70e9d30424f1e51`; qualification on that
runtime is pending. The pilot has a standalone entry point alongside fleet v1.

## Replay the usr reader's snapshot

Use the usr checkout at `0d97ca9eef521208d5e2a9eba1a75391faea5042` and the
verified XSH release named above. Run from the Stuff root with `USR_CHECKOUT`
and `WORK_XSH` set to absolute paths. The manifest comes from usr's project
record. Stuff reads the emitter's stdout file directly.

```sh
set -eu
scratch=$(mktemp -d)
(
    cd "$USR_CHECKOUT" &&
    WORK_XSH="$WORK_XSH" tools/work/work snapshot tools/work/fixtures
) > "$scratch/snapshot.json"
python3 - "$USR_CHECKOUT/tools/work/fixtures/project.json" "$scratch/manifest.json" <<'PY'
import json
import sys
from pathlib import Path

project = json.loads(Path(sys.argv[1]).read_bytes())
entry = {"repo": project["repo"], "revision": project["revision"], "file": "snapshot.json"}
Path(sys.argv[2]).write_text(json.dumps({"projects": [entry]}) + "\n")
PY
XSH_PREPARED_CACHE=off "$WORK_XSH" xsh/work-pilot/cli.xsh "$scratch/manifest.json"
(
    cd "$USR_CHECKOUT" &&
    WORK_XSH="$WORK_XSH" tools/work/work show WRK-7 tools/work/fixtures
)
```

The complete report has ready refs `WRK-1` and `WRK-7` and preserves the
reader's reasons and affected refs for the remaining rows. `work show WRK-7`
shows the `linux-fixture` gate and the accepted prerequisite `WRK-6`. Follow
that ref with `work show WRK-6` for its historical passing evidence. To check
incomplete coverage, change only the manifest revision or remove the scratch
snapshot before running the Stuff command again. Either case exits 1 with zero
packets. These commands use local fixture files and write the replay inputs
inside the scratch directory.
