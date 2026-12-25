##! Substitution policy parsing and matching fixtures.
use casefold
use substitutes

pure fixture() -> Str {
  "version = 1\n[producers.'z/first']\nlabel = ' First '\nactions = ['actions/setup-node']\nurls = ['github.com/example']\n[producers.'z/first'.packages]\napt-get = [' ninja ', '^clang-\\d+$']\n[producers.'z/first'.manifests]\ncargo = ['Serde_Derive']\npypi = ['Pytest_Xdist']\nnpm = ['@A/Thing']\n[producers.'a/second']\nlabel = 'Second'\n[producers.'a/second'.packages]\napt = ['ninja']\n[producers.'a/second'.manifests]\ncargo = ['serde-derive']\n[exempt.'acme/consumer'.producers.'z/first']\nreason = ' Justified '\nreassess = ' Later '\n"
}

test declaration_order_and_matching [error] {
  let policy = substitutes.parse(fixture())?
  assert policy.order == ["z/first", "a/second"]
  let first = policy.producers.get("z/first")?
  assert first.label == "First" and first.packages.get("apt")? == ["ninja", "^clang-\\d+$"]
  assert first.actions == set.from(["actions/setup-node"])
  let reasons = policy.exempt.get("acme/consumer")?
  assert reasons.len() == 1 and reasons[0].reason == "Justified" and reasons[0].reassess == "Later"
  assert substitutes.package_producer("ninja", "apt", policy)? == "z/first"
  assert substitutes.package_producer("NINJA", "apt", policy)? == null
  assert substitutes.package_producer("clang-18", "apt", policy)? == "z/first"
  assert substitutes.package_producer("clang-18-extra", "apt", policy)? == null
  assert substitutes.normalize_manager("apt-get") == "apt" and substitutes.normalize_manager("yum") == "dnf"
  guard let cargo = substitutes.manifest_producer("serde-derive", "cargo", policy) else { fail "missing cargo" }
  assert cargo.producer == "z/first" and cargo.matched == "Serde_Derive"
  assert substitutes.manifest_producer("PYTEST.xdist", "pypi", policy)?.matched == "Pytest_Xdist"
  assert substitutes.manifest_producer("@a/thing", "npm", policy) == null
  assert substitutes.manifest_producer("@A/Thing", "npm", policy) != null
  assert substitutes.manifest_key("cargo", " Straße_É ") == "strasse-é"
  assert substitutes.package_match("NINJA", "ninja") == "NINJA"
  assert substitutes.package_match("^clang-\\d+$", "CLANG-18") == "CLANG-18"
  assert substitutes.package_match("^[", "x") == null
  assert substitutes.package_match("^foo|bar", "xxbar") == null
  assert substitutes.package_match("^foo|bar", "bar") == "bar"
}

pure rejected(source: Str, message: Str) -> Result[Unit, Error] {
  if let Err(problem) = substitutes.parse(source) {
    assert problem.message == message
  } else {
    fail "accepted invalid policy"
  }

  Ok(())
}

test policy_validation [error] {
  rejected("version=2\n", "unknown or missing owned-substitutes policy, or invalid version")
  rejected("version=1\nextra=3\n", "unknown or missing owned-substitutes policy, or invalid version")
  rejected("version=1\nproducers=3\n", "[producers] must be a table")
  rejected("version=1\n[producers.x]\nlabel=''\n", "producers.x.label must be a non-empty string")
  rejected("version=1\n[producers.x]\nlabel='a|b'\n", "producers.x.label must be a single-line table label")
  rejected("version=1\n[producers.x]\nlabel='a'\nunknown=true\n", "producers.x has unknown keys: unknown")
  rejected("version=1\n[producers.x]\nlabel='a'\n", "producers.x must declare packages, actions, urls, or manifests")
  rejected(
    "version=1\n[producers.x]\nlabel='a'\npackages=1\n",
    "producers.x.packages must be a table of manager package lists",
  )
  rejected(
    "version=1\n[producers.x]\nlabel='a'\n[producers.x.packages]\nzypper=['pkg']\n",
    "producers.x.packages names an unknown manager 'zypper'",
  )
  rejected(
    "version=1\n[producers.x]\nlabel='a'\n[producers.x.packages]\napt=['a']\napt-get=['b']\n",
    "producers.x.packages lists manager apt more than once",
  )
  rejected(
    "version=1\n[producers.x]\nlabel='a'\nactions=['bad']\n",
    "producers.x.actions entry 'bad' is not OWNER/REPO",
  )
  rejected(
    "version=1\n[producers.x]\nlabel='a'\nurls=['https://bad']\n",
    "producers.x.urls entry 'https://bad' must name a host or host/path prefix",
  )
  rejected(
    "version=1\n[producers.x]\nlabel='a'\n[producers.x.manifests]\ncargo=['two words']\n",
    "producers.x.manifests.cargo entry 'two words' must not contain whitespace",
  )
  rejected(
    "version=1\n[exempt.repo.producers.producer]\nreassess='later'\n",
    "exempt.repo.producers.producer needs a non-empty reason",
  )
  rejected(
    "version=1\n[exempt.repo.producers.producer]\nreason='reason'\n",
    "exempt.repo.producers.producer needs a non-empty reassessment condition",
  )
}

