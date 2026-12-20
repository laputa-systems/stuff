##! Checkout path layout and confinement, using disposable workspace fixtures.
use fleet.checkout
use fleet.intent
use which

const forge = "forge.example"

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
    assert which.repository_path(data, "caseowner/tool")? == f"{root}/caseowner/tool"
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
