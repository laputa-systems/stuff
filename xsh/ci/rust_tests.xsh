##! Build the workspace tests online or run them under the caller's network boundary.

cli main(build = false) {
  let runner = env.get_or("FREIGHT", "")?
  if runner.is_empty() {
    if build { run cargo build --locked --workspace --tests } else { run cargo test --locked --workspace }
    exit 0
  }
  let wrapper = env.get_or("RUSTC_WRAPPER", "")?
  let flags = if wrapper.is_empty() { [] } else { ["--wrapper", wrapper] }
  let args = ["test", "--workspace", "--no-fail-fast", "--memory-mib", "8192", "--job-memory-mib", "2048", @flags]
  env ({CARGO_INCREMENTAL: "0"}) {
    if build {
      run $runner @args --no-run
    } else {
      run $runner @args
      run $runner @args --doc
    }
  }
}
