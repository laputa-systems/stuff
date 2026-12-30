##! Catalog loading and repository lookup contracts.
use fleet.api
use fleet.intent
use fleet.views
use owner_gate
use selection

const head = "version = 3\n[workspace]\nroot = '/tmp/repos'\npersonal_owner = 'me'\n"
const basic = "[repos.acme]\ntool = ['tool']\n"

proc decoded(body: Str) -> Result[intent.Object, Error] { api.decode_catalog(p"catalog.toml", head + body) }

test typed_tickets_do_not_gain_a_second_writer [fs, net, env, process, time, error] { |ctx|
  let base = ctx.temp_root / "base"
  let updated = ctx.temp_root / "changed"
  let revision = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let legacy = "### WRK-4 · P2 · Legacy\n"
  for root in [base, updated] {
    let directory = root / "work/tickets"
    directory.mkdir()
    (directory / "typed.json").write(json.encode({
      kind: "ticket", version: 2, ref: {repo: "fixture/usr", id: "WRK-3"}, title: "Typed", state: "open",
    })?)
    (root / "TODO.md").write(legacy)
  }
  owner_gate.validate_changes(base, updated, "fixture/usr", revision)
  for row in ["### WRK-3 · P1 · Typed", "### WRK-5 · P3 · New"] {
    (updated / "TODO.md").write(legacy + row)
    assert try { owner_gate.validate_changes(base, updated, "fixture/usr", revision)? } is Err(_)
  }
  (updated / "TODO.md").write("Use work/tickets for WRK-3.\n")
  owner_gate.validate_changes(base, updated, "fixture/usr", revision)
}

test typed_repositories_do_not_grow_a_second_queue [fs, net, env, process, time, error] { |ctx|
  let base = ctx.temp_root / "base"
  let updated = ctx.temp_root / "changed"
  let revision = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let ticket = json.encode({kind: "ticket", version: 2, ref: {repo: "fixture/usr", id: "WRK-3"}, title: "Typed", state: "open"})?
  let old = "# Roadmap\n- [ ] Measure the cache.\n"
  for root in [base, updated] {
    (root / "work/tickets").mkdir()
    (root / "work/tickets/typed.json").write(ticket)
    (root / "docs").mkdir()
    (root / "docs/roadmap.md").write(old)
  }
  let roadmap = updated / "docs/roadmap.md"
  for text in [old + "- [x] Measured.\n", "# Plan\n- [ ] Measure the cache.\n", "# Roadmap\n", old + "```\n- [ ] Example.\n```\n"] {
    roadmap.write(text)
    owner_gate.validate_changes(base, updated, "fixture/usr", revision)
  }
  for line in ["- [ ] Ship it.", "  * [ ] Ship it.", "- [ ] Measure the cache."] {
    roadmap.write(old + line + "\n")
    assert try { owner_gate.validate_changes(base, updated, "fixture/usr", revision)? } is Err(_), line
  }
  roadmap.write(old)
  (updated / "TODO.md").write("Ship it.\n")
  assert try { owner_gate.validate_changes(base, updated, "fixture/usr", revision)? } is Err(_)

  # The rule starts once the repository has tickets.
  (base / "work/tickets/typed.json").remove()
  (updated / "TODO.md").remove()
  roadmap.write(old + "- [ ] Ship it.\n")
  (updated / "work/tickets/typed.json").remove()
  owner_gate.validate_changes(base, updated, "fixture/usr", revision)
}

test rollback_returns_only_open_tickets_with_their_ids [fs, net, env, process, time, error] { |ctx|
  let base = ctx.temp_root / "base"
  let reverted = ctx.temp_root / "reverted"
  let revision = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let ref = {repo: "fixture/usr", id: "WRK-3"}
  let ticket: Map[Any] = {kind: "ticket", version: 2, ref, title: "Typed", state: "open"}
  let restored = "### WRK-3 · P2 · Typed\n"
  (base / "work/tickets").mkdir()
  reverted.mkdir()
  let record = base / "work/tickets/typed.json"
  record.write(json.encode(ticket)?)
  (base / "work/tickets/check.json").write(json.encode({kind: "gate", version: 1, id: "check"})?)
  let queue = reverted / "TODO.md"
  queue.write(restored)
  owner_gate.validate_changes(base, reverted, "fixture/usr", revision)
  queue.write(restored + "- [ ] Measure the cache.\n")
  owner_gate.validate_changes(base, reverted, "fixture/usr", revision)
  for text in ["", "### WRK-4 · P2 · Typed\n", restored + "### WRK-5 · P2 · New\n"] {
    queue.write(text)
    assert try { owner_gate.validate_changes(base, reverted, "fixture/usr", revision)? } is Err(_)
  }
  queue.write(restored)
  let evidence: Map[Any] = {kind: "evidence", ticket: ref}
  for prior in [ticket.set("state", "closed").set("resolution", "accepted"), evidence] {
    record.write(json.encode(prior)?)
    assert try { owner_gate.validate_changes(base, reverted, "fixture/usr", revision)? } is Err(_)
  }
  record.write(json.encode(ticket)?)
  (reverted / "work/tickets").mkdir()
  (reverted / "work/tickets/renamed.json").write(json.encode(ticket)?)
  assert try { owner_gate.validate_changes(base, reverted, "fixture/usr", revision)? } is Err(_)
}

