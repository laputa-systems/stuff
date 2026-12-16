#!/usr/bin/env xsh
##! Stage an Orange application descriptor and bundle.

use orange_config
use stage_orange_runtime

proc entry(arguments: List[Str]) {
  guard let destination = arguments.get(0) else {
    fail "usage: node scripts/stage-orange.mjs APP RELEASE"
  }
  guard let release = arguments.get(1) else {
    fail "usage: node scripts/stage-orange.mjs APP RELEASE"
  }
  if destination == "" or release == "" {
    fail "usage: node scripts/stage-orange.mjs APP RELEASE"
  }

  let root = orange_config.worker_root()?
  let worker_directory = orange_config.default_worker_directory(root)
  stage_orange_runtime.stage(root, fp"{destination}", release, worker_directory)
}

match entry(args) {
  Ok(_) => {},
  Err(error) => {
    eprint f"Error: {error.message}"
    exit 1
  }
}
