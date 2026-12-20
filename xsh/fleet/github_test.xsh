use github
use intent

const sha = "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"
const parent_sha = "b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"

pure fork() -> intent.Object {
  {
    archived: false,
    private: true,
    default_branch: "main",
    parent: {full_name: "upstream/tool", default_branch: "trunk"},
  }
}

pure commits(oid: Str) -> github.Reply {
  github.Reply(status: 200, value: [{sha: oid, commit: {committer: {date: "2026-12-01T00:00:00Z"}}}], problem: null)
}

pure failed(status: Int) -> github.Reply {
  github.Reply(status:, value: null, problem: f"GitHub HTTP {status}")
}

pure document(value: Any) -> github.Reply {
  github.Reply(status: 200, value:, problem: null)
}

pure statuses(count: Int, state: Str) -> intent.Object {
  {total_count: count, state}
}

pure runs(rows: List[intent.Object]) -> intent.Object {
  {total_count: rows.len(), check_runs: rows}
}

pure run_state(status: Str, conclusion: Str?) -> intent.Object {
  {status, conclusion}
}

test each_host_gets_only_its_own_token_and_graphql_endpoint [process, env, error] {
  let both = {
    GH_TOKEN: "github",
    GITHUB_TOKEN: "github-fallback",
    GH_ENTERPRISE_TOKEN: "forge",
    GITHUB_ENTERPRISE_TOKEN: "forge-fallback",
  }
  let cases = [
    {
      origin: "",
      token: "github",
      rest: "https://api.github.com/user",
      graphql: "https://api.github.com/graphql",
    },
    {
      origin: "https://api.github.com/",
      token: "github",
      rest: "https://api.github.com/user",
      graphql: "https://api.github.com/graphql",
    },
    {
      origin: "https://forge.example/api/v3/",
      token: "forge",
      rest: "https://forge.example/api/v3/user",
      graphql: "https://forge.example/api/graphql",
    },
    {
      origin: "https://api.github.com.forge.example",
      token: "forge",
      rest: "https://api.github.com.forge.example/user",
      graphql: "https://api.github.com.forge.example/graphql",
    },
  ]
  for case in cases {
    let connection = env ({...both, GITHUB_API_URL: case.origin}) { github.client() }?
    assert connection.token == case.token
    assert github.endpoint(connection, "user") == case.rest
    assert github.endpoint(connection, "graphql") == case.graphql
  }
}

test a_host_without_its_own_token_gets_none [process, env, error] {
  let only_github = {GH_TOKEN: "github", GITHUB_TOKEN: "github", GH_ENTERPRISE_TOKEN: "", GITHUB_ENTERPRISE_TOKEN: ""}
  let forge = env ({...only_github, GITHUB_API_URL: "https://forge.example/api/v3"}) { github.client() }?
  assert forge.token == ""
  assert github.authorization(forge)?.is_empty()
  let fallback = env ({...only_github, GITHUB_ENTERPRISE_TOKEN: "forge", GITHUB_API_URL: "https://forge.example/api/v3"}) {
    github.client()
  }?
  assert fallback.token == "forge"
  let only_forge = {GH_TOKEN: "", GITHUB_TOKEN: "", GH_ENTERPRISE_TOKEN: "forge", GITHUB_ENTERPRISE_TOKEN: "forge"}
  let public = env ({...only_forge, GITHUB_API_URL: "https://api.github.com"}) { github.client() }?
  assert public.token == ""
}

test the_gh_login_is_read_for_github_com_whatever_gh_host_names [fs, process, env, error] { |ctx|
  let bin = test.temp_dir(ctx, name: "gh-login")?
  let gh = bin / "gh"
  gh.write("#!/bin/sh\n[ \"$*\" = 'auth token --hostname github.com' ] && echo login\n")
  gh.chmod(0o755)
  let connection = env ({
    PATH: f"{bin}:/usr/bin:/bin",
    GH_HOST: "forge.example",
    GITHUB_API_URL: "",
    GH_TOKEN: "",
    GITHUB_TOKEN: "",
    GH_ENTERPRISE_TOKEN: "forge",
  }) { github.client() }?
  assert connection.token == "login"
}

