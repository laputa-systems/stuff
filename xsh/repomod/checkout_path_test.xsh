##! Checkout path layout and confinement, using disposable workspace fixtures.
use fleet.checkout
use fleet.intent
use which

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
