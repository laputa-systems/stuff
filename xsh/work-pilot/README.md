# Work snapshot projection pilot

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

The CLI emits one `work-projection-pilot/1` JSON report. `ready` and `blocked`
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
Stuff CI pins `30a551d1192466e874a650caff8c5e89e2f07189`. Compatibility with
that runtime and a replay of the usr reader's emitted packet are integration
checks. The pilot has a standalone entry point alongside fleet v1.
