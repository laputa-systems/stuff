##! Install the pinned npm release in a GitHub Actions runner.
use npm

cli main(destination: Path) {
  let script = process.script_path()?.resolve()?
  let root = script.parent().parent().parent()
  let configured = e"GITHUB_PATH" ?? ""
  let github_path = if configured == "" { null } else { fp"{configured}" }
  guard let bin = npm.setup(root, destination, github_path) else { |problem|
    io.write_stderr(f"setup-npm: {problem.message}\n")
    exit 1
  }
  print $bin
}
