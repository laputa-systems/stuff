##! Cache policy behavior.

use cache_write
use finding

pure check(source: Str) -> List[finding.Finding] {
  cache_write.check("owner/repo", ".github/workflows/ci.yml", source)
}

test cache_matching {
  let source = "jobs:\n  build:\n    steps:\n      - with:\n          cache-from: type=gha,scope=app\n          cache-to: type=gha,mode=max,scope=app\n      - uses: actions/cache/restore@v4\n      - uses: actions/cache/save@v4\n"
  assert check(source).len() == 0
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
  assert check(source).len() == 0
  let missing = "jobs:\n  build:\n    steps:\n      - run: docker buildx build --cache-from=type=gha,scope=app .\n"
  assert check(missing).len() == 1
}
