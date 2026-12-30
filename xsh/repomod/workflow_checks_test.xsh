##! Static workflow check-name discovery on disposable repositories.
use workflow_checks

proc write(root: Path, name: Str, content: Str) {
  let file = root / ".github/workflows" / name
  file.parent().mkdir()
  file.write(content)
}

test no_workflows_and_static_jobs [fs, error] {
  let root = fs.tempdir()?.host_path()?
  assert workflow_checks.produced_check_names(root)? == null
  write(root, "ci.yml", "jobs:\n  build: {}\n  lint:\n    name: Lint code\n")
  let names = workflow_checks.produced_check_names(root)?
  assert names != null and (names ?? set.from([])) == set.from(["build", "Lint code"])
  write(root, "other.yaml", "jobs:\n  deploy: {}\n")
  assert workflow_checks.produced_check_names(root)? == set.from(["build", "Lint code", "deploy"])
}

test stuff_declares_its_required_policy_check [fs, error] {
  let names = workflow_checks.produced_check_names(p".", required: ["fleet-policy"])?
  assert names != null and "fleet-policy" in names
}

test dynamic_axes_leave_only_the_static_sibling_verified [fs, error] {
  let root = fs.tempdir()?.host_path()?
  let expression = r"'${{ fromJSON(inputs.os) }}'"
  write(root, "ci.yml", "jobs: {fleet-policy: {}, build: {strategy: {matrix: {os: " + expression + "}}}}")
  assert workflow_checks.produced_check_names(root)? == null
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == set.from(["fleet-policy"])
  assert workflow_checks.produced_check_names(root, required: ["build"])? == null
  write(root, "ci.yml", "jobs: {fleet-policy: {}, build: {strategy: {matrix: {os: linux}}}}")
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == null
}

test github_context_names_do_not_hide_or_supply_literal_checks [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(root, "gate.yml", "jobs: {fleet-policy: {}}")
  write(root, "release.yml", r"jobs: {publish: {name: 'publish release-${{ github.sha }}'}}")
  assert workflow_checks.produced_check_names(root)? == null
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == set.from(["fleet-policy"])
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy", "publish"])? == null
  assert workflow_checks.produced_check_names(root, required: ["publish release-"])? == null
  write(root, "release.yml", r"jobs: {publish: {name: '${{ github.sha }} ${{ matrix.missing }}'}}")
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == null
  write(root, "gate.yml", r"jobs: {fleet-policy: {name: 'fleet-policy${{github.ref}}'}}")
  write(root, "release.yml", "jobs: {publish: {}}")
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == null
}

test input_names_do_not_hide_or_supply_literal_checks [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(root, "gate.yml", "jobs: {fleet-policy: {}}")
  write(root, "probe.yml", r"jobs: {probe: {name: 'capability probe (${{ inputs.runner }})'}}")
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == set.from(["fleet-policy"])
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy", "probe"])? == null
  assert workflow_checks.produced_check_names(root, required: ["capability probe ()"])? == null
  write(root, "gate.yml", r"jobs: {fleet-policy: {name: '${{ inputs.runner }}'}}")
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == null
}

test reusable_jobs_never_supply_a_required_name [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(root, "release.yml", "jobs: {release: {uses: ./.github/workflows/ci.yml}}")
  write(root, "ci.yml", "jobs: {fleet-policy: {}}")
  assert workflow_checks.produced_check_names(root)? == null
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == set.from(["fleet-policy"])
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy", "release"])? == null
  write(root, "ci.yml", "jobs: {fleet-policy: {name: other}}")
  assert workflow_checks.produced_check_names(root, required: ["fleet-policy"])? == null
}

test object_members_cannot_hide_the_reserved_check [error] {
  let source = r"""jobs:
  build:
    name: ${{ matrix.distro.name }}
    strategy:
      matrix:
        distro: [{name: safe}, {name: fleet-policy}]
"""
  assert workflow_checks.declares_check(source, "fleet-policy")?
  assert !workflow_checks.declares_check(source.replace("fleet-policy", with: "second"), "fleet-policy")?
  for invalid in ["other: missing", "name: [nested]"] {
    assert workflow_checks.declares_check(source.replace("name: fleet-policy", with: invalid), "fleet-policy") is Err(_)
  }
}

test unnamed_object_axes_keep_the_job_id_without_proving_full_inventory [fs, error] {
  let root = fs.tempdir()?.host_path()?
  let source = "jobs: {build: {strategy: {matrix: {settings: [{artifact: fleet-policy}]}}}}"
  assert !workflow_checks.declares_check(source, "fleet-policy")?
  assert workflow_checks.declares_check(source.replace("build:", with: "fleet-policy:"), "fleet-policy")?
  write(root, "ci.yml", source)
  assert workflow_checks.produced_check_names(root)? == null
}

test matrix_expansion_and_exclusion [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(
    root,
    "ci.yml",
    r"""jobs:
  test:
    name: café (${{ matrix.os }}, ${{ matrix.python }})
    strategy:
      matrix:
        os: [ubuntu, macos]
        python: ['3.14', '3.15']
        exclude:
          - os: macos
            python: '3.14'
        include:
          - os: windows
            python: '3.15'
  unit:
    strategy:
      matrix:
        node: [20, 22]
""",
  )
  let names = workflow_checks.produced_check_names(root)?
  assert names == set.from(
    ["café (ubuntu, 3.14)", "café (ubuntu, 3.15)", "café (macos, 3.15)", "café (windows, 3.15)", "unit (20)", "unit (22)"],
  )
}

