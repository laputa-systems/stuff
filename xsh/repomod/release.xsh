##! Read-only release preflight. Never dispatches a workflow.

use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views
use selection
use stdlib.git

const workflow_names = ["release.yml", "release.yaml", "prerelease.yml", "prerelease.yaml"]

## Recognize the SHA-derived release tags that the Python dispatcher supports.
export pure dispatchable(source: Str) -> Bool {
  let text = source.lower()
  "workflow_dispatch" in text and rx"release-(\$\{\{\s*github\.sha\s*\}\}|\$\{github_sha\}|\$github_sha\b)".matches(
    text,
  )
}

## The checkout's first release workflow that manual dispatch can drive, or null.
export proc workflow(directory: Path) -> Str? {
  for name in workflow_names {
    let file = fp"{directory}/.github/workflows/{name}"
    if (file.is_file() ?? false) and ! (file.is_symlink() ?? false) {
      if let Ok(source) = file.read_text() {
        return name when dispatchable(source)
      }
    }
  }

  null
}

type Target = {repository: Str, state: Str, detail: Str, workflow: Str?, branch: Str?, tag: Str?}

type Response = {status: Int, body: Bytes}

pure outcome(initial: Target, state: Str, detail: Str, branch: Str? = null, tag: Str? = null) -> Target {
  Target(repository: initial.repository, workflow: initial.workflow, state:, detail:, branch:, tag:)
}

proc request(connection: github.Client, route: Str, query: Str?) -> Result[Response] {
  var headers = [{name: "Accept", value: "application/vnd.github+json"}] + github.authorization(connection)?
  let address = github.endpoint(connection, route)
  if query == null {
    let response = net.request(
      {method: "GET", url: address, headers, timeout: 8s, max_body_bytes: 1048576, redirects: 0},
    )?
    return Ok({status: response.status, body: response.body})
  }

  let body_text = codec.encode("json", {query})?
  headers = [@headers, {name: "Content-Type", value: "application/json"}]
  let response = net.request(
    {method: "POST", url: address, headers, body_text, timeout: 8s, max_body_bytes: 1048576, redirects: 0},
  )?
  Ok({status: response.status, body: response.body})
}

pure graphql_rollup(body: Bytes, sha: Str) -> Result[Str?] {
  let reply = codec.decode("json", body as Str)?.require(intent.Object)?
  fail "GitHub returned check rollup errors" when ! (intent.field(reply, "errors").require(List[Any]) ?? []).is_empty()
  let data = intent.object_at(reply, "data")?
  let repo = intent.object_at(data, "r0")?
  let commit = intent.object_at(repo, "object")?
  fail "CI result is not for the default branch tip" unless intent.field(commit, "oid") == sha
  let rollup = intent.object_at(commit, "statusCheckRollup")?
  return Ok(null) when rollup.is_empty()
  Ok(intent.field(rollup, "state").require(Str)?)
}

proc ci_state(connection: github.Client, repository: Str, sha: Str) -> Result[Str] {
  let parts = repository.split("/")
  let owner = codec.encode("json", parts[0])?
  let name = codec.encode("json", parts[1])?
  let revision = codec.encode("json", sha)?
  let query = f"{{ r0: repository(owner: {owner}, name: {name}) {{ object(oid: {revision}) {{ ... on Commit {{ oid statusCheckRollup {{ state }} }} }} }} }}"
  var answered = false
  var state = null
  if let Ok(response) = request(connection, "graphql", query) {
    if response.status == 200 {
      answered = true
      state = graphql_rollup(response.body, sha)?
    }
  }

  if ! answered {
    state = github.rest_rollup(connection, repository, sha)?
  }

  return Ok("none") when state == null
  Ok(
    if state == "SUCCESS" {
      "passed"
    } else if state in ["FAILURE", "ERROR"] {
      "failed"
    } else if state in ["PENDING", "EXPECTED"] {
      "pending"
    } else {
      "unknown"
    },
  )
}

