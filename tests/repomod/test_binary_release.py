from __future__ import annotations

import difflib
import shutil
import struct
import subprocess
import sys
from dataclasses import replace
from hashlib import sha256
from pathlib import Path

import pytest

from repomod import paths
from repomod.rules import musl_toolchain, release_notes, rules, static_elf
from repomod.rules.binary_release import (
    _binary_release_findings,
    _binary_release_notes_findings,
    _binary_release_notes_fix,
    _binary_release_standard_findings,
    _binary_release_standard_fix,
    _binary_release_static_findings,
    _binary_release_static_fix,
    has_binary_release_contract,
)
from repomod.types import RepoId, Repository

STATIC_FIXTURES = Path(__file__).parent / "fixtures" / "static_elf"


def write_workflow(root: Path, source: str) -> None:
    workflows = root / ".github" / "workflows"
    workflows.mkdir(parents=True, exist_ok=True)
    (workflows / "release.yml").write_text(source, encoding="utf-8")


def binary_workflow(command: str) -> str:
    return (
        "name: release\n"
        "on:\n"
        "  workflow_dispatch:\n"
        "jobs:\n"
        "  build:\n"
        "    strategy:\n"
        "      matrix:\n"
        "        target: [x86_64-unknown-linux-musl, aarch64-apple-darwin]\n"
        "    steps:\n"
        f"      - run: {command}\n"
        "      - uses: actions/upload-artifact@v7\n"
        "        with:\n          path: demo\n"
        "  release:\n"
        "    env:\n"
        "      RELEASE_TAG: release-${{ github.sha }}\n"
        "    steps:\n"
        "      - uses: actions/download-artifact@v7\n"
        "        with:\n          path: dist\n"
        "      - run: zip dist/demo.zip demo\n"
        "      - run: gh release create \"$RELEASE_TAG\" dist/demo.zip --prerelease --target \"$GITHUB_SHA\"\n"
    )


def standard_workflow(targets: list[str]) -> str:
    matrix = "\n".join(f"            target: {target}" for target in targets)
    return (
        "name: release\n"
        "on:\n"
        "  workflow_dispatch:\n"
        "jobs:\n"
        "  preflight:\n"
        "    steps:\n"
        "      - run: |\n"
        "          default_branch=$(gh api \"repos/$REPOSITORY\" --jq '.default_branch')\n"
        "          if [[ \"$REF\" != \"refs/heads/$default_branch\" ]]; then exit 1; fi\n"
        "  build:\n"
        "    strategy:\n"
        "      matrix:\n"
        "        include:\n"
        f"{matrix}\n"
        "    steps:\n"
        "      - run: cargo build --locked --release --target \"${{ matrix.target }}\"\n"
        "      - uses: actions/upload-artifact@v7\n"
        "  release:\n"
        "    env:\n"
        "      RELEASE_TAG: release-${{ github.sha }}\n"
        "    steps:\n"
        "      - uses: actions/download-artifact@v7\n"
        "        with:\n          path: dist\n"
        "      - run: |\n"
        "          if response=$(gh api \"repos/$REPOSITORY/git/refs\" "
        "-f \"ref=refs/tags/$RELEASE_TAG\" -f \"sha=$GITHUB_SHA\" 2>&1); then\n"
        "            echo ok\n"
        "          fi\n"
        "      - run: |\n"
        "          tar -cJf dist/demo.tar.xz demo\n"
        "          sha256sum dist/demo.tar.xz > dist/SHA256SUMS\n"
        "          gh release create \"$RELEASE_TAG\" dist/demo.tar.xz dist/SHA256SUMS "
        "--prerelease --verify-tag --title \"$RELEASE_TAG\"\n"
    )


def write_rust_executable(root: Path) -> None:
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "1.0.0"\nedition = "2024"\n',
        encoding="utf-8",
    )
    source = root / "src" / "main.rs"
    source.parent.mkdir(exist_ok=True)
    source.write_text("fn main() {}\n", encoding="utf-8")


@pytest.mark.parametrize(
    ("language", "manifest", "command"),
    [
        ("rust", "Cargo.toml", "cargo build --release --target x86_64-unknown-linux-musl"),
        ("go", "go.mod", "go build -o demo ./cmd/demo"),
        ("swift", "Package.swift", "swift build -c release"),
    ],
)
def test_standard_native_prerelease_requires_tool_only(
    tmp_path: Path, language: str, manifest: str, command: str
) -> None:
    if language == "rust":
        (tmp_path / manifest).write_text(
            '[package]\nname = "demo"\nversion = "1.0.0"\nedition = "2024"\n',
            encoding="utf-8",
        )
        source = tmp_path / "src" / "main.rs"
        source.parent.mkdir()
        source.write_text("fn main() {}\n", encoding="utf-8")
    elif language == "go":
        (tmp_path / manifest).write_text("module example.com/demo\ngo 1.23\n", encoding="utf-8")
        (tmp_path / "main.go").write_text("package main\nfunc main() {}\n", encoding="utf-8")
    else:
        (tmp_path / manifest).write_text(
            '// swift-tools-version: 6.0\nimport PackageDescription\n'
            'let package = Package(name: "Demo", targets: [.executableTarget(name: "Demo")])\n',
            encoding="utf-8",
        )
    write_workflow(tmp_path, binary_workflow(command))
    tool = Repository(RepoId("laputa-systems", "srv"), ("tool",))

    assert _binary_release_findings(tmp_path, tool) == []
    vacuous = Repository(tool.id, ("library",))
    vacuous_findings = _binary_release_findings(tmp_path, vacuous)

    assert len(vacuous_findings) == 1
    assert vacuous_findings[0].rule == "binary-release-tags"
    assert "require the tool role" in vacuous_findings[0].message


_TOOL_FIXTURES = [
    ("laputa-systems_srv", "laputa-systems/srv"),
    ("joshuarli_ish", "joshuarli/ish"),
    ("laputa-systems_diff-pretty", "laputa-systems/diff-pretty"),
    ("laputa-systems_xsh", "laputa-systems/xsh"),
    ("joshuarli_mactop", "joshuarli/mactop"),
    ("joshuarli_gh", "joshuarli/gh"),
    ("laputa-systems_zzz", "laputa-systems/zzz"),
    ("laputa-systems_git-build", "laputa-systems/git-build"),
]


