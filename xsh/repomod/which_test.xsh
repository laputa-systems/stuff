##! Install proof checks against real trees.

use which

const cache_parts = "D ./lib/__pycache__ 755\nF ./lib/__pycache__/mod.pyc 644 8\ncompiled"

pure proof(kind: Str, parts: List[Str]) -> which.Entry {
  which.Entry(kind:, fingerprint: hash.sha256(bytes.from_text(parts.join(""))).hex())
}

proc tree(root: Path, script: Str) {
  (root / "lib").mkdir()
  (root / "lib" / script).write("x = 1\n", mode: 0o644)
  root.chmod(0o755)
  (root / "lib").chmod(0o755)
}

proc cache(root: Path) {
  let directory = root / "lib/__pycache__"
  directory.mkdir()
  (directory / "mod.pyc").write("compiled", mode: 0o644)
  directory.chmod(0o755)
}

test a_python_tree_keeps_its_proof_after_the_interpreter_writes_caches { |ctx|
  let root = test.temp_dir(ctx, name: "python")?
  tree(root, "mod.py")
  let installed = proof("D", ["D . 755\nD ./lib 755\n", "F ./lib/mod.py 644 6\nx = 1\n"])
  assert which.entry_holds(installed, root)?
  cache(root)
  assert which.entry_holds(installed, root)?
  let counted = proof("D", ["D . 755\nD ./lib 755\n", cache_parts, "F ./lib/mod.py 644 6\nx = 1\n"])
  assert which.entry_holds(counted, root)?
  (root / "lib/mod.py").write("x = 2\n")
  assert ! which.entry_holds(installed, root)?
  assert ! which.entry_holds(counted, root)?
}

test a_cache_directory_in_another_tree_breaks_its_proof { |ctx|
  let root = test.temp_dir(ctx, name: "plain")?
  tree(root, "mod.txt")
  let installed = proof("D", ["D . 755\nD ./lib 755\n", "F ./lib/mod.txt 644 6\nx = 1\n"])
  assert which.entry_holds(installed, root)?
  cache(root)
  assert ! which.entry_holds(installed, root)?
}

test file_proofs_cover_content_unless_the_claim_is_for_the_shape { |ctx|
  let root = test.temp_dir(ctx, name: "file")?
  let item = root / "tool"
  item.write("one", mode: 0o755)
  let exact = proof("F", ["F . 755 3\none"])
  let shape = proof("S", ["F . 755 3\n"])
  assert which.entry_holds(exact, item)? and which.entry_holds(shape, item)?
  item.write("two")
  assert ! which.entry_holds(exact, item)?
  assert which.entry_holds(shape, item)?
  assert ! which.entry_holds(proof("D", ["F . 755 3\ntwo"]), item)?
}

test the_backlog_link_follows_the_authoritative_queue { |ctx|
  let root = test.temp_dir(ctx, name: "queue")?
  let legacy = "blob/HEAD/TODO.md"
  assert which.queue_path(null) == legacy
  assert which.queue_path(root.display()) == legacy
  (root / "work/tickets").mkdir()
  (root / "TODO.md").write("### LIB-1 · P2 · staged\n")
  assert which.queue_path(root.display()) == legacy
  (root / "TODO.md").remove()
  assert which.queue_path(root.display()) == "tree/HEAD/work/tickets"
}
