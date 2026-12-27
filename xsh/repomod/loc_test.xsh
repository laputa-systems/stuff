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
  let result = env (overlay) { loc.snapshot(data, ["acme/first", "acme/second"], output, false, 2, "2026-01-01")? }?
  assert result.repositories.len() == 2
  assert result.repositories[0].state == .Unavailable
  let again = env (overlay) { loc.snapshot(data, ["acme/first"], output, true, 1, "2026-01-01")? }?
  assert again.deleted.is_empty()
  assert (output / "repos" / "acme" / "second.json").is_file()?
  let full = env (overlay) { loc.snapshot(data, ["acme/first"], output, false, 1, "2026-01-01")? }?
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
    "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 2'; else echo '{\"languages\":[{\"name\":\"XSH\",\"from\":{\"file_count\":0,\"lines\":{\"total\":0,\"code\":0,\"comment\":0,\"blank\":0,\"shebang\":0}},\"to\":{\"file_count\":1,\"lines\":{\"total\":1,\"code\":1,\"comment\":0,\"blank\":0,\"shebang\":0}}}],\"totals\":{\"from\":{},\"to\":{}},\"paths\":[\".\"]}'; fi\n",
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
  let first = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, "2026-01-01")? }?
  assert first.repositories[0].state == .Complete, first.repositories[0].error ?? "missing error"
  assert first.written.len() == 2
  let second = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, "2026-01-01")? }?
  assert second.written.is_empty()
  let old_index = (output / "index.json").read_text()?
  (repo / "file").write("changed")
  let added = run.capture --text git -C $repo add file
  assert added.status.ok
  let next = run.capture --text git -C $repo -c user.name=test -c "user.email=test@example.invalid" commit -qm next
  assert next.status.ok
  let updated = run.capture --text git -C $repo update-ref refs/remotes/origin/main HEAD
  assert updated.status.ok
  let changed = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, "2026-01-01")? }?
  assert changed.written.len() == 1
  assert (output / "index.json").read_text()? == old_index
  let row = codec.decode("json", (output / "repos" / "acme" / "active.json").read_text()?)?.require(intent.Object)?
  let payload = intent.field(row, "loc").require(intent.Object)?
  assert intent.field(payload, "paths").require(List[Str])? == ["acme/active"]

  fake.write(
    "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 3'; else echo 'cannot read a file' >&2; exit 1; fi\n",
  )
  let failure = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, "2026-01-01")? }?
  assert failure.repositories[0].state == .Failed
  assert failure.repositories[0].error == "cannot read a file"
  fake.write("#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 3'; else echo 'not json'; fi\n")
  let invalid = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, "2026-01-01")? }?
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
    let attempt = loc.snapshot(data, ["acme/linked"], ctx.temp_root / "counts", false, 1, "2026-01-01")
    assert attempt is Err(_)
  }?
}

test missing_loc_binary_exits_two [fs, process, env, error] { |ctx|
  let cli = ctx.file.parent() / "cli.xsh"
  let result = run.capture --text --timeout=30s PATH=${ctx.temp_root} ${ctx.xsh_bin} $cli loc snapshot
  assert result.status.exit_code()? == 2
  assert result.stderr.starts_with("repomod loc: `loc` is required")
}

# Reports the lines of `file` at each revision as XSH, reading them from git as loc does.
const counting_loc = r"""#!/bin/sh
if [ "$1" = --version ]; then echo 'loc 2'; exit; fi
side() {
  n=$(git show "$1:file" | wc -l | tr -d ' ') || exit 1
  printf '{"file_count":1,"lines":{"total":%s,"code":%s,"comment":0,"blank":0,"shebang":0}}' "$n" "$n"
}
from=$(git show "$2:file") || exit 1
to=$(git show "$4:file") || exit 1
printf '{"languages":[{"name":"XSH","from":%s,"to":%s},{"name":"Zig","from":null,"to":%s}],"totals":{"from":{},"to":{}}}' "$(side "$2")" "$(side "$4")" "$(side "$4")"
"""

proc commit_lines(repo: Path, content: Str, date: Str) -> Result[Str, Error] {
  (repo / "file").write(content)
  run git -C $repo add file
  run GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git -C $repo -c user.name=test -c "user.email=test@example.invalid" commit -qm change
  Ok((run.text git -C $repo rev-parse HEAD).trim())
}

proc published(repo: Path) {
  run git -C $repo update-ref refs/remotes/origin/main HEAD
  run git -C $repo symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}

proc code(payload: intent.Object?) -> Result[Int, Error] {
  let languages = intent.field(payload.require()?, "languages").require(List[intent.Object])?
  intent.field(intent.object_at(languages[0], "lines")?, "code").require()
}

proc counted(ctx: TestContext, date: Str) -> Result[loc.Inspection, Error] {
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  (bin / "loc").write(counting_loc)
  run chmod +x ${bin / "loc"}
  let root = ctx.temp_root / "fleet"
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let overlay = {REPOMOD_ROOT: f"{root}", PATH: f"{bin}:" + (e"PATH" ?? "")}
  let found = env (overlay) { loc.snapshot(data, ["acme/active"], ctx.temp_root / "counts", false, 1, date)? }?
  Ok(found.repositories[0])
}

