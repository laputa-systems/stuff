#!/usr/bin/env xsh
##! Build the Worker bundle and generated configuration.

use build_runtime
use orange_config

proc entry(arguments: List[Str]) {
  let root = orange_config.worker_root()?
  let worker_directory = build_runtime.worker_directory_argument(root, arguments)?
  build_runtime.build(root, worker_directory)
}

match entry(args) {
  Ok(_) => {},
  Err(error) => {
    eprint f"Error: {error.message}"
    exit 1
  }
}
