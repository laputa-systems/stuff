#!/usr/bin/env xsh
##! Stage an Orange application descriptor and bundle.

use orange_config
use stage_orange_runtime

proc entry(arguments: List[Str]) {
  guard let destination = arguments.get(0) else {
    fail "usage: xsh scripts/stage-orange.xsh APP RELEASE"
  }
  guard let release = arguments.get(1) else {
    fail "usage: xsh scripts/stage-orange.xsh APP RELEASE"
  }
  if destination == "" or release == "" {
    fail "usage: xsh scripts/stage-orange.xsh APP RELEASE"
  }

  let root = orange_config.worker_root()?
  let directory = arguments.get(2) ?? orange_config.default_worker_directory(root).display()
  let worker_directory = fp"{directory}"
  let _ = stage_orange_runtime.stage(root, fp"{destination}", release, worker_directory)?
  Ok()
}

match entry(args) {
  Ok(_) => {},
  Err(error) => {
    eprint f"Error: {error.message}"
    exit 1
  }
}
