##! Run the disposable acme/tool fixture in a separate process for lock and signal tests.

use fix_repository
use fleet.github
use fleet.intent
use rule

cli main(root: Path, base: Str, output: Path) {
  let data: intent.Object = {workspace: {root: f"{root}", personal_owner: "acme"}}
  let repo = rule.Repo(name: "acme/tool", tags: [], private: false, ignored: [])
  let conn = github.Client(base: "http://127.0.0.1:1", token: "")
  let outcome = fix_repository.fix_repository(data, repo, ["generated-artifacts"], "main", base, conn)?
  output.write(json.encode({commits: outcome.commits.len(), failures: outcome.failures.len(), branch: outcome.branch})?)
}
