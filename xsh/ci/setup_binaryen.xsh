##! Install Binaryen in a GitHub Actions runner.

use binaryen

cli main() {
  let directory = e"RUNNER_TEMP"?
  let path = e"GITHUB_PATH"?
  binaryen.setup(fp"{directory}", fp"{path}")
}
