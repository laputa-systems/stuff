##! Line-count snapshot serialization and inventory behavior.

use fleet.intent
use loc

const january = loc.Window(since: "2026-01-01", through: "2026-01-02")

test sorted_serialization_matches_python {
  let value: intent.Object = {z: [1, 2], a: {b: "é", a: null}}
  assert loc.render(value, 0, false)? == "{\"a\":{\"a\":null,\"b\":\"é\"},\"z\":[1,2]}"
  assert loc.render(value, 0, true)? == "{\n \"a\": {\n  \"a\": null,\n  \"b\": \"é\"\n },\n \"z\": [\n  1,\n  2\n ]\n}"
}

test missing_checkout_and_filtered_retention [fs, process, env, time, error] { |ctx|
  let output = ctx.temp_root / "counts"
  let root = ctx.temp_root / "fleet"
  root.mkdir()
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let overlay = {REPOMOD_ROOT: f"{root}"}
  let result = env (overlay) { loc.snapshot(data, ["acme/first", "acme/second"], output, false, 2, january)? }?
  assert result.repositories.len() == 2
  assert result.repositories[0].state == .Unavailable
  let again = env (overlay) { loc.snapshot(data, ["acme/first"], output, true, 1, january)? }?
  assert again.deleted.is_empty()
  assert (output / "repos" / "acme" / "second.json").is_file()?
  let full = env (overlay) { loc.snapshot(data, ["acme/first"], output, false, 1, january)? }?
  assert full.deleted.len() == 1
  assert ! (output / "repos" / "acme" / "second.json").exists()?
}

test complete_snapshot_is_fixed_point [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root / "fleet"
  let repo = root / "active"
  let bin = ctx.temp_root / "bin"
  repo.mkdir()
  bin.mkdir()
  let fake = bin / "loc"
  fake.write(
    "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 2'; else shift 4; for tree; do echo '{\"revision\":\"'$tree'\",\"totals\":{},\"languages\":[{\"name\":\"XSH\",\"file_count\":1,\"lines\":{\"total\":1,\"code\":1,\"comment\":0,\"blank\":0,\"shebang\":0}}]}'; done | paste -sd, - | sed 's/^/{\"revisions\":[/; s/$/]}/'; fi\n",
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
  let first = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, january)? }?
  assert first.repositories[0].state == .Complete, first.repositories[0].error ?? "missing error"
  assert first.written.len() == 2
  let second = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, january)? }?
  assert second.written.is_empty()
  let old_index = (output / "index.json").read_text()?
  (repo / "file").write("changed")
  let added = run.capture --text git -C $repo add file
  assert added.status.ok
  let next = run.capture --text git -C $repo -c user.name=test -c "user.email=test@example.invalid" commit -qm next
  assert next.status.ok
  let updated = run.capture --text git -C $repo update-ref refs/remotes/origin/main HEAD
  assert updated.status.ok
  let changed = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, january)? }?
  assert changed.written.len() == 1
  assert (output / "index.json").read_text()? == old_index
  let row = codec.decode("json", (output / "repos" / "acme" / "active.json").read_text()?)?.require(intent.Object)?
  let payload = intent.field(row, "loc").require(intent.Object)?
  assert intent.field(payload, "paths").require(List[Str])? == ["acme/active"]

  fake.write(
    "#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 3'; else echo 'cannot read a file' >&2; exit 1; fi\n",
  )
  let failure = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, january)? }?
  assert failure.repositories[0].state == .Failed
  assert failure.repositories[0].error == "cannot read a file"
  fake.write("#!/bin/sh\nif [ \"$1\" = --version ]; then echo 'loc 3'; else echo 'not json'; fi\n")
  let invalid = env (overlay) { loc.snapshot(data, ["acme/active"], output, false, 1, january)? }?
  assert invalid.repositories[0].state == .Failed
  assert "loc produced invalid JSON" in (invalid.repositories[0].error ?? "")
}

test checkout_symlink_is_refused [fs, process, env, time, error] { |ctx|
  let root = ctx.temp_root / "fleet"
  root.mkdir()
  let link = root / "linked"
  let made = run.capture --text ln -s $root $link
  assert made.status.ok
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let overlay = {REPOMOD_ROOT: f"{root}"}
  env (overlay) {
    let attempt = loc.snapshot(data, ["acme/linked"], ctx.temp_root / "counts", false, 1, january)
    assert attempt is Err(_)
  }?
}