test rest_repository_matches_the_graphql_node [error] {
  let observed = github.rest_repository(fork(), commits(sha), commits(parent_sha))
  let expected: intent.Object = {
    isArchived: false,
    isPrivate: true,
    defaultBranchRef: {
      name: "main",
      target: {
        oid: sha,
        committedDate: "2026-12-01T00:00:00Z",
      },
    },
    parent: {
      nameWithOwner: "upstream/tool",
      defaultBranchRef: {
        name: "trunk",
        target: {
          oid: parent_sha,
          committedDate: "2026-12-01T00:00:00Z",
        },
      },
    },
  }
  assert intent.fingerprint(observed.data)? == intent.fingerprint(expected)?
  assert observed.errors.is_empty()
}

test rest_repository_reports_empty_and_unread_branches [error] {
  let plain: intent.Object = {archived: false, private: false, default_branch: "main"}
  let empty = github.rest_repository(plain, failed(409), failed(0))
  assert intent.field(empty.data, "defaultBranchRef") == null
  assert intent.field(empty.data, "parent") == null
  assert empty.errors.is_empty()
  let unread = github.rest_repository(fork(), failed(502), failed(403))
  assert unread.errors == ["GitHub HTTP 502 reading the default branch"]
  let parent = intent.object_at(unread.data, "parent")?
  assert intent.field(parent, "nameWithOwner") == "upstream/tool"
  assert intent.object_at(intent.object_at(parent, "defaultBranchRef")?, "target")?.is_empty()
}

test rest_pulls_keep_graphql_states_and_coverage [error] {
  var items: List[intent.Object] = []
  while items.len() < 21 {
    let n = items.len() + 1
    items = [@items, {number: n, html_url: f"https://example.test/{n}", title: f"t{n}", draft: n == 1}]
  }

  let details: Map[Str, github.Reply] = {
    "repos/acme/tool/pulls/1": document({mergeable: false, mergeable_state: "dirty"}),
    "repos/acme/tool/pulls/2": document({mergeable: true, mergeable_state: "clean"}),
  }
  let observed = github.rest_pulls_node(document(items), details, "acme/tool")
  let connection = intent.object_at(observed.data, "pullRequests")?
  let nodes = intent.field(connection, "nodes").require(List[intent.Object])?
  assert nodes.len() == 20
  assert intent.field(intent.object_at(connection, "pageInfo")?, "hasNextPage") is true
  let first: intent.Object = {
    number: 1,
    url: "https://example.test/1",
    title: "t1",
    isDraft: true,
    mergeable: "CONFLICTING",
    mergeStateStatus: "DIRTY",
  }
  assert intent.fingerprint(nodes[0])? == intent.fingerprint(first)?
  assert intent.field(nodes[1], "mergeable") == "MERGEABLE"
  assert intent.field(nodes[2], "mergeable") == "UNKNOWN"
  assert intent.field(nodes[2], "mergeStateStatus") == "UNKNOWN"
  let refused = github.rest_pulls_node(failed(404), {}, "acme/tool")
  assert refused.errors == ["GitHub HTTP 404"]
}

test rollup_follows_the_graphql_states [error] {
  let none = statuses(0, "pending")
  let green = statuses(1, "success")
  let checks = runs([])
  assert github.rollup(none, checks)? == null
  assert github.rollup(green, checks)? == "SUCCESS"
  assert github.rollup(statuses(1, "failure"), checks)? == "FAILURE"
  assert github.rollup(none, runs([run_state("completed", "skipped")]))? == "SUCCESS"
  assert github.rollup(green, runs([run_state("in_progress", null)]))? == "PENDING"
  let mixed = runs([run_state("in_progress", null), run_state("completed", "timed_out")])
  assert github.rollup(none, mixed)? == "FAILURE"
  let partial: intent.Object = {total_count: 101, check_runs: []}
  assert github.rollup(none, partial) is Err(_)
  assert github.rollup(statuses(1, "weird"), checks) is Err(_)
}
