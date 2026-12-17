##! Mapping declared owned commands to producers.

use dependency_command_policy as policy
use ownedpolicy

pure declared(name: Str) -> ownedpolicy.Declared {
  {name, status: "supported", support: "", help: null, record: null, launcher_dir: "", installed_from: null}
}

pure producer(repo: Str, commands: List[ownedpolicy.Declared]) -> ownedpolicy.Producer {
  {repo, commands, bin: [], upstream: null, sources: [], installer: null}
}

test first_producer_in_casefold_order_wins {
  let doc: ownedpolicy.Policy = ownedpolicy.Policy(
    procedure: "",
    maintainer: "",
    owners: [],
    install_manifest: "",
    not_applicable: [],
    producers: [producer("z/repo", [declared("git"), declared("z")]), producer("A/repo", [declared("git")])],
  )
  let found = policy.owned_commands(doc)
  assert found.get("git")? == "A/repo"
  assert found.get("z")? == "z/repo"
}