proc rejects(source: Str, expected: Str) {
  let result = api.decode_catalog(p"catalog.toml", source)
  assert result is Err(_), f"accepted invalid catalog; expected {expected}"
  if let Err(problem) = result { assert problem.message == expected, f"expected {expected}; got {problem.message}" }
  Ok(())
}

proc override(fields: Str) -> Result[intent.Object, Error] {
  decoded(basic + "[overrides.'acme/tool']\n" + fields + "\n")
}

test reads_files_and_rejects_bad_toml [fs, env, error] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let file = temp.host_path()? / "catalog.toml"
  let absent = api.load_catalog(file)
  if let Err(problem) = absent {
    assert problem.message.starts_with(f"cannot read catalog {file}: ")
  } else {
    fail "missing catalog loaded"
  }

  file.write_atomic("version = [")
  let malformed = api.load_catalog(file)
  if let Err(problem) = malformed {
    assert problem.message.starts_with(f"cannot read catalog {file}: ")
  } else {
    fail "bad TOML loaded"
  }

  file.write_atomic(head + basic)
  let data = api.load_catalog(file)?
  assert intent.field(data, "version") is 3
}

test versions_workspace_and_unknown_keys [env, error] {
  for version in ["1", "2", "3", "4"] {
    let data = api.decode_catalog(
      p"catalog.toml",
      "version = " + version + "\n[workspace]\nroot='/tmp/repos'\npersonal_owner='me'\n" + basic,
    )?
    assert intent.field(data, "version") is Int
  }

  for version in ["0", "5", "'1'", "true", "1.0"] {
    rejects(
      "version = " + version + "\n[workspace]\nroot='/tmp/repos'\npersonal_owner='me'\n" + basic,
      "catalog version must be 1, 2, 3, or 4",
    )
  }

  for workspace in [
    "",
    "workspace = 3\n",
    "[workspace]\nroot='/tmp/repos'\n",
    "[workspace]\npersonal_owner='me'\n",
    "[workspace]\nroot='/tmp/repos'\npersonal_owner='me'\nextra=1\n",
  ] {
    rejects("version = 3\n" + workspace + basic, "[workspace] must contain only root and personal_owner")
  }

  rejects(
    "version=3\n[workspace]\nroot=3\npersonal_owner='me'\n" + basic,
    "workspace root and personal_owner must be strings",
  )
  rejects(
    "version=3\n[workspace]\nroot='/tmp/repos'\npersonal_owner='not valid'\n" + basic,
    "invalid owner 'not valid'",
  )
  rejects(
    "version=3\nzeta=1\nalpha=2\n[workspace]\nroot='/tmp/repos'\npersonal_owner='me'\n" + basic,
    "unknown catalog keys: alpha, zeta",
  )
  rejects(head, "[repos] must contain at least one owner")
}

test owner_names_tags_and_primary_rules [env, error] {
  rejects(head + "[repos.'a b']\ntool=['tool']\n", "invalid owner 'a b'")
  rejects(head + "[repos.acme]\n'a b'=['tool']\n", "invalid repository 'a b'")
  rejects(head + "[repos]\nacme=['tool']\n", "repositories for 'acme' must be a table")
  for tags in ["'tool'", "3", "{a='tool'}"] {
    rejects(head + "[repos.acme]\ntool=" + tags + "\n", "tags for acme/tool must be an array")
  }

  for tags in ["['tool',3]", "[3]", "['tool',['x']]"] {
    rejects(head + "[repos.acme]\ntool=" + tags + "\n", "tags for acme/tool must be strings")
  }

  rejects(head + "[repos.acme]\ntool=['tool','rust','tool']\n", "duplicate tags for acme/tool")
  rejects(head + "[repos.acme]\ntool=['tool','zebra','apple','rust']\n", "unknown tags for acme/tool: apple, zebra")
  rejects(head + "[repos.acme]\ntool=['tool','fork-diverged']\n", "acme/tool: fork-diverged requires the fork tag")
  rejects(head + "[repos.acme]\ntool=['IGNORE','fork-diverged']\n", "acme/tool: fork-diverged requires the fork tag")
  rejects(head + "[repos.acme]\nb=['rust']\n", "acme/b must have at least one primary tag")
  let data = decoded("[repos.acme]\nignored=['IGNORE','rust']\npending=[]\nkeep=['tool','fork','fork-diverged']\n")?
  let rows = views.inventory(data)?
  assert intent.field(rows.get("acme/ignored")?, "management") == "ignored"
  assert intent.field(rows.get("acme/pending")?, "management") == "pending"
  assert intent.field(rows.get("acme/keep")?, "management") == "managed"
}

