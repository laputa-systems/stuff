##! Exercise the standalone launchers with the verified runtime seeded by fleet/xsh.

cli main() {
  let cache = fp"{e"REPOMOD_XSH_CACHE"?}"
  let _ = run.text sh fleet/repomod rule list
  let seeds = collect {
    for entry in fs.children(cache)? {
      let file = entry.path / "xsh"
      yield file when (entry.path.is_dir() ?? false) and (file.is_file() ?? false)
    }
  }
  fail "expected one verified XSH seed" unless seeds.len() == 1
  let temp = path.absolute(p".work/tmp")?
  temp.mkdir()
  let seed = seeds[0]
  run TMPDIR=$temp sh fleet/test-python-free $seed
}
