##! Merged ticket validation against the owned `todo` tool, which CI links beside `workflow-lint`.

use todo_check

proc tool_path() -> Result[Str, Error] {
  let found = process.which("todo") ?? { |_| process.which("workflow-lint")?.resolve()? }
  Ok(f"{found.parent()}:{e"PATH"?}")
}

pure ticket(id: Int, priority: Str) -> Str {
  f"### TST-{id} · {priority} · Ticket {id}\n\n- **Area:** a{id}\n- **Where:** w{id}\n- **Problem:** p{id}\n- **Recommendation:** r{id}\n- **Fix with:** none\n- **Effort:** S\n\n"
}

pure backlog(next: Int, tickets: List[Str]) -> Str {
  f"Prefix: TST\nNext: {next}\n\n## Tickets\n\n" + tickets.join("").trim() + "\n"
}

proc git(root: Path, arguments: List[Str]) {
  let result = run.capture --text --timeout=30s git -c user.name=test -c "user.email=test@example.invalid" -C $root \
    @arguments
  fail f"git {arguments.join(" ")}: {result.stderr}" unless result.status.ok
  Ok()
}

proc commit(root: Path, source: Str) {
  (root / "TODO.md").write(source)
  git(root, ["add", "TODO.md"])
  git(root, ["commit", "-qm", "docs(todo): edit the backlog"])
}

## Two branches of one backlog, each valid alone; HEAD is the second.
proc branches(root: Path, base: Str, first: Str, second: Str) {
  root.mkdir()
  git(root, ["init", "-q", "--initial-branch=main"])
  commit(root, base)
  git(root, ["checkout", "-qb", "second"])
  commit(root, second)
  git(root, ["checkout", "-q", "main"])
  commit(root, first)
  assert todo_check.problems(root, null)?.is_empty()
  git(root, ["checkout", "-q", "second"])
}

test a_clean_merge_with_reused_or_twice_moved_tickets_is_refused [fs, process, env, error] { |ctx|
  let one = ticket(1, "P1")
  let two = ticket(2, "P2")
  let three = ticket(3, "P3")
  let four = ticket(4, "P4")
  env ({PATH: tool_path()?}) {
    let filed = ctx.temp_root / "filed"
    branches(
      filed,
      backlog(5, [one, two, three, four]),
      backlog(6, [one, ticket(5, "P1"), two, three, four]),
      backlog(6, [one, two, three, four, ticket(5, "P4")]),
    )
    assert todo_check.problems(filed, null)?.is_empty()
    let reused = todo_check.problems(filed, "main")?
    assert reused.len() == 1 and reused[0].starts_with("TODO.md merged into main: TST-5: duplicate ID"), reused.join(";")

    let moved = ctx.temp_root / "moved"
    branches(
      moved,
      backlog(6, [one, two, ticket(5, "P3"), four]),
      backlog(6, [one, ticket(5, "P1"), two, four]),
      backlog(6, [one, two, four, ticket(5, "P4")]),
    )
    let twice = todo_check.problems(moved, "main")?
    assert twice.len() == 1 and "TST-5: duplicate ID" in twice[0], twice.join(";")
  }?
}

test a_retired_backlog_has_nothing_to_check [fs, process, env, error] { |ctx|
  let root = ctx.temp_root / "retired"
  root.mkdir()
  git(root, ["init", "-q", "--initial-branch=main"])
  env ({PATH: tool_path()?}) {
    commit(root, backlog(2, [ticket(1, "P1")]))
    git(root, ["checkout", "-qb", "retire"])
    git(root, ["rm", "-q", "TODO.md"])
    git(root, ["commit", "-qm", "docs(todo): retire the backlog"])
    assert todo_check.problems(root, null)?.is_empty()
    assert todo_check.problems(root, "main")?.is_empty()
    git(root, ["checkout", "-q", "main"])
    commit(root, backlog(3, [ticket(1, "P1"), ticket(2, "P2")]))
    git(root, ["checkout", "-q", "retire"])
    assert todo_check.problems(root, "main") is Err(_), "an edit on main must not vanish with the file"
  }?
}

test invalid_records_and_order_are_reported [fs, process, env, error] { |ctx|
  let file = ctx.temp_root / "TODO.md"
  env ({PATH: tool_path()?}) {
    file.write(backlog(3, [ticket(2, "P2"), ticket(1, "P1")]))
    assert todo_check.problems(ctx.temp_root, null)? == ["TODO.md: tickets are not ordered by priority and ID"]
    file.write(backlog(2, [ticket(1, "P1").replace("- **Fix with:**", with: "- **Progress:** half\n- **Fix with:**")]))
    let unknown = todo_check.problems(ctx.temp_root, null)?
    assert unknown.len() == 1 and "unknown field \"Progress\"" in unknown[0], unknown.join(";")
    file.write(backlog(2, [ticket(1, "P1")]))
    assert todo_check.problems(ctx.temp_root, null)?.is_empty()
  }?
}

test a_tool_that_cannot_start_says_why [fs, process, env, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  (bin / "todo").write("#!/bin/sh\necho 'todo: cannot download its runtime' >&2\nexit 1\n", mode: 0o755)
  (ctx.temp_root / "TODO.md").write(backlog(2, [ticket(1, "P1")]))
  env ({PATH: f"{bin}:{e"PATH"?}"}) {
    let said = match todo_check.problems(ctx.temp_root, null) {
      Ok(_) => "passed"
      Err(problem) => problem.message
    }
    assert said == "todo check: todo: cannot download its runtime", said
  }?
}
