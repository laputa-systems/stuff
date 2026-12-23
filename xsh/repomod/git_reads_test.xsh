##! Reading a checkout's default commit and listed files.

use git_reads

test default_commit_reads_origin_head_and_explains_its_absence [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  if let Err(problem) = git_reads.default_commit(root) {
    assert problem.message.starts_with("git cannot resolve refs/remotes/origin/HEAD to a commit:")
  } else {
    fail "accepted a checkout without origin/HEAD"
  }

  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -q --allow-empty -m snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  assert git_reads.default_commit(root)? == (run.text git -C $root rev-parse HEAD).trim()
}

test listing_names_files_and_refuses_one_that_is_not_utf8 [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  (root / "a b").write("")
  (root / "c\nd").write("")
  run git -C $root add .
  assert git_reads.listed(root)? == ["a b", "c\nd"]
  assert git_reads.listed(root, ["--", "c*"])? == ["c\nd"]
  let id = (run.text git -C $root rev-parse ":a b").trim()
  let record = bytes.concat([bytes.from_text(f"100644 {id}\t"), b"bad\xff\0"])
  run git -C $root update-index -z --index-info < $record
  if let Err(problem) = git_reads.listed(root) {
    assert problem.message.starts_with("git ls-files returned a path that is not UTF-8: bad")
  } else {
    fail "dropped a name that is not UTF-8"
  }
}
