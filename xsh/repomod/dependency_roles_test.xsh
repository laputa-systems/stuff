##! Dependency role policy validation and matching.
use dependency_roles as roles
use fleet.intent

pure parse(text: Str) -> Result[List[roles.Role], Error] {
  let raw = codec.decode("toml", text)?
  let data: intent.Object = raw.require()?
  roles.parse_roles_ordered(data, "fixture.toml", text)
}

pure rejected(text: Str, expected: Str) -> Result[Unit, Error] {
  if let Err(problem) = parse(text) { assert problem.message == expected } else { fail "accepted invalid policy" }
  Ok(())
}

test ordering_and_matching [error] {
  let text = "[zeta]\necosystem='cargo'\npreferred='own'\ncomplements=['extra']\n[zeta.options]\nown=['laputa-tokio', 'laputa-async-io']\nextra=['extra']\nupstream=['tokio']\nexact=['parking']\nasync=['async-io']\n[zeta.ban]\nupstream='prefix'\nexact='exact'\nasync='prefix'\n[alpha]\necosystem='cargo'\npreferred='own'\n[alpha.options]\nown=['native']\nother=['tokio']\n[alpha.ban]\nother='exact'\n"
  let list = parse(text)?
  assert list[0].name == "zeta"
  assert roles.allows(list[0], set.from(["own", "extra"]))
  assert ! roles.allows(list[0], set.from(["own", "upstream"]))
  guard let exact = roles.find_ban(list, "cargo", "TOKIO") else { fail "missing match" }
  assert exact.role.name == "zeta"
  assert exact.replacement == "laputa-tokio from own"
  guard let prefix = roles.find_ban(list, "cargo", "tokio_util") else { fail "missing prefix match" }
  assert prefix.replacement == "own"
  guard let fork = roles.find_ban(list, "cargo", "async_io") else { fail "missing fork" }
  assert fork.replacement == "laputa-async-io from own"
  assert roles.find_ban(list, "cargo", "parking_lot") == null
  assert roles.find_ban(list, "npm", "tokio") == null
  assert roles.normalize("cargo", "Straße_A") == "strasse-a"
}

test ban_order_and_load [fs, error] {
  let text = "[role]\necosystem='cargo'\npreferred='own'\n[role.options]\nown=['ours']\nz=['tokio']\na=['tokio-util']\n[role.ban]\nz='prefix'\na='exact'\n"
  let temp = fs.tempdir()?
  let path = temp.host_path()? / "policy.toml"
  path.write(text)
  let list = roles.load_roles(path)?
  assert list[0].option_order == ["own", "z", "a"]
  guard let found = roles.find_ban(list, "cargo", "tokio-util") else { fail "missing match" }
  assert found.option == "z"
}

test validates_policy [error] {
  rejected("[x]\necosystem='bad'\n", "fixture.toml [x] has an unknown ecosystem")
  rejected("[x]\necosystem='cargo'\nunknown=1\n", "fixture.toml [x] has unknown keys: unknown")
  rejected("[x]\necosystem='cargo'\n[x.options]\na=['a']\n", "fixture.toml [x.options] must name at least two options")
  rejected("[x]\necosystem='cargo'\n[x.options]\na=['a']\nb=['a']\n", "fixture.toml [x] lists a under both a and b")
  rejected(
    "[x]\necosystem='cargo'\npreferred='a'\n[x.options]\na=['a']\nb=[]\n",
    "fixture.toml [x.options] b is empty; only the preferred option may stand for the standard library",
  )
  rejected(
    "[x]\necosystem='cargo'\npreferred='missing'\n[x.options]\na=['a']\nb=['b']\n",
    "fixture.toml [x] prefers 'missing', which is not an option",
  )
  rejected(
    "[x]\necosystem='cargo'\ncomplements=['a']\n[x.options]\na=['a']\nb=['b']\n",
    "fixture.toml [x] complements need a preferred option",
  )
  rejected(
    "[x]\necosystem='cargo'\npreferred='a'\ncomplements=['a']\n[x.options]\na=['a']\nb=['b']\n",
    "fixture.toml [x] complements must be other options of the role",
  )
  rejected(
    "[x]\necosystem='cargo'\npreferred='a'\n[x.options]\na=['a']\nb=['b']\n[x.exceptions]\nrepo='  '\n",
    "fixture.toml [x] exceptions must map repositories to reasons",
  )
  rejected(
    "[x]\necosystem='cargo'\n[x.options]\na=['a']\nb=['b']\n[x.ban]\nb='exact'\n",
    "fixture.toml [x] bans need a preferred option to name as the replacement",
  )
  rejected(
    "[x]\necosystem='cargo'\npreferred='a'\n[x.options]\na=['a']\nb=['b']\n[x.ban]\na='exact'\n",
    "fixture.toml [x.ban] a must be another option of the role",
  )
  rejected(
    "[x]\necosystem='cargo'\npreferred='a'\n[x.options]\na=['a']\nb=['b']\n[x.ban]\nb='fuzzy'\n",
    "fixture.toml [x.ban] b must be exact or prefix",
  )
  let standard = parse("[x]\necosystem='pypi'\npreferred='std'\n[x.options]\nstd=[]\nother=['package']\n")?
  assert standard.len() == 1
}

test fleet_curated_policy [fs, error] {
  let list = roles.load_roles(p"fleet/dependency-roles.toml")?
  for name in [
    "clap",
    "tokio",
    "criterion-plot",
    "proptest",
    "hyper-util",
    "reqwest",
    "smol-hyper",
    "async-std",
    "futures-lite",
    "polling",
    "atty",
  ] {
    assert roles.find_ban(list, "cargo", name) != null
  }

  for name in [
    "lexopt",
    "laputa-smol",
    "parking_lot",
    "quickcheck",
    "rustybench",
    "h12tiny",
    "laputa-hyper-futures-lite",
    "fastrand",
  ] {
    assert roles.find_ban(list, "cargo", name) == null
  }
}
