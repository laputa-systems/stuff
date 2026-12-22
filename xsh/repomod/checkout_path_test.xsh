##! Checkout path layout and confinement, using disposable workspace fixtures.
use fleet.checkout
use fleet.intent
use which

type Ctx = {core_dir: Path, file: Path, name: Str, temp_root: Path, xsh_bin: Path}

const forge = "forge.example"
const forge_api = "http://127.0.0.1:3000/api/v3"
const core_remote = "ssh://git@127.0.0.1:2222/demo.git"

pure catalog(root: Path) -> intent.Object {
  {workspace: {root: f"{root}", personal_owner: "me"}}
}

test resolves_personal_and_organization_paths [fs, env, error] { |ctx|
  let root = ctx.temp_root / "root"
  (root / "acme/tool").mkdir()
  (root / "other").symlink(to: root)
  let data = catalog(root)
  env ({REPOMOD_ROOT: f"{root}"}) {
    assert which.repository_path(data, "me/tool")? == f"{root}/tool"
    assert checkout.location(data, "me/tool")? == root / "tool"
    assert which.repository_path(data, "ME/tool")? == f"{root}/tool"
    assert checkout.location(data, "ME/tool")? == root / "tool"
    assert which.repository_path(data, "acme/tool")? == f"{root}/acme/tool"
    assert checkout.location(data, "acme/tool")? == root / "acme/tool"
    (root / "caseowner/TOOL").mkdir()
    if ! (root / "caseowner/tool").exists()? {
      assert which.repository_path(data, "caseowner/tool")? == f"{root}/caseowner/tool"
    }

    assert checkout.location(data, "caseowner/tool")? == root / "caseowner/tool"
  }?
}

test rejects_checkout_owner_and_dangling_symlinks [fs, env, error] { |ctx|
  let root = ctx.temp_root / "root"
  let outside = ctx.temp_root / "outside"
  root.mkdir()
  outside.mkdir()
  (root / "tool").symlink(to: outside)
  (root / "acme").symlink(to: outside)
  (root / "dangling").symlink(to: ctx.temp_root / "missing")
  let data = catalog(root)
  env ({REPOMOD_ROOT: f"{root}"}) {
    for name in ["me/tool", "acme/tool", "me/dangling"] {
      let expected = if name == "acme/tool" {
        root / "acme"
      } else if name == "me/tool" {
        root / "tool"
      } else {
        root / "dangling"
      }
      let result = which.repository_path(data, name)
      if let Err(problem) = result {
        assert problem.message == f"checkout path contains a symlink: {expected}"
      } else {
        fail f"accepted symlink for {name}"
      }

      let other = checkout.location(data, name)
      if let Err(problem) = other {
        assert problem.message == f"checkout path contains a symlink: {expected}"
      } else {
        fail f"fleet accepted symlink for {name}"
      }
    }
  }?
}

test refuses_parent_component_escape [fs, env, error] { |ctx|
  let root = ctx.temp_root / "root"
  root.mkdir()
  let data = catalog(root)
  env ({REPOMOD_ROOT: f"{root}"}) {
    let result = which.repository_path(data, "../tool")
    if let Err(problem) = result {
      assert problem.message == "checkout path escapes configured root: ../tool"
    } else {
      fail "accepted parent component outside workspace"
    }
  }?
}

test fleet_refuses_parent_component_escape [fs, env, error] { |ctx|
  let root = ctx.temp_root / "root"
  root.mkdir()
  let data = catalog(root)
  env ({REPOMOD_ROOT: f"{root}"}) {
    let result = checkout.location(data, "../tool")
    if let Err(problem) = result {
      assert problem.message == "checkout path escapes configured root: ../tool"
    } else {
      fail "fleet accepted parent component outside workspace"
    }
  }?
}

test configured_symlink_root_is_resolved [fs, env, error] { |ctx|
  let root = ctx.temp_root / "root"
  let link = ctx.temp_root / "link"
  root.mkdir()
  link.symlink(to: root)
  let data = catalog(link)
  env ({REPOMOD_ROOT: f"{link}"}) {
    assert which.repository_path(data, "me/tool")? == f"{root}/tool"
    assert checkout.location(data, "me/tool")? == link / "tool"
  }?
}