test a_loc_without_revisions_exits_two [fs, process, env, error] { |ctx|
  let old = ctx.temp_root / "loc"
  old.write("#!/bin/sh\necho \"unexpected argument '--help' found\" >&2\nexit 2\n")
  run chmod +x $old
  let cli = ctx.file.parent() / "cli.xsh"
  let result = run.capture --text --timeout=120s PATH=f"{ctx.temp_root}:/usr/bin:/bin" ${ctx.xsh_bin} $cli loc snapshot
  assert result.status.exit_code()? == 2
  assert "has no `revisions` command" in result.stderr
}

test missing_loc_binary_exits_two [fs, process, env, time, error] { |ctx|
  let cli = ctx.file.parent() / "cli.xsh"
  let result = run.capture --text --timeout=120s PATH=${ctx.temp_root} ${ctx.xsh_bin} $cli loc snapshot
  assert result.status.exit_code()? == 2
  assert result.stderr.starts_with("repomod loc: `loc` is required")
}

# Reports the lines of `file` in each tree as XSH, reading them from git as loc does, and logs the trees it was given.
const counting_loc = r"""#!/bin/sh
if [ "$1" = --version ]; then echo 'loc 2'; exit; fi
[ "$1 $2 $3 $4" = 'revisions --no-config --output json-compact' ] || exit 2
shift 4
echo "$#" >> "$COUNTED"
separator=
printf '{"revisions":['
for tree; do
  n=$(git show "$tree:file" | wc -l | tr -d ' ') || exit 1
  printf '%s{"revision":"%s","totals":{},"languages":[{"name":"XSH","file_count":1,"lines":{"total":%s,"code":%s,"comment":0,"blank":0,"shebang":0}}]}' "$separator" "$tree" "$n" "$n"
  separator=,
done
printf ']}'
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

proc counted(ctx: TestContext, since: Str, through: Str) -> Result[loc.Inspection, Error] {
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  (bin / "loc").write(counting_loc)
  run chmod +x ${bin / "loc"}
  let root = ctx.temp_root / "fleet"
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let overlay = {
    REPOMOD_ROOT: f"{root}",
    COUNTED: f"{ctx.temp_root / "counted"}",
    PATH: f"{bin}:" + (e"PATH" ?? ""),
  }
  let window = loc.Window(since:, through:)
  let found = env (overlay) { loc.snapshot(data, ["acme/active"], ctx.temp_root / "counts", false, 1, window)? }?
  Ok(found.repositories[0])
}

# How many trees each run of loc was given since the last call.
proc runs(ctx: TestContext) -> Result[List[Str], Error] {
  let log = ctx.temp_root / "counted"
  return Ok([]) unless log.exists()
  let found = log.read_text()?.trim().split("\n")
  log.remove()
  Ok(found)
}

# Each step as "date lines", or "date unknown".
proc steps(row: loc.Inspection) -> Result[List[Str], Error] {
  assert row.state == .Complete, row.error ?? ""
  Ok([
    step.date + " " + (if let known = step.code { f"{known.get("XSH") ?? 0}" } else { "unknown" })
    for step in row.history.require(loc.History)?.steps
  ])
}

proc checkout_at(ctx: TestContext) -> Result[Path, Error] {
  let repo = ctx.temp_root / "fleet/active"
  repo.mkdir()
  run git -C $repo init -q -b main
  Ok(repo)
}

test a_day_starts_from_the_last_commit_before_it_whatever_is_checked_out [fs, process, env, time, error] { |ctx|
  let repo = checkout_at(ctx)?
  let old = commit_lines(repo, "1\n", "2026-02-20T12:00:00Z")?
  let last = commit_lines(repo, "1\n2\n", "2026-02-28T23:59:59Z")?
  let _ = commit_lines(repo, "1\n2\n3\n", "2026-03-01T00:00:01Z")?
  let _ = commit_lines(repo, "1\n2\n3\n4\n5\n6\n", "2026-03-01T18:00:00Z")?
  let _ = commit_lines(repo, "1\n2\n", "2026-03-04T09:00:00Z")?
  let head = commit_lines(repo, "1\n2\n3\n4\n", "2026-03-06T00:00:01Z")?
  published(repo)
  run git -C $repo checkout -q -b feature $old
  let _ = commit_lines(repo, "1\n2\n3\n4\n5\n6\n7\n", "2026-03-02T00:00:00Z")?
  (repo / "file").write("dirty\n")

  let row = counted(ctx, "2026-03-01", "2026-03-06")?
  assert row.commit == head and code(row.payload)? == 4
  assert steps(row)? == ["2026-03-01 2", "2026-03-02 6", "2026-03-05 2"]
  assert row.history.require(loc.History)?.steps[0].commit == last
  # The first and last steps share a tree, so loc is given three: that one, the head and the peak.
  assert runs(ctx)? == ["3"]
  assert (repo / "file").read_text()? == "dirty\n"
  let branch = run.text git -C $repo branch --show-current
  assert branch.trim() == "feature"
}

test only_the_first_parent_counts [fs, process, env, time, error] { |ctx|
  let repo = checkout_at(ctx)?
  let _ = commit_lines(repo, "1\n", "2026-03-01T12:00:00Z")?
  run git -C $repo checkout -q -b side
  let _ = commit_lines(repo, "1\n2\n3\n", "2026-03-02T12:00:00Z")?
  run git -C $repo checkout -q main
  let date = "2026-03-04T12:00:00Z"
  run GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git -C $repo -c user.name=test -c "user.email=test@example.invalid" merge -q --no-ff -m merge side
  published(repo)
  assert steps(counted(ctx, "2026-03-01", "2026-03-06")?)? == ["2026-03-02 1", "2026-03-05 3"]
}

test a_later_repository_has_no_step_before_it_and_a_shallow_one_is_unknown [fs, process, env, time, error] { |ctx|
  let origin = ctx.temp_root / "origin"
  origin.mkdir()
  run git -C $origin init -q -b main
  let _ = commit_lines(origin, "1\n", "2026-01-01T00:00:00Z")?
  let _ = commit_lines(origin, "1\n2\n", "2026-05-01T12:00:00Z")?
  let repo = ctx.temp_root / "fleet/active"
  run git clone -q $origin $repo
  assert steps(counted(ctx, "2025-12-30", "2026-01-03")?)? == ["2026-01-02 1"]

  repo.remove()
  let source = f"file://{origin}"
  run git clone -q --depth 1 $source $repo
  let shallow = counted(ctx, "2026-04-29", "2026-05-03")?
  assert code(shallow.payload)? == 2
  assert steps(shallow)? == ["2026-04-29 unknown", "2026-05-02 2"]
  assert shallow.history.require(loc.History)?.steps[0].error == "the checkout is shallow"
}

test a_partial_clone_fetches_what_every_day_lacks_at_once_or_says_so [fs, process, env, time, error] { |ctx|
  let origin = ctx.temp_root / "origin"
  origin.mkdir()
  run git -C $origin init -q -b main
  run git -C $origin config uploadpack.allowFilter true
  run git -C $origin config uploadpack.allowAnySHA1InWant true
  let _ = commit_lines(origin, "1\n", "2026-03-01T12:00:00Z")?
  let _ = commit_lines(origin, "1\n2\n3\n", "2026-03-02T12:00:00Z")?
  let _ = commit_lines(origin, "1\n2\n", "2026-03-03T12:00:00Z")?
  # With bitmaps the server works out, as GitHub does, which files the commits it is told of imply.
  run git -C $origin repack -adbq
  let repo = ctx.temp_root / "fleet/active"
  let source = f"file://{origin}"
  run git clone -q --filter=blob:none $source $repo
  let away = ctx.temp_root / "away"
  origin.rename(to: away)
  let cut_off = counted(ctx, "2026-03-02", "2026-03-05")?
  assert code(cut_off.payload)? == 2
  assert steps(cut_off)? == ["2026-03-02 unknown", "2026-03-03 unknown", "2026-03-04 2"]

  away.rename(to: origin)
  let trace = ctx.temp_root / "trace"
  let whole = env ({GIT_TRACE: f"{trace}"}) { counted(ctx, "2026-03-02", "2026-03-05")? }?
  assert steps(whole)? == ["2026-03-02 1", "2026-03-03 3", "2026-03-04 2"]
  assert [line for line in trace.read_text()?.split("\n") if "built-in: git fetch" in line].len() == 1
}

test a_history_starts_on_a_month_three_months_back {
  assert loc.history_start(2026, 12) == "2026-09-01"
  assert loc.history_start(2027, 3) == "2026-12-01"
  assert loc.history_start(2027, 1) == "2026-10-01"
}

test only_new_trees_are_counted [fs, process, env, time, error] { |ctx|
  let repo = checkout_at(ctx)?
  let _ = commit_lines(repo, "1\n", "2026-03-01T12:00:00Z")?
  let _ = commit_lines(repo, "1\n2\n", "2026-03-03T12:00:00Z")?
  published(repo)
  let first = counted(ctx, "2026-03-02", "2026-03-03")?
  assert steps(first)? == ["2026-03-02 1"] and runs(ctx)? == ["2"]
  let file = ctx.temp_root / "counts/repos/acme/active.json"
  assert steps(counted(ctx, "2026-03-02", "2026-03-04")?)? == ["2026-03-02 1", "2026-03-04 2"]
  assert runs(ctx)?.is_empty()
  let settled = file.read_text()?
  let later = counted(ctx, "2026-03-02", "2026-03-20")?
  assert later.reused and steps(later)? == ["2026-03-02 1", "2026-03-04 2"]
  assert runs(ctx)?.is_empty() and file.read_text()? == settled
  assert steps(counted(ctx, "2026-03-04", "2026-03-20")?)? == ["2026-03-04 2"] and runs(ctx)?.is_empty()

  let _ = commit_lines(repo, "1\n2\n3\n", "2026-03-20T12:00:00Z")?
  published(repo)
  let grown = counted(ctx, "2026-03-04", "2026-03-21")?
  assert steps(grown)? == ["2026-03-04 2", "2026-03-21 3"] and code(grown.payload)? == 3
  assert runs(ctx)? == ["1"]
  assert counted(ctx, "2026-03-04", "2026-03-22")?.reused

  file.write(file.read_text()?.replace("revisions --no-config", with: "revisions"))
  assert ! counted(ctx, "2026-03-04", "2026-03-22")?.reused and runs(ctx)? == ["2"]
  file.write(file.read_text()?.replace("loc 2", with: "loc 1"))
  assert ! counted(ctx, "2026-03-04", "2026-03-22")?.reused and runs(ctx)? == ["2"]
}

test a_new_day_changes_one_line_and_a_filtered_run_keeps_the_recorded_days [fs, process, env, time, error] { |ctx|
  let repo = checkout_at(ctx)?
  let _ = commit_lines(repo, "1\n", "2026-03-01T12:00:00Z")?
  published(repo)
  let _ = counted(ctx, "2026-03-02", "2026-03-02")?
  let index = ctx.temp_root / "counts/index.json"
  assert "\"through\": \"2026-03-02\"" in index.read_text()?
  let before = (ctx.temp_root / "counts/repos/acme/active.json").read_text()?
  assert [line for line in before.split("\n") if "2026-03-02" in line and "\"code\":{\"XSH\":1}" in line].len() == 1
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root / "fleet"}", personal_owner: "acme"}}
  let overlay = {REPOMOD_ROOT: f"{ctx.temp_root / "fleet"}", COUNTED: "/dev/null", PATH: f"{ctx.temp_root / "bin"}:" + (e"PATH" ?? "")}
  let _ = commit_lines(repo, "1\n2\n", "2026-03-02T12:00:00Z")?
  published(repo)
  let window = loc.Window(since: "2026-03-05", through: "2026-03-09")
  let _ = env (overlay) { loc.snapshot(data, ["acme/active"], ctx.temp_root / "counts", true, 1, window)? }?
  assert "\"through\": \"2026-03-02\"" in index.read_text()?
  let after = (ctx.temp_root / "counts/repos/acme/active.json").read_text()?
  assert "\"since\": \"2026-03-02\"" in after and "\"XSH\":2" not in after
}
