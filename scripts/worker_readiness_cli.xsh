##! CLI entry point for Worker readiness verification.
use lifecycle
use worker_readiness

if !args.is_empty() { io.write_stderr("usage: worker_readiness_cli.xsh\n"); exit 2 }
unix.signal_setup(["INT", "TERM"])
let root = fs.cwd()?.resolve()?
let result = worker_readiness.verify(root, capture_interrupts: true)
let signals = unix.take_signals()?
if !signals.is_empty() {
  io.write_stderr("buildlib: interrupted; stopping checks\n")
  lifecycle.finish_interrupt(signals)
}
if let Err(problem) = result { io.write_stderr(f"{problem.message}\n"); exit 1 }
