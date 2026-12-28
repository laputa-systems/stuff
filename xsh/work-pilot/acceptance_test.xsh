use acceptance

const source = "f10066d635c4b90bf4fc66e77383280524b0b005"
const digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const env_main = {
  GITHUB_REPOSITORY: "laputa-systems/stuff",
  GITHUB_EVENT_NAME: "push",
  GITHUB_REF: "refs/heads/main",
  GITHUB_WORKFLOW_REF: "laputa-systems/stuff/.github/workflows/lint.yml@refs/heads/main",
  GITHUB_WORKFLOW_SHA: source,
  GITHUB_SHA: source,
  GITHUB_JOB: "lint",
  GITHUB_RUN_ID: "100",
  GITHUB_RUN_ATTEMPT: "1",
  WORK_PILOT_XSH_REVISION: "5490e600653dcc7ff29de5d278e29ed51073e8ac",
  WORK_PILOT_USR_REVISION: "861ae6b7ecca226b0763070b88682b7322a8670d",
  WORK_PILOT_XSH_SHA256: digest,
  WORK_PILOT_XSHT_SHA256: digest,
  WORK_PILOT_STANDALONE_SHA256: digest,
  WORK_PILOT_NAMED_SHA256: digest,
}
const reports = {standalone_sha256: digest, named_sha256: digest}
const attempt = {source: source, id: "100", attempt: "1"}
const inputs = {
  xsh_revision: "5490e600653dcc7ff29de5d278e29ed51073e8ac",
  usr_revision: "861ae6b7ecca226b0763070b88682b7322a8670d",
  xsh_sha256: digest,
  xsht_sha256: digest,
  standalone_fixture_sha256: digest,
  named_fixture_sha256: digest,
}

test receipt_is_deterministic_and_fails_closed [fs, env, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "acceptance-receipt")?
  let first = fp"{directory}/first.json"
  let second = fp"{directory}/second.json"
  assert first.read_text() is Err(_)
  assert acceptance.check("", attempt, inputs) is Err(_)
  env (env_main) {
    acceptance.retain(first, reports)
    acceptance.retain(second, reports)
  }

  let text = first.read_text()?
  assert text == second.read_text()?
  assert acceptance.check(text, attempt, inputs) is Ok(_)
  assert acceptance.check(text, {...attempt, attempt: "2"}, inputs) is Err(_)
  assert acceptance.check(text, {...attempt, id: "101"}, inputs) is Err(_)
  assert acceptance.check(text, {...attempt, source: "d0674912e6e79b21de8d6c68c1089d5bbc6e97c3"}, inputs) is Err(_)
  assert acceptance.check(text, attempt, {...inputs, xsh_sha256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}) is Err(_)
  assert acceptance.check(
    text.replace(digest, with: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
    attempt, inputs,
  ) is Err(_)

  let envelope = json.decode(text)?.require(Map[Any])?
  let payload = envelope.get("payload")?.require(Map[Any])?
  let recorded_inputs = payload.get("inputs")?.require(Map[Any])?
  for field in ["xsh_revision", "usr_revision", "xsh_sha256", "xsht_sha256", "standalone_fixture_sha256", "named_fixture_sha256"] {
    let replacement = if field == "xsh_revision" or field == "usr_revision" { source } else { "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" }
    let forged = payload.set("inputs", recorded_inputs.set(field, replacement))
    let forged_hash = bytes.from_text(json.encode(forged)?).sha256().hex()
    let contents = json.encode(envelope.set("payload", forged).set("sha256", forged_hash))?
    assert acceptance.check(contents, attempt, inputs) is Err(_)
  }
  for invalid in [
    payload.set("ref", "refs/pull/322/merge"),
    payload.set("event", "pull_request"),
    payload.set("outcome", "skipped"),
    payload.set("outcome", "failure"),
    payload.set("scope", ["xsh/work-pilot"]),
    payload.set("workflow", ".github/workflows/release.yml"),
    payload.set("reports", {standalone_sha256: "invalid", named_sha256: digest}),
    payload.set("logs", "unexpected data"),
  ] {
    let content_hash = bytes.from_text(json.encode(invalid)?).sha256().hex()
    let contents = json.encode(envelope.set("payload", invalid).set("sha256", content_hash))?
    assert acceptance.check(contents, attempt, inputs) is Err(_)
  }

  let wrong_schema = json.encode(envelope.set("schema", "work-pilot-acceptance/2"))?
  assert acceptance.check(wrong_schema, attempt, inputs) is Err(_)
  assert acceptance.check("{", attempt, inputs) is Err(_)
}

test receipt_writer_refuses_pr_and_mismatched_workflow_revision [fs, env, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "untrusted-receipt")?
  let file = fp"{directory}/receipt.json"
  assert env ({...env_main, GITHUB_EVENT_NAME: "pull_request", GITHUB_REF: "refs/pull/322/merge"}) {
    acceptance.retain(file, reports) is Err(_)
  }?
  assert env ({...env_main, GITHUB_WORKFLOW_SHA: "d0674912e6e79b21de8d6c68c1089d5bbc6e97c3"}) {
    acceptance.retain(file, reports) is Err(_)
  }?
  assert file.read_text() is Err(_)
}