test invalid_regex_fails_closed [error] {
  let policy = substitutes.parse("version=1\n[producers.x]\nlabel='X'\n[producers.x.packages]\napk=['^[']\n")?
  assert substitutes.package_producer("something", "apk", policy) is Err(_)
}

test real_policy [fs, error] {
  let policy = substitutes.load(p"fleet/policy/owned-substitutes.toml")?
  assert policy.order[0] == "laputa-systems/gluon"
  assert substitutes.package_producer("ninja", "apk", policy)? == "laputa-systems/gluon"
  assert substitutes.package_producer("clang-18", "apt", policy)? == "laputa-systems/llvm-prebuilt-musl"
  assert substitutes.package_producer("ShellCheck", "dnf", policy)? == "joshuarli/shck"
  assert substitutes.manifest_producer("CRITERION", "cargo", policy)?.producer == "laputa-systems/rustybench"
  assert substitutes.manifest_producer("pytest_xdist", "pypi", policy)?.producer == "joshuarli/pytest-parallel"
  assert policy.exempt.get("laputa-systems/stuff")?.len() > 0
  let backlog = p"TODO.md".read_text()?
  for entry in policy.exempt {
    for item in entry.value {
      for id in rx"[^A-Z0-9-]+".replace(f"{item.reason} {item.reassess}", with: " ").split(" ") {
        assert ! id.starts_with("STUF-") or f"### {id} " in backlog, f"{entry.key}: {item.producer} cites {id}, which is not an open ticket"
      }
    }
  }
}

test symlink_refused [fs, error] {
  let tmp = fs.tempdir()?
  let root = tmp.host_path()?
  (root / "policy.toml").write(fixture())
  (root / "link.toml").symlink(to: p"policy.toml")
  let result = substitutes.load(root / "link.toml")
  if let Err(problem) = result {
    assert problem.message == "owned-substitutes policy is a symlink"
  } else {
    fail "followed symlink"
  }
}

test inline_tables_and_unicode_regex [error] {
  let source = "version=1\nproducers={ 'z/first'={label='First', packages={apk=['foo']}}, 'a/second'={label='Second', packages={apk=['foo']}} }\n"
  let policy = substitutes.parse(source)?
  assert policy.order == ["z/first", "a/second"]
  assert substitutes.package_producer("foo", "apk", policy)? == "z/first"
  assert substitutes.package_match("^k$", casefold.fold("K")) == "k"
  assert substitutes.package_match("^s$", casefold.fold("ſ")) == "s"
}

test unicode_whitespace_and_digits [error] {
  let source = "version=1\n[producers.x]\nlabel='\u{a0}X\u{a0}'\n[producers.x.packages]\napk=['^clang-\\d+$']\n[producers.x.manifests]\ncargo=['\u{a0}thing\u{a0}']\n"
  let policy = substitutes.parse(source)?
  assert policy.producers.get("x")?.label == "X"
  assert substitutes.package_producer("clang-٣", "apk", policy)? == "x"
  assert substitutes.manifest_producer("thing", "cargo", policy)?.matched == "thing"
  rejected(
    "version=1\n[producers.x]\nlabel='a'\n[producers.x.manifests]\ncargo=['two\u{a0}words']\n",
    "producers.x.manifests.cargo entry 'two\u{a0}words' must not contain whitespace",
  )
}