def test_captured_fleet_workflows_require_exactly_the_tool_role(tmp_path: Path) -> None:
    for fixture_name, repository_id in _TOOL_FIXTURES:
        fixture = Path(__file__).parent / "fixtures" / "binary_release" / fixture_name
        root = tmp_path / fixture_name
        shutil.copytree(fixture, root)
        owner, name = repository_id.split("/")

        assert _binary_release_findings(
            root, Repository(RepoId(owner, name), ("tool",))
        ) == [], fixture_name


def test_captured_binary_releases_reject_extra_roles(tmp_path: Path) -> None:
    for fixture_name, repository_id in _TOOL_FIXTURES:
        fixture = Path(__file__).parent / "fixtures" / "binary_release" / fixture_name
        for extra_tag in ("library", "app"):
            root = tmp_path / f"{fixture_name}-{extra_tag}"
            shutil.copytree(fixture, root)
            owner, name = repository_id.split("/")

            findings = _binary_release_findings(
                root, Repository(RepoId(owner, name), ("tool", extra_tag))
            )

            assert len(findings) == 1, (fixture_name, extra_tag)
            assert findings[0].severity == "error"
            assert "remove " + extra_tag in findings[0].message


def test_captured_binary_releases_allow_fork_platform_and_language_tags(
    tmp_path: Path,
) -> None:
    allowed = [
        ("tool", "fork"),
        ("tool", "fork", "fork-diverged", "rust"),
        ("tool", "linux"),
        ("tool", "macos", "swift"),
        ("tool", "rust"),
    ]
    for fixture_name, repository_id in _TOOL_FIXTURES:
        fixture = Path(__file__).parent / "fixtures" / "binary_release" / fixture_name
        owner, name = repository_id.split("/")
        for tags in allowed:
            root = tmp_path / f"{fixture_name}-{'-'.join(tags)}"
            shutil.copytree(fixture, root)

            assert _binary_release_findings(
                root, Repository(RepoId(owner, name), tags)
            ) == [], (fixture_name, tags)


def write_c_executable(root: Path) -> None:
    (root / "Makefile").write_text(
        "CC ?= clang\nCFLAGS ?= -O3\n\ndemo: src/demo/demo.c\n"
        "\t$(CC) $(CFLAGS) src/demo/demo.c -o demo\n",
        encoding="utf-8",
    )
    source = root / "src" / "demo" / "demo.c"
    source.parent.mkdir(parents=True, exist_ok=True)
    source.write_text("int main(void) { return 0; }\n", encoding="utf-8")


def test_make_c_build_recognizes_c_makefile_layout(tmp_path: Path) -> None:
    write_c_executable(tmp_path)
    write_workflow(tmp_path, binary_workflow("make git"))
    tool = Repository(RepoId("laputa-systems", "git-build"), ("tool",))

    assert _binary_release_findings(tmp_path, tool) == []
    assert _binary_release_findings(tmp_path, Repository(tool.id, ("tool", "c"))) == []

    bare = Repository(tool.id, ("library",))
    bare_findings = _binary_release_findings(tmp_path, bare)

    assert len(bare_findings) == 1
    assert bare_findings[0].rule == "binary-release-tags"


def test_make_without_c_sources_is_not_a_native_build(tmp_path: Path) -> None:
    (tmp_path / "Makefile").write_text("help:\n\techo help\n", encoding="utf-8")
    write_workflow(tmp_path, binary_workflow("make git"))
    repository = Repository(RepoId("laputa-systems", "git-build"), ("tool",))

    findings = _binary_release_findings(tmp_path, repository)

    assert len(findings) == 1
    assert findings[0].severity == "warning"
    assert "does not establish" in findings[0].message


def write_c_dockerfile(root: Path) -> None:
    (root / "Dockerfile").write_text(
        "FROM alpine:3.24.1\n"
        "ADD --checksum=sha256:abc --unpack=true "
        "https://www.kernel.org/pub/software/scm/git/git-2.56.0.tar.xz /src/\n"
        "WORKDIR /src/git-2.56.0\n"
        'RUN make CC=clang CFLAGS="-O3" git git-shell\n',
        encoding="utf-8",
    )


def test_docker_c_build_recognizes_tarball_layout_without_sources(
    tmp_path: Path,
) -> None:
    write_c_dockerfile(tmp_path)
    write_workflow(tmp_path, binary_workflow("make git"))
    repository = Repository(RepoId("laputa-systems", "git-build"), ("tool", "c"))

    assert _binary_release_findings(tmp_path, repository) == []

    (tmp_path / "Dockerfile").write_text("FROM alpine:3.24.1\n", encoding="utf-8")

    findings = _binary_release_findings(tmp_path, repository)

    assert len(findings) == 1
    assert findings[0].severity == "warning"


def test_captured_c_makefile_fixture_passes_binary_policy(tmp_path: Path) -> None:
    fixture = (
        Path(__file__).parent
        / "fixtures"
        / "binary_release"
        / "laputa-systems_git-build"
    )
    root = tmp_path / "git-build"
    shutil.copytree(fixture, root)
    repository = Repository(RepoId("laputa-systems", "git-build"), ("tool", "c"))

    assert _binary_release_findings(root, repository) == []
    assert any(".tar.xz archives" in f.message for f in _binary_release_standard_findings(root, repository))

    plan = _binary_release_static_fix(root, repository)
    assert set(plan) == {".github/workflows/release.yml"}
    (root / ".github" / "workflows" / "release.yml").write_text(
        plan[".github/workflows/release.yml"], encoding="utf-8"
    )

    assert _binary_release_static_findings(root, repository) == []