test counts_the_default_branch_whatever_is_checked_out [fs, process, env, error] { |ctx|
  let repo = ctx.temp_root / "fleet/active"
  repo.mkdir()
  run git -C $repo init -q
  let old = commit_lines(repo, "1\n", "2026-02-27T12:00:00Z")?
  let last = commit_lines(repo, "1\n2\n", "2026-02-28T23:59:59Z")?
  let first_after = commit_lines(repo, "1\n2\n3\n", "2026-03-01T00:00:01Z")?
  let head = commit_lines(repo, "1\n2\n3\n4\n", "2026-05-01T00:00:00Z")?
  published(repo)
  run git -C $repo checkout -q -b feature $old
  let _ = commit_lines(repo, "1\n2\n3\n4\n5\n6\n7\n", "2026-05-02T00:00:00Z")?
  (repo / "file").write("dirty\n")

  let row = counted(ctx, "2026-03-01")?
  assert row.state == .Complete, row.error ?? ""
  assert row.commit == head and code(row.payload)? == 4
  let baseline = row.baseline.require(loc.Baseline)?
  assert baseline.state == .Counted and baseline.commit == last and baseline.commit != first_after
  assert code(baseline.payload)? == 2
  assert intent.field(baseline.payload.require()?, "languages").require(List[intent.Object])?.len() == 1
  assert intent.field(row.payload.require()?, "languages").require(List[intent.Object])?.len() == 2
  assert (repo / "file").read_text()? == "dirty\n"
  let branch = run.text git -C $repo branch --show-current
  assert branch.trim() == "feature"
}

test a_repository_created_later_or_shallow_has_no_earlier_count [fs, process, env, error] { |ctx|
  let origin = ctx.temp_root / "origin"
  origin.mkdir()
  run git -C $origin init -q -b main
  let _ = commit_lines(origin, "1\n", "2026-01-01T00:00:00Z")?
  let _ = commit_lines(origin, "1\n2\n", "2026-05-01T00:00:00Z")?
  let repo = ctx.temp_root / "fleet/active"
  run git clone -q $origin $repo
  let created = counted(ctx, "2025-01-01")?
  assert created.state == .Complete, created.error ?? ""
  assert created.baseline.require(loc.Baseline)?.state == .Absent

  repo.remove()
  let source = f"file://{origin}"
  run git clone -q --depth 1 $source $repo
  let shallow = counted(ctx, "2026-03-01")?
  assert shallow.state == .Complete and code(shallow.payload)? == 2
  assert shallow.baseline.require(loc.Baseline)?.state == .Unknown
}

test a_partial_clone_fetches_what_it_lacks_or_says_so [fs, process, env, error] { |ctx|
  let origin = ctx.temp_root / "origin"
  origin.mkdir()
  run git -C $origin init -q -b main
  run git -C $origin config uploadpack.allowFilter true
  run git -C $origin config uploadpack.allowAnySHA1InWant true
  let _ = commit_lines(origin, "1\n", "2026-01-01T00:00:00Z")?
  let _ = commit_lines(origin, "1\n2\n", "2026-05-01T00:00:00Z")?
  let repo = ctx.temp_root / "fleet/active"
  let source = f"file://{origin}"
  run git clone -q --filter=blob:none $source $repo
  let away = ctx.temp_root / "away"
  origin.rename(to: away)
  let cut_off = counted(ctx, "2026-03-01")?
  assert cut_off.state == .Complete and code(cut_off.payload)? == 2
  assert cut_off.baseline.require(loc.Baseline)?.state == .Unknown

  away.rename(to: origin)
  let whole = counted(ctx, "2026-03-01")?
  let baseline = whole.baseline.require(loc.Baseline)?
  assert baseline.state == .Counted and code(baseline.payload)? == 1
}

test the_baseline_date_is_a_month_start_three_months_back {
  assert loc.baseline_date(2026, 12) == "2026-09-01"
  assert loc.baseline_date(2027, 3) == "2026-12-01"
  assert loc.baseline_date(2027, 1) == "2026-10-01"
}

test unchanged_commits_are_not_counted_again [fs, process, env, error] { |ctx|
  let repo = ctx.temp_root / "fleet/active"
  repo.mkdir()
  run git -C $repo init -q
  let _ = commit_lines(repo, "1\n", "2026-01-01T00:00:00Z")?
  let _ = commit_lines(repo, "1\n2\n", "2026-05-01T00:00:00Z")?
  published(repo)
  let first = counted(ctx, "2026-03-01")?
  let file = ctx.temp_root / "counts/repos/acme/active.json"
  file.write(file.read_text()?.replace("\"code\": 2", with: "\"code\": 77"))
  assert code(counted(ctx, "2026-03-01")?.payload)? == 77
  assert code(counted(ctx, "2026-04-01")?.payload)? == 2
  assert counted(ctx, "2026-04-01")?.baseline.require(loc.Baseline)?.commit == first.baseline.require(loc.Baseline)?.commit
  file.write(file.read_text()?.replace("\"code\": 2", with: "\"code\": 77").replace("loc 2", with: "loc 1"))
  assert code(counted(ctx, "2026-04-01")?.payload)? == 2
  let _ = commit_lines(repo, "1\n2\n3\n", "2026-05-02T00:00:00Z")?
  published(repo)
  assert code(counted(ctx, "2026-04-01")?.payload)? == 3
}
