##! System package installation inventory.
use dependency_installs as installs
use dependency_model as model

test surfaces {
  for path in [
    ".github/workflows/ci.yaml",
    "sub/dir/Makefile",
    "tools/build.mk",
    "flake.nix",
    "docker/Dockerfile",
    "scripts/deploy.sh",
    "docker/proxy.conf",
  ] { assert installs.matches(path), path }

  for path in [
    "Cargo.toml",
    "pyproject.toml",
    "package.json",
    "tests/scripts/install.sh",
    "docs/scripts/install.sh",
    "src/main.rs",
  ] { assert ! installs.matches(path), path }
}

test system_packages_and_docker_apk_exclusion {
  let workflow = "jobs:\n  build:\n    steps:\n      - run: apt-get update && apt-get install -y git curl \\\n          python3\n"
  let shell = "apk add --no-cache git\npacman -S --noconfirm mold\nbrew install cmake\n"
  let result = installs.extract(
    [
      model.input_content(".github/workflows/ci.yml", workflow),
      model.input_content("scripts/setup.sh", shell),
      model.input_content("Makefile", "all:\n\tapt-get install -y jq\n"),
      model.input_content("Dockerfile", "RUN apk add git\nRUN apt-get install -y curl\n"),
    ],
  )?
  let purls = set.from([i.purl for i in result.instances])
  assert purls == set.from(
    [
      "pkg:system/apt/git",
      "pkg:system/apt/curl",
      "pkg:system/apt/python3",
      "pkg:apk/git",
      "pkg:system/pacman/mold",
      "pkg:system/brew/cmake",
      "pkg:system/apt/jq",
    ],
  )
  for edge in result.edges {
    assert edge.relation == "direct" and edge.scope == "system" and edge.resolution == "declared_only"
  }
}

test unresolved_arguments_keep_literal_packages_without_copying_shell_fragments {
  let source = "apt install git >/dev/null 2>&1 \$*; exec sh other\nbrew install owner/tap/tool@2\napk add > log curl; echo done"
  let result = installs.extract([model.input_content("scripts/setup.sh", source)])?
  assert [item.name for item in result.components] == ["apt/git", "brew/owner/tap/tool@2", "curl"]
  assert result.issues.len() == 1 and result.issues[0].locator == "L1"
  assert "/dev/null" not in result.issues[0].message
}

test unknown_and_recursive_variables_leave_visible_coverage_gaps {
  let source = "MORE=git \$UNKNOWN\nLOOP=\$LOOP\napt install \$PACKAGES\napk add \$MORE\nbrew install \$LOOP"
  let result = installs.extract([model.input_content("scripts/setup.sh", source)])?
  assert [item.name for item in result.components] == ["git"]
  assert [item.locator ?? "" for item in result.issues] == ["L3", "L4", "L5"]
  for item in result.issues { assert item.kind == "dynamic_value" }
}

test assignments_and_continuations {
  let text = """
    PKGS=git curl
    apt-get install -y \$PKGS \\
        python3

    """
  let values = installs.assignments(text)
  let rows = installs.logical_lines(text)
  let result = installs.system_package_installs(rows[1].text, values)
  assert [item.name for item in result] == ["git", "curl", "python3"]
  assert rows[1].line == 2
}

test package_managers_and_expansion_boundaries {
  let values: Map[Str, Str] = {PACKAGES: "git curl", ONE: r"$PACKAGES", LOOP: r"$LOOP"}
  let row = "apt install -y " + r"$ONE" + " && dnf install --assumeyes wget && yum install rpm && pacman -Sy --noconfirm make && brew install cmake"
  let found = installs.system_package_installs(row, values)
  assert [item.manager + "/" + item.name for item in found] == [
    "apt/git",
    "apt/curl",
    "brew/cmake",
    "dnf/wget",
    "dnf/rpm",
    "pacman/make",
  ]
  assert installs.system_package_installs("apt install " + r"$LOOP", values).is_empty()
  assert installs.system_package_installs("pacman -Q installed", values).is_empty()
}