test validates_overrides [env, error] {
  assert override("autofix=false\nreason='why'") is Ok(_)
  assert override("ignore=['make-lint-target','scope:code']\nignore_reason='why'") is Ok(_)
  for fields in ["autofix=true", "autofix=0", "reason='why'", "autofix=true\nreason='why'"] {
    rejects(
      head + basic + "[overrides.'acme/tool']\n" + fields + "\n",
      "override for acme/tool can only disable autofix with a reason",
    )
  }

  for fields in ["autofix=false", "autofix=false\nreason=' '", "autofix=false\nreason=3"] {
    rejects(
      head + basic + "[overrides.'acme/tool']\n" + fields + "\n",
      "override for acme/tool must disable autofix with a reason",
    )
  }

  for fields in ["ignore='a'\nignore_reason='y'", "ignore=['a',3]\nignore_reason='y'"] {
    rejects(
      head + basic + "[overrides.'acme/tool']\n" + fields + "\n",
      "ignored rule codes for acme/tool must be an array of strings",
    )
  }

  rejects(
    head + basic + "[overrides.'acme/tool']\nignore=[]\n",
    "override for acme/tool must ignore at least one rule code",
  )
  rejects(
    head + basic + "[overrides.'acme/tool']\nignore=['a','a']\nignore_reason='y'\n",
    "duplicate ignored rule codes for acme/tool",
  )
  rejects(
    head + basic + "[overrides.'acme/tool']\nignore=['a']\nignore_reason=' '\n",
    "override for acme/tool must explain ignored rules with ignore_reason",
  )
  rejects(
    head + basic + "[overrides.'acme/tool']\nignore_reason='why'\n",
    "override for acme/tool has ignore_reason without ignore",
  )
  rejects(
    head + basic + "[overrides.'acme/missing']\nautofix=false\nreason='x'\n",
    "override refers to uncatalogued repository acme/missing",
  )
}

test lookup_qualified_unique_ambiguous_and_excluded [env, error] {
  let data = decoded(
    "[repos.acme]\ntool=['tool']\nTwin=['tool']\nold=['tool','IGNORE']\nnew=[]\n[repos.beta]\ntwin=['tool']\nsolo=['tool']\n",
  )?
  let inventory = views.inventory(data)?
  for {raw, expected} in [
    {raw: "ACME/TOOL", expected: "acme/tool"},
    {raw: "beta/twin", expected: "beta/twin"},
    {raw: "acme/twin", expected: "acme/Twin"},
    {raw: "SOLO", expected: "beta/solo"},
  ] {
    let filters = selection.Filters(repos: [raw], owners: [], tags: [], rules: [], include_private: false)
    assert selection.repositories(inventory, filters)? == [expected]
  }

  for raw in ["absent", "old", "new", "acme/old", "acme/new", "beta/tool"] {
    let filters = selection.Filters(repos: [raw], owners: [], tags: [], rules: [], include_private: false)
    let result = selection.repositories(inventory, filters)
    if let Err(problem) = result {
      assert problem.message == f"repository is not catalogued: {raw}"
    } else {
      fail f"{raw} unexpectedly resolved"
    }
  }

  let ambiguous = selection.repositories(
    inventory,
    selection.Filters(repos: ["twin"], owners: [], tags: [], rules: [], include_private: false),
  )
  if let Err(problem) = ambiguous {
    assert problem.message == "ambiguous repository 'twin': acme/Twin, beta/twin"
  } else {
    fail "ambiguous name resolved"
  }

  let invalid = selection.repositories(
    inventory,
    selection.Filters(repos: ["bad name"], owners: [], tags: [], rules: [], include_private: false),
  )
  if let Err(problem) = invalid {
    assert problem.message == "invalid repository 'bad name'"
  } else {
    fail "invalid name resolved"
  }
}

test duplicate_owner_and_repository_names [env, error] {
  rejects(
    head + "[repos.acme]\na=['tool']\n[repos.ACME]\nb=['tool']\n",
    "duplicate owner ignoring case: 'ACME' and 'acme'",
  )
  rejects(
    head + "[repos.acme]\nTool=['tool']\ntool=['library']\n",
    "duplicate repository ignoring case under acme: 'tool' and 'Tool'",
  )
  assert decoded("[repos.acme]\ntool=['tool']\n[repos.beta]\ntool=['tool']\n") is Ok(_)
}

test override_key_names_are_validated [env, error] {
  for {key, message} in [
    {key: "acme", message: "expected OWNER/REPO, got 'acme'"},
    {key: "a/b/c", message: "expected OWNER/REPO, got 'a/b/c'"},
    {key: "../tool", message: "invalid owner '..'"},
    {key: "acme/..", message: "invalid repository '..'"},
    {key: "acme/bad name", message: "invalid repository 'bad name'"},
  ] {
    rejects(head + basic + f"[overrides.'{key}']\nautofix=false\nreason='x'\n", message)
  }

  assert decoded("[repos.acme]\nTool=['tool']\n[overrides.'ACME/tool']\nautofix=false\nreason='why'\n") is Ok(_)
}

