##! Authenticate the bounded Stuff inbox replay, independently of ticket assertions.

## Reviewed main push for the inbox replay.
export const source = "d786cb7c1f23716a6c3dcaff22aebcc79743078d"
const repository = "laputa-systems/stuff"
const workflow_run = 52553540257
const job_id = 162601850227
const step_name = "Replay the owner inbox against the committed Stuff records"
enum Event: Str { Push = "push", Pull = "pull_request" }
enum JobStatus: Str { Completed = "completed", Pending = "queued" }
enum Outcome: Str { Pass = "success", Skip = "skipped", Fail = "failure" }
type Repository = {full_name: Str}
type Attempt = {
  id: Int, run_attempt: Int, workflow_id: Int, path: Str, event: Event, head_branch: Str,
  head_sha: Str, status: JobStatus, conclusion: Outcome, repository: Repository, head_repository: Repository,
}
type Step = {number: Int, name: Str, status: JobStatus, conclusion: Outcome}
type Job = {
  id: Int, run_id: Int, run_attempt: Int, head_sha: Str, name: Str, status: JobStatus,
  conclusion: Outcome, labels: List[Str], steps: List[Step],
}

## Check the GitHub attempt and job from the two authenticated endpoints.
export pure check(raw_attempt: Any, raw_job: Any) -> Result[Unit, Error] {
  let attempt = raw_attempt.require(Attempt)?
  let job = raw_job.require(Job)?
  fail "wrong inbox workflow or revision" unless attempt.repository.full_name == repository
    and attempt.head_repository.full_name == repository and attempt.id == workflow_run
    and attempt.workflow_id == 415424397 and attempt.path == ".github/workflows/lint.yml"
    and attempt.event == .Push and attempt.head_branch == "main" and attempt.head_sha == source
    and attempt.run_attempt == 1 and attempt.status == .Completed and attempt.conclusion == .Pass
  fail "wrong inbox job or target" unless job.id == job_id and job.run_id == workflow_run
    and job.run_attempt == 1 and job.head_sha == source and job.name == "lint"
    and job.labels == ["ubuntu-26.04-arm"] and job.status == .Completed and job.conclusion == .Pass
  let replay = [step for step in job.steps if step.name == step_name or step.number == 12]
  fail "missing or ambiguous inbox replay" unless replay.len() == 1
  let step = replay[0]
  fail "wrong or unsuccessful inbox replay" unless step.name == step_name and step.number == 12
    and step.status == .Completed and step.conclusion == .Pass
  Ok()
}

proc github(endpoint: Str) -> Result[Any, Error] {
  let url = f"repos/laputa-systems/stuff/actions/{endpoint}"
  let result = run.capture --text --timeout=30s gh api --hostname github.com $url
  fail "unavailable authenticated GitHub evidence" unless result.status.ok
  json.decode(result.stdout)
}

## Produce reader evidence only from the registered scope and authenticated push.
export proc evidence() -> Result[Str, Error] {
  let scope = [".github/workflows/lint.yml", "fleet/xsh", "fleet/xsh-runtime.toml", "xsh/work-pilot/verify_decisions.xsh", "xsh/fleet/decisions.xsh", "work/decisions"]
  let listing = run.text git --no-replace-objects ls-tree -r $source -- @scope
  let digest = bytes.from_text(listing).sha256().hex()
  fail "inbox workflow or locked inputs changed" unless digest == "e412c2cc4f2f48cd4b4f9f8820fe485fe80f74c240a10356195827cdccefc5bb"
  let attempt = github(f"runs/{workflow_run}/attempts/1")?
  let job = github(f"jobs/{job_id}")?
  check(attempt, job)
  json.encode({
    kind: "evidence", version: 1, id: "inbox-replay-725",
    ticket: {repo: repository, id: "STUF-292"}, gate: "inbox-linux-arm64",
    source_revision: source, input_digest: digest, scope, target: "linux-aarch64",
    tool: "fleet/xsh xsh/work-pilot/verify_decisions.xsh", result: "pass",
    reference: f"https://github.com/{repository}/actions/runs/{workflow_run}/job/{job_id}#step:12:1",
  })
}
