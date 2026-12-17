##! Document regeneration from isolated substitution-policy fixtures.
use substitutes
use substitution_docs

const policy = "version = 1\n[producers.'z/tool']\nlabel = 'Zeta'\nurls = ['example.com/z']\n[producers.'a/tool']\nlabel = 'Alpha'\nactions = ['owner/tool']\n"
const expected = "<!-- generated: owned-substitutes -->\n\n| Upstream tool | Owned producer |\n| --- | --- |\n| Zeta | `z/tool` |\n| Alpha | `a/tool` |\n\n<!-- end generated -->"
const stub = "café before\n<!-- generated: owned-substitutes -->\nold\n<!-- end generated -->\nafter\n"

proc write(root: Path, relative: Str, source: Str) {
  let file = root / relative
  file.parent().mkdir()
  file.write(source)
}

test declaration_order_marker_replacement_and_idempotence [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "policy.toml", policy)
  write(root, "fleet.md", stub)
  (root / "fleet.md").chmod(0o640)
  let parsed = substitutes.parse(policy)?
  assert substitution_docs.render(parsed) == expected
  assert substitution_docs.replace(stub, parsed)? == "café before\n" + expected + "\nafter\n"
  assert substitution_docs.update(root / "policy.toml", root / "fleet.md")?
  assert (root / "fleet.md").read_text()? == "café before\n" + expected + "\nafter\n"
  assert (fs.stat(root / "fleet.md")?).mode % 4096 == 0o640
  assert ! substitution_docs.update(root / "policy.toml", root / "fleet.md")?
}

test refuses_missing_reordered_and_duplicate_begin_markers [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "policy.toml", policy)
  for source in [
    "missing",
    "<!-- end generated -->\n<!-- generated: owned-substitutes -->",
    "<!-- generated: owned-substitutes -->\n<!-- generated: owned-substitutes -->\n<!-- end generated -->",
  ] {
    write(root, "fleet.md", source)
    let result = substitution_docs.update(root / "policy.toml", root / "fleet.md")
    assert result is Err(_)
    assert (root / "fleet.md").read_text()? == source
  }

  let duplicate_end = "<!-- generated: owned-substitutes -->\nold\n<!-- end generated -->\n<!-- end generated -->"
  write(root, "fleet.md", duplicate_end)
  assert substitution_docs.update(root / "policy.toml", root / "fleet.md")?
  assert (root / "fleet.md").read_text()? == expected + "\n<!-- end generated -->"
}

test invalid_policy_never_rewrites [fs, error] { |ctx|
  let root = ctx.temp_root
  for source in [
    "bad toml [",
    "version = 2",
    "version = 1\n[producers.'a/tool']\nlabel = 'wrong | table'\nurls = ['example.com']\n",
    "version = 1\n[exempt.'a/tool'.producers.bad]\nreason = 'missing reassessment'\n",
  ] {
    write(root, "fleet.md", stub)
    write(root, "policy.toml", source)
    assert substitution_docs.update(root / "policy.toml", root / "fleet.md") is Err(_)
    assert (root / "fleet.md").read_text()? == stub
  }
}

test symlinks_and_newline_behavior [fs, error] { |ctx|
  let root = ctx.temp_root
  write(root, "policy.toml", policy)
  write(root, "real.md", stub)
  (root / "link.md").symlink(to: root / "real.md")
  assert substitution_docs.update(root / "policy.toml", root / "link.md") is Err(_)
  assert (root / "real.md").read_text()? == stub
  (root / "policy-link.toml").symlink(to: root / "policy.toml")
  assert substitution_docs.update(root / "policy-link.toml", root / "real.md") is Err(_)
  let crlf = ("café before\n" + expected + "\nafter\n").replace("\n", with: "\r\n")
  write(root, "real.md", crlf)
  assert ! substitution_docs.update(root / "policy.toml", root / "real.md")?
  assert (root / "real.md").read_text()? == crlf
  write(root, "real.md", stub.replace("\n", with: "\r\n"))
  assert substitution_docs.update(root / "policy.toml", root / "real.md")?
  assert (root / "real.md").read_text()? == "café before\n" + expected + "\nafter\n"
}

test real_policy_and_docs_copied_into_scratch [fs, error] { |ctx|
  let project = ctx.file.parent().parent().parent()
  let source_policy = (project / "fleet/policy/owned-substitutes.toml").read_text()?
  let source_docs = (project / "docs/fleet.md").read_text()?
  write(ctx.temp_root, "policy.toml", source_policy)
  write(ctx.temp_root, "fleet.md", source_docs)
  assert ! substitution_docs.update(ctx.temp_root / "policy.toml", ctx.temp_root / "fleet.md")?
  assert (ctx.temp_root / "fleet.md").read_text()? == source_docs
}

test cli_updates_only_the_selected_scratch_root [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  write(root, "fleet/policy/owned-substitutes.toml", policy)
  write(root, "docs/fleet.md", stub)
  let cli = ctx.file.resolve()?.parent() / "substitution_docs_cli.xsh"
  let vars = {REPOMOD_CATALOG: f"{root / "fleet/catalog.toml"}"}
  let first = env (vars) { run.capture --text ${ctx.xsh_bin} $cli --write-docs }?
  assert first.status.ok and first.stdout == "docs/fleet.md: updated\n"
  let second = env (vars) { run.capture --text ${ctx.xsh_bin} $cli --write-docs }?
  assert second.status.ok and second.stdout == "docs/fleet.md: unchanged\n"
  let abbreviated = env (vars) { run.capture --text ${ctx.xsh_bin} $cli --write }?
  assert abbreviated.status.ok and abbreviated.stdout == "docs/fleet.md: unchanged\n"
  let invalid = env (vars) { run.capture --text ${ctx.xsh_bin} $cli }?
  assert ! invalid.status.ok and invalid.status.shell_code()? == 2
  let help = env (vars) { run.capture --text ${ctx.xsh_bin} $cli --help }?
  assert help.status.ok and "--write-docs" in help.stdout
  let unknown = env (vars) { run.capture --text ${ctx.xsh_bin} $cli --unknown }?
  assert ! unknown.status.ok and "unrecognized arguments: --unknown" in unknown.stderr
  let explicit = env (vars) { run.capture --text ${ctx.xsh_bin} $cli --write=foo }?
  assert ! explicit.status.ok and "argument --write-docs: ignored explicit argument 'foo'" in explicit.stderr
  let abbreviated_help = env (vars) { run.capture --text ${ctx.xsh_bin} $cli --unknown --he }?
  assert abbreviated_help.status.ok and "--write-docs" in abbreviated_help.stdout
  let local = cd (root) { run.capture --text env -u REPOMOD_CATALOG ${ctx.xsh_bin} $cli --write-docs }?
  assert local.status.ok and local.stdout == "docs/fleet.md: unchanged\n", local.stderr
}