test all_ignore_families [env, error] {
  for code in [
    "audit-upgrades:pypi:requests",
    "audit-upgrades:npm:@types/node",
    "audit-upgrades:crates:getrandom",
    "audit-upgrades:go:golang.org/x/sys",
    "audit-banned:transitive:tokio-macros",
    "audit-banned:direct:tokio",
    "registry-sources:git:serde",
    "registry-sources:path:local/dep",
    "rust-project:lockfile:crates/app",
    "registry-sources:vendored:fixtures/app",
    "laputa-rustix:manifest:crates/epsh/Cargo.toml",
    "make-lint-target",
    "scope:code",
  ] {
    assert override(f"ignore=['{code}']\nignore_reason='why'") is Ok(_), f"valid code rejected: {code}"
  }

  for {code, message} in [
    {
      code: "laputa-rustix:manifest:crates/../Cargo.toml",
      message: "invalid manifest ignore 'laputa-rustix:manifest:crates/../Cargo.toml' for acme/tool; use laputa-rustix:manifest:PATH with PATH a repository-relative Cargo.toml",
    },
    {
      code: "audit-upgrades:swift:x",
      message: "invalid dependency ignore 'audit-upgrades:swift:x' for acme/tool; use audit-upgrades:ECOSYSTEM:NAME with pypi, npm, crates, or go",
    },
    {
      code: "audit-banned:transitive:a b",
      message: "invalid banned transitive ignore 'audit-banned:transitive:a b' for acme/tool; use audit-banned:transitive:NAME",
    },
    {
      code: "audit-banned:direct:",
      message: "invalid banned direct ignore 'audit-banned:direct:' for acme/tool; use audit-banned:direct:NAME",
    },
    {
      code: "audit-banned:other",
      message: "invalid banned ignore 'audit-banned:other' for acme/tool; use audit-banned:transitive:NAME or audit-banned:direct:NAME",
    },
    {
      code: "registry-sources:git:a b",
      message: "invalid git source ignore 'registry-sources:git:a b' for acme/tool; use registry-sources:git:NAME",
    },
    {
      code: "registry-sources:path:",
      message: "invalid local source ignore 'registry-sources:path:' for acme/tool; use registry-sources:path:NAME",
    },
    {
      code: "registry-sources:vendored:/abs",
      message: "invalid vendored source ignore 'registry-sources:vendored:/abs' for acme/tool; use registry-sources:vendored:DIR with DIR relative to the repository root",
    },
    {
      code: "rust-project:lockfile:/abs",
      message: "invalid lockfile ignore 'rust-project:lockfile:/abs' for acme/tool; use rust-project:lockfile:DIR with DIR relative to the repository root",
    },
    {
      code: "bad rule",
      message: "invalid ignored rule code 'bad rule'",
    },
    {
      code: "a:b c",
      message: "invalid ignored rule code 'a-b c'",
    },
    {
      code: "a:b:c",
      message: "invalid ignored rule code 'a-b:c'",
    },
  ] {
    rejects(head + basic + f"[overrides.'acme/tool']\nignore=['{code}']\nignore_reason='y'\n", message)
  }
}

test more_override_shapes_and_versions [env, error] {
  rejects(
    "version=3\noverrides=3\n[workspace]\nroot='/tmp/repos'\npersonal_owner='me'\n" + basic,
    "[overrides] must be a table",
  )
  for value in ["3", "[]", "'x'"] {
    rejects(
      head + basic + "[overrides]\n'acme/tool'=" + value + "\n",
      "override for acme/tool must be a non-empty table",
    )
  }

  rejects(head + basic + "[overrides.'acme/tool']\n", "override for acme/tool must be a non-empty table")
  rejects(
    head + basic + "[overrides.'acme/tool']\nzeta=1\nalpha=2\nautofix=false\nreason='x'\n",
    "override for acme/tool has unknown keys: alpha, zeta",
  )
  for version in ["1", "2"] {
    rejects(
      "version=" + version + "\n[workspace]\nroot='/tmp/repos'\npersonal_owner='me'\n" + basic + "[overrides.'acme/tool']\nignore=['a']\nignore_reason='y'\n",
      "override for acme/tool has unknown keys: ignore, ignore_reason",
    )
  }
}

test missing_primary_tags_keep_file_order [env, error] {
  rejects(
    head + "[repos.acme]\nb=['rust']\nok=['tool']\na=['linux']\n",
    "acme/b must have at least one primary tag\nacme/a must have at least one primary tag",
  )
}

test override_reason_is_normalized [env, error] {
  let data = decoded(
    "[repos.acme]\nTool=['tool']\n[overrides.'ACME/tool']\nautofix=false\nreason='  padded  '\nignore=['a-b']\nignore_reason='  vendored  '\n",
  )?
  let row = (views.inventory(data)?).get("acme/Tool")?
  let options = intent.object_at(row, "overrides")?
  assert intent.field(options, "autofix") is false
  assert intent.field(options, "reason") == "padded"
  assert intent.field(options, "ignore_reason") == "vendored"
}

