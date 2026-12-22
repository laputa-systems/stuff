##! Licensing rule checks against real git checkouts.
use finding
use licensing
use rule

const mit = """
MIT License

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies.
"""

const apache = """
                                 Apache License
                           Version 2.0, January 2004

   TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION
"""

const bsd2 = """
/* Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 */
"""

const header = "version = 2\n"
const entry = "[projects.'acme/tool']\n"

proc checkout(base: Path, name: Str, files: Map[Str, Str]) -> Result[Path, Error] {
  let root = base / name
  root.mkdir()
  for {key: path, value: content} in files {
    let file = root / path
    file.parent().mkdir()
    file.write(content)
  }

  run.text git init -q $root
  run.text git -C $root add -A
  Ok(root)
}

proc check(base: Path, name: Str, policy: Str, files: Map[Str, Str]) -> Result[List[finding.Finding], Error] {
  let root = checkout(base, name, files)?
  let file = base / f"{name}.toml"
  file.write(header + policy)
  licensing.check(root, "acme/tool", file, ["acme/tool"])
}

pure messages(rows: List[finding.Finding]) -> Str {
  let lines = [row.message for row in rows]
  lines.join("\n")
}

test spdx_expressions_normalise [error] {
  let ordered = licensing.parse_spdx("Apache-2.0 OR MIT")?
  assert licensing.parse_spdx("MIT OR Apache-2.0")?.canonical == ordered.canonical
  assert licensing.parse_spdx("MIT/Apache-2.0")?.canonical == ordered.canonical
  assert licensing.parse_spdx("(MIT OR Apache-2.0) AND ISC")?.canonical == licensing.parse_spdx(
    "ISC AND (Apache-2.0 OR MIT)",
  )?.canonical
  assert licensing.parse_spdx("Apache-2.0 WITH LLVM-exception OR ISC")?.ids == ["Apache-2.0", "ISC"]
  assert licensing.parse_spdx("LicenseRef-acme")?.ids == ["LicenseRef-acme"]
  for bad in ["", "MIT OR", "(MIT", "MIT Apache-2.0", "WTFPL", "MIT WITH Unknown-exception", "MIT AND AND ISC"] {
    assert licensing.parse_spdx(bad) is Err(_), bad
  }
}

test similar_texts_are_told_apart {
  let grant = "Permission is hereby granted, free of charge, to any person obtaining a copy of this software, "
  let unicode = grant + "furnished to do so, provided that this copyright and permission notice appear."
  assert licensing.recognise(unicode).is_empty()
  assert licensing.recognise(grant + "furnished to do so.\n") == [["MIT-0"]]
  assert licensing.recognise(mit) == [["MIT"]]
  assert licensing.recognise(mit + apache) == [["MIT"], ["Apache-2.0"]]
  assert licensing.recognise(bsd2) == [["BSD-2-Clause"]]
}

test the_shipped_inventory_is_valid [fs, error] {
  assert licensing.parse(fp"fleet/policy/licensing.toml".read_text()?) is Ok(_)
}

test policy_schema_is_strict [error] {
  assert licensing.parse(header + entry + "license = 'MIT'\n") is Ok(_)
  for bad in [
    "version = 1\n[projects]\n",
    header + entry,
    header + entry + "license = 'MIT'\nextra = 1\n",
    header + entry + "license = 'Nope'\n",
    header + entry + "license = 3\n",
    header + entry + "license = 'MIT'\nupstream = 'nothing'\n",
    header + "[defaults]\nautomatic_relicensing = 'no'\n",
    header + entry + "scopes = [{ path = '/abs', license = 'MIT' }]\n",
    header + entry + "scopes = [{ path = 'a/../b', license = 'MIT' }]\n",
    header + entry + "scopes = [{ path = 'a/*', license = 'MIT' }]\n",
    header + entry + "scopes = [{ path = 'a', license = 'MIT' }, { path = 'a', license = 'ISC' }]\n",
    header + entry + "scopes = [{ path = 'a' }]\n",
  ] {
    assert licensing.parse(bad) is Err(_), bad
  }
}

test matching_grant_manifests_and_scopes_are_silent [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let rows = check(
    base,
    "good",
    entry + "license = 'MIT OR Apache-2.0'\nupstream = 'other/tool'\nscopes = [{ path = 'vendor/x', license = 'BSD-2-Clause' }]\n",
    {
      "LICENSE-MIT": mit,
      "LICENSE-APACHE": apache,
      "README.md": "vendor/x keeps its own terms.\n",
      "Cargo.toml": "[workspace.package]\nlicense = 'Apache-2.0 OR MIT'\n[package]\nlicense = 'MIT/Apache-2.0'\n",
      "crates/a/Cargo.toml": "[package]\nlicense.workspace = true\n",
      "pyproject.toml": "[project]\nlicense = 'MIT OR Apache-2.0'\n",
      "tests/case/package.json": "{\"license\": \"ISC\"}",
      "vendor/x/LICENSE": bsd2,
      "vendor/x/package.json": "{\"license\": \"BSD-2-Clause\"}",
    },
  )?
  assert rows.is_empty(), messages(rows)
}

