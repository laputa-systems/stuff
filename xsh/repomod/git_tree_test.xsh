##! Git tree and batch object reading.

use git_tree

const id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const id2 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

test parse_tree_filters_and_sorts [error] {
  let records = bytes.concat(
    [
      bytes.from_text(f"100644 blob {id}\tz.txt\0"),
      bytes.from_text(f"100755 blob {id}\ty.sh\0"),
      bytes.from_text(f"120000 blob {id2}\ta-link\0"),
      bytes.from_text(f"160000 commit {id}\tmod\0"),
      bytes.from_text(f"040000 tree {id}\tdir\0"),
      bytes.from_text(f"100644 blob {id}\t"),
      b"\xff\0",
    ],
  )
  let entries = git_tree.parse_tree(records)?
  assert [item.path for item in entries] == ["a-link", "mod", "y.sh", "z.txt"]
  assert [item.kind for item in entries] == ["symlink", "gitlink", "blob", "blob"]
  assert [item.executable for item in entries] == [false, false, true, false]
  assert git_tree.parse_tree(b"broken\0") is Err(_)
  assert git_tree.parse_tree(b"not enough\tpath\0") is Err(_)
  assert git_tree.parse_tree(b"100644 blob ABC\tpath\0") is Err(_)
}

test parse_sizes_skips_missing_objects_and_rejects_malformed_lines [error] {
  let listing = bytes.from_text(f"{id} blob 12\n{id2} missing\n")
  let sizes = git_tree.parse_sizes(listing, [id, id2])?
  assert sizes.get(id)? == 12
  assert ! (id2 in sizes)
  assert git_tree.parse_sizes(bytes.from_text(f"{id} blob 12\n"), [id, id2]) is Err(_)
  assert git_tree.parse_sizes(bytes.from_text(f"{id2} blob 1\n"), [id]) is Err(_)
  assert git_tree.parse_sizes(bytes.from_text(f"{id} commit 1\n"), [id]) is Err(_)
  assert git_tree.parse_sizes(bytes.from_text(f"{id} blob -1\n"), [id]) is Err(_)
  assert git_tree.parse_sizes(b"", [])?.is_empty()
}

test parse_batch_binary_empty_and_rejections [error] {
  let valid = bytes.concat([bytes.from_text(f"{id} blob 3\n"), b"\0\xffx\n", bytes.from_text(f"{id2} blob 0\n\n")])
  let blobs = git_tree.parse_batch(valid, [id, id2])?
  assert blobs.get(id)? == b"\0\xffx"
  assert blobs.get(id2)? == b""
  assert git_tree.parse_batch(b"", [id]) is Err(_)
  assert git_tree.parse_batch(bytes.from_text(f"{id} missing\n"), [id]) is Err(_)
  assert git_tree.parse_batch(bytes.from_text(f"{id2} blob 0\n\n"), [id]) is Err(_)
  assert git_tree.parse_batch(bytes.from_text(f"{id} commit 0\n\n"), [id]) is Err(_)
  assert git_tree.parse_batch(bytes.from_text(f"{id} blob -1\n"), [id]) is Err(_)
  assert git_tree.parse_batch(bytes.from_text(f"{id} blob 4\nabc"), [id]) is Err(_)
  assert git_tree.parse_batch(bytes.from_text(f"{id} blob 3\nabcX"), [id]) is Err(_)
}

test committed_tree_is_independent_of_worktree [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  (root / "Cargo.toml").write("[package]\nname = 'demo'\n")
  (root / "binary").write(b"\0\xff\n")
  (root / "link").symlink(to: p"Cargo.toml")
  run git -C $root add .
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  (root / "Cargo.toml").write("modified\n")
  let commit = git_tree.default_commit(root)?
  let entries = git_tree.tree_entries(root, commit)?
  assert [entry.path for entry in entries] == ["Cargo.toml", "binary", "link"]
  assert [entry.kind for entry in entries] == ["blob", "blob", "symlink"]
  let blobs = git_tree.read_blobs(root, [entries[0].object_id, entries[1].object_id, entries[1].object_id])?
  assert blobs.len() == 2
  assert blobs.get(entries[0].object_id)? == bytes.from_text("[package]\nname = 'demo'\n")
  assert blobs.get(entries[1].object_id)? == b"\0\xff\n"
  assert git_tree.read_blobs(root, [])?.is_empty()
  let sizes = git_tree.blob_sizes(
    root,
    [entries[0].object_id, entries[1].object_id, "0000000000000000000000000000000000000000"],
  )?
  assert sizes.get(entries[0].object_id)? == bytes.from_text("[package]\nname = 'demo'\n").len()
  assert sizes.get(entries[1].object_id)? == 3
  assert sizes.len() == 2
  assert git_tree.blob_sizes(root, [])?.is_empty()
  assert git_tree.fetch_blobs(root, [])?
  assert ! git_tree.fetch_blobs(root, ["0000000000000000000000000000000000000000"])?
  assert git_tree.fetch_blobs(root, ["HEAD"]) is Err(_)
  assert git_tree.blob_sizes(root, ["HEAD"]) is Err(_)
  assert git_tree.read_blobs(root, ["HEAD"]) is Err(_)
  assert git_tree.read_blobs(root, ["0000000000000000000000000000000000000000"]) is Err(_)
}