test collision_variants_and_excluded_repositories [env, error] {
  let unrelated = "[repos.me]\nab=['tool']\nabc=['tool']\n[repos.acme]\nab=['tool']\nabc=['tool']\n[repos.other]\nab=['tool']\n"
  assert decoded(unrelated) is Ok(_)
  let cases = [
    {
      body: "[repos.me]\nacme=['tool']\n[repos.acme]\ndemo=['tool']\n",
      message: "checkout path overlaps another repository: acme and acme/demo",
    },
    {
      body: "[repos.acme]\ndemo=['tool']\n[repos.me]\nacme=['tool']\n",
      message: "checkout path overlaps another repository: acme/demo and acme",
    },
    {
      body: "[repos.me]\nAcme=['tool']\n[repos.acme]\ndemo=['tool']\n",
      message: "checkout path overlaps another repository: Acme and acme/demo",
    },
    {
      body: "[repos.acme]\ndemo=['tool']\n[repos.me]\nACME=['tool']\n",
      message: "checkout path overlaps another repository: acme/demo and ACME",
    },
  ]
  for item in cases { rejects(head + item.body, item.message) }
  assert decoded("[repos.me]\nacme=['tool','IGNORE']\nold=[]\n[repos.acme]\ndemo=['tool']\n") is Ok(_)
}

test tag_order_and_documented_tag_set [env, error] {
  let data = decoded("[repos.acme]\ntool=['rust','tool','linux']\n")?
  let item = intent.object_at(intent.object_at(data, "repos")?, "acme")?
  assert intent.field(item, "tool").require(List[Str])? == ["rust", "tool", "linux"]
  for tag in intent.tags {
    continue when tag in ["IGNORE", "fork-diverged", "tool"]
    let body = f"[repos.acme]\ntool=['tool','{tag}']\n"
    assert decoded(body) is Ok(_), f"documented tag {tag} rejected"
  }
}
use rule

test new_blockers_and_scope_are_enforced [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-ratchet")?
  let before = root / "before"
  let after = root / "after"
  before.mkdir()
  (after / "work/decisions").mkdir()
  (after / "docs").mkdir()
  (after / "src").mkdir()
  (after / "work/decisions/a.json").write("""{"id":"STUF-1/a","blocked":[{"repo":"acme/demo","id":"STUF-1"}]}""")
  (after / "work/decisions/b.json").write("""{"id":"STUF-1/b","blocked":[{"repo":"acme/demo","id":"STUF-1"}]}""")
  (after / "TODO.md").write("### STUF-1 · task\n- **Blocked by:** owner: decision:STUF-1/a, owner: decision:STUF-1/b\n")
  assert owner_gate.regressions(before, after, "acme/demo")?.is_empty()
  (after / "docs/roadmap.md").write("Pending owner approval to publish.\n")
  (after / "AGENTS.md").write("Awaiting owner decision to proceed.\n")
  (after / "src/example.rs").write("// Requires owner approval before enabling.\n")
  let missing = owner_gate.regressions(before, after, "acme/demo")?
  assert [row for row in missing if "no structured" in row.message].len() == 3
  (after / "TODO.md").write("### STUF-2 · task\n- **Blocked by:** owner: decision:STUF-1/a, owner: decision:STUF-1/b\n")
  let wrong = owner_gate.regressions(before, after, "acme/demo")?
  assert [row for row in wrong if "containing ticket" in row.message].len() == 2
  (after / "TODO.md").write("### STUF-1 · task\n- **Blocked by:** owner: decision:STUF-1/a, owner: decision:STUF-1/b!bad\n")
  let malformed = owner_gate.regressions(before, after, "acme/demo")?
  assert [row for row in malformed if "malformed" in row.message].len() == 1
  (after / "TODO.md").write("### STUF-1 · task\n- **Blocked by:** owner: decision:STUF-1/a.bad!\n")
  let suffix = owner_gate.regressions(before, after, "acme/demo")?
  assert [row for row in suffix if "malformed" in row.message].len() == 1
}

test examples_and_completed_work_are_not_blockers [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-negative")?
  (root / "docs").mkdir()
  (root / "src").mkdir()
  (root / "docs/handoff.md").write("""
## History
- [ ] Waiting for owner approval for the old release.
## Current
- [x] Waiting for owner decision on the completed task.
> Waiting for owner approval in an example.
```
Waiting for owner approval in a fixture.
```
Assign an owner to review the implementation.
The task was waiting for owner approval last year.
""")
  (root / "src/example.rs").write("let example = \"Waiting for owner approval\";\n")
  assert owner_gate.check(root, "acme/demo")?.is_empty()
}