test github_origins_match_with_or_without_a_forge [error] {
  for forge_host in ["", forge] {
    for url in [
      "https://github.com/Acme/Tool.git",
      "https://GitHub.com/acme/tool/",
      "ssh://git@github.com/acme/tool",
      "ssh://github.com/acme/tool.git",
      "git@github.com:acme/tool.git",
    ] {
      assert checkout.origin_matches("acme/tool", url, forge_host)
    }

    assert ! checkout.origin_matches("acme/tool", "https://github.com/acme/other.git", forge_host)
    assert ! checkout.origin_matches("acme/tool", "https://github.com.evil.example/acme/tool.git", forge_host)
  }
}

test a_forge_remote_matches_only_when_a_forge_is_configured [error] {
  for url in [
    "https://forge.example/acme/tool.git",
    "https://FORGE.example:8443/Acme/Tool",
    "ssh://git@forge.example/acme/tool.git",
    "ssh://git@forge.example:2222/acme/tool.git",
    "ssh://forge.example:2222/acme/tool/",
    "git@forge.example:acme/tool.git",
    "git@forge.example:acme/tool",
  ] {
    assert checkout.origin_matches("acme/tool", url, forge)
    assert ! checkout.origin_matches("acme/tool", url)
  }

  assert checkout.origin_matches("acme/tool", "ssh://git@[::1]:2222/acme/tool.git", "[::1]")
  assert ! checkout.origin_matches("acme/tool", "ssh://git@[::1]:2222/acme/tool.git", "127.0.0.1")
}

test a_remote_on_another_host_or_path_never_matches_the_forge [error] {
  for url in [
    "https://forge.example.evil.example/acme/tool.git",
    "https://evil.example/forge.example/acme/tool.git",
    "https://evil.example@forge.example/acme/tool.git",
    "https://forge.example@evil.example/acme/tool.git",
    "https://forge.example:80@evil.example/acme/tool.git",
    "https://forge.example\\@evil.example/acme/tool.git",
    "https://user@forge.example/acme/tool.git",
    "ssh://other@forge.example/acme/tool.git",
    "ssh://git@forge.example:abc/acme/tool.git",
    "ssh://git@forge.example:123456/acme/tool.git",
    "ssh://git@evil.example/forge.example/acme/tool.git",
    "git@forge.example/x:acme/tool.git",
    "git@evil.example:acme/tool.git",
    "git@forge.example:2222/acme/tool.git",
    "git@forge.example:acme/tool.git/extra",
    "http://forge.example/acme/tool.git",
    "https://forge.example/acme/tool.git?x",
    "https://forge.example",
    "git@forge.example",
    "git@",
    "forge.example:acme/tool.git",
  ] {
    assert ! checkout.origin_matches("acme/tool", url, forge)
  }
}

test niceforge_core_slug_remotes_are_not_guessed [error] {
  # Core serves ssh://git@HOST:PORT/SLUG.git, and forge.json maps SLUG to any OWNER/REPO.
  for slug in ["tool", "acme-tool", "demo"] {
    assert ! checkout.origin_matches("acme/tool", f"ssh://git@forge.example:2222/{slug}.git", forge)
  }
}

proc forge_checkout(ctx: Ctx, reported: Str) -> Result[Path] {
  let directory = ctx.temp_root / "workspace/Demo"
  directory.mkdir()
  let _ = run.text git init -q $directory
  let _ = run.text git -C $directory remote add origin $core_remote
  (ctx.temp_root / "config/repomod").mkdir()
  (ctx.temp_root / "config/repomod/forge-remotes.toml").write(f"[forge.\"{forge_api}\"]\n{reported}")
  Ok(directory)
}

proc read_forge_origin(ctx: Ctx, directory: Path, url: Str, api: Str) -> Result[checkout.Local] {
  let _ = run.text git -C $directory config remote.origin.url $url
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}/workspace", personal_owner: "Example"}}
  env ({XDG_CONFIG_HOME: f"{ctx.temp_root}/config", GITHUB_API_URL: api}) {
    checkout.read(data, "Example/Demo", null, 0, override: directory)?
  }
}

