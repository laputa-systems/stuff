##! Public command help must work before reading a catalog or validating required options.

use reference
use version

test complete_reference {
  assert reference.full.starts_with("usage: repomod ")
  let pages = [line[..-1] for line in reference.full.lines() if line.starts_with("repomod ") and line.ends_with(":")]
  assert pages.len() == 51
  for page in pages {
    assert f"usage: {page}" in reference.full
    assert f"    {page}" in reference.full
  }

  assert reference.full.split("Examples:").len() == pages.len() + 1
}

test native_help_before_required_arguments { |ctx|
  let runtime = ctx.xsh_bin
  let missing = ctx.temp_root / "absent"
  let cli = ctx.core_dir / "repomod/cli.xsh"
  let fleet = ctx.core_dir / "fleet/cli.xsh"
  let upgrades = ctx.core_dir / "upgrades/cli.xsh"
  let producer = "Maintained by Joshua Li: https://github.com/laputa-systems/stuff"
  env ({REPOMOD_CATALOG: f"{missing}"}) {
    for program in [cli, fleet] {
      let result = run.capture --text --timeout=60s $runtime $program --help
      assert result.status.ok and result.stderr == "", result.stderr
      assert "Bugs and features: follow that repository's AGENTS.md or use its issue tracker." in result.stdout
      assert result.stdout.split(producer).len() == 2
      if program == cli { assert result.stdout == reference.full + "\n" }
    }

    for tool in [{name: "repomod", program: cli}, {name: "fleet", program: fleet}] {
      for selector in ["--version", "version"] {
        let program = tool.program
        let result = run.capture --text --timeout=60s $runtime $program $selector
        assert result.status.ok and result.stderr == "", result.stderr
        assert result.stdout == f"{tool.name} 0.1.0 (source tree)\n"
      }

      let shown = version.text(tool.name, true)
      assert shown == version.text(tool.name, false) + "\n" + version.footer + "\n"
      assert producer in shown
    }

    let bare = run.capture --text --timeout=60s $runtime $cli
    assert bare.status.ok and bare.stdout == reference.full + "\n" and bare.stderr == ""
    let why = run.capture --text --timeout=60s $runtime $cli deps why -h
    assert why.status.ok and why.stdout.starts_with("usage: repomod deps why ") and "Full reference: repomod -h" in why.stdout
    let check = run.capture --text --timeout=60s $runtime $upgrades check --help
    assert check.status.ok and check.stdout.starts_with("usage: repomod upgrades check ") and "--evidence" in check.stdout
  }?
}