test active_work_and_structured_references [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate")?
  (root / "work/decisions").mkdir()
  (root / "work/decisions/one.json").write("{\"id\":\"STUF-235/limits\",\"answers\":[]}")
  (root / "TODO.md").write("""
- [ ] Waiting for owner approval to deploy.
- [ ] Owner approval required: decision:STUF-235/missing
- [x] Waiting for owner approval on the old release.
The owner approved this last year.
- [ ] Assign an owner to the task.
## History
- [ ] Waiting for owner approval on the old release.
### Details
- [ ] Waiting for owner decision on the old release.
## Current
- [x] Waiting for owner decision on a completed task.
## Unresolved
- [ ] Waiting for owner decision: decision:STUF-235/limits.
""")
  let rows = owner_gate.check(root, "acme/demo")?
  assert rows.len() == 2
  assert [row for row in rows if "no structured" in row.message].len() == 1
  assert [row for row in rows if "unverified" in row.message].len() == 1
  assert [row for row in rows if row.severity != "info"].is_empty()
  assert rule.find("owner-gate")?.fixer == false
}

test duplicate_and_unreadable_records_are_reported [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-duplicate")?
  (root / "work/decisions").mkdir()
  (root / "work/decisions/a.json").write("{\"id\":\"STUF-1/a\"}")
  (root / "work/decisions/b.json").write("{\"id\":\"STUF-1/a\"}")
  (root / "work/decisions/bad.json").write("{")
  (root / "TODO.md").write("- [ ] Waiting for owner approval: decision:STUF-1/a\n- [ ] Waiting for owner approval: decision:STUF-1/a\n")
  let rows = owner_gate.check(root, "acme/demo")?
  assert [row for row in rows if "duplicate decision record" in row.message].len() == 1
  assert [row for row in rows if "duplicate reference" in row.message].is_empty()
  assert [row for row in rows if "invalid decision record" in row.message].len() == 1
}

test active_answer_history_is_unverified [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-answer")?
  (root / "work/decisions").mkdir()
  (root / "work/decisions/one.json").write("{\"id\":\"STUF-1/a\",\"answers\":[{}]}")
  (root / "AGENTS.md").write("- [ ] Waiting for owner decision: decision:STUF-1/a\n")
  let rows = owner_gate.check(root, "acme/demo")?
  assert rows.len() == 1 and "status unverified" in rows[0].message
}

test backlog_and_roadmap_share_a_decision [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-todo")?
  (root / "work/decisions").mkdir()
  (root / "docs").mkdir()
  (root / "work/decisions/a.json").write("{\"id\":\"STUF-1/a\",\"answers\":[]}")
  (root / "TODO.md").write("""
- **Blocked by:** owner: decision:STUF-1/a
- **Blocked by:** owner: decide whether to publish
- **Blocked by:** external: waiting for hardware
""")
  (root / "docs/roadmap.md").write("See decision:STUF-1/a and `decision:STUF-2/other`.\n")
  let rows = owner_gate.check(root, "acme/demo")?
  assert rows.len() == 2
  assert [row for row in rows if "no structured" in row.message].len() == 1
  assert [row for row in rows if "not found" in row.message].len() == 1
}

test owner_gate_regressions_are_scoped_and_counted [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-regression")?
  let before = root / "before"
  let after = root / "after"
  before.mkdir()
  after.mkdir()
  (before / "TODO.md").write("- **Blocked by:** owner: legacy decision\n")
  (after / "TODO.md").write("- **Blocked by:** owner: legacy decision\n- [ ] Waiting for owner approval\n")
  let waiting = owner_gate.regressions(before, after, "acme/demo")?
  assert waiting.len() == 1 and "no structured" in waiting[0].message
  (after / "TODO.md").write("- **Blocked by:** owner: legacy decision\n- **Blocked by:** owner: new decision\n")
  let added = owner_gate.regressions(before, after, "acme/demo")?
  assert added.len() == 1 and "no structured" in added[0].message
  (after / "work/decisions").mkdir()
  (after / "work/decisions/bad.json").write("{")
  let invalid = owner_gate.regressions(before, after, "acme/demo")?
  assert [row for row in invalid if "invalid decision" in row.message].len() == 1
}

