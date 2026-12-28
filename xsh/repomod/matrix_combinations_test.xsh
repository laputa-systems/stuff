##! Matrix include and exclude mutation witnesses for workflow check names.
use remote_policy as protection
use workflow_checks

type Example = {matrix: Str, expected: List[Str]}

proc checks(root: Path, matrix: Str) -> Result[Set[Str]?, Error] {
  let file = root / ".github/workflows/test.yml"
  file.parent().mkdir()
  file.write("jobs:\n  test:\n    strategy:\n      matrix:\n" + matrix)
  workflow_checks.produced_check_names(root)
}

test excludes_match_only_present_axes [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let cases: List[Example] = [
    Example(
      "        exclude:\n          - os: macos\n          - missing_axis: null\n        os: [linux, macos]\n",
      [
        "test (linux)",
      ],
    ),
    Example(
      "        os: [linux, macos]\n        python: ['3.14', '3.15']\n        exclude:\n          - os: macos\n",
      [
        "test (linux, 3.14)",
        "test (linux, 3.15)",
      ],
    ),
    Example("        os: [linux, macos]\n        exclude: [{}]\n", ["test"]),
    Example("        os: [linux, macos]\n        exclude: [{os: windows}]\n", ["test (linux)", "test (macos)"]),
    Example("        v: [[one], two]\n        exclude: [{v: [one]}]\n", ["test (two)"]),
  ]
  for example in cases {
    let expected = set.from(example.expected)
    assert checks(root, example.matrix)? == expected, example.matrix
  }
}

test appended_includes_never_receive_later_overlays [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let matrix = "        os: [linux]\n        python: ['3.15']\n        include:\n          - os: windows\n          - python: '3.15'\n            extra: yes\n"
  let names = checks(root, matrix)?
  assert names == set.from(["test (linux, 3.15, yes)", "test (windows)"])
  let required = protection.Protection(
    name: "acme/demo",
    protected: true,
    strict_policy: false,
    count: 0,
    contexts: ["test (linux, 3.15, yes)", "test (windows)", "test (windows, 3.15, yes)"],
    error: null,
  )
  let findings = protection.protection_findings("acme/demo", required, names)
  assert findings.len() == 2 and ! findings[1].fixable
  assert findings[1].message == "branch protection requires status checks no workflow produces: test (windows, 3.15, yes)"
}

test excludes_then_includes_and_empty_products [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let cases: List[Example] = [
    Example(
      "        os: [linux, windows]\n        exclude: [{os: windows}]\n        include: [{os: windows, extra: yes}]\n",
      [
        "test (linux)",
        "test (windows, yes)",
      ],
    ),
    Example(
      "        os: [linux]\n        exclude: [{os: linux}]\n        include: [{extra: yes}, {os: linux, extra: no}]\n",
      [
        "test (yes)",
        "test (linux, no)",
      ],
    ),
    Example("        os: []\n        include: [{os: linux}, {os: macos}]\n", ["test (linux)", "test (macos)"]),
    Example("        include: []\n        exclude: null\n", ["test"]),
    Example("        os: [linux]\n        include: null\n        exclude: null\n", ["test (linux)"]),
    Example("        value: [1, 2]\n        include: [{value: true, extra: yes}]\n", ["test (true, yes)", "test (2)"]),
    Example("        include: [{}, {os: linux}]\n", ["test ()", "test (linux)"]),
  ]
  for example in cases { assert checks(root, example.matrix)? == set.from(example.expected), example.matrix }
}

test malformed_include_and_exclude_are_unknown [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  for matrix in [
    "        os: [linux]\n        include: {os: linux}\n",
    "        os: [linux]\n        exclude: {os: linux}\n",
    "        os: [linux]\n        exclude: [linux]\n",
    "        os: [linux]\n        include: [{42: linux}]\n",
    "        os: [linux]\n        exclude: [{42: linux}]\n",
  ] { assert checks(root, matrix)? == null, matrix }

  let required = protection.Protection(
    name: "acme/demo",
    protected: true,
    strict_policy: false,
    count: 0,
    contexts: ["anything"],
    error: null,
  )
  assert protection.protection_findings("acme/demo", required, null)[0].kind == "operational"
}
