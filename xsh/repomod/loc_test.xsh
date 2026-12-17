##! Line-count snapshot serialization and inventory behavior.

use fleet.intent
use loc

test sorted_serialization_matches_python {
  let value: intent.Object = {z: [1, 2], a: {b: "é", a: null}}
  assert loc.render(value, 0, false)? == "{\"a\":{\"a\":null,\"b\":\"é\"},\"z\":[1,2]}"
  assert loc.render(value, 0, true)? == "{\n \"a\": {\n  \"a\": null,\n  \"b\": \"é\"\n },\n \"z\": [\n  1,\n  2\n ]\n}"
}

test missing_checkout_and_filtered_retention [fs, process, env, error] { |ctx|
  let output = ctx.temp_root / "counts"
  let root = ctx.temp_root / "fleet"
  root.mkdir()
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let overlay = {REPOMOD_ROOT: f"{root}"}
  let result = env (overlay) { loc.snapshot(data, ["acme/first", "acme/second"], output, false, 2)? }?
  assert result.repositories.len() == 2
  assert result.repositories[0].state == .Unavailable
  let again = env (overlay) { loc.snapshot(data, ["acme/first"], output, true, 1)? }?
  assert again.deleted.is_empty()
  assert (output / "repos" / "acme" / "second.json").is_file()?
  let full = env (overlay) { loc.snapshot(data, ["acme/first"], output, false, 1)? }?
  assert full.deleted.len() == 1
  assert ! (output / "repos" / "acme" / "second.json").exists()?
}

test complete_snapshot_is_fixed_point [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "fleet"
  let repo = root / "active"
  let bin = ctx.temp_root / "bin"
  repo.mkdir()
  bin.mkdir()
  let fake = bin / "loc"
  fake.write(
    "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 2'; else echo '{\"languages\":[{\"name\":\"XSH\",\"file_count\":1,\"lines\":{\"total\":1,\"code\":1,\"comment\":0,\"blank\":0,\"shebang\":0}}],\"totals\":{},\"paths\":[\".\"]}'; fi\n",
  )
  let mode = run.capture --text chmod +x $fake
  assert mode.status.ok
  let init = run.capture --text git -C $repo init -q
  assert init.status.ok
  (repo / "file").write("data")
  let add = run.capture --text git -C $repo add file
  assert add.status.ok
  let commit = run.capture --text git -C $repo -c user.name=test -c "user.email=test@example.invalid" commit -qm initial
  assert commit.status.ok
  let ref = run.capture --text git -C $repo update-ref refs/remotes/origin/main HEAD
  assert ref.status.ok
  let head = run.capture --text git -C $repo symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  assert head.status.ok
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let overlay = {REPOMOD_ROOT: f"{root}", PATH: f"{bin}:" + (e"PATH" ?? "")}
  let output = ctx.temp_root / "counts"
  let first = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1)? }?
  assert first.repositories[0].state == .Complete, first.repositories[0].error ?? "missing error"
  assert first.written.len() == 2
  let second = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1)? }?
  assert second.written.is_empty()
  let old_index = (output / "index.json").read_text()?
  (repo / "file").write("changed")
  let added = run.capture --text git -C $repo add file
  assert added.status.ok
  let next = run.capture --text git -C $repo -c user.name=test -c "user.email=test@example.invalid" commit -qm next
  assert next.status.ok
  let updated = run.capture --text git -C $repo update-ref refs/remotes/origin/main HEAD
  assert updated.status.ok
  let changed = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1)? }?
  assert changed.written.len() == 1
  assert (output / "index.json").read_text()? == old_index
  let row = codec.decode("json", (output / "repos" / "acme" / "active.json").read_text()?)?.require(intent.Object)?
  let payload = intent.field(row, "loc").require(intent.Object)?
  assert intent.field(payload, "paths").require(List[Str])? == ["acme/active"]

  fake.write(
    "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 2'; else echo 'cannot read a file' >&2; exit 1; fi\n",
  )
  let failure = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1)? }?
  assert failure.repositories[0].state == .Failed
  assert failure.repositories[0].error == "cannot read a file"
  fake.write("#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 2'; else echo 'not json'; fi\n")
  let invalid = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1)? }?
  assert invalid.repositories[0].state == .Failed
  assert "loc produced invalid JSON" in (invalid.repositories[0].error ?? "")
}

test checkout_symlink_is_refused [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "fleet"
  root.mkdir()
  let link = root / "linked"
  let made = run.capture --text ln -s $root $link
  assert made.status.ok
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let overlay = {REPOMOD_ROOT: f"{root}"}
  env (overlay) {
    let attempt = loc.snapshot(data, ["acme/linked"], ctx.temp_root / "counts", false, 1)
    assert attempt is Err(_)
  }?
}

test missing_loc_binary_exits_two [fs, process, env, error] { |ctx|
  let cli = ctx.file.parent() / "cli.xsh"
  let result = run.capture --text --timeout=30s PATH=${ctx.temp_root} ${ctx.xsh_bin} $cli loc snapshot
  assert result.status.exit_code()? == 2
  assert result.stderr.starts_with("repomod loc: `loc` is required")
}