proc plan(data: intent.Object, name: Str, remote: intent.Object, connection: github.Client) -> Result[Target] {
  let directory = checkout.location(data, name)?
  let selected = workflow(directory)
  let initial = Target(
    repository: name,
    state: "skipped",
    detail: "no dispatchable release workflow",
    workflow: selected,
    branch: null,
    tag: null,
  )
  return Ok(initial) when selected == null
  let current = checkout.read(data, name, null, 0)?
  if ! current.valid_origin {
    return Ok(
      outcome(initial, "blocked", intent.field(current.row, "local_error").require(Str) ?? "checkout is unavailable"),
    )
  }

  if ! (intent.field(current.row, "dirty") is false) {
    return Ok(outcome(initial, "blocked", "checkout is dirty"))
  }

  let problem = intent.field(remote, "error").require(Str) ?? ""
  let branch = intent.field(remote, "default_branch").require(Str) ?? ""
  let sha = intent.field(remote, "sha").require(Str) ?? ""
  if problem != "" or branch == "" or sha == "" {
    return Ok(outcome(initial, "error", if problem == "" { "default branch HEAD unavailable" } else { problem }))
  }

  if ! (intent.field(remote, "archived") is false) {
    return Ok(outcome(initial, "blocked", "GitHub did not confirm repository is active"))
  }

  if intent.field(current.row, "branch") != branch or git.commit_id(directory, "HEAD")? != sha {
    return Ok(outcome(initial, "blocked", "checkout is not at GitHub's default branch tip"))
  }

  let ci = ci_state(connection, name, sha)
  if let Err(failure) = ci {
    return Ok(outcome(initial, "blocked", f"CI unavailable: {failure.message}"))
  }

  let state = ci?
  if state != "passed" {
    return Ok(outcome(initial, "blocked", f"CI on {sha[..12]} is {state}"))
  }

  let tag = f"release-{sha}"
  let response = request(connection, f"repos/{name}/releases/tags/{tag}", null)?
  return Ok(outcome(initial, "exists", tag, branch, tag)) when response.status == 200
  if response.status != 404 {
    return Ok(outcome(initial, "error", f"cannot read release {tag}: HTTP {response.status}"))
  }

  Ok(outcome(initial, "planned", f"{tag} on {branch}", branch, tag))
}

## Run release preflight for explicitly selected repositories.
export proc run_release(
  data: intent.Object,
  filters: selection.Filters,
  machine: Bool,
) [fs, net, process, env, error, io] -> Result[Int, Error] {
  fail "native release planning requires an explicit repository, owner, or tag" when filters.repos.is_empty() and filters.owners.is_empty() and filters.tags.is_empty()
  let names = selection.repositories(views.inventory(data)?, filters)?
  let connection = github.client()
  let remotes = github.metadata(names, connection)?
  var targets: List[Target] = []
  for name in names {
    let result = plan(data, name, intent.object_at(remotes, name)?, connection)
    if let Ok(target) = result {
      targets = [@targets, target]
    } else if let Err(problem) = result {
      targets = [
        @targets,
        Target(repository: name, state: "error", detail: problem.message, workflow: null, branch: null, tag: null),
      ]
    }
  }

  let passed = [row for row in targets if row.state in ["exists", "planned"]].len()
  let failed = [row for row in targets if row.state in ["error", "blocked"]].len()
  let skipped = [row for row in targets if row.state == "skipped"].len()
  if machine {
    print (codec.encode("json", {targets, summary: {ok: passed, failed, skipped}})?)
  } else {
    for row in targets {
      let padded = (row.state + "          ")[..10]
      print f"{padded} {row.repository}  {row.detail}"
    }

    print f"summary: ok {passed}; failed {failed}; skipped {skipped}"
  }

  Ok(if failed == 0 { 0 } else { 1 })
}
