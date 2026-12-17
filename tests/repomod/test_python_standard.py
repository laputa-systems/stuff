import os
from pathlib import Path

import pytest

from repomod import paths
from repomod.rules.python_standard import load_approved_python_tool_versions, python_standard_rules
from repomod.types import RepoId, Repository


def refresh_python_standard(root: Path, repository: Repository) -> dict[str, str]:
    fix = python_standard_rules()[0].fix
    assert fix is not None
    return fix(root, repository)


def fake_uv(root: Path, monkeypatch: pytest.MonkeyPatch, output: str) -> None:
    binary = root / "bin"
    binary.mkdir()
    executable = binary / "uv"
    executable.write_text(
        '#!/bin/sh\nset -eu\n'
        '[ "$PWD" != "$FIXTURE" ]\n'
        'cp pyproject.toml "$FIXTURE/observed-project"\n'
        'if [ -f .python-version ]; then cp .python-version "$FIXTURE/observed-version"; fi\n'
        'cp "$FIXTURE/fixture.lock" uv.lock\n',
        encoding="utf-8",
    )
    executable.chmod(0o755)
    (root / "fixture.lock").write_text(output, encoding="utf-8")
    monkeypatch.setenv("PATH", f"{binary}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setenv("FIXTURE", str(root))


def _repository() -> Repository:
    return Repository(RepoId("acme", "demo"), ("tool", "python"))


def _write_approvals(
    root: Path,
    monkeypatch: pytest.MonkeyPatch,
    *,
    uv: str = "0.9.8",
    ruff: str = "0.15.15",
    ty: str = "0.0.89",
) -> Path:
    path = root / "policy/python-tools.toml"
    path.parent.mkdir(exist_ok=True)
    monkeypatch.setattr(paths, "CATALOG", root / "catalog.toml")
    path.write_text(
        "[tools]\n"
        f'uv = "{uv}"\n'
        f'ruff = "{ruff}"\n'
        f'ty = "{ty}"\n',
        encoding="utf-8",
    )
    monkeypatch.setattr("repomod.rules.python_standard.python_tools_file", lambda: path)
    return path


def _write_project(
    root: Path,
    *,
    python: str = ">=3.15",
    uv: str = "0.9.8",
    ruff: str = "0.15.15",
    ty: str = "0.0.89",
) -> None:
    (root / "pyproject.toml").write_text(
        f'[project]\nname = "demo"\nversion = "1.0.0"\nrequires-python = "{python}"\n\n'
        '[dependency-groups]\n'
        'dev = [\n'
        '    "pytest>=9",\n'
        f'    "uv=={uv}",\n'
        f'    "ruff=={ruff}",\n'
        f'    "ty=={ty}",\n'
        ']\n\n'
        '[tool.ruff]\n'
        'target-version = "py315"\n\n'
        '[tool.ty.environment]\n'
        'python-version = "3.15"\n',
        encoding="utf-8",
    )
    _write_lock(root, uv=uv, ruff=ruff, ty=ty, python=python)


def _write_lock(
    root: Path,
    *,
    uv: str = "0.9.8",
    ruff: str = "0.15.15",
    ty: str = "0.0.89",
    python: str = ">=3.15",
) -> None:
    (root / "uv.lock").write_text(
        f'version = 1\nrequires-python = "{python}"\n\n'
        f'[[package]]\nname = "uv"\nversion = "{uv}"\n\n'
        f'[[package]]\nname = "ruff"\nversion = "{ruff}"\n\n'
        f'[[package]]\nname = "ty"\nversion = "{ty}"\n',
        encoding="utf-8",
    )


def _write_workflow(root: Path, source: str) -> Path:
    path = root / ".github" / "workflows" / "ci.yml"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(source, encoding="utf-8")
    return path


def test_python_standard_accepts_python_315_and_locked_tool_versions(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)

    assert python_standard_rules()[0].check(tmp_path, _repository()) == []


def test_python_standard_accepts_python_315_with_an_upper_bound(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path, python=">=3.15,<3.16")
    _write_lock(tmp_path, python="==3.15.*")

    assert python_standard_rules()[0].check(tmp_path, _repository()) == []


def test_python_standard_uses_central_approved_versions_offline(tmp_path: Path) -> None:
    versions = load_approved_python_tool_versions()
    _write_project(tmp_path, **versions)

    assert python_standard_rules()[0].check(tmp_path, _repository()) == []


def test_python_standard_reports_python_tool_and_lock_drift(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path, python=">=3.14")
    project = tmp_path / "pyproject.toml"
    source = project.read_text(encoding="utf-8").replace('"py315"', '"py314"').replace(
        '"3.15"', '"3.14"'
    )
    source = source.replace('"ruff==0.15.15"', '"ruff>=0.15"')
    project.write_text(source, encoding="utf-8")
    _write_lock(tmp_path, ruff="0.15.14", python=">=3.14")

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert [(finding.file, finding.message, finding.fixable) for finding in findings] == [
        ("pyproject.toml", "project.requires-python must be >=3.15", True),
        ("pyproject.toml", "tool.ruff.target-version must be py315", True),
        ("pyproject.toml", "tool.ty.environment.python-version must be 3.15", True),
        ("pyproject.toml", "dev dependency ruff must be pinned as ruff==0.15.15", True),
        ("uv.lock", "uv.lock ruff version must match approved ruff==0.15.15", True),
    ]


def test_python_standard_reports_lock_metadata_and_tool_version_drift(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)
    _write_lock(tmp_path, ruff="0.15.14", python=">=3.14")

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert [(finding.file, finding.message) for finding in findings] == [
        ("uv.lock", "uv.lock requires-python must match project.requires-python"),
        ("uv.lock", "uv.lock ruff version must match approved ruff==0.15.15"),
    ]


def test_python_standard_compares_exact_dependencies_with_approved_versions(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch, uv="0.9.9")
    _write_project(tmp_path)

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert [(finding.file, finding.message) for finding in findings] == [
        ("pyproject.toml", "dev dependency uv must match approved uv==0.9.9"),
        ("uv.lock", "uv.lock uv version must match approved uv==0.9.9"),
    ]


def test_python_standard_reports_missing_approvals_as_operational(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_project(tmp_path)
    monkeypatch.setattr(paths, "CATALOG", tmp_path / "catalog.toml")

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert findings[0].kind == "operational"
    assert findings[0].file == "python-tools.toml"
    assert "cannot read approved Python tool versions" in findings[0].message


def test_python_standard_reports_unreadable_manifests_as_operational(tmp_path: Path) -> None:
    (tmp_path / "pyproject.toml").write_text("[project\n", encoding="utf-8")

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert len(findings) == 1
    assert findings[0].kind == "operational"
    assert findings[0].file == "pyproject.toml"
    assert "invalid TOML" in findings[0].message


def test_python_standard_fixes_explicit_matrix_and_setup_python_versions(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)
    _write_workflow(
        tmp_path,
        "jobs:\n"
        "  test:\n"
        "    strategy:\n"
        "      matrix:\n"
        "        include:\n"
        "          - os: ubuntu-latest\n"
        '            python-version: "3.13"\n'
        "          - os: ubuntu-latest\n"
        '            python-version: "3.14"\n'
        "          - os: macos-latest\n"
        '            python-version: "3.13"\n'
        "          - os: macos-latest\n"
        '            python-version: "3.14"\n'
        "    steps:\n"
        "      - uses: actions/setup-python@v5\n"
        "        with:\n"
        "          python-version: ${{ matrix.python-version }}\n"
        "  pytest-nightly:\n"
        "    steps:\n"
        "      - uses: actions/setup-python@v5\n"
        "        with:\n"
        '          python-version: "3.13" # prerelease test\n',
    )
    fake_uv(tmp_path, monkeypatch, (tmp_path / "uv.lock").read_text(encoding="utf-8"))

    findings = python_standard_rules()[0].check(tmp_path, _repository())
    plan = refresh_python_standard(tmp_path, _repository())

    ci_findings = [finding for finding in findings if finding.file == ".github/workflows/ci.yml"]
    assert len(ci_findings) == 5
    assert all(finding.fixable for finding in ci_findings)
    assert ".github/workflows/*.yml" in python_standard_rules()[0].allowed_paths
    assert ".github/workflows/*.yaml" in python_standard_rules()[0].allowed_paths
    updated = plan[".github/workflows/ci.yml"]
    assert updated.count("- os:") == 2
    assert updated.count('python-version: "3.15"') == 3
    assert "python-version: ${{ matrix.python-version }}" in updated
    for relative, contents in plan.items():
        (tmp_path / relative).write_text(contents, encoding="utf-8")
    assert python_standard_rules()[0].check(tmp_path, _repository()) == []


def test_python_standard_marks_block_style_ci_version_lists_for_manual_update(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)
    _write_workflow(
        tmp_path,
        "jobs:\n"
        "  test:\n"
        "    strategy:\n"
        "      matrix:\n"
        "        python-version:\n"
        '          - "3.13"\n'
        '          - "3.14"\n',
    )

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    ci_findings = [finding for finding in findings if finding.file == ".github/workflows/ci.yml"]
    assert len(ci_findings) == 1
    assert not ci_findings[0].fixable
    assert ci_findings[0].message == (
        "line 5: Python CI versions below 3.15: 3.13, 3.14; update this workflow manually"
    )


def test_python_standard_updates_python_version_file_before_refreshing_lock(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)
    python_version = tmp_path / ".python-version"
    python_version.write_text("3.14.7\n", encoding="utf-8")
    lock = (tmp_path / "uv.lock").read_text(encoding="utf-8")
    fake_uv(tmp_path, monkeypatch, lock)

    findings = python_standard_rules()[0].check(tmp_path, _repository())
    plan = refresh_python_standard(tmp_path, _repository())

    assert [(finding.file, finding.message, finding.fixable) for finding in findings] == [
        (".python-version", ".python-version must be at least 3.15 (found 3.14.7)", True)
    ]
    assert (tmp_path / "observed-version").read_text(encoding="utf-8") == "3.15\n"
    assert plan[".python-version"] == "3.15\n"
    assert ".python-version" in python_standard_rules()[0].allowed_paths
    python_version.write_text(plan[".python-version"], encoding="utf-8")
    assert python_standard_rules()[0].check(tmp_path, _repository()) == []


def test_python_standard_does_not_follow_python_version_symlink(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)
    target = tmp_path / "outside-python-version"
    target.write_text("3.14.7\n", encoding="utf-8")
    (tmp_path / ".python-version").symlink_to(target)

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert len(findings) == 1
    assert findings[0].kind == "operational"
    assert findings[0].message == ".python-version is a symlink and is not followed"


def test_python_standard_fixes_inline_dev_group_arrays(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch, uv="0.9.9", ruff="0.15.16", ty="0.0.90")
    _write_project(
        tmp_path,
        python=">=3.14,<3.16",
        uv="0.9.0",
        ruff="0.15.0",
        ty="0.0.80",
    )
    project = tmp_path / "pyproject.toml"
    source = project.read_text(encoding="utf-8")
    source = source.replace(
        'dev = [\n    "pytest>=9",\n    "uv==0.9.0",\n    "ruff==0.15.0",\n    "ty==0.0.80",\n]',
        'dev = ["pytest[time]>=9", "uv==0.9.0", "ruff==0.15.0", "ty==0.0.80"] # keep [group]',
    )
    project.write_text(source, encoding="utf-8")
    _write_lock(
        tmp_path,
        uv="0.9.9",
        ruff="0.15.16",
        ty="0.0.90",
        python=">=3.15,<3.16",
    )
    lock = (tmp_path / "uv.lock").read_text(encoding="utf-8")
    fake_uv(tmp_path, monkeypatch, lock)

    plan = refresh_python_standard(tmp_path, _repository())

    assert (
        'dev = ["pytest[time]>=9", "uv==0.9.9", "ruff==0.15.16", "ty==0.0.90"] # keep [group]'
        in plan["pyproject.toml"]
    )


def test_python_standard_reports_a_missing_lock_as_fixable(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)
    (tmp_path / "uv.lock").unlink()

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert [(finding.file, finding.message, finding.fixable) for finding in findings] == [
        ("uv.lock", "uv.lock is required for Python standards", True)
    ]


def test_python_standard_does_not_follow_a_pyproject_symlink(tmp_path: Path) -> None:
    target = tmp_path / "outside.toml"
    target.write_text('[project]\nrequires-python = ">=3.15"\n', encoding="utf-8")
    (tmp_path / "pyproject.toml").symlink_to(target)

    findings = python_standard_rules()[0].check(tmp_path, _repository())

    assert len(findings) == 1
    assert findings[0].kind == "operational"
    assert findings[0].message == "pyproject.toml is a symlink and is not followed"


def test_python_standard_fixer_uses_approved_versions_and_returns_a_coherent_plan(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch, uv="0.9.9", ruff="0.15.16", ty="0.0.90")
    _write_project(
        tmp_path,
        python=">=3.14,<3.16",
        uv="0.9.0",
        ruff="0.15.0",
        ty="0.0.80",
    )

    fake_uv(tmp_path, monkeypatch, _fake_lock().replace(">=3.15", "==3.15.*"))
    plan = refresh_python_standard(tmp_path, _repository())
    observed = (tmp_path / "observed-project").read_text(encoding="utf-8")
    assert observed == plan["pyproject.toml"]
    assert '"uv==0.9.9"' in observed
    assert '"ruff==0.15.16"' in observed
    assert '"ty==0.0.90"' in observed

    assert set(plan) == {"pyproject.toml", "uv.lock"}
    assert 'requires-python = ">=3.15,<3.16"' in plan["pyproject.toml"]
    assert 'target-version = "py315"' in plan["pyproject.toml"]
    assert 'python-version = "3.15"' in plan["pyproject.toml"]
    for relative, contents in plan.items():
        (tmp_path / relative).write_text(contents, encoding="utf-8")
    assert python_standard_rules()[0].check(tmp_path, _repository()) == []


def test_python_standard_rule_has_a_stable_blacklistable_id() -> None:
    rule, = python_standard_rules()

    assert rule.id == "python-standard"
    assert rule.applies_to.matches(("python",))
    assert rule.fix is not None




def _fake_lock() -> str:
    return (
        'version = 1\nrequires-python = ">=3.15"\n\n'
        '[[package]]\nname = "uv"\nversion = "0.9.9"\n\n'
        '[[package]]\nname = "ruff"\nversion = "0.15.16"\n\n'
        '[[package]]\nname = "ty"\nversion = "0.0.90"\n'
    )


def test_python_standard_creates_an_unpackaged_project_when_pyproject_is_missing(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch, uv="0.9.9", ruff="0.15.16", ty="0.0.90")
    fake_uv(tmp_path, monkeypatch, _fake_lock())
    findings = python_standard_rules()[0].check(tmp_path, _repository())
    assert [(finding.file, finding.fixable) for finding in findings] == [("pyproject.toml", True)]

    plan = refresh_python_standard(tmp_path, _repository())

    assert set(plan) == {"pyproject.toml", "uv.lock"}
    assert plan["pyproject.toml"] == (
        '[project]\nname = "demo"\nversion = "0.0.0"\nrequires-python = ">=3.15"\n'
        "dependencies = []\n\n[tool.uv]\npackage = false\n\n"
        '[dependency-groups]\ndev = [\n    "uv==0.9.9",\n    "ruff==0.15.16",\n    "ty==0.0.90",\n]\n\n'
        '[tool.ruff]\ntarget-version = "py315"\n\n'
        '[tool.ty.environment]\npython-version = "3.15"\n'
    )
    for relative, contents in plan.items():
        (tmp_path / relative).write_text(contents, encoding="utf-8")
    assert python_standard_rules()[0].check(tmp_path, _repository()) == []


def test_python_standard_rejects_repository_names_that_are_not_project_names(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    repository = Repository(RepoId("acme", ".github"), ("python",))

    with pytest.raises(RuntimeError, match="not a valid Python project name"):
        refresh_python_standard(tmp_path, repository)


def test_python_standard_never_creates_over_a_pyproject_symlink(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    (tmp_path / "pyproject.toml").symlink_to(tmp_path / "missing.toml")

    with pytest.raises(RuntimeError, match=r"without a regular pyproject\.toml"):
        refresh_python_standard(tmp_path, _repository())


def test_python_standard_requires_tool_pins_when_dependency_groups_are_missing(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    _write_approvals(tmp_path, monkeypatch)
    _write_project(tmp_path)
    pyproject = tmp_path / "pyproject.toml"
    source = pyproject.read_text(encoding="utf-8")
    start = source.index("[dependency-groups]")
    pyproject.write_text(source[:start] + source[source.index("[tool.ruff]"):], encoding="utf-8")

    messages = [finding.message for finding in python_standard_rules()[0].check(tmp_path, _repository())]

    for tool in ("uv", "ruff", "ty"):
        assert any(f"dev dependency {tool} must be pinned" in message for message in messages)
