##! Exercise shared fleet, Worker and reservation contracts on the installed CI pin.

cli main() {
  let runtime = process.which("xsh")?
  let checkout = fp"{e"FLEET_WORK_READER_CHECKOUT"?}"
  fail "missing pinned decision reader checkout" unless (checkout / ".git").exists()
  let _ = run.text todo --help
  run xsht check xsh/ crates/stuff-worker/scripts/
  run xsht test --exact-id xsh/fleet/claims_test.xsh::typed_migration_preserves_mirror_and_claim
  run xsht test crates/stuff-worker/scripts/worker_test.xsh
  run sh xsh/cloud-preflight/smoke.sh $runtime
}
