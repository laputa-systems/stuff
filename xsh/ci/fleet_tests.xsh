##! Run the whole fleet tooling suite with the tools the workflow selected.

cli main() {
  run uv sync --locked --only-group dev
  let replay = json.decode(p"work/tickets/replay.json".read_text()?)?.require(Map[Any])?
  let tested = replay.get("source_revision")?.require(Str)?
  fail "the accepted replay names no commit" unless rx"^[0-9a-f]{40}$".matches(tested)
  run git fetch -q --depth=1 --no-tags origin $tested
  let _ = process.which("ast-grep")?
  let python = path.absolute(p".venv/bin")?
  tempdir bin {
    link_tool(bin, "workflow-lint")
    env ({PATH: f"{bin}:{python}:{e"PATH"?}", REPOMOD_RUFF: f"{python}/ruff"}) {
      # The first use fetches the pinned runner, which the denied network could not.
      let _ = run.text sh fleet/xsht --help
      run sh deploy/offline.sh make repomod-test

      # The suite above skips these without todo, which fetches its own runtime.
      link_tool(bin, "todo")
      run sh fleet/xsht test xsh/fleet/claims_test.xsh
    }
  }
}

proc link_tool(bin: Path, name: Str) {
  let tool = bin / name
  tool.symlink(to: fp".work/usr-tools/dotfiles/base/.local/bin/{name}".resolve()?)
  let probe = run.capture --text $tool --help
  fail f"unavailable pinned {name}" unless probe.status.ok
}