test owner_gate_scans_versioned_surfaces_and_reports_coverage_gaps [fs, process, env, net, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-surfaces")?
  let before = root / "before"
  let after = root / "after"
  for tree in [before, after] {
    (tree / "src").mkdir()
    assert (run.capture --bytes git -C $tree init -q).status.ok
    (tree / "src/fixture.rs").write(b"\xff")
    (tree / "TODO.md").write("Normal work.\n")
    assert (run.capture --bytes git -C $tree add .).status.ok
    (tree / "local.rs").write(b"\xff")
  }
  (after / "work/decisions").mkdir()
  (after / "work/decisions/local.json").write("{")
  owner_gate.validate_changes(before, after, "acme/demo", "1111111111111111111111111111111111111111")
  let gaps = owner_gate.check(after, "acme/demo")?
  assert gaps.len() == 1 and gaps[0].code == "unscannable"
  assert owner_gate.regressions(before, after, "acme/demo")?.is_empty()
  (after / "src/fixture.rs").write(b"\xfe")
  assert owner_gate.regressions(before, after, "acme/demo")?.len() == 1
  (after / "src/fixture.rs").write("// Waiting for owner approval\n")
  let gate = owner_gate.regressions(before, after, "acme/demo")?
  assert gate.len() == 1 and gate[0].code == "missing-reference"
  (after / "TODO.md").write("x".repeat(1048577)? + "\nWaiting for owner approval\n")
  owner_gate.validate_changes(before, after, "acme/demo", "1111111111111111111111111111111111111111")
  assert [row for row in owner_gate.regressions(before, after, "acme/demo")? if row.code == "unscannable"].len() == 1
  (before / "TODO.md").write((after / "TODO.md").read_bytes()?)
  assert [row for row in owner_gate.regressions(before, after, "acme/demo")? if row.code == "unscannable"].is_empty()
  (after / "TODO.md").write("y".repeat(1048577)?)
  # Above the prose bound a file is keyed by path and bound, so editing an already
  # unscannable document is not a new regression.
  assert [row for row in owner_gate.regressions(before, after, "acme/demo")? if row.code == "unscannable"].is_empty()
  (after / "TODO.md").write("Normal work.\n")
  assert [row for row in owner_gate.regressions(before, after, "acme/demo")? if row.code == "unscannable"].is_empty()
}

test owner_gate_scans_large_code_surfaces [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-large-code")?
  let before = root / "before"
  let after = root / "after"
  for tree in [before, after] {
    (tree / "src").mkdir()
  }
  let filler = "// filler for the policy scan\n".repeat(40000)?
  (before / "src/big.rs").write(filler)
  (after / "src/big.rs").write(filler + "// an edit that stays clean\n")
  assert [row for row in owner_gate.check(after, "acme/demo")? if row.code == "unscannable"].is_empty()
  assert owner_gate.regressions(before, after, "acme/demo")?.is_empty()
  (after / "src/big.rs").write(filler + "// Waiting for owner approval\n")
  let found = owner_gate.regressions(before, after, "acme/demo")?
  assert found.len() == 1 and found[0].code == "missing-reference"
  let huge = "//" + "x".repeat(16777215)? + "\n"
  (after / "src/huge.rs").write(huge)
  assert [row for row in owner_gate.regressions(before, after, "acme/demo")? if row.code == "unscannable"].len() == 1
  (before / "src/huge.rs").write(huge)
  assert [row for row in owner_gate.regressions(before, after, "acme/demo")? if row.code == "unscannable"].is_empty()
  (after / "src/huge.rs").write(huge + "// edited past the bound\n")
  assert [row for row in owner_gate.regressions(before, after, "acme/demo")? if row.code == "unscannable"].is_empty()
}

test owner_gate_checks_tracked_links_without_following_untrusted_paths [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-links")?
  (root / "src").mkdir()
  assert (run.capture --bytes git -C $root init -q).status.ok
  (root / "src/target.xsh").write("# Waiting for owner approval\n")
  let link = root / "src/alias.xsh"
  link.symlink(to: p"target.xsh")
  assert (run.capture --bytes git -C $root add .).status.ok
  let rows = owner_gate.check(root, "acme/demo")?
  assert [row for row in rows if row.code == "missing-reference"].len() == 1
  link.remove()
  link.symlink(to: p"../../outside.xsh")
  assert try { owner_gate.check(root, "acme/demo")? } is Err(_)
  assert (run.capture --bytes git -C $root add src/alias.xsh).status.ok
  assert try { owner_gate.check(root, "acme/demo")? } is Err(_)
  link.remove()
  (root / "src/untracked.xsh").write("# normal\n")
  link.symlink(to: p"untracked.xsh")
  assert (run.capture --bytes git -C $root add src/alias.xsh).status.ok
  assert try { owner_gate.check(root, "acme/demo")? } is Err(_)
  link.remove()
  (root / "src/indirect.xsh").symlink(to: p"target.xsh")
  assert (run.capture --bytes git -C $root add src/indirect.xsh).status.ok
  link.symlink(to: p"indirect.xsh")
  assert (run.capture --bytes git -C $root add src/alias.xsh).status.ok
  assert try { owner_gate.check(root, "acme/demo")? } is Err(_)
  link.remove()
  link.symlink(to: p"target.xsh")
  assert (run.capture --bytes git -C $root add src/alias.xsh).status.ok
  (root / "src/indirect.xsh").remove()
  (root / "src/indirect.xsh").write("normal\n")
  (root / "AGENTS.md").symlink(to: p"src/target.xsh")
  assert (run.capture --bytes git -C $root add AGENTS.md).status.ok
  assert try { owner_gate.check(root, "acme/demo")? } is Err(_)
  (root / "AGENTS.md").remove()
  (root / "AGENTS.md").write("normal\n")
  (root / "nested").mkdir()
  (root / "nested/file.xsh").write("normal\n")
  assert (run.capture --bytes git -C $root add nested/file.xsh).status.ok
  let outside = test.temp_dir(ctx, name: "owner-gate-outside")?
  (outside / "file.xsh").write("normal\n")
  (root / "nested/file.xsh").remove()
  (root / "nested").remove()
  (root / "nested").symlink(to: outside)
  assert try { owner_gate.check(root, "acme/demo")? } is Err(_)
  (root / "nested").remove()
  (root / "inside").mkdir()
  (root / "inside/file.xsh").write("normal\n")
  (root / "nested").symlink(to: p"inside")
  assert try { owner_gate.check(root, "acme/demo")? } is Err(_)
}

