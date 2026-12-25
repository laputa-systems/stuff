##! Checkout walks report what they cannot read and keep the documented skips.

use checkout_tree

proc put(root: Path, relative: Str) {
  (root / relative).parent().mkdir()
  (root / relative).write("x\n")
  Ok()
}

test walk_order_skips_and_depth { |ctx|
  let root = test.temp_dir(ctx, name: "walk")?
  for file in ["b/two", "a/deep/er/three", "z", "vendor/v", "build/out/o", ".hid/h"] { put(root, file) }
  run ln -s b ${root / "link"}
  let all = checkout_tree.walk(root, ["vendor"], ["./build//"])?
  assert [f"{entry.kind} {entry.relative}" for entry in all] == [
    "symlink link",
    "file z",
    "file .hid/h",
    "file a/deep/er/three",
    "file b/two",
  ]
  assert [entry.relative for entry in checkout_tree.walk(root, ["vendor"], ["build"], depth: 1)?] == [
    "link",
    "z",
    ".hid/h",
    "b/two",
  ]
}

test text_separates_an_unreadable_file_from_one_that_is_not_utf8 { |ctx|
  let root = test.temp_dir(ctx, name: "text")?
  put(root, "plain")
  put(root, "sealed")
  let script = root / "binary.sh"
  script.write("printf '\\377\\376' > \"$1\"\n")
  run sh $script ${root / "binary"}
  (root / "sealed").chmod(0o000)
  assert checkout_tree.text(root, "plain")? == "x\n"
  assert checkout_tree.text(root, "binary")? == null
  match checkout_tree.text(root, "sealed") {
    Ok(_) => fail "read a sealed file"
    Err(problem) => assert problem.message.starts_with("cannot read sealed: ")
  }
}

test listing_and_searching_name_the_directory_they_cannot_read { |ctx|
  let root = test.temp_dir(ctx, name: "paths")?
  for file in ["b/two.c", "a", ".hid", "b/sealed/three.c"] { put(root, file) }
  assert [item.name() for item in checkout_tree.paths(root, root)?] == [".hid", "a", "b"]
  assert [item.name() for item in checkout_tree.matching(root, root, "b/*.c")?] == ["two.c"]
  let sealed = root / "b/sealed"
  sealed.chmod(0o000)
  let listed = checkout_tree.paths(root, sealed)
  let searched = checkout_tree.matching(root, root / "b", "*/*.c")
  let named = [checkout_tree.matching(root, root, pattern) for pattern in ["b/sealed/three.c", "*/sealed/three.c"]]
  sealed.chmod(0o700)
  match listed {
    Ok(_) => fail "listed a sealed directory"
    Err(problem) => assert problem.message.starts_with("cannot list b/sealed: ")
  }

  match searched {
    Ok(_) => fail "searched a sealed directory"
    Err(problem) => assert problem.message.starts_with("cannot search b for */*.c: ")
  }

  for result in named {
    match result {
      Ok(_) => fail "a sealed file read as absent"
      Err(problem) => assert problem.message.starts_with("cannot search the checkout root for ") and "b/sealed/three.c" in problem.message
    }
  }
}

test a_pattern_ending_in_literal_names_finds_what_exists { |ctx|
  let root = test.temp_dir(ctx, name: "literal")?
  for file in ["a/one/item", "b/one/item", "b/two/item", "c", ".hid/one/item"] { put(root, file) }
  run ln -s nowhere ${root / "a/one/dangling"}
  run ln -s b ${root / "link"}
  for row in [
    {pattern: "a/one/item", found: ["a/one/item"]},
    {pattern: "*/one/item", found: ["a/one/item", "b/one/item"]},
    {pattern: "link/one/item", found: ["link/one/item"]},
    {pattern: "l*/one", found: []},
    {pattern: "b/*/item", found: ["b/one/item", "b/two/item"]},
    {pattern: "a//one/", found: ["a/one"]},
    {pattern: "a/one/dangling", found: []},
    {pattern: "c/item", found: []},
    {pattern: "missing/item", found: []},
  ] {
    let found = [f"{item.relative_to(root)}" for item in checkout_tree.matching(root, root, row.pattern)?]
    assert (found |> sort |> collect()) == row.found, row.pattern
  }
}
