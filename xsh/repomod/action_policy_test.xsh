##! Action approvals and local dependency closure.

use action_graph
use action_policy
use action_uses

const workflow = ".github/workflows/ci.yml"
const outer = ".github/actions/outer/action.yml"
const inner = ".github/actions/inner/action.yaml"

test local_closure_terminates_on_cycles_and_prefers_yml {
  let paths = [workflow, outer, inner, ".github/actions/inner/action.yml"]
  let caller = "jobs:\n  build:\n    steps:\n      - uses: ./.github/actions/outer\n"
  let first = "runs:\n  steps:\n    - uses: './.github/actions/inner' # nested\n"
  let second = "runs:\n  steps:\n    - uses: ./.github/actions/outer\n"
  let remote = "    - uses: actions/checkout@v4\n"
  var uses: Map[Str, List[action_uses.Use]] = {}
  uses = uses.set(workflow, action_uses.discover(caller, true)?)
  uses = uses.set(outer, action_uses.discover(first, false)?)
  uses = uses.set(inner, action_uses.discover(second + remote, false)?)
  uses = uses.set(paths[3], action_uses.discover(second, false)?)
  let graph = action_graph.build(paths, uses)
  assert action_graph.migrations(graph, paths).is_empty()
  assert action_graph.affected(graph, [outer]).len() == 4
  let selected = paths[..3]
  let active = action_graph.build(selected, uses)
  assert action_graph.migrations(active, selected).len() == 3
  let rewritten = action_graph.rewrite(first, active.local.get(outer)?)?
  assert rewritten == first.replace("./.github", with: r"$/.github")
  assert action_graph.rewrite(rewritten, action_uses.discover(rewritten, false)?)? == rewritten
}

test lock_coverage_and_manual_diagnostics [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let config = root / "policy/actions.toml"
  config.parent().mkdir()
  config.write(
    "[actions.\"actions/checkout\"]\nchannel = \"v4\"\nversion = \"v4.4.0\"\nsha = \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"\n",
  )
  let file = root / workflow
  file.parent().mkdir()
  file.write("jobs:\n  build:\n    steps:\n      - uses: actions/checkout@v4.4.0\n      - uses: acme/other@v1\n")
  let pins = env ({REPOMOD_CATALOG: f"{root}/catalog.toml"}) { action_policy.read(root)? }?
  let rows = action_policy.approvals(root, "owner/repo", [workflow], pins)?
  assert rows.len() == 2
  assert rows[0].line == 4 and rows[0].column == 15
  assert rows[0].code == "missing-lock-pin" and rows[0].fixable
  assert rows[1].code == "unknown-action" and ! rows[1].fixable
}