test root_text_must_be_present_and_recognised [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let policy = entry + "license = 'MIT OR Apache-2.0'\n"
  let missing = check(base, "missing", policy, {LICENSE: mit})?
  assert missing.len() == 1 and missing[0].severity == "info", messages(missing)
  assert "no standard Apache-2.0 text" in missing[0].message
  let unknown = check(base, "unknown", policy, {LICENSE: "All rights reserved.\n"})?
  assert unknown.len() == 1 and unknown[0].file == "LICENSE", messages(unknown)
  assert "not a recognised standard text" in unknown[0].message
}

test manifests_must_agree_with_the_covering_grant [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let rows = check(
    base,
    "manifests",
    entry + "license = 'MIT'\n",
    {
      LICENSE: mit,
      "Cargo.toml": "[workspace.package]\nlicense = 'Apache-2.0'\n",
      "a/Cargo.toml": "[package]\nlicense.workspace = true\n",
      "b/package.json": "{\"license\": \"UNLICENSED\"}",
      "c/package.json": "{\"license\": \"SEE LICENSE IN x\"}",
      "d/pyproject.toml": "[project]\nlicense = { file = 'COPY' }\n",
      "d/COPY": apache,
      "e/pyproject.toml": "[project]\nlicense = { text = 'MIT' }\n",
      "f/package.json": "{}",
    },
  )?
  let expected: List[Str?] = ["Cargo.toml", "a/Cargo.toml", "b/package.json", "c/package.json", "d/pyproject.toml"]
  assert [row.file for row in rows] == expected, messages(rows)
  assert "declares UNLICENSED" in rows[2].message
  assert [row for row in rows if row.severity != "info"].is_empty()
}

test nested_and_declared_exceptions [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let files: Map[Str, Str] = {
    LICENSE: mit,
    "README.md": "see vendor/a\n",
    "vendor/a/LICENSE": apache,
    "vendor/a/deep/COPYING": bsd2,
    "vendor/b/LICENSE": mit,
  }
  let undeclared = check(base, "undeclared", entry + "license = 'MIT'\n", files)?
  assert undeclared.len() == 1 and undeclared[0].file == "vendor/a", messages(undeclared)
  let declared = check(
    base,
    "declared",
    entry + "license = 'MIT'\nscopes = [{ path = 'vendor/a', license = 'Apache-2.0 WITH LLVM-exception' }]\n",
    files,
  )?
  assert declared.is_empty(), messages(declared)
}

test scopes_need_a_path_a_text_and_documentation [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let rows = check(
    base,
    "scopes",
    entry + "license = 'MIT'\nscopes = [{ path = 'gone', license = 'MIT' }, { path = 'bare', license = 'ISC' }]\n",
    {LICENSE: mit, "bare/file.c": "x\n"},
  )?
  assert rows.len() == 3, messages(rows)
  assert rows[0].file == "gone" and "no tracked file" in rows[0].message
  assert rows[1].file == "bare" and "no licence text" in rows[1].message
  assert "do not mention: gone, bare" in rows[2].message
}

test unknown_repositories_and_unresolved_terms [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let root = checkout(base, "repo", {LICENSE: mit})?
  let policy = base / "policy.toml"
  policy.write(header + "[projects.'acme/other']\nunresolved = 'No root grant yet.'\n")
  let unlisted = licensing.check(root, "acme/tool", policy, ["acme/tool"])?
  assert unlisted.len() == 1 and "unclassified" in unlisted[0].message and unlisted[0].severity == "info"
  assert licensing.check(root, "acme/tool", policy, [])?.is_empty()
  let listed = licensing.check(root, "acme/other", policy, [])?
  assert listed.len() == 1 and listed[0].message == "No root grant yet."
}

test unreadable_inputs_are_operational [fs, process, env, time, error] {
  let base = fs.tempdir()?.host_path()?
  let root = checkout(base, "repo", {"README.md": "x\n"})?
  (root / "LICENSE").symlink(to: base / "absent")
  (root / "package.json").write("{")
  run.text git -C $root add -A
  let policy = base / "policy.toml"
  policy.write(header + entry + "license = 'MIT'\n")
  let rows = licensing.check(root, "acme/tool", policy, [])?
  assert rows.len() == 2, messages(rows)
  assert [row for row in rows if row.kind != "operational"].is_empty()
  let broken = licensing.check(root, "acme/tool", base / "none.toml", [])?
  assert broken.len() == 1 and broken[0].kind == "operational"
}

test the_registered_rule_requires_entries_for_tiers_one_and_two [fs, net, process, env, time, error, io] {
  let base = fs.tempdir()?.host_path()?
  let root = checkout(base, "repo", {"README.md": "x\n"})?
  (base / "policy").mkdir()
  (base / "policy/licensing.toml").write(header + "[projects]\n")
  let catalog = base / "catalog.toml"
  catalog.write(
    "version = 4\n[workspace]\nroot='/tmp/repos'\npersonal_owner='me'\n[repos.acme]\none=['tool']\ntwo=['tool']\nthree=['tool']\n[policy.'acme/one']\ntier=1\nstanding='demand-driven'\n[policy.'acme/two']\ntier=2\nstanding='demand-driven'\n[policy.'acme/three']\ntier=3\nstanding='demand-driven'\n",
  )
  let counts: Map[Str, Int] = {"acme/one": 1, "acme/two": 1, "acme/three": 0}
  env ({REPOMOD_CATALOG: f"{catalog}"}) {
    for {key: name, value: count} in counts {
      let target = rule.Repo(name:, tags: ["tool"], private: false, ignored: [])
      assert rule.check("licensing", root, target)?.len() == count, name
    }
  }?
}
