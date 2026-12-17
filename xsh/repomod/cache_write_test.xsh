##! Cache policy behavior.

use cache_write
use finding

pure check(source: Str) -> List[finding.Finding] {
  cache_write.check("owner/repo", ".github/workflows/ci.yml", source)
}

test cache_matching {
  let source = "jobs:\n  build:\n    steps:\n      - with:\n          cache-from: type=gha,scope=app\n          cache-to: type=gha,mode=max,scope=app\n      - uses: actions/cache/restore@v4\n      - uses: actions/cache/save@v4\n"
  assert check(source).is_empty()
}

test unmatched_reads_are_job_local {
  let source = "jobs:\n  read:\n    steps:\n      - with:\n          cache-from: type=gha,scope=app\n      - uses: actions/cache/restore@v4\n  write:\n    steps:\n      - with:\n          cache-to: type=gha,scope=app\n      - uses: actions/cache/save@v4\n"
  let results = check(source)
  assert results.len() == 2
  assert results[0].message == "job 'read' reads buildx cache type=gha,scope=app without a matching cache-to"
  assert results[1].severity == "warning"
}

test command_flags {
  let source = "jobs:\n  build:\n    steps:\n      - run: docker buildx build --cache-from type=gha,scope=app --cache-to type=gha,mode=max,scope=app .\n"
  assert check(source).is_empty()
  let missing = "jobs:\n  build:\n    steps:\n      - run: docker buildx build --cache-from=type=gha,scope=app .\n"
  assert check(missing).len() == 1
}

test backend_identity {
  for pair in [
    ["type=gha", "type=gha,mode=max"],
    ["type=registry,ref=owner/app:cache", "type=registry,mode=max,ref=owner/app:cache"],
    ["type=local,src=/tmp/cache", "type=local,mode=max,dest=/tmp/cache"],
  ] {
    let from = pair[0]
    let to = pair[1]
    let source = f"jobs:\n  build:\n    steps:\n      - with:\n          cache-from: {from}\n          cache-to: {to}\n"
    assert check(source).is_empty()
  }
}

test distinct_scope_and_ordinary_steps {
  let source = "jobs:\n  build:\n    steps:\n      - uses: actions/checkout@pin\n      - run: cargo test\n      - with:\n          cache-from: type=gha,scope=app\n          cache-to: type=gha,mode=max,scope=other\n"
  let results = check(source)
  assert results.len() == 1
  assert results[0].message == "job 'build' reads buildx cache type=gha,scope=app without a matching cache-to"
}

test quoted_command_read {
  let source = "jobs:\n  build:\n    steps:\n      - run: docker buildx build --cache-from \"type=gha,scope=app\" .\n"
  let results = check(source)
  assert results.len() == 1
  assert results[0].message == "job 'build' reads buildx cache type=gha,scope=app without a matching cache-to"
}

test merged_step_inputs {
  let source = "defaults: &cache\n  cache-from: type=gha,scope=app\n  cache-to: type=gha,scope=app\njobs:\n  build:\n    steps:\n      - with:\n          <<: *cache\n"
  assert check(source).is_empty()
  let missing = "defaults: &cache\n  cache-from: type=gha,scope=app\njobs:\n  build:\n    steps:\n      - with:\n          <<: *cache\n"
  assert check(missing).len() == 1
}

test scalar_types_and_job_order {
  let source = "jobs:\n  z:\n    steps:\n      - with:\n          cache-from: 123\n      - with:\n          cache-from: !!str 123\n  a:\n    steps:\n      - uses: actions/cache/restore@v4\n"
  let results = check(source)
  assert results.len() == 2
  assert results[0].message == "job 'z' reads buildx cache 123 without a matching cache-to"
  assert results[1].message == "job 'a' runs actions/cache/restore without actions/cache/save in the same job"
}

test malformed_workflow_is_operational {
  let rows = check("jobs: [")
  assert rows.len() == 1
  assert rows[0].kind == "operational"
  assert rows[0].message.starts_with("cannot parse workflow YAML:")
  assert check("jobs:\n  test:\n    steps:\n      - uses: actions/checkout@pin\n      - run: cargo test\n").is_empty()
}
