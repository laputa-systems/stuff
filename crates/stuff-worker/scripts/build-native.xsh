#!/usr/bin/env xsh
##! Build the native Worker application and optionally run its suites.

use native_runtime
use orange_config

proc entry(arguments: List[Str]) -> Result[Int, Error] {
  let root = orange_config.worker_root()?
  native_runtime.build_native(root, arguments)
}

match entry(args) {
  Ok(code) => exit code when code != 0,
  Err(error) => {
    eprint f"Error: {error.message}"
    exit 1
  }
}
