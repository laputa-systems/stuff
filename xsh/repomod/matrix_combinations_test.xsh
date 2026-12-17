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
    Example(matrix: "        exclude:\n          - os: macos\n          - missing_axis: null\n        os: [linux, macos]\n", expected: ["test (linux)"]),
    Example(matrix: "        os: [linux, macos]\n        python: ['3.14', '3.15']\n        exclude:\n          - os: macos\n", expected: ["test (linux, 3.14)", "test (linux, 3.15)"]),
    Example(matrix: "        os: [linux, macos]\n        exclude: [{}]\n", expected: ["test"]),
    Example(matrix: "        os: [linux, macos]\n        exclude: [{os: windows}]\n", expected: ["test (linux)", "test (macos)"]),
    Example(matrix: "        v: [[one], two]\n        exclude: [{v: [one]}]\n", expected: ["test (two)"]),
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
  let required = protection.Protection(name: "acme/demo", protected: true, count: 0, contexts: ["test (linux, 3.15, yes)", "test (windows)", "test (windows, 3.15, yes)"], error: null)
  let findings = protection.protection_findings("acme/demo", required, names)
  assert findings.len() == 1 and !findings[0].fixable
  assert findings[0].message == "branch protection requires status checks no workflow produces: test (windows, 3.15, yes)"
}

test excludes_then_includes_and_empty_products [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let cases: List[Example] = [
    Example(matrix: "        os: [linux, windows]\n        exclude: [{os: windows}]\n        include: [{os: windows, extra: yes}]\n", expected: ["test (linux)", "test (windows, yes)"]),
    Example(matrix: "        os: [linux]\n        exclude: [{os: linux}]\n        include: [{extra: yes}, {os: linux, extra: no}]\n", expected: ["test (yes)", "test (linux, no)"]),
    Example(matrix: "        os: []\n        include: [{os: linux}, {os: macos}]\n", expected: ["test (linux)", "test (macos)"]),
    Example(matrix: "        include: []\n        exclude: null\n", expected: ["test"]),
    Example(matrix: "        os: [linux]\n        include: null\n        exclude: null\n", expected: ["test (linux)"]),
    Example(matrix: "        value: [1, 2]\n        include: [{value: true, extra: yes}]\n", expected: ["test (true, yes)", "test (2)"]),
    Example(matrix: "        include: [{}, {os: linux}]\n", expected: ["test ()", "test (linux)"]),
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
  let required = protection.Protection(name: "acme/demo", protected: true, count: 0, contexts: ["anything"], error: null)
  assert protection.protection_findings("acme/demo", required, null).is_empty()
}