test changed_decision_trees_use_the_pinned_reader [fs, process, env, net, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "owner-gate-reader")?
  let before = root / "before"
  let after = root / "after"
  before.mkdir()
  (after / "work/decisions").mkdir()
  let record = """{"version":1,"id":"WRK-1/limits","repo":"fixture/usr","question":"Which limit?","kind":"decision","options":[{"id":"small","label":"Small"}],"reason":"Capacity choice","risk":"Pressure","recommendation":"small","blocked":[{"repo":"fixture/usr","id":"WRK-1"}],"evidence":[{"ref":"proposal","revision":"1111111111111111111111111111111111111111","status":"ready"}],"prerequisites":[],"answers":[],"fulfillment":[]}"""
  let file = after / "work/decisions/a.json"
  file.write(record)
  let revision = "1111111111111111111111111111111111111111"
  (after / "work/tool.rs").write("fn main() {}\n")
  assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
  (after / "work/tool.rs").remove()
  let fake = root / "fake.xsh"
  fake.write("print \"ok\"\n")
  let rejected = env ({FLEET_WORK_READER_PATH: f"{fake}"}) { try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } }?
  assert rejected is Err(_)
  if e"FLEET_WORK_READER_PATH" is Ok(_) {
    owner_gate.validate_changes(before, after, "fixture/usr", revision)
    (after / "work/decisions/b.json").write(record)
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    (after / "work/decisions/b.json").remove()
    file.write(record.replace("\"prerequisites\":[]", with: "\"prerequisites\":[\"WRK-1/limits\"]"))
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    file.write(record.replace("\"answers\":[]", with: "\"answers\":[{}]"))
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    file.write(record)
    (after / "work/tickets").mkdir()
    let ticket = after / "work/tickets/one.json"
    let standalone = """{"kind":"ticket","version":2,"state":"open","title":"Inspect a limit","ref":{"repo":"fixture/usr","id":"WRK-2"},"scope":["input"]}"""
    ticket.write(standalone)
    owner_gate.validate_changes(before, after, "fixture/usr", revision)
    let fabricated = after / "work/tickets/replay.json"
    fabricated.write("""{"kind":"evidence","version":1,"result":"pass"}""")
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    fabricated.remove()
    for invalid in [
      standalone.replace("WRK-2", with: "WRK-1"),
      standalone.replace("\"version\":2", with: "\"version\":99"),
      standalone.replace("\"scope\"", with: "\"gate_ids\":[\"unknown\"],\"scope\""),
      standalone.replace("\"scope\"", with: "\"depends_on\":[{\"repo\":\"fixture/usr\",\"id\":\"WRK-2\"}],\"scope\""),
      standalone.replace("\"scope\"", with: "\"depends_on\":[{\"repo\":\"fixture/usr\",\"id\":\"WRK-3\"}],\"scope\""),
    ] {
      ticket.write(invalid)
      assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    }
    ticket.write("""{"kind":"ticket","version":2,"state":"open","title":"Check limits","ref":{"repo":"fixture/usr","id":"WRK-1"},"decision_ids":["WRK-1/limits"]}""")
    owner_gate.validate_changes(before, after, "fixture/usr", revision)
    ticket.write("""{"kind":"ticket","version":2,"state":"open","title":"Check limits","ref":{"repo":"fixture/usr","id":"WRK-2"},"decision_ids":["WRK-1/limits"]}""")
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    ticket.write("""{"kind":"ticket","version":2,"state":"open","title":"Check limits","ref":{"repo":"fixture/usr","id":"WRK-1"},"decision_ids":["WRK-1/missing"]}""")
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    (before / "work/decisions").mkdir()
    (before / "work/decisions/a.json").write(record)
    ticket.write(standalone)
    (before / "work/tickets").mkdir()
    (before / "work/tickets/one.json").write(standalone)
    ticket.write(standalone.replace("Inspect", with: "Verify"))
    owner_gate.validate_changes(before, after, "fixture/usr", revision)
    ticket.write(standalone.replace("WRK-2", with: "WRK-3"))
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    let gated = standalone.replace("\"scope\"", with: "\"gate_ids\":[\"check\"],\"scope\"")
    (before / "work/tickets/one.json").write(gated)
    ticket.write(standalone)
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    (before / "work/tickets/one.json").write(standalone)
    owner_gate.validate_changes(before, after, "fixture/usr", revision)
    file.write(record.replace("WRK-1", with: "WRK-3"))
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
    file.remove()
    assert try { owner_gate.validate_changes(before, after, "fixture/usr", revision)? } is Err(_)
  }
}
