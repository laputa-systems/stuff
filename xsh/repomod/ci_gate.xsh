##! Report observed CI regressions and reject unqualified baseline changes.
use ci

let report = ci.snapshot_gate(fp"{args[0]}", p"fleet/ci/v1/baseline.json", p"fleet/ci/v1/index.json")?
io.write_stdout(report.stdout)
io.write_stderr(report.stderr)
exit report.status
