##! Clone URLs a forge reports, read from explicit configuration.

use forge_remotes

const core = "http://127.0.0.1:3000/api/v3"
const demo = "ssh://git@127.0.0.1:2222/demo.git"

const configuration = r"""
  [forge."http://127.0.0.1:3000/api/v3"]
  "Example/Demo" = ["ssh://git@127.0.0.1:2222/demo.git"]
  "Example/Other" = ["ssh://git@127.0.0.1:2222/other.git", "https://forge.example/other.git", "git@forge.example:other.git"]

  [forge."https://elsewhere.example/api/v3"]
  "Example/Demo" = ["ssh://git@elsewhere.example/demo.git"]
  """

pure table(entries: Str) -> Str { f"[forge.\"{core}\"]\n{entries}" }

proc configure(root: Path, text: Str) {
  (root / "repomod").mkdir()
  (root / "repomod/forge-remotes.toml").write(text)
  Ok()
}

test a_forge_table_lists_each_repository_by_lowercase_name [error] {
  let listed = forge_remotes.parse(configuration, core)?
  assert listed.len() == 2
  assert listed.get("example/demo")? == [demo]
  assert listed.get("example/other")?.len() == 3
  assert forge_remotes.parse(configuration, "https://elsewhere.example/api/v3")?.get("example/demo")? == [
    "ssh://git@elsewhere.example/demo.git",
  ]
  assert forge_remotes.parse(configuration, "https://unlisted.example/api/v3")?.is_empty()
  assert forge_remotes.parse("", core)?.is_empty()
}

test a_malformed_file_is_refused_with_its_reason [error] {
  let cases = [
    {
      source: "forge = 1",
      reason: "expected Map, found Int",
    },
    {
      source: "[other]\nx = 1",
      reason: "unknown fields: other",
    },
    {
      source: table("\"demo\" = [\"ssh://git@h/demo.git\"]"),
      reason: "demo is not OWNER/REPO",
    },
    {
      source: table("\"A/B\" = [\"ssh://git@h/b.git\"]\n\"a/b\" = [\"ssh://git@h/c.git\"]"),
      reason: "a/b is listed twice",
    },
    {
      source: table("\"A/B\" = []"),
      reason: "A/B lists no clone URL",
    },
    {
      source: table("\"A/B\" = \"ssh://git@h/b.git\""),
      reason: "A/B must be an array",
    },
    {
      source: table("\"A/B\" = [\"ssh://git@h/b.git\", \"ssh://git@h/b.git\"]"),
      reason: "A/B contains duplicates",
    },
    {
      source: "[forge",
      reason: "cannot decode forge remotes",
    },
  ]
  for case in cases {
    if let Err(problem) = forge_remotes.parse(case.source, core) {
      assert case.reason in problem.message, f"{problem.message} lacks {case.reason}"
    } else {
      fail f"accepted {case.source}"
    }
  }

  for url in ["-oProxyCommand=x", "file:///tmp/x", "http://h/x.git", "ssh://git@h/a b.git", "/srv/x.git", "ssh://"] {
    if let Err(problem) = forge_remotes.parse(table(f"\"A/B\" = [\"{url}\"]"), core) {
      assert "is not ssh://, https:// or git@" in problem.message, problem.message
    } else {
      fail f"accepted {url}"
    }
  }
}

test only_the_url_the_forge_reports_for_that_repository_is_accepted [error] {
  let listed = forge_remotes.parse(configuration, core)?
  assert forge_remotes.refusal("Example/Demo", demo, listed) == null
  assert forge_remotes.refusal("example/demo", demo, listed) == null
  assert forge_remotes.refusal("Example/Other", "https://forge.example/other.git", listed) == null
  assert forge_remotes.refusal("Example/Other", "git@forge.example:other.git", listed) == null
  for url in [
    "ssh://git@127.0.0.1:2222/unknown.git",
    "ssh://git@127.0.0.1:2223/demo.git",
    "ssh://other@127.0.0.1:2222/demo.git",
    "ssh://git@127.0.0.1.evil.example:2222/demo.git",
    "ssh://git@127.0.0.1:2222/demo",
    "ssh://git@127.0.0.1:2222/DEMO.git",
    "http://127.0.0.1:2222/demo.git",
    "",
  ] {
    assert forge_remotes.refusal("Example/Demo", url, listed) == forge_remotes.Unreported, url
  }

  assert forge_remotes.refusal("Example/Demo", "ssh://git@127.0.0.1:2222/other.git", listed) == forge_remotes.ReportedFor(
    "example/other",
  )
}

