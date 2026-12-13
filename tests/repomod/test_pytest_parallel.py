from __future__ import annotations

from pathlib import Path

import pytest

from repomod.rules import rules
from repomod.types import Finding, RepoId, Repository, Rule

_RUNNER = "joshuarli-pytest-parallel>=0.4.0"
_WORKFLOW = "on: pull_request\njobs:\n  test:\n    runs-on: ubuntu-26.04\n    steps:\n"


def _rule() -> Rule:
    return next(rule for rule in rules() if rule.id == "pytest-parallel")


def _repository(tags: tuple[str, ...] = ("library", "python")) -> Repository:
    return Repository(RepoId("owner", "repo"), tags)


def _pyproject(root: Path, *, declared: bool = True, addopts: str | None = None) -> None:
    dev = '"pytest==9.2.0"'
    if declared:
        dev += f', "{_RUNNER}"'
    source = (
        '[project]\nname = "demo"\nversion = "0.0.0"\nrequires-python = ">=3.15"\n\n'
        f"[dependency-groups]\ndev = [{dev}]\n"
    )
    if addopts is not None:
        source += f'\n[tool.pytest.ini_options]\naddopts = {addopts!r}\n'
    (root / "pyproject.toml").write_text(source, encoding="utf-8")


def _workflow(root: Path, steps: str, *, header: str = _WORKFLOW) -> None:
    path = root / ".github" / "workflows" / "ci.yml"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(header + steps, encoding="utf-8")


def _makefile(root: Path, recipe: str) -> None:
    (root / "Makefile").write_text(f"test:\n{recipe}\n", encoding="utf-8")


def _findings(root: Path) -> list[Finding]:
    return _rule().check(root, _repository())


def test_declared_runner_with_a_default_invocation_passes(tmp_path: Path) -> None:
    _pyproject(tmp_path)
    _makefile(tmp_path, "\tuv run --locked pytest")

    assert _findings(tmp_path) == []


def test_missing_runner_is_reported_from_workflow_and_makefile(tmp_path: Path) -> None:
    _pyproject(tmp_path, declared=False)
    _workflow(tmp_path, "      - run: uv run pytest tests\n")
    _makefile(tmp_path, "\tuv run --locked pytest")

    findings = _findings(tmp_path)

    assert [(finding.file, finding.severity) for finding in findings] == [
        (".github/workflows/ci.yml", "warning"),
        ("Makefile", "warning"),
    ]
    assert all("joshuarli-pytest-parallel" in finding.message for finding in findings)


@pytest.mark.parametrize(
    ("command", "bypass"),
    [
        ("uv run pytest --serial", "--serial"),
        ("uv run pytest -j 0", "-j 0"),
        ("uv run pytest -p no:parallel", "-p no:parallel"),
        ("uv run pytest -n auto", "-n/--numprocesses"),
        ("uv run coverage run -m pytest -q", None),
        ("uv run python -m pytest", None),
    ],
)
def test_pytest_invocations_are_recognized(tmp_path: Path, command: str, bypass: str | None) -> None:
    _pyproject(tmp_path)
    _workflow(tmp_path, f"      - run: {command}\n")

    findings = _findings(tmp_path)

    if bypass is None:
        assert findings == []
    else:
        assert [finding.message for finding in findings] == [
            f"runs pytest with {bypass}, which bypasses the pytest-parallel network guard"
        ]


def test_addopts_serial_is_reported_once(tmp_path: Path) -> None:
    _pyproject(tmp_path, addopts="--serial")
    _workflow(tmp_path, "      - run: uv run pytest tests\n")
    _makefile(tmp_path, "\tuv run pytest")

    findings = _findings(tmp_path)

    assert [(finding.file, finding.message.split(",")[0]) for finding in findings] == [
        ("pyproject.toml", "tool.pytest.ini_options.addopts runs pytest with --serial"),
    ]


def test_a_make_recipe_continuation_keeps_its_flags(tmp_path: Path) -> None:
    _pyproject(tmp_path)
    _makefile(tmp_path, "\t@uv run pytest \\\n\t\t--serial")

    assert [finding.file for finding in _findings(tmp_path)] == ["Makefile"]


def test_a_serial_pytest_addopts_environment_is_reported(tmp_path: Path) -> None:
    _pyproject(tmp_path)
    _workflow(
        tmp_path,
        "      - run: uv run pytest\n        env:\n          PYTEST_ADDOPTS: --serial\n",
    )

    assert [finding.file for finding in _findings(tmp_path)] == [".github/workflows/ci.yml"]


def test_a_test_script_is_followed(tmp_path: Path) -> None:
    _pyproject(tmp_path)
    _makefile(tmp_path, "\tbash scripts/test.sh")
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    (scripts / "test.sh").write_text("uv run pytest tests\n", encoding="utf-8")

    assert _findings(tmp_path) == []

    _pyproject(tmp_path, declared=False)
    findings = _findings(tmp_path)

    assert [(finding.file, finding.severity) for finding in findings] == [("scripts/test.sh", "warning")]


@pytest.mark.parametrize("symlink", [False, True])
def test_workflow_cannot_scan_a_script_outside_the_checkout(tmp_path: Path, symlink: bool) -> None:
    root = tmp_path / "checkout"
    root.mkdir()
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "test.sh").write_text("uv run pytest --serial\n", encoding="utf-8")
    directory = outside.as_posix()
    if symlink:
        directory = "linked"
        (root / directory).symlink_to(outside, target_is_directory=True)
    _workflow(root, f"      - run: ./test.sh\n        working-directory: {directory}\n")

    assert _findings(root) == []


def test_a_subproject_uses_its_own_pyproject(tmp_path: Path) -> None:
    _pyproject(tmp_path)
    _makefile(tmp_path, "\tcd py && uv run pytest")
    nested = tmp_path / "py"
    nested.mkdir()
    (nested / "pyproject.toml").write_text('[project]\nname = "nested"\n', encoding="utf-8")

    findings = _findings(tmp_path)

    assert [(finding.file, finding.severity) for finding in findings] == [("Makefile", "warning")]
    assert "py/pyproject.toml" in findings[0].message

    (nested / "pyproject.toml").write_text(
        f'[project]\nname = "nested"\ndependencies = ["{_RUNNER}"]\n', encoding="utf-8"
    )
    assert _findings(tmp_path) == []


def test_makefile_indirection_is_operational(tmp_path: Path) -> None:
    _pyproject(tmp_path)
    (tmp_path / "Makefile").write_text("include common.mk\ntest:\n\tuv run pytest\n", encoding="utf-8")

    findings = _findings(tmp_path)

    assert [(finding.file, finding.kind) for finding in findings] == [("Makefile", "operational")]


def test_an_unresolved_working_directory_is_operational(tmp_path: Path) -> None:
    _pyproject(tmp_path)
    _workflow(
        tmp_path,
        "      - run: uv run pytest\n        working-directory: ${{ matrix.directory }}\n",
    )

    findings = _findings(tmp_path)

    assert [(finding.file, finding.kind) for finding in findings] == [
        (".github/workflows/ci.yml", "operational")
    ]


def test_the_producer_repository_is_skipped(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: uv run pytest --serial\n")

    assert _rule().check(tmp_path, Repository(RepoId("joshuarli", "pytest-parallel"), ("python",))) == []


def test_non_python_repositories_are_not_checked() -> None:
    assert not _rule().applies_to.matches(("tool", "rust"))
    assert _rule().applies_to.matches(("python",))
