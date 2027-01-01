##! Parity of native rules with their retired Python definitions. Each case under tests/fixtures/parity is
##! a checkout tree and the findings the Python rule reported for it (tests/fixtures/parity/record.py wrote
##! them before the rule moved to XSH); the native rule must report the same findings in order.

use finding
use rule

type Case = {repository: Str, tags: List[Str], git: Bool, symlinks: Map[Str, Str]}

proc shell(arguments: List[Str]) {
  let result = run.capture --text --timeout=60s @arguments
  fail f"{arguments.join(" ")}: {result.stderr.trim()}" unless result.status.ok
  Ok()
}

## Build the case's checkout in scratch, as record.py does, and run the native rule over it.
proc observed(id: Str, case: Path, scratch: Path) -> Result[List[finding.Finding], Error] {
  let spec = codec.read("toml", case / "case.toml")?.require(Case)?
  let root = scratch / "repo"
  shell(["cp", "-a", f"{case / "tree"}", f"{root}"])
  let outside = case / "outside"
  if outside.is_dir() ?? false { shell(["cp", "-a", f"{outside}", f"{scratch / "outside"}"]) }
  if spec.git {
    shell(["git", "init", "-q", f"{root}"])
    shell(["git", "-C", f"{root}", "add", "--", "."])
  }

  let symlinks = spec.symlinks
  for link in symlinks.keys() {
    let path = root / link
    path.parent().mkdir()
    shell(["ln", "-s", symlinks[link], f"{path}"])
  }

  let target = rule.Repo(name: spec.repository, tags: spec.tags, private: false, ignored: [])
  if id == "mdtool" {
    let overlay = {HOME: f"{scratch / "outside"}"}
    return env (overlay) { rule.check(id, root, target)? }
  }

  let catalog = case / "catalog.toml"
  if catalog.is_file() ?? false {
    return env ({REPOMOD_CATALOG: f"{catalog}"}) { rule.check(id, root, target)? }
  }
  rule.check(id, root, target)
}

proc cases(root: Path) -> Result[List[Path], Error] {
  var found = []
  for id in rule.ids() {
    let directory = root / id
    continue unless directory.is_dir() ?? false
    for item in fs.children(directory)? {
      if item.path.is_dir() ?? false { found = [@found, item.path] }
    }
  }

  Ok(found)
}

test every_native_rule_matches_its_python_goldens [fs, net, process, env, time, error, io] { |ctx|
  let goldens = ctx.file.parent().parent().parent() / "tests" / "fixtures" / "parity"
  let all = cases(goldens)?
  assert ! all.is_empty()
  for index, case in all {
    let id = case.parent().name()
    let scratch = ctx.temp_root / f"case-{index}"
    scratch.mkdir()
    let got = codec.decode("json", codec.encode("json", observed(id, case, scratch)?)?)?
    let want = codec.read("json", case / "findings.json")?
    assert got == want, f"{id}/{case.name()}: got {codec.encode("json", got)?}"
  }
}

test every_native_rule_has_parity_cases [fs, error] { |ctx|
  let goldens = ctx.file.parent().parent().parent() / "tests" / "fixtures" / "parity"
  for id in rule.ids() {
    continue when id == "owner-gate"
    assert (goldens / id).is_dir() ?? false, f"{id} has no parity cases"
  }
}
