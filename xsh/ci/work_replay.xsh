##! Require a deterministic work report and refuse tampering without emitting a packet.

cli main() {
  tempdir root {
    let file = root / "work.json"
    let report = run.text sh fleet/fleet work
    file.write(report)
    let replay = run.text sh fleet/fleet work --verify $file
    fail "work replay changed" unless replay == report
    file.write(report + "\n")
    let invalid = run.capture --text sh fleet/fleet work --verify $file
    fail "changed work report was accepted" when invalid.status.ok or !invalid.stdout.is_empty()
  }
}
