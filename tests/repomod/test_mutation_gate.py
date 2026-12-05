from __future__ import annotations

from pathlib import Path

import mutation_gate
import pytest
from git_helpers import git

SOURCE = """\
import os


def first():
    return 1


def middle():
    return 2


def second():
    return 3


def other():
    return 4
"""


@pytest.fixture
def repo(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, git_environment: None) -> Path:
    git("init", "-q", "-b", "main", cwd=tmp_path)
    (tmp_path / "repomod").mkdir()
    (tmp_path / "repomod" / "shared.py").write_text(SOURCE, encoding="utf-8")
    git("add", ".", cwd=tmp_path)
    git("commit", "-q", "-m", "base", cwd=tmp_path)
    git("checkout", "-q", "-b", "change", cwd=tmp_path)
    monkeypatch.setattr(mutation_gate, "ROOT", tmp_path)
    monkeypatch.setattr(
        mutation_gate,
        "SCOPES",
        {
            "one": ("repomod/shared.py", ("x_first",), "test_one.py", ""),
            "two": ("repomod/shared.py", ("x_second",), "test_two.py", ""),
        },
    )
    return tmp_path


def commit(repo: Path, content: str) -> dict[str, bool]:
    (repo / "repomod" / "shared.py").write_text(content, encoding="utf-8")
    git("add", ".", cwd=repo)
    git("commit", "-q", "-m", "change", cwd=repo)
    return mutation_gate.select("main", "HEAD")


def change(repo: Path, old: str, new: str) -> dict[str, bool]:
    assert old in SOURCE
    return commit(repo, SOURCE.replace(old, new))


def test_an_edit_inside_one_protected_function_selects_only_its_shard(repo: Path) -> None:
    assert change(repo, "return 1", "return 10") == {"one": False}


def test_an_edit_inside_the_other_protected_function_selects_only_that_shard(repo: Path) -> None:
    assert change(repo, "return 3", "return 30") == {"two": False}


def test_edits_inside_both_functions_select_both_shards(repo: Path) -> None:
    assert commit(repo, SOURCE.replace("return 1", "return 10").replace("return 3", "return 30")) == {
        "one": False, "two": False,
    }


@pytest.mark.parametrize(
    ("old", "new"),
    [
        ("return 2", "return 20"),
        ("return 4", "return 40"),
        ("import os", "import sys"),
        ("def first", "@staticmethod\ndef first"),
        ("def second():\n    return 3\n\n\n", ""),
    ],
)
def test_any_edit_outside_the_protected_function_bodies_selects_the_whole_file_for_each_shard(
    repo: Path, old: str, new: str
) -> None:
    assert change(repo, old, new) == {"one": True, "two": True}


def test_reordering_protected_functions_selects_the_whole_file(repo: Path) -> None:
    first = "def first():\n    return 1\n\n\n"
    second = "def second():\n    return 3\n\n\n"

    assert commit(repo, SOURCE.replace(first, "").replace(second, second + first)) == {"one": True, "two": True}


def test_a_new_source_file_selects_its_whole_file(repo: Path) -> None:
    assert mutation_gate.source_selection("repomod/shared.py", ["one", "two"], "main", "HEAD", "A") == {
        "one": True, "two": True,
    }


def test_an_unclassified_or_unwitnessed_source_is_refused(repo: Path) -> None:
    other = repo / "repomod" / "unwitnessed.py"
    other.write_text("x = 1\n", encoding="utf-8")
    git("add", ".", cwd=repo)
    git("commit", "-q", "-m", "add", cwd=repo)

    with pytest.raises(ValueError, match=r"missing whole-file mutation witness: repomod/unwitnessed\.py"):
        mutation_gate.select("main", "HEAD")


def test_every_committed_shard_names_an_existing_witness_file_and_functions() -> None:
    root = Path(__file__).resolve().parents[2]
    for shard, (source, functions, test_file, _names) in mutation_gate.SCOPES.items():
        assert (root / source).is_file(), shard
        assert (root / "tests" / "repomod" / test_file).is_file(), shard
        names = tuple(function.removeprefix("x_") for function in functions)
        parsed = mutation_gate.split_functions((root / source).read_bytes(), names)
        assert parsed is not None, shard
