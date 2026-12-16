#!/usr/bin/env xsh
##! Generate an Orange descriptor for a release label.

use orange_config

proc entry(arguments: List[Str]) {
  guard let destination = arguments.get(0) else {
    fail "usage: node scripts/orange.mjs OUTPUT RELEASE"
  }
  if destination == "" {
    fail "usage: node scripts/orange.mjs OUTPUT RELEASE"
  }
  let release = arguments.get(1) ?? ""
  let root = orange_config.worker_root()?
  let path_to_write = path.absolute(fp"{destination}")?
  let worker_directory = orange_config.default_worker_directory(root)
  let _ = orange_config.generate(root, path_to_write, release, worker_directory)?
  Ok()
}

match entry(args) {
  Ok(_) => {},
  Err(error) => {
    eprint f"Error: {error.message}"
    exit 1
  }
}
