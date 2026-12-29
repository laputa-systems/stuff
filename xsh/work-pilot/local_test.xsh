use local_gate

const repository = {full_name: "laputa-systems/stuff"}
const attempt = {
  id: 52553540257, run_attempt: 1, workflow_id: 415424397, path: ".github/workflows/lint.yml",
  event: "push", head_branch: "main", head_sha: local_gate.source, status: "completed",
  conclusion: "success", repository, head_repository: repository,
}
const step = {
  number: 12, name: "Replay the owner inbox against the committed Stuff records",
  status: "completed", conclusion: "success",
}
const job = {
  id: 162601850227, run_id: 52553540257, run_attempt: 1, head_sha: local_gate.source,
  name: "lint", status: "completed", conclusion: "success", labels: ["ubuntu-26.04-arm"], steps: [step],
}

test require_the_reviewed_push_and_exact_linux_replay {
  assert local_gate.check(attempt, job) is Ok(_)
  assert local_gate.check({...attempt, head_repository: {full_name: "other/stuff"}}, job) is Err(_)
  assert local_gate.check({...attempt, workflow_id: 1}, job) is Err(_)
  assert local_gate.check({...attempt, event: "pull_request"}, job) is Err(_)
  assert local_gate.check({...attempt, run_attempt: 2}, {...job, run_attempt: 2}) is Err(_)
  assert local_gate.check({...attempt, head_sha: "stale"}, {...job, head_sha: "stale"}) is Err(_)
  assert local_gate.check(attempt, {...job, run_id: 1}) is Err(_)
  assert local_gate.check(attempt, {...job, labels: ["ubuntu-26.04"]}) is Err(_)
  assert local_gate.check(attempt, {...job, conclusion: "failure"}) is Err(_)
  assert local_gate.check(attempt, {...job, steps: [step, step]}) is Err(_)
  assert local_gate.check(attempt, {...job, steps: [{...step, number: 13}]}) is Err(_)
  assert local_gate.check(attempt, {...job, steps: [{...step, name: "Other"}]}) is Err(_)
  assert local_gate.check(attempt, {...job, steps: [{...step, conclusion: "skipped"}]}) is Err(_)
}
