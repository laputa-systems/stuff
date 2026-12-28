##! Work-pilot receipt wire format and offline payload check.

const repo = "laputa-systems/stuff"
const workflow = ".github/workflows/lint.yml"
const ref = "refs/heads/main"
const scope = [".github/workflows/lint.yml", "xsh/work-pilot", "xsht-config.ini"]
const schema = "work-pilot-acceptance/1"

## Source revision and attempt coordinates from the trusted workflow run.
export type Run = {source: Str, id: Str, attempt: Str}

## SHA-256 of the two checked portfolio reports.
export type Reports = {standalone_sha256: Str, named_sha256: Str}

## Locked runtime and fixture inputs supplied by the trusted verifier.
export type Inputs = {
  xsh_revision: Str,
  usr_revision: Str,
  xsh_sha256: Str,
  xsht_sha256: Str,
  standalone_fixture_sha256: Str,
  named_fixture_sha256: Str,
}

type Payload = {
  repository: Str,
  workflow: Str,
  job: Str,
  gate: Str,
  event: Str,
  ref: Str,
  target: Str,
  outcome: Str,
  run: Run,
  scope: List[Str],
  inputs: Inputs,
  reports: Reports,
}

type Receipt = {schema: Str, payload: Payload, sha256: Str}

pure validate(payload: Payload) -> Result[Unit] {
  if payload.repository != repo or payload.workflow != workflow or payload.job != "lint"
    or payload.gate != "work-pilot-linux-arm64-query" or payload.event != "push" or payload.ref != ref
    or payload.target != "linux-aarch64" or payload.outcome != "success" or payload.scope != scope {
    fail "unrecognized work-pilot receipt identity, scope or outcome"
  }

  let revision = rx"^[0-9a-f]{40}$"
  let digest = rx"^[0-9a-f]{64}$"
  let number = rx"^[1-9][0-9]{0,19}$"
  let inputs = payload.inputs
  for value in [payload.run.source, inputs.xsh_revision, inputs.usr_revision] {
    fail "invalid work-pilot revision" unless revision.matches(value)
  }

  for value in [payload.run.id, payload.run.attempt] {
    fail "invalid work-pilot run identity" unless number.matches(value)
  }

  for value in [
    inputs.xsh_sha256,
    inputs.xsht_sha256,
    inputs.standalone_fixture_sha256,
    inputs.named_fixture_sha256,
    payload.reports.standalone_sha256,
    payload.reports.named_sha256,
  ] {
    fail "invalid work-pilot input or report digest" unless digest.matches(value)
  }

  Ok()
}

pure payload_digest(payload: Payload) -> Result[Str] {
  Ok(bytes.from_text(json.encode(payload)?).sha256().hex())
}

## Validate the payload against authenticated run metadata and independently verified inputs.
export pure check(text: Str, expected: Run, expected_inputs: Inputs) -> Result[Unit, Error] {
  fail "missing or oversized work-pilot receipt" when text == "" or bytes.from_text(text).len() > 4096
  let receipt = json.decode(text)?.require_exact(Receipt)?
  fail "unsupported work-pilot receipt schema" unless receipt.schema == schema
  validate(receipt.payload)
  fail "stale or mismatched work-pilot run" unless receipt.payload.run == expected
  fail "mismatched work-pilot inputs" unless receipt.payload.inputs == expected_inputs
  fail "work-pilot receipt content digest mismatch" unless receipt.sha256 == payload_digest(receipt.payload)?
  Ok()
}

## Write one receipt after both reports have passed the existing replay checks.
export proc retain(file: Path, reports: Reports) {
  if e"GITHUB_REPOSITORY"? != repo or e"GITHUB_EVENT_NAME"? != "push" or e"GITHUB_REF"? != ref
    or e"GITHUB_WORKFLOW_REF"? != f"{repo}/{workflow}@{ref}" or e"GITHUB_JOB"? != "lint"
    or e"GITHUB_WORKFLOW_SHA"? != e"GITHUB_SHA"? {
    fail "work-pilot receipt requires a trusted main push"
  }

  let payload = Payload(
    repository: repo,
    workflow:,
    job: "lint",
    gate: "work-pilot-linux-arm64-query",
    event: "push",
    ref:,
    target: "linux-aarch64",
    outcome: "success",
    run: Run(source: e"GITHUB_SHA"?, id: e"GITHUB_RUN_ID"?, attempt: e"GITHUB_RUN_ATTEMPT"?),
    scope:,
    inputs: Inputs(
      xsh_revision: e"WORK_PILOT_XSH_REVISION"?,
      usr_revision: e"WORK_PILOT_USR_REVISION"?,
      xsh_sha256: e"WORK_PILOT_XSH_SHA256"?,
      xsht_sha256: e"WORK_PILOT_XSHT_SHA256"?,
      standalone_fixture_sha256: e"WORK_PILOT_STANDALONE_SHA256"?,
      named_fixture_sha256: e"WORK_PILOT_NAMED_SHA256"?,
    ),
    reports:,
  )
  validate(payload)
  file.write_atomic(json.encode(Receipt(schema:, payload:, sha256: payload_digest(payload)?))? + "\n")
}
