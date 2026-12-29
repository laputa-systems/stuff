##! Exercise the fleet scopes with the exact usr tools selected by the workflow.

cli main() {
  tempdir bin {
    let root = p".work/usr-tools/dotfiles/base/.local/bin".resolve()?
    for name in ["workflow-lint", "todo"] {
      let tool = bin / name
      tool.symlink(to: root / name)
      let probe = run.capture --text $tool --help
      fail f"unavailable pinned {name}" unless probe.status.ok
    }
    let _ = process.which("ast-grep")?
    env ({PATH: f"{bin}:{e"PATH"?}"}) {
      run sh fleet/xsht test xsh/ci/path_filter_test.xsh xsh/fleet/ xsh/repomod/dependency_ xsh/repomod/fleet_preview_test.xsh xsh/repomod/preview_golden_test.xsh
    }
  }
}