test two_repositories_reporting_one_url_are_both_refused [error] {
  let listed = forge_remotes.parse(
    table("\"A/One\" = [\"ssh://git@h/x.git\"]\n\"A/Two\" = [\"ssh://git@h/x.git\", \"ssh://git@h/two.git\"]"),
    core,
  )?
  let reason = forge_remotes.Ambiguous(["a/one", "a/two"])
  assert forge_remotes.refusal("A/One", "ssh://git@h/x.git", listed) == reason
  assert forge_remotes.refusal("A/Two", "ssh://git@h/x.git", listed) == reason
  assert forge_remotes.refusal("A/Three", "ssh://git@h/x.git", listed) == reason
  assert forge_remotes.refusal("A/Two", "ssh://git@h/two.git", listed) == null
}

test an_unconfigured_forge_accepts_no_remote_by_name [error] {
  let nothing = forge_remotes.parse("", core)?
  assert forge_remotes.refusal("Example/Demo", demo, nothing) == forge_remotes.Unconfigured
  assert "no clone URLs are configured for this forge" in forge_remotes.describe(
    forge_remotes.Unconfigured,
    "Example/Demo",
  )
}

test the_file_is_read_only_for_a_forge [fs, env, error] { |ctx|
  let root = ctx.temp_root / "config"
  configure(root, configuration)
  let selected = {XDG_CONFIG_HOME: f"{root}", GITHUB_API_URL: core}
  assert env (selected) { forge_remotes.configured()? }?.get("example/demo")? == [demo]
  assert env ({...selected, GITHUB_API_URL: "https://unlisted.example/api/v3"}) { forge_remotes.configured()? }?.is_empty()
  assert env ({XDG_CONFIG_HOME: f"{ctx.temp_root}/absent", GITHUB_API_URL: core}) { forge_remotes.configured()? }?.is_empty()

  configure(root, "[forge")
  for base in ["", "https://api.github.com/"] {
    assert env ({...selected, GITHUB_API_URL: base}) { forge_remotes.configured()? }?.is_empty()
  }

  let unreadable = env (selected) { forge_remotes.configured() }?
  if let Err(problem) = unreadable {
    assert f"{root}/repomod/forge-remotes.toml: cannot decode forge remotes" in problem.message, problem.message
  } else {
    fail "accepted a file that does not decode"
  }
}

test a_clone_url_is_github_com_or_the_one_the_forge_reports [fs, env, error] { |ctx|
  let root = ctx.temp_root / "config"
  configure(root, configuration)
  let selected = {XDG_CONFIG_HOME: f"{root}", GITHUB_API_URL: core}
  assert env ({XDG_CONFIG_HOME: f"{root}", GITHUB_API_URL: ""}) { forge_remotes.clone_url("Acme/Tool")? }? == "https://github.com/Acme/Tool.git"
  assert env (selected) { forge_remotes.clone_url("example/DEMO")? }? == demo
  assert env (selected) { forge_remotes.clone_url("Example/Other")? }? == "ssh://git@127.0.0.1:2222/other.git"
  let missing = env (selected) { forge_remotes.clone_url("Example/Missing") }?
  if let Err(problem) = missing {
    assert problem.message.starts_with(
      f"no clone URL is configured for Example/Missing on {core}; list its ssh_url or clone_url in ",
    ), problem.message
  } else {
    fail "cloned a repository the forge was not configured for"
  }

  configure(root, table("\"A/One\" = [\"ssh://git@h/x.git\"]\n\"A/Two\" = [\"ssh://git@h/x.git\"]"))
  let ambiguous = env (selected) { forge_remotes.clone_url("A/One") }?
  if let Err(problem) = ambiguous {
    assert problem.message == "cannot clone A/One: origin is a clone URL the forge reports for more than one repository: a/one, a/two"
  } else {
    fail "cloned a URL two repositories report"
  }
}