test includes_are_separate_and_overwrite_values [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(
    root,
    "ci.yml",
    "jobs:\n  test:\n    strategy:\n      matrix:\n        fruit: [apple, pear]\n        animal: [cat, dog]\n        include:\n          - color: green\n          - color: pink\n            animal: cat\n          - fruit: apple\n            shape: circle\n          - fruit: banana\n",
  )
  assert workflow_checks.produced_check_names(root)? == set.from(
    [
      "test (apple, cat, pink, circle)",
      "test (apple, dog, green, circle)",
      "test (pear, cat, pink)",
      "test (pear, dog, green)",
      "test (banana)",
    ],
  )
}

test empty_axes_and_includes [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(
    root,
    "ci.yml",
    "jobs:\n  first:\n    strategy:\n      matrix:\n        include:\n          - os: linux\n            runtime: '3.15'\n          - os: macos\n            runtime: '3.15'\n  second:\n    strategy:\n      matrix:\n        value: []\n",
  )
  assert workflow_checks.produced_check_names(root)? == set.from(
    ["first (linux, 3.15)", "first (macos, 3.15)", "second"],
  )
}

test unknown_workflows_and_invalid_matrix [fs, error] {
  let root = fs.tempdir()?.host_path()?
  for source in [
    "jobs: [bad]",
    "jobs: {test: {name: 2024-01-01}}",
    "jobs: {test: {name: .inf}}",
    "jobs: {test: {uses: owner/repo/path@v1}}",
    "jobs: {test: {name: 42}}",
    "jobs: {test: {strategy: {matrix: {os: linux}}}}",
    "jobs: {test: {strategy: {matrix: {42: [linux]}}}}",
    "jobs: {test: {strategy: {matrix: {include: [wrong]}}}}",
    "jobs: [",
    r"jobs: {test: {name: '${{ github.ref }}'}}",
    r"jobs: {test: {strategy: {matrix: '${{ fromJSON(needs.plan.outputs.matrix) }}'}}}",
  ] {
    write(root, "ci.yml", source)
    assert workflow_checks.produced_check_names(root)? == null, source
  }
}

test symlink_refusal_and_scalar_rendering [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(root, "ci.yml", "jobs:\n  test:\n    strategy:\n      matrix:\n        value: [true, false, null, yes, 42]\n")
  assert workflow_checks.produced_check_names(root)? == set.from(
    ["test (true)", "test (false)", "test ()", "test (yes)", "test (42)"],
  )
  (root / ".github/workflows/linked.yml").symlink(to: root / ".github/workflows/ci.yml")
  assert workflow_checks.produced_check_names(root)? == null
}

test merged_axes_and_numeric_equality [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(
    root,
    "ci.yml",
    "base: &base {os: [linux], value: [1, 2]}\njobs:\n  test:\n    strategy:\n      matrix:\n        <<: *base\n        exclude: [{value: true}]\n        include: [{value: 2, extra: yes}]\n",
  )
  assert workflow_checks.produced_check_names(root)? == set.from(["test (linux, 2, yes)"])
  write(
    root,
    "ci.yml",
    "jobs: {test: {strategy: {matrix: {v: [9007199254740992, 9007199254740993], exclude: [{v: 9007199254740992}]}}}}",
  )
  assert workflow_checks.produced_check_names(root)? == set.from(["test (9007199254740993)"])
}

test floats_nonfinite_and_dates [fs, error] {
  let root = fs.tempdir()?.host_path()?
  write(root, "ci.yml", "jobs: {test: {strategy: {matrix: {v: [1.0, -0.0, 1e-5, 1e16, .nan, .inf, -.inf]}}}}")
  assert workflow_checks.produced_check_names(root)? == set.from(
    ["test (1.0)", "test (-0.0)", "test (1e-05)", "test (1e+16)", "test (nan)", "test (inf)", "test (-inf)"],
  )
  write(
    root,
    "ci.yml",
    "jobs: {test: {strategy: {matrix: {v: [2024-01-01, '2024-01-01'], exclude: [{v: 2024-01-01}]}}}}",
  )
  assert workflow_checks.produced_check_names(root)? == set.from(["test (2024-01-01)"])
  write(root, "ci.yml", "jobs: {test: {strategy: {matrix: {v: [2024-01-01]}}}}")
  assert workflow_checks.produced_check_names(root)? == null
  write(
    root,
    "ci.yml",
    "jobs: {test: {strategy: {matrix: {v: [0xffffffffffffffff, !!int 9223372036854775808, !!float .inf]}}}}",
  )
  assert workflow_checks.produced_check_names(root)? == set.from(
    ["test (18446744073709551615)", "test (9223372036854775808)", "test (inf)"],
  )
  write(root, "ci.yml", "unused: .inf\njobs: {test: {}}")
  assert workflow_checks.produced_check_names(root)? == set.from(["test"])
}
