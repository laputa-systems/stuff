##! Pure owned-tools behavior: ordered JSON text, policy checks, installer scanning and coverage.

use jsonout
use ownedpolicy
use pyscan
use tools
use which

const policy_head = """
  version = 1
  maintainer = "Maintainer"
  procedure = "https://example.test/procedure"
  owners = ["acme"]
  install_manifest = ".local/state/sync/dl-owned.verified.json"
  """

const installer = """
  REPO = "acme/media-build"
  OTHER = "someone/else"

  def install_release(prog):
      owners = {
          **{name: "acme" for name in ("tool", "short")},
          "renamed": "acme",
      }
      repo = {"short": "short-rs"}.get(prog, prog)
      url = f"https://github.com/{owners[prog]}/{repo}/releases"

  def install_lz():
      fetch("https://github.com/acme/lz/releases.atom")
      fetch("https://github.com/upstream/fd/releases/latest")
  """

test json_text_matches_python_ensure_ascii {
  assert jsonout.string("a\"b\\c\n") == "\"a\\\"b\\\\c\\n\""
  assert jsonout.string("café") == "\"caf\\u00e9\""
  assert jsonout.string("😀") == "\"\\ud83d\\ude00\""
  assert jsonout.string("\u{1}") == "\"\\u0001\""
  assert jsonout.optional(null) == "null"
  assert jsonout.array(0, []) == "[]"
  assert jsonout.strings(1, ["x", "y"]) == "[\n    \"x\",\n    \"y\"\n  ]"
}

test json_objects_keep_declared_order {
  let text = jsonout.object(0, [{key: "z", value: "1"}, {key: "a", value: jsonout.string("v")}])
  assert text == "{\n  \"z\": 1,\n  \"a\": \"v\"\n}"
}

test python_repr_quotes_like_python {
  assert ownedpolicy.repr("plain") == "'plain'"
  assert ownedpolicy.repr("it's") == "\"it's\""
  assert ownedpolicy.repr("a\"b'c") == "'a\"b\\'c'"
  assert ownedpolicy.repr("tab\there") == "'tab\\there'"
}

test policy_accepts_a_declared_producer [error] {
  let source = policy_head + "\n" + """
    [producers."acme/tool"]
    bin = ["bin/tool"]
    [producers."acme/tool".commands]
    tool = { help = { source = "src/main.rs", test = "tests/help.rs" } }
    [not_applicable]
    "acme/site" = "web application"
    """
  let policy = ownedpolicy.check(source)?
  assert [producer.repo for producer in policy.producers] == ["acme/tool"]
  assert policy.maintainer == "Maintainer"
  assert policy.producers[0].bin == ["bin/tool"]
  assert policy.producers[0].commands[0].help == ownedpolicy.Help(source: "src/main.rs", test: "tests/help.rs")
}

test policy_rejects_producers_outside_owners [error] {
  let source = policy_head + "\n" + """
    [producers."other/tool".commands]
    tool = { gap = "x" }
    """
  assert ownedpolicy.check(source) is Err(_)
}

test policy_rejects_a_producer_that_is_also_not_applicable [error] {
  let source = policy_head + "\n" + """
    [producers."acme/tool".commands]
    tool = { gap = "x" }
    [not_applicable]
    "acme/tool" = "reason"
    """
  assert ownedpolicy.check(source) is Err(_)
}

test installer_scan_reads_owned_references_statically {
  let found = [item.owner + "/" + item.name for item in pyscan.repositories(installer, ["acme"])]
  assert found == ["acme/lz", "acme/media-build", "acme/renamed", "acme/short-rs", "acme/tool"]
}

test installer_scan_ignores_other_owners {
  assert pyscan.repositories(installer, ["nobody"]).is_empty()
}

test origin_matching_accepts_equivalent_remotes {
  assert which.origin_matches("acme/tool", "https://github.com/acme/tool.git")
  assert which.origin_matches("acme/tool", "git@github.com:acme/tool.git")
  assert which.origin_matches("acme/tool", "https://github.com/Acme/Tool")
  assert ! which.origin_matches("acme/tool", "https://github.com/acme/other.git")
  assert ! which.origin_matches("acme/tool", "https://example.test/acme/tool.git")
}

test coverage_states_are_covered_only_when_implemented_or_not_applicable {
  let rows: List[tools.Coverage] = [
    {repository: "acme/a", state: "implemented", detail: "", commands: []},
    {repository: "acme/b", state: "not-applicable", detail: "", commands: []},
  ]
  assert tools.all_covered(rows)
  assert ! tools.all_covered([@rows, {repository: "acme/c", state: "gap", detail: "x", commands: []}])
}