def test_static_smoke_permits_multiple_elf_artifacts_per_arch(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    write_workflow(
        tmp_path,
        binary_workflow("cargo build --release --target x86_64-unknown-linux-musl"),
    )
    tool = Repository(RepoId("acme", "demo"), ("tool",))
    workflow = _binary_release_static_fix(tmp_path, tool)[
        ".github/workflows/release.yml"
    ]

    assert "expected at least one artifact for" in workflow
    assert "ELFCLASS64" in workflow
    assert "aarch64" in workflow


def test_captured_python_wheel_prerelease_is_not_a_binary_tool_policy(
    tmp_path: Path,
) -> None:
    fixture = Path(__file__).parent / "fixtures" / "binary_release" / "joshuarli_pytest-parallel"
    root = tmp_path / "pytest-parallel"
    shutil.copytree(fixture, root)

    findings = _binary_release_findings(
        root,
        Repository(RepoId("joshuarli", "pytest-parallel"), ("library", "pypi", "python")),
    )

    assert findings == []


def test_binary_static_fixer_checks_downloaded_linux_artifacts_before_prerelease(
    tmp_path: Path,
) -> None:
    write_rust_executable(tmp_path)
    write_workflow(
        tmp_path,
        binary_workflow("cargo build --release --target x86_64-unknown-linux-musl"),
    )
    tool = Repository(RepoId("acme", "demo"), ("tool", "fork"))

    finding = _binary_release_static_findings(tmp_path, tool)
    plan = _binary_release_static_fix(tmp_path, tool)

    assert len(finding) == 1
    assert finding[0].rule == "binary-release-static"
    assert finding[0].fixable
    assert set(plan) == {".github/workflows/release.yml"}
    workflow = plan[".github/workflows/release.yml"]
    release_job = workflow.split("  release:\n", 1)[1]
    assert release_job.index("actions/download-artifact") < release_job.index(
        "Verify Linux ELF artifacts are fully static"
    ) < release_job.index("gh release create")
    assert "ELFCLASS64" in release_job
    assert "DT_NEEDED" in release_job
    assert "<<'PY'" in release_job
    assert "self-contained" in release_job
    assert '"$RUNNER_TEMP/linker-trace"' not in release_job

    workflow_path = tmp_path / ".github" / "workflows" / "release.yml"
    workflow_path.write_text(workflow, encoding="utf-8")

    assert _binary_release_static_findings(tmp_path, tool) == []
    assert _binary_release_static_fix(tmp_path, tool) == {}


def test_binary_static_fixer_repositions_a_misplaced_smoke(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    write_workflow(
        tmp_path,
        binary_workflow("cargo build --release --target x86_64-unknown-linux-musl"),
    )
    tool = Repository(RepoId("acme", "demo"), ("tool",))
    workflow_path = tmp_path / ".github" / "workflows" / "release.yml"
    workflow = _binary_release_static_fix(tmp_path, tool)[".github/workflows/release.yml"]
    smoke_start = workflow.index("      - name: Verify Linux ELF artifacts are fully static")
    smoke_end = workflow.index("      - run: zip dist/demo.zip demo", smoke_start)
    smoke = workflow[smoke_start:smoke_end]
    misplaced = workflow[:smoke_start] + workflow[smoke_end:] + smoke
    workflow_path.write_text(misplaced, encoding="utf-8")

    finding = _binary_release_static_findings(tmp_path, tool)
    plan = _binary_release_static_fix(tmp_path, tool)

    assert len(finding) == 1
    assert finding[0].fixable
    fixed = plan[".github/workflows/release.yml"]
    release_job = fixed.split("  release:\n", 1)[1]
    assert release_job.index("actions/download-artifact") < release_job.index(
        "Verify Linux ELF artifacts are fully static"
    ) < release_job.index("gh release create")
    assert fixed.count("Verify Linux ELF artifacts are fully static") == 1


def test_binary_static_rule_skips_macos_only_tools(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    write_workflow(
        tmp_path,
        binary_workflow("cargo build --release --target x86_64-unknown-linux-musl"),
    )

    assert _binary_release_static_findings(
        tmp_path,
        Repository(RepoId("acme", "demo"), ("tool", "macos")),
    ) == []

def test_shared_library_prerelease_does_not_require_tool_only(tmp_path: Path) -> None:
    (tmp_path / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "1.0.0"\nedition = "2024"\n'
        '[lib]\ncrate-type = ["cdylib"]\n',
        encoding="utf-8",
    )
    workflow = binary_workflow("cargo build --release --lib").replace(
        "zip dist/demo.zip demo", "tar -czf dist/libdemo.tar.gz target/release/libdemo.so"
    )
    write_workflow(tmp_path, workflow)
    library = Repository(RepoId("acme", "demo"), ("library", "rust", "crates-io"))

    assert _binary_release_findings(tmp_path, library) == []


def test_python_wheel_prerelease_does_not_activate_binary_release_policy(
    tmp_path: Path,
) -> None:
    (tmp_path / "pyproject.toml").write_text("[project]\nname = 'demo'\n", encoding="utf-8")
    write_workflow(
        tmp_path,
        "on:\n  workflow_dispatch:\njobs:\n  package:\n    steps:\n"
        "      - run: uv build\n"
        "      - uses: actions/upload-artifact@v7\n"
        "        with:\n          path: dist/*.whl\n"
        "      - run: gh release create \"release-${GITHUB_SHA}\" dist/*.whl --prerelease --target \"$GITHUB_SHA\"\n",
    )
    repository = Repository(RepoId("joshuarli", "pytest-parallel"), ("library", "pypi", "python"))

    assert _binary_release_findings(tmp_path, repository) == []


def test_library_ci_without_release_is_not_classified(tmp_path: Path) -> None:
    (tmp_path / "Cargo.toml").write_text("", encoding="utf-8")
    write_workflow(tmp_path, "on:\n  push:\njobs:\n  test:\n    steps:\n      - run: cargo test\n")
    repository = Repository(RepoId("laputa-systems", "h12tiny"), ("library", "rust", "crates-io"))

    assert _binary_release_findings(tmp_path, repository) == []


def test_unconventional_prerelease_is_reported_without_guessing_role(tmp_path: Path) -> None:
    write_workflow(
        tmp_path,
        "on:\n  workflow_dispatch:\njobs:\n  release:\n    steps:\n"
        "      - run: gh release create \"release-${GITHUB_SHA}\" --prerelease --target \"$GITHUB_SHA\"\n",
    )
    repository = Repository(RepoId("acme", "unknown"), ("library",))

    findings = _binary_release_findings(tmp_path, repository)

    assert len(findings) == 1
    assert findings[0].severity == "warning"
    assert "does not establish" in findings[0].message
    assert "tool role" not in findings[0].message


def test_api_tag_creation_establishes_binary_contract(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    write_workflow(
        tmp_path,
        "on:\n  workflow_dispatch:\njobs:\n  build:\n    steps:\n"
        "      - run: cargo build --locked --release --target x86_64-unknown-linux-musl\n"
        "      - uses: actions/upload-artifact@v7\n"
        "      - uses: actions/download-artifact@v7\n"
        "      - run: zip dist/demo.zip demo\n"
        "  release:\n    steps:\n"
        "      - run: |\n"
        "          if response=$(gh api \"repos/$REPOSITORY/git/refs\" "
        "-f \"ref=refs/tags/$RELEASE_TAG\" -f \"sha=$GITHUB_SHA\" 2>&1); then\n"
        "            echo ok\n"
        "          fi\n"
        "      - run: gh release create \"release-${{ github.sha }}\" dist/demo.zip --prerelease --verify-tag\n",
    )

    assert _binary_release_findings(tmp_path, Repository(RepoId("acme", "demo"), ("tool",))) == []


def test_standard_rule_accepts_portable_musl_matrix(tmp_path: Path) -> None:
    write_workflow(
        tmp_path,
        standard_workflow(
            [
                "aarch64-apple-darwin",
                "x86_64-unknown-linux-musl",
                "aarch64-unknown-linux-musl",
            ]
        ),
    )
    repository = Repository(RepoId("acme", "demo"), ("tool",))

    assert _binary_release_standard_findings(tmp_path, repository) == []


def test_standard_rule_enforces_scope_matrix(tmp_path: Path) -> None:
    portable = Repository(RepoId("acme", "demo"), ("tool",))
    write_workflow(tmp_path, standard_workflow(["aarch64-apple-darwin"]))

    findings = _binary_release_standard_findings(tmp_path, portable)

    assert any("must build exactly" in finding.message for finding in findings)

    macos = Repository(RepoId("acme", "demo"), ("tool", "macos", "swift"))
    assert _binary_release_standard_findings(tmp_path, macos) == []

    linux = Repository(RepoId("acme", "demo"), ("tool", "linux"))
    write_workflow(tmp_path, standard_workflow(["x86_64-linux-musl", "aarch64-linux-musl"]))

    assert _binary_release_standard_findings(tmp_path, linux) == []
    assert any(
        "must build exactly" in finding.message
        for finding in _binary_release_standard_findings(tmp_path, portable)
    )


def test_standard_rule_rejects_glibc_targets(tmp_path: Path) -> None:
    write_workflow(
        tmp_path,
        standard_workflow(
            [
                "aarch64-apple-darwin",
                "x86_64-unknown-linux-gnu",
                "aarch64-unknown-linux-gnu",
            ]
        ),
    )
    repository = Repository(RepoId("acme", "demo"), ("tool",))

    findings = _binary_release_standard_findings(tmp_path, repository)

    assert any("glibc" in finding.message for finding in findings)


def test_standard_rule_ignores_glibc_triples_in_the_static_verifier(tmp_path: Path) -> None:
    targets = ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]
    repository = Repository(RepoId("acme", "demo"), ("tool",))
    write_workflow(tmp_path, standard_workflow(targets))
    without = _binary_release_standard_findings(tmp_path, repository)
    step = "\n".join(static_elf.render_workflow_step(6, image_mode=False))
    assert "-linux-gnu/" in step

    write_workflow(tmp_path, standard_workflow(targets).rstrip("\n") + "\n" + step + "\n")

    assert _binary_release_standard_findings(tmp_path, repository) == without


def test_standard_rule_requires_ish_format(tmp_path: Path) -> None:
    write_workflow(tmp_path, binary_workflow("cargo build --release"))
    repository = Repository(RepoId("acme", "demo"), ("tool",))

    findings = _binary_release_standard_findings(tmp_path, repository)
    messages = [finding.message for finding in findings]

    assert any("SHA256SUMS" in message for message in messages)
    assert any("--verify-tag" in message for message in messages)
    assert any("preflight" in message for message in messages)


def test_standard_rule_skips_forks_and_private_tools(tmp_path: Path) -> None:
    write_workflow(
        tmp_path,
        standard_workflow(
            [
                "aarch64-apple-darwin",
                "x86_64-unknown-linux-gnu",
                "aarch64-unknown-linux-gnu",
            ]
        ),
    )
    fork = Repository(RepoId("acme", "demo"), ("tool", "fork"))
    private = Repository(RepoId("acme", "demo"), ("tool",), private=True)

    assert _binary_release_standard_findings(tmp_path, fork) == []
    assert _binary_release_standard_findings(tmp_path, private) == []


@pytest.mark.parametrize("tag", ["extension", "build"])
def test_extension_and_build_repositories_accept_ambiguous_prerelease(
    tmp_path: Path, tag: str
) -> None:
    write_workflow(
        tmp_path,
        "name: release\non:\n  push:\njobs:\n  release:\n    steps:\n"
        "      - run: gh release create v1 plugin.zip --prerelease\n",
    )
    repo = RepoId("acme", "demo")

    assert _binary_release_findings(tmp_path, Repository(repo, (tag,))) == []
    warnings = _binary_release_findings(tmp_path, Repository(repo, ("library",)))
    assert [finding.severity for finding in warnings] == ["warning"]


@pytest.mark.parametrize("tag", ["extension", "build"])
def test_extension_and_build_repositories_keep_binary_contract_checks(
    tmp_path: Path, tag: str
) -> None:
    write_rust_executable(tmp_path)
    write_workflow(tmp_path, binary_workflow("cargo build --release"))
    repo = RepoId("acme", "demo")

    without_tool = _binary_release_findings(tmp_path, Repository(repo, (tag,)))
    with_tool = _binary_release_findings(tmp_path, Repository(repo, ("tool", tag)))

    assert [finding.message for finding in without_tool] == [
        "standard binary prerelease repositories require the tool role"
    ]
    assert len(with_tool) == 1
    assert f"remove {tag}" in with_tool[0].message


def run_verifier(*arguments: Path | str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [
            sys.executable,
            str(paths.MUSL_IMAGE / "verify-static-elf"),
            *[str(argument) for argument in arguments],
        ],
        capture_output=True,
        text=True,
        check=False,
    )


def test_checked_in_verifier_matches_the_single_source() -> None:
    verifier = paths.MUSL_IMAGE / "verify-static-elf"

    assert verifier.read_text(encoding="utf-8") == static_elf.SCRIPT
    assert verifier.stat().st_mode & 0o111


def test_verifier_accepts_static_and_rejects_dynamic_artifacts() -> None:
    static = run_verifier(STATIC_FIXTURES / "static-x86_64.elf")
    dynamic = run_verifier(STATIC_FIXTURES / "dynamic-x86_64.elf")

    assert static.returncode == 0
    assert dynamic.returncode == 1
    assert "dynamic ELF interpreter" in dynamic.stderr


def test_verifier_requires_both_arches_only_when_scanning_a_directory(
    tmp_path: Path,
) -> None:
    dist = tmp_path / "dist"
    dist.mkdir()
    shutil.copy(STATIC_FIXTURES / "static-x86_64.elf", dist / "x86_64.elf")

    only_x86_64 = run_verifier(dist)

    assert only_x86_64.returncode == 1
    assert "expected at least one artifact for aarch64" in only_x86_64.stderr

    shutil.copy(STATIC_FIXTURES / "static-aarch64.elf", dist / "aarch64.elf")

    assert run_verifier(dist).returncode == 0
    assert run_verifier(STATIC_FIXTURES / "static-x86_64.elf").returncode == 0


def test_verifier_rejects_an_unsupported_machine() -> None:
    result = run_verifier(STATIC_FIXTURES / "unsupported.elf")

    assert result.returncode == 1
    assert "unsupported ELF machine 3" in result.stderr


def test_verifier_checks_the_linker_trace() -> None:
    artifact = STATIC_FIXTURES / "static-x86_64.elf"

    good = run_verifier("--trace", STATIC_FIXTURES / "trace-good.txt", artifact)
    compiler_rt = run_verifier("--trace", STATIC_FIXTURES / "trace-compiler-rt.txt", artifact)
    bad = run_verifier("--trace", STATIC_FIXTURES / "trace-bad.txt", artifact)
    glibc = run_verifier("--trace", STATIC_FIXTURES / "trace-glibc.txt", artifact)

    assert good.returncode == 0
    assert compiler_rt.returncode == 0
    assert bad.returncode == 1
    assert "non-builder path" in bad.stderr
    assert glibc.returncode == 1
    assert "non-builder path" in glibc.stderr


@pytest.mark.parametrize(
    "library",
    [
        "/usr/lib/x86_64-linux-gnu/libm.a",
        "/usr/lib/aarch64-linux-gnu/libm.a",
        "/usr/lib/gcc/x86_64-linux-gnu/14/libgcc.a",
        "/usr/lib/gcc-cross/aarch64-linux-gnu/14/libgcc.a",
    ],
)
def test_verifier_rejects_a_glibc_library_directory_in_the_trace(tmp_path: Path, library: str) -> None:
    trace = tmp_path / "trace.txt"
    builder = "/usr/lib/libc.a\n/usr/lib/musl-crt/x86_64-unknown-linux-musl/crtbegin.o\n"
    trace.write_text(f"{builder}{library}\n", encoding="utf-8")

    result = run_verifier("--trace", trace, STATIC_FIXTURES / "static-x86_64.elf")

    assert result.returncode == 1
    assert "linker trace contains a non-builder path: -linux-gnu/" in result.stderr


@pytest.mark.parametrize(
    ("std", "accepted"),
    [
        ("local_rustc_sysroot/lib/rustlib/x86_64-unknown-linux-musl/lib/libstd_std.rlib(std.rcgu.o)", True),
        ("/opt/rust/lib/rustlib/x86_64-unknown-linux-musl/lib/libstd-0123.rlib(std.rcgu.o)", False),
        ("../../src/third_party/rust-toolchain/lib/rustlib/x86_64-unknown-linux-musl/lib/libstd-0123.rlib", False),
    ],
)
def test_verifier_accepts_only_a_rust_std_built_in_the_link_directory(
    tmp_path: Path, std: str, accepted: bool
) -> None:
    trace = tmp_path / "trace.txt"
    trace.write_text(f"/usr/lib/libc.a\nclang_rt.crtbegin.o\n{std}\n", encoding="utf-8")

    result = run_verifier("--trace", trace, STATIC_FIXTURES / "static-x86_64.elf")

    assert result.returncode == (0 if accepted else 1)
    if not accepted:
        assert "linker trace contains a non-builder path: /rustlib/" in result.stderr


def test_verifier_step_names_no_glibc_target_triple() -> None:
    step = "\n".join(static_elf.render_workflow_step(6, image_mode=True))

    assert "x86_64-linux-gnu" not in step
    assert "aarch64-linux-gnu" not in step


def test_binary_static_fixer_requires_a_trace_in_image_mode(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    write_rust_executable(tmp_path)
    write_workflow(
        tmp_path,
        binary_workflow("cargo build --release --target x86_64-unknown-linux-musl"),
    )
    lock = musl_toolchain.load_musl_toolchain()
    image = musl_toolchain.Image("ghcr.io/acme/musl-toolchain", "sha256:" + "a" * 64)
    monkeypatch.setattr(
        musl_toolchain,
        "load_musl_toolchain",
        lambda path=None: replace(lock, image=image),
    )
    (tmp_path / "Dockerfile").write_text(
        f"FROM {image.reference}@{image.digest}\n", encoding="utf-8"
    )
    tool = Repository(RepoId("acme", "demo"), ("tool",))

    plan = _binary_release_static_fix(tmp_path, tool)

    workflow = plan[".github/workflows/release.yml"]
    assert '--trace "$RUNNER_TEMP/linker-trace"' in workflow
    (tmp_path / ".github" / "workflows" / "release.yml").write_text(
        workflow, encoding="utf-8"
    )
    assert _binary_release_static_findings(tmp_path, tool) == []


def build_elf(
    *,
    needed: tuple[str, ...] = (),
    soname: str | None = None,
    comments: tuple[str, ...] = ("clang version 23.1.0",),
    extra_strings: tuple[str, ...] = (),
) -> bytes:
    values = (*needed, *((soname,) if soname is not None and soname != "" else ()), *extra_strings)
    strings = b"\0" + b"".join(value.encode() + b"\0" for value in values)
    offsets: dict[str, int] = {}
    cursor = 1
    for value in values:
        offsets[value] = cursor
        cursor += len(value) + 1
    dynamic_entries = [(1, offsets[name]) for name in needed]
    if soname is not None and soname != "":
        dynamic_entries.append((14, offsets[soname]))
    dynamic = b""
    base = 64 + 56 * 2
    strtab_offset = base
    dynamic_offset = strtab_offset + len(strings)
    dynamic_entries.extend([(5, strtab_offset), (10, len(strings)), (0, 0)])
    dynamic = b"".join(struct.pack("<qQ", tag, value) for tag, value in dynamic_entries)
    comment = b"".join(value.encode() + b"\0" for value in comments)
    shstrtab = b"\0.comment\0.shstrtab\0"
    comment_offset = dynamic_offset + len(dynamic)
    shstrtab_offset = comment_offset + len(comment)
    section_offset = shstrtab_offset + len(shstrtab)
    load_size = dynamic_offset + len(dynamic)
    header = bytearray(64)
    header[:4] = b"\x7fELF"
    header[4], header[5], header[6] = 2, 1, 1
    struct.pack_into("<H", header, 18, 62)
    struct.pack_into("<Q", header, 32, 64)
    struct.pack_into("<Q", header, 40, section_offset)
    struct.pack_into("<HHH", header, 54, 56, 2, 64)
    struct.pack_into("<HHH", header, 58, 64, 3, 2)
    load = struct.pack("<IIQQQQQQ", 1, 5, 0, 0, 0, load_size, load_size, 0x1000)
    dynamic_header = struct.pack(
        "<IIQQQQQQ", 2, 6, dynamic_offset, dynamic_offset, dynamic_offset, len(dynamic), len(dynamic), 8
    )
    sections = (
        bytes(64)
        + struct.pack("<IIQQQQIIQQ", 1, 1, 0, 0, comment_offset, len(comment), 0, 0, 1, 1)
        + struct.pack("<IIQQQQIIQQ", 10, 3, 0, 0, shstrtab_offset, len(shstrtab), 0, 0, 1, 0)
    )
    return bytes(header) + load + dynamic_header + strings + dynamic + comment + shstrtab + sections


def write_elf(
    tmp_path: Path,
    *,
    needed: tuple[str, ...] = (),
    soname: str | None = None,
    comments: tuple[str, ...] = ("clang version 23.1.0",),
    extra_strings: tuple[str, ...] = (),
) -> Path:
    path = tmp_path / "artifact.elf"
    path.write_bytes(
        build_elf(
            needed=needed,
            soname=soname,
            comments=comments,
            extra_strings=extra_strings,
        )
    )
    return path


def test_verifier_accepts_a_clean_llvm_built_elf(tmp_path: Path) -> None:
    assert run_verifier(write_elf(tmp_path)).returncode == 0


def packaged_elf(tmp_path: Path, *, elf_type: int = 2, entry: int = 64, needed: tuple[str, ...] = ()) -> Path:
    artifact = tmp_path / "artifact.elf"
    payload = bytearray(build_elf(needed=needed))
    struct.pack_into("<H", payload, 16, elf_type)
    struct.pack_into("<Q", payload, 24, entry)
    artifact.write_bytes(payload)
    return artifact


@pytest.mark.parametrize(
    ("elf_type", "entry", "error"),
    [
        (2, 64, ""),
        (3, 64, "not an ELF executable"),
        (1, 0, "not an ELF executable"),
        (2, 4096, "entry point is outside"),
    ],
)
def test_packaged_verifier_checks_the_executable_shape(
    tmp_path: Path, elf_type: int, entry: int, error: str,
) -> None:
    artifact = packaged_elf(tmp_path, elf_type=elf_type, entry=entry)
    digest = sha256(artifact.read_bytes()).hexdigest()
    result = run_verifier("--machine", "x86_64", "--sha256", digest, artifact)

    assert result.returncode == bool(error), result.stderr
    if error:
        assert error in result.stderr
    else:
        assert result.stdout == "verified static ELF and SHA-256 for x86_64\n"


def test_packaged_verifier_requires_matching_evidence(tmp_path: Path) -> None:
    artifact = packaged_elf(tmp_path)
    digest = sha256(artifact.read_bytes()).hexdigest()
    missing_digest = run_verifier("--machine", "x86_64", artifact)
    missing_machine = run_verifier("--sha256", digest, artifact)
    malformed = run_verifier("--machine", "x86_64", "--sha256", "z" * 64, artifact)
    wrong_digest = run_verifier("--machine", "x86_64", "--sha256", "0" * 64, artifact)
    wrong_machine = run_verifier("--machine", "aarch64", "--sha256", digest, artifact)
    directory = run_verifier("--machine", "x86_64", "--sha256", digest, tmp_path)

    assert missing_machine.returncode == missing_digest.returncode == malformed.returncode == 2
    assert "--machine and --sha256 must be supplied together" in missing_digest.stderr
    assert "--machine and --sha256 must be supplied together" in missing_machine.stderr
    assert "expected 64 hexadecimal digits" in malformed.stderr
    assert wrong_digest.returncode == wrong_machine.returncode == directory.returncode == 1
    assert "SHA-256 mismatch" in wrong_digest.stderr
    assert "expected aarch64, found x86_64" in wrong_machine.stderr
    assert "one explicit regular file" in directory.stderr


@pytest.mark.parametrize("names", ["intact", "missing-table", "invalid-name-offset"])
def test_packaged_verifier_rejects_the_dependency_tag(tmp_path: Path, names: str) -> None:
    artifact = packaged_elf(tmp_path, needed=("libdependency.so",))
    payload = bytearray(artifact.read_bytes())
    dynamic_start = struct.unpack_from("<Q", payload, 128)[0]
    if names == "missing-table":
        struct.pack_into("<qQ", payload, dynamic_start + 16, 21, 0)
    elif names == "invalid-name-offset":
        struct.pack_into("<Q", payload, dynamic_start + 8, len(payload))
    artifact.write_bytes(payload)
    digest = sha256(payload).hexdigest()
    result = run_verifier("--machine", "x86_64", "--sha256", digest, artifact)

    assert result.returncode == 1
    assert "declares a dynamic library dependency (DT_NEEDED)" in result.stderr


@pytest.mark.parametrize(
    ("malformed", "message"),
    [("duplicate", "multiple ELF dynamic segments"), ("unterminated", "ELF dynamic segment has no DT_NULL")],
)
def test_packaged_verifier_rejects_malformed_dynamic_segments(tmp_path: Path, malformed: str, message: str) -> None:
    artifact = packaged_elf(tmp_path)
    payload = bytearray(artifact.read_bytes())
    if malformed == "duplicate":
        struct.pack_into("<Q", payload, 32, len(payload))
        struct.pack_into("<H", payload, 56, 3)
        payload.extend(payload[64:176] + payload[120:176])
    else:
        start = struct.unpack_from("<Q", payload, 128)[0]
        size = struct.unpack_from("<Q", payload, 152)[0]
        struct.pack_into("<qQ", payload, start + size - 16, 21, 0)
    artifact.write_bytes(payload)
    digest = sha256(payload).hexdigest()
    strict = run_verifier("--machine", "x86_64", "--sha256", digest, artifact)

    assert strict.returncode == 1
    assert message in strict.stderr
    assert run_verifier(artifact).returncode == 0


def test_verifier_rejects_a_libgcc_s_dependency(tmp_path: Path) -> None:
    result = run_verifier(write_elf(tmp_path, needed=("libgcc_s.so.1",)))

    assert result.returncode == 1
    assert "libgcc_s runtime dependency: DT_NEEDED libgcc_s.so.1" in result.stderr


def test_verifier_rejects_a_glibc_dependency(tmp_path: Path) -> None:
    needed = run_verifier(write_elf(tmp_path, needed=("libc.so.6",)))
    versioned = run_verifier(write_elf(tmp_path, extra_strings=("GLIBC_2.17",)))

    assert needed.returncode == 1
    assert "glibc runtime dependency" in needed.stderr
    assert versioned.returncode == 1
    assert "glibc symbol version GLIBC_2.17" in versioned.stderr


def test_verifier_rejects_a_bundled_libgcc_s(tmp_path: Path) -> None:
    result = run_verifier(write_elf(tmp_path, soname="libgcc_s.so.1"))

    assert result.returncode == 1
    assert "bundles a libgcc_s library: SONAME libgcc_s.so.1" in result.stderr


def test_verifier_rejects_gcc_objects_in_the_comment_section(tmp_path: Path) -> None:
    result = run_verifier(
        write_elf(tmp_path, comments=("clang version 23.1.0", "GCC: (Alpine 15.2.0) 15.2.0"))
    )

    assert result.returncode == 1
    assert "links GCC-built objects" in result.stderr
    assert "GCC: (Alpine 15.2.0) 15.2.0" in result.stderr


def fix_release_notes(root: Path, repository: Repository) -> str:
    findings = _binary_release_notes_findings(root, repository)
    assert [finding.fixable for finding in findings] == [True]
    plan = _binary_release_notes_fix(root, repository)
    assert set(plan) == {".github/workflows/release.yml"}
    workflow = plan[".github/workflows/release.yml"]
    (root / ".github" / "workflows" / "release.yml").write_text(workflow, encoding="utf-8")
    assert _binary_release_notes_findings(root, repository) == []
    assert _binary_release_notes_fix(root, repository) == {}
    return workflow


def test_release_notes_fixer_writes_the_changelog_before_publication(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    write_workflow(
        tmp_path,
        standard_workflow(["x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"]),
    )
    tool = Repository(RepoId("acme", "demo"), ("tool",))

    workflow = fix_release_notes(tmp_path, tool)

    release_job = workflow.split("  release:\n", 1)[1]
    assert release_job.count("- name: Write release notes") == 1
    assert release_job.index("Write release notes") < release_job.index("tar -cJf dist/demo.tar.xz")
    assert (
        '--prerelease --notes-file "$RUNNER_TEMP/release-notes.md" --verify-tag' in release_job
    )
    assert "\n\n\n" not in workflow


@pytest.mark.parametrize(
    ("fixture", "tags"),
    [
        ("joshuarli_ish", ("tool", "rust")),
        ("joshuarli_mactop", ("tool", "macos", "swift")),
        ("joshuarli_gh", ("tool", "go", "fork")),
        ("laputa-systems_srv", ("tool", "rust")),
    ],
)
def test_release_notes_fixer_repairs_captured_fleet_workflows(
    tmp_path: Path, fixture: str, tags: tuple[str, ...]
) -> None:
    source = Path(__file__).parent / "fixtures" / "binary_release" / fixture
    root = tmp_path / fixture
    shutil.copytree(source, root)
    owner, name = fixture.split("_", 1)
    workflows = root / ".github" / "workflows"
    for path in workflows.iterdir():
        if path.name != "release.yml":
            path.rename(workflows / "release.yml")

    workflow = fix_release_notes(root, Repository(RepoId(owner, name), tags))

    create = next(line for line in workflow.splitlines() if "gh release create" in line)
    assert release_notes.RELEASE_NOTES_FLAG in workflow
    assert workflow.index("- name: Write release notes") < workflow.index(create)


def test_release_notes_fixer_replaces_a_drifted_or_misplaced_step(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    write_workflow(tmp_path, binary_workflow("cargo build --release"))
    tool = Repository(RepoId("acme", "demo"), ("tool",))
    workflow = fix_release_notes(tmp_path, tool)
    start = workflow.index("      - name: Write release notes")
    end = workflow.index("      - run: gh release create", start)
    step = workflow[start:end].replace("--limit 1", "--limit 2")
    drifted = workflow[:start] + workflow[end:] + "\n" + step
    write_workflow(tmp_path, drifted)

    fixed = fix_release_notes(tmp_path, tool)

    assert fixed.count("- name: Write release notes") == 1
    assert "--limit 2" not in fixed
    assert fixed.index("Write release notes") < fixed.index("gh release create")


def test_release_notes_rule_reports_release_action_publishers_as_manual(
    tmp_path: Path,
) -> None:
    write_rust_executable(tmp_path)
    workflow = binary_workflow("cargo build --release").replace(
        '      - run: gh release create "$RELEASE_TAG" dist/demo.zip --prerelease --target "$GITHUB_SHA"\n',
        "      - uses: softprops/action-gh-release@v2\n"
        "        with:\n          prerelease: true\n          files: dist/demo.zip\n"
        "          target_commitish: ${{ github.sha }}\n",
    )
    write_workflow(tmp_path, workflow)
    tool = Repository(RepoId("acme", "demo"), ("tool",))

    findings = _binary_release_notes_findings(tmp_path, tool)

    assert [finding.fixable for finding in findings] == [False]
    assert _binary_release_notes_fix(tmp_path, tool) == {}


FAKE_GH = """#!/usr/bin/env bash
set -euo pipefail
case "$*" in
  "release list --repo acme/demo "*) printf '%s\\n' "$FAKE_PREVIOUS" ;;
  "api --paginate repos/acme/demo/compare/release-old...abc123?per_page=100 "*)
    printf -- '- 1111111111aa feat: one\\n- 2222222222bb fix: two\\n' ;;
  "api repos/acme/demo/compare/release-old...abc123 "*) printf '%s\\n' "$FAKE_STATUS" ;;
  *) echo "unexpected gh $*" >&2; exit 2 ;;
esac
"""


def run_release_notes(tmp_path: Path, previous: str, status: str) -> tuple[int, str, str]:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    fake = bin_dir / "gh"
    fake.write_text(FAKE_GH, encoding="utf-8")
    fake.chmod(0o755)
    runner_temp = tmp_path / "runner"
    runner_temp.mkdir()
    result = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", release_notes.SCRIPT],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": f"{bin_dir}:/usr/bin:/bin",
            "RUNNER_TEMP": str(runner_temp),
            "GITHUB_REPOSITORY": "acme/demo",
            "GITHUB_SHA": "abc123",
            "GITHUB_SERVER_URL": "https://github.com",
            "FAKE_PREVIOUS": previous,
            "FAKE_STATUS": status,
        },
    )
    notes = runner_temp / "release-notes.md"
    return result.returncode, notes.read_text() if notes.exists() else "", result.stderr


def test_release_notes_script_lists_commits_since_the_previous_release(tmp_path: Path) -> None:
    code, notes, _ = run_release_notes(tmp_path, "release-old", "ahead")

    assert code == 0
    assert notes == (
        "## Changes since release-old\n\n"
        "- 1111111111aa feat: one\n"
        "- 2222222222bb fix: two\n\n"
        "**Full changelog**: https://github.com/acme/demo/compare/release-old...abc123\n"
    )


def test_release_notes_script_marks_the_initial_release(tmp_path: Path) -> None:
    code, notes, _ = run_release_notes(tmp_path, "", "ahead")

    assert code == 0
    assert notes == "Initial release at abc123.\n"


def test_release_notes_script_rejects_a_head_that_is_not_ahead(tmp_path: Path) -> None:
    code, _, stderr = run_release_notes(tmp_path, "release-old", "diverged")

    assert code == 1
    assert "abc123 is diverged relative to release-old" in stderr


@pytest.mark.parametrize("invalid", ["dynamic", "gcc", "unsupported", "truncated"])
def test_directory_verification_rejects_every_recognized_invalid_elf(tmp_path: Path, invalid: str) -> None:
    dist = tmp_path / "dist"
    dist.mkdir()
    for arch in ("x86_64", "aarch64"):
        shutil.copy(STATIC_FIXTURES / f"static-{arch}.elf", dist / arch)
    (dist / "README").write_text("not an ELF")
    assert run_verifier(dist).returncode == 0
    if invalid == "gcc":
        payload = build_elf(comments=("GCC: forbidden",))
    elif invalid == "truncated":
        payload = b"\x7fELF"
    else:
        name = "dynamic-x86_64.elf" if invalid == "dynamic" else "unsupported.elf"
        payload = (STATIC_FIXTURES / name).read_bytes()
    (dist / "invalid").write_bytes(payload)
    result = run_verifier(dist)
    assert result.returncode == 1
    assert "invalid:" in result.stderr


def test_static_fixer_replaces_a_stale_embedded_verifier(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    write_workflow(tmp_path, binary_workflow("cargo build --release --target x86_64-unknown-linux-musl"))
    tool = Repository(RepoId("acme", "demo"), ("tool",))
    path = ".github/workflows/release.yml"
    current = _binary_release_static_fix(tmp_path, tool)[path]
    stale = current.replace("except NotElfError:", "except ValueError:")
    assert stale != current
    write_workflow(tmp_path, stale)
    assert _binary_release_static_findings(tmp_path, tool)
    refreshed = _binary_release_static_fix(tmp_path, tool)[path]
    assert "except NotElfError:" in refreshed
    write_workflow(tmp_path, refreshed)
    assert _binary_release_static_findings(tmp_path, tool) == []
    assert _binary_release_static_fix(tmp_path, tool) == {}


def test_converted_archive_without_executable_mode_is_reported_and_fixed(tmp_path: Path) -> None:
    fixture = Path(__file__).parent / "fixtures/binary_release/ish_archive/release.yml"
    repo = Repository(RepoId("joshuarli", "ish"), ("tool",))
    write_workflow(tmp_path, fixture.read_text())
    converted = _binary_release_standard_fix(tmp_path, repo)[".github/workflows/release.yml"]
    plain = converted.replace(" --mode=0755", "", 1)
    assert plain != converted
    write_workflow(tmp_path, plain)
    findings = _binary_release_standard_findings(tmp_path, repo)
    assert [f.message for f in findings if f.fixable] == [
        "binary prerelease archives must store executable binaries (tar --mode=0755) like ish"
    ]
    assert _binary_release_standard_fix(tmp_path, repo) == {".github/workflows/release.yml": converted}


def test_ish_archive_fixer_produces_valid_file_plan(tmp_path: Path) -> None:
    fixture = Path(__file__).parent / "fixtures/binary_release/ish_archive/release.yml"
    source = fixture.read_text().replace("jobs:\n", "jobs:\n  # Release jobs.\n", 1)
    assert source.endswith("\n")
    assert "  # Release jobs.\n" in source
    write_workflow(tmp_path, source)
    repo = Repository(RepoId("joshuarli", "ish"), ("tool",))
    findings = _binary_release_standard_findings(tmp_path, repo)
    assert any(f.fixable and ".tar.xz archives" in f.message for f in findings)
    plan = _binary_release_standard_fix(tmp_path, repo)
    assert set(plan) == {".github/workflows/release.yml"}
    fixed = plan[".github/workflows/release.yml"]
    assert 'tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode=0755 -cJf' in fixed
    assert 'sha256sum *.tar.xz | LC_ALL=C sort -k2 > SHA256SUMS' in fixed
    assert 'dist/archives/*.tar.xz dist/archives/SHA256SUMS' in fixed
    assert 'dist/zips' not in fixed
    removed = [
        line for line in difflib.ndiff(source.splitlines(keepends=True), fixed.splitlines(keepends=True))
        if line.startswith("- ")
    ]
    assert removed
    assert all("zip" in line for line in removed), removed
    write_workflow(tmp_path, fixed)
    assert _binary_release_standard_findings(tmp_path, repo) == []
    archive_findings = next(rule.check for rule in rules() if rule.id == "release-archive-format")
    assert archive_findings(tmp_path, repo) == []
    assert _binary_release_standard_fix(tmp_path, repo) == {}


def test_tar_xz_tool_is_not_a_build_release(tmp_path: Path) -> None:
    write_rust_executable(tmp_path)
    source = binary_workflow("cargo build --release").replace(".zip", ".tar.xz")
    write_workflow(tmp_path, source)
    tool = Repository(RepoId("acme", "demo"), ("tool",))
    assert has_binary_release_contract(tmp_path, tool)
    assert _binary_release_findings(tmp_path, tool) == []


def test_non_template_archive_is_not_fixed(tmp_path: Path) -> None:
    write_workflow(tmp_path, standard_workflow(["aarch64-apple-darwin"]).replace(".tar.xz", ".zip"))
    repo = Repository(RepoId("acme", "demo"), ("tool",))
    assert any(
        ".tar.xz archives" in f.message and not f.fixable for f in _binary_release_standard_findings(tmp_path, repo)
    )
    assert _binary_release_standard_fix(tmp_path, repo) == {}