test a_forge_remote_is_valid_only_as_the_url_the_forge_reports_for_that_repository [fs, process, env, error] { |ctx|
  let directory = forge_checkout(
    ctx,
    f"\"Example/Demo\" = [\"{core_remote}\"]\n\"Example/Other\" = [\"ssh://git@127.0.0.1:2222/other.git\"]\n",
  )?
  let accepted = read_forge_origin(ctx, directory, core_remote, forge_api)?
  assert accepted.valid_origin and intent.field(accepted.row, "local_error") == null

  let unreported = "origin is not a clone URL the forge reports for Example/Demo"
  for url in [
    "ssh://git@127.0.0.1:2223/demo.git",
    "ssh://other@127.0.0.1:2222/demo.git",
    "ssh://git@127.0.0.1.evil.example:2222/demo.git",
    "ssh://git@127.0.0.1:2222/unknown.git",
  ] {
    let refused = read_forge_origin(ctx, directory, url, forge_api)?
    assert ! refused.valid_origin
    assert intent.field(refused.row, "local_error") == unreported, url
  }

  let other = read_forge_origin(ctx, directory, "ssh://git@127.0.0.1:2222/other.git", forge_api)?
  assert intent.field(other.row, "local_error") == "origin is the forge's clone URL for example/other, not Example/Demo"

  let github = read_forge_origin(ctx, directory, core_remote, "")?
  assert ! github.valid_origin
  assert intent.field(github.row, "local_error") == "origin does not match the catalogued GitHub repository"

  let elsewhere = read_forge_origin(ctx, directory, core_remote, "http://127.0.0.1:3001/api/v3")?
  assert ! elsewhere.valid_origin
  assert "no clone URLs are configured for this forge" in (intent.field(elsewhere.row, "local_error").require(Str) ?? "")
}

test two_repositories_reporting_one_remote_leave_the_checkout_unvalidated [fs, process, env, error] { |ctx|
  let directory = forge_checkout(
    ctx,
    f"\"Example/Demo\" = [\"{core_remote}\"]\n\"Example/Other\" = [\"{core_remote}\"]\n",
  )?
  let refused = read_forge_origin(ctx, directory, core_remote, forge_api)?
  assert ! refused.valid_origin
  assert intent.field(refused.row, "local_error") == "origin is a clone URL the forge reports for more than one repository: example/demo, example/other"
}

test an_unreadable_forge_file_is_reported_not_ignored [fs, process, env, error] { |ctx|
  let directory = forge_checkout(ctx, "")?
  (ctx.temp_root / "config/repomod/forge-remotes.toml").write("[forge")
  let refused = read_forge_origin(ctx, directory, core_remote, forge_api)?
  assert ! refused.valid_origin
  assert f"{ctx.temp_root}/config/repomod/forge-remotes.toml: cannot decode forge remotes" in (intent.field(
    refused.row,
    "local_error",
  ).require(Str) ?? "")
}

test validated_names_the_forge_reason_and_leaves_github_messages_alone [fs, process, env, error] { |ctx|
  let directory = forge_checkout(ctx, f"\"Example/Demo\" = [\"{core_remote}\"]\n")?
  env ({XDG_CONFIG_HOME: f"{ctx.temp_root}/config", GITHUB_API_URL: forge_api}) {
    assert checkout.validated(directory, "Example/Demo")? == directory
    let _ = run.text git -C $directory config remote.origin.url "ssh://git@127.0.0.1:2223/demo.git"
    if let Err(problem) = checkout.validated(directory, "Example/Demo") {
      assert problem.message == f"checkout origin does not match Example/Demo: {directory} (origin is not a clone URL the forge reports for Example/Demo)"
    } else {
      fail "accepted another port"
    }
  }
  env ({XDG_CONFIG_HOME: f"{ctx.temp_root}/config", GITHUB_API_URL: ""}) {
    if let Err(problem) = checkout.validated(directory, "Example/Demo") {
      assert problem.message == f"checkout origin does not match Example/Demo: {directory}"
    } else {
      fail "accepted a forge remote for github.com"
    }
  }?
}