test every_git_operation_disables_lazy_fetch [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  (root / "file").write("hello\n")
  run git -C $root add file
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let real = process.which("git")?
  let bin = root / "bin"
  bin.mkdir()
  let wrapper = bin / "git"
  let log = root / "log"
  let code = """
    #!/bin/sh
    printf '%s\\n' \"\$GIT_NO_LAZY_FETCH\" >> \"\$GIT_TEST_LOG\"
    exec \"\$GIT_TEST_REAL\" \"\$@\"

    """
  wrapper.write(code, mode: 0o755)
  env ({PATH: f"{bin}:" + (e"PATH" ?? ""), GIT_TEST_REAL: f"{real}", GIT_TEST_LOG: f"{log}"}) {
    let commit = git_tree.default_commit(root)?
    let entries = git_tree.tree_entries(root, commit)?
    assert git_tree.read_blobs(root, [entries[0].object_id])?.len() == 1
  }
  assert log.read_text()? == "1\n1\n1\n"
}

test sha256_git_repositories [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q --object-format=sha256
  (root / "file").write("content")
  run git -C $root add file
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let commit = git_tree.default_commit(root)?
  assert commit.count_chars() == 64
  let entries = git_tree.tree_entries(root, commit)?
  assert entries[0].object_id.count_chars() == 64
  assert git_tree.read_blobs(root, [entries[0].object_id])?.get(entries[0].object_id)? == bytes.from_text("content")
}

test protocol_errors_report_the_failed_condition [error] {
  let truncated_header = git_tree.parse_batch(b"incomplete", [id])
  if let Err(problem) = truncated_header {
    assert problem.message == "git cat-file returned a truncated header"
  } else {
    fail "accepted truncated header"
  }

  let missing = git_tree.parse_batch(bytes.from_text(f"{id} missing\n"), [id])
  if let Err(problem) = missing {
    assert problem.message == f"missing Git object: {id}"
  } else {
    fail "accepted missing object"
  }

  let invalid_size = git_tree.parse_batch(bytes.from_text(f"{id} blob -1\n"), [id])
  if let Err(problem) = invalid_size {
    assert problem.message.starts_with("git cat-file returned an invalid size:")
  } else {
    fail "accepted negative object size"
  }

  let malformed = git_tree.parse_batch(bytes.from_text(f"{id} blob 3\nabcX"), [id])
  if let Err(problem) = malformed {
    assert problem.message == f"git cat-file returned a malformed object: {id}"
  } else {
    fail "accepted missing delimiter"
  }
}

test unavailable_origin_and_non_blob_are_refused [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  run git -C $root init -q
  let missing = git_tree.default_commit(root)
  if let Err(problem) = missing {
    assert problem.message.starts_with("cannot resolve refs/remotes/origin/HEAD:")
  } else {
    fail "accepted missing origin"
  }

  (root / "file").write("content")
  run git -C $root add file
  run git -C $root -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm snapshot
  run git -C $root update-ref refs/remotes/origin/main HEAD
  run git -C $root symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let commit = git_tree.default_commit(root)?
  let wrong_type = git_tree.read_blobs(root, [commit])
  if let Err(problem) = wrong_type {
    assert problem.message.starts_with("git cat-file returned an unexpected header:")
  } else {
    fail "accepted non-blob object"
  }

  let invalid_id = git_tree.read_blobs(root, ["not-a-hash"])
  if let Err(problem) = invalid_id {
    assert problem.message == "invalid Git object id: 'not-a-hash'"
  } else {
    fail "accepted invalid object id"
  }
}

test rejects_invalid_origin_object_id [fs, process, env, error] { |ctx|
  let bin = ctx.temp_root / "bin"
  bin.mkdir()
  let executable = bin / "git"
  executable.write("#!/bin/sh\nprintf 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\\n'\n", mode: 0o755)
  env ({PATH: f"{bin}:" + (e"PATH" ?? "")}) {
    let result = git_tree.default_commit(ctx.temp_root)
    if let Err(problem) = result {
      assert problem.message == "git returned an invalid origin/HEAD object id"
    } else {
      fail "accepted invalid origin ID"
    }
  }?
}
