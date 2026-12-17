##! Python CI workflow detection and rewrite parity.

use fleet.intent
use python_ci

const goldens = r"""[
  {
    "before": "python-version: '3.13'\n",
    "after": "python-version: '3.15'\n"
  },
  {
    "before": "PYTHON-VERSION: \"3.14.9\" # old\r\n",
    "after": "PYTHON-VERSION: \"3.15\" # old\r\n"
  },
  {
    "before": "python-version: [3.13, '3.14', 3.15.0, \"3.16\"] # legacy\r\n",
    "after": "python-version: [3.15, \"3.16\"] # legacy\r\n"
  },
  {
    "before": "python-version: [3.13, ${{ matrix.python }}] # manual\n",
    "after": "python-version: [3.13, ${{ matrix.python }}] # manual\n"
  },
  {
    "before": "python-version: [3.16, 3.15]\n",
    "after": "python-version: [3.16, 3.15]\n"
  },
  {
    "before": "python-version: 3.09.99\n",
    "after": "python-version: 3.15\n"
  },
  {
    "before": "python-version: '3.13#foo' # comment\n",
    "after": "python-version: '3.13#foo' # comment\n"
  },
  {
    "before": "python-version: foo3.14bar\n",
    "after": "python-version: foo3.14bar\n"
  },
  {
    "before": "python-version: ${{ matrix.python-version }}\n",
    "after": "python-version: ${{ matrix.python-version }}\n"
  },
  {
    "before": "python-version: '3.15'\n",
    "after": "python-version: '3.15'\n"
  },
  {
    "before": "python-version: 3.14",
    "after": "python-version: 3.15"
  },
  {
    "before": "python-version: [3.14, 3.015.000, 3.16]\n",
    "after": "python-version: [3.15, 3.16]\n"
  },
  {
    "before": "jobs:\n  a:\n    strategy:\n      matrix:\n        include:\n          - os: linux\n            python-version: '3.13'\n          - os: linux\n            python-version: '3.14'\n          - os: macos\n            python-version: '3.14'\n    steps:\n      - run: hi\n",
    "after": "jobs:\n  a:\n    strategy:\n      matrix:\n        include:\n          - os: linux\n            python-version: '3.15'\n          - os: macos\n            python-version: '3.15'\n    steps:\n      - run: hi\n"
  },
  {
    "before": "jobs:\r\n  a:\r\n    strategy:\r\n      matrix:\r\n        include:\r\n          - os: linux\r\n            python-version: '3.13'\r\n          - os: linux\r\n            python-version: '3.14'\r\n    steps:\r\n      - run: hi\r\n",
    "after": "jobs:\r\n  a:\r\n    strategy:\r\n      matrix:\r\n        include:\r\n          - os: linux\r\n            python-version: '3.15'\r\n    steps:\r\n      - run: hi\r\n"
  },
  {
    "before": "python-version:\n  - '3.13'\n  - '3.14'\n",
    "after": "python-version:\n  - '3.13'\n  - '3.14'\n"
  },
  {
    "before": "python-version: [\"3.13\", '3.13', 3.14.1] #x\n",
    "after": "python-version: [\"3.15\"] #x\n"
  }
]"""

type Object = Map[Str, Any]

proc write(root: Path, name: Str, content: Str) {
  let file = root / name
  file.parent().mkdir()
  file.write_atomic(content)
  Ok()
}

test rewrite_matches_python_goldens {
  let cases = codec.decode("json", goldens)?.require(List[Object])?
  for index, item in cases {
    let before = intent.field(item, "before").require(Str)?
    let after = intent.field(item, "after").require(Str)?
    assert python_ci.rewrite(before) == after, f"case {index}: {before}"
    assert python_ci.rewrite(after) == after, f"idempotence {index}"
  }
}

test matrix_findings_and_nonmutating_plan [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let source = """
    jobs:
      test:
        strategy:
          matrix:
            include:
              - os: ubuntu-latest
                python-version: \"3.13\"
              - os: ubuntu-latest
                python-version: \"3.14\"
              - os: macos-latest
                python-version: \"3.13\"
              - os: macos-latest
                python-version: \"3.14\"
        steps:
          - uses: actions/setup-python@v5
            with:
              python-version: \${{ matrix.python-version }}
      pytest-nightly:
        steps:
          - uses: actions/setup-python@v5
            with:
              python-version: \"3.13\" # prerelease test

    """
  let relative = ".github/workflows/ci.yml"
  write(root, relative, source)
  let findings = python_ci.check(root, "acme/demo", ["python"])?
  assert findings.len() == 5
  assert [row.message for row in findings] == [
    "line 7: Python CI versions below 3.15: 3.13",
    "line 9: Python CI versions below 3.15: 3.14",
    "line 11: Python CI versions below 3.15: 3.13",
    "line 13: Python CI versions below 3.15: 3.14",
    "line 22: Python CI versions below 3.15: 3.13",
  ]
  assert [row for row in findings if ! row.fixable].is_empty()
  let plan = python_ci.plan(root, "acme/demo", ["python"])?
  let updated = plan.get(relative)?
  assert updated.split("- os:").len() == 3
  assert updated.split("python-version: \"3.15\"").len() == 4
  assert r"python-version: ${{ matrix.python-version }}" in updated
  assert (root / relative).read_text()? == source
  write(root, relative, updated)
  assert python_ci.check(root, "acme/demo", ["python"])?.is_empty()
  assert python_ci.plan(root, "acme/demo", ["python"])?.is_empty()
}

test block_list_requires_manual_update [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    ".github/workflows/ci.yml",
    "jobs:\n  test:\n    strategy:\n      matrix:\n        python-version:\n          - \"3.13\"\n          - \"3.14\"\n",
  )
  let findings = python_ci.check(root, "acme/demo", ["python"])?
  assert findings.len() == 1 and ! findings[0].fixable
  assert findings[0].message == "line 5: Python CI versions below 3.15: 3.13, 3.14; update this workflow manually"
  assert python_ci.plan(root, "acme/demo", ["python"])?.is_empty()
}

test crlf_file_plan_matches_python_universal_newlines [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  let relative = ".github/workflows/ci.yml"
  write(root, relative, "jobs:\r\n  test:\r\n    python-version: '3.14'\r\n")
  let plan = python_ci.plan(root, "acme/demo", ["python"])?
  assert plan.get(relative)? == "jobs:\n  test:\n    python-version: '3.15'\n"
  assert (root / relative).read_text()? == "jobs:\r\n  test:\r\n    python-version: '3.14'\r\n"
}

test workflow_symlinks_and_fork_filter [fs, process, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(root, ".github/workflows/custom.yml", "python-version: '3.13'\n")
  write(root, "outside.yml", "python-version: '3.13'\n")
  let link = root / ".github/workflows/ci.yml"
  let target = root / "outside.yml"
  let made = run.capture --text ln -s $target $link
  assert made.status.ok
  let findings = python_ci.check(root, "acme/demo", ["fork", "python"])?
  assert findings.len() == 1 and findings[0].kind == "operational" and findings[0].file == ".github/workflows/ci.yml"
  assert python_ci.plan(root, "acme/demo", ["fork", "python"])?.is_empty()
}

test nonempty_dynamic_value_does_not_consume_indented_lines [fs, error] {
  let temp = fs.tempdir()?
  let root = temp.host_path()?
  write(
    root,
    ".github/workflows/ci.yml",
    r"""python-version: ${{ matrix.python }}
  - '3.13'
""",
  )
  assert python_ci.check(root, "acme/demo", ["python"])?.is_empty()
}

const finding_goldens = r"""[{"source": "python-version: \"3.13\" # comment\n", "messages": ["line 1: Python CI versions below 3.15: 3.13"], "fixable": [true]}, {"source": "python-version: [3.13, \"3.14\", 3.15]\n", "messages": ["line 1: Python CI versions below 3.15: 3.13, 3.14"], "fixable": [true]}, {"source": "python-version: [3.13, ${{ matrix.ver }}]\n", "messages": ["line 1: Python CI versions below 3.15: 3.13; update this workflow manually"], "fixable": [false]}, {"source": "python-version: ${{ matrix.ver }}\n  - 3.13\n", "messages": [], "fixable": []}, {"source": "python-version:\n  - \"3.13\"\n  - \"3.14\"\n", "messages": ["line 1: Python CI versions below 3.15: 3.13, 3.14; update this workflow manually"], "fixable": [false]}, {"source": "python-version: foo3.14.2bar\n", "messages": ["line 1: Python CI versions below 3.15: 3.14.2; update this workflow manually"], "fixable": [false]}, {"source": "python-version: \"3.13#suffix\" # comment\n", "messages": ["line 1: Python CI versions below 3.15: 3.13; update this workflow manually"], "fixable": [false]}, {"source": "python-version: \"3.15\"\n", "messages": [], "fixable": []}, {"source": "python-version: 3.14\r\npython-version: 3.9\r\n", "messages": ["line 1: Python CI versions below 3.15: 3.14", "line 2: Python CI versions below 3.15: 3.9"], "fixable": [true, true]}, {"source": "python-version: [3.13, 3.13, 3.14, 3.014]\n", "messages": ["line 1: Python CI versions below 3.15: 3.13, 3.14, 3.014"], "fixable": [true]}, {"source": "python-version: [3.15, other3.14, 3.12] # unsafe\n", "messages": ["line 1: Python CI versions below 3.15: 3.14, 3.12; update this workflow manually"], "fixable": [false]}, {"source": "python-version: '# 3.13'\n", "messages": ["line 1: Python CI versions below 3.15: 3.13; update this workflow manually"], "fixable": [false]}, {"source": "python-version: |\n  - 3.13\n", "messages": [], "fixable": []}, {"source": "python-version:\n  - \"3.13\" # first\n  - \"3.13\"\n  - \"3.14\"\n", "messages": ["line 1: Python CI versions below 3.15: 3.13, 3.14; update this workflow manually"], "fixable": [false]}]"""

test findings_match_python_goldens [fs, error] {
  let temp = fs.tempdir()?
  let base = temp.host_path()?
  let cases = codec.decode("json", finding_goldens)?.require(List[Object])?
  for index, item in cases {
    let root = base / f"case-{index}"
    root.mkdir()
    let text = intent.field(item, "source").require(Str)?
    write(root, ".github/workflows/ci.yml", text)
    let expected = intent.field(item, "messages").require(List[Str])?
    let flags = intent.field(item, "fixable").require(List[Bool])?
    let observed = python_ci.check(root, "acme/demo", ["python"])?
    assert [row.message for row in observed] == expected, f"case {index}: {text}"
    assert [row.fixable for row in observed] == flags, f"case {index}: {text}"
  }
}
