from __future__ import annotations

import json
import os
import shutil
import subprocess
from collections.abc import Callable
from pathlib import Path

import pytest

from repomod import paths, substitutes

_POLICY = r"""version = 1

[producers."acme/gluon"]
label = "Meson, Ninja"
urls = ["github.com/ninja-build"]

[producers."acme/gluon".packages]
apk = ["meson", "ninja", "ninja-build"]
apt = ["ninja-build"]
brew = ["ninja"]

[producers."acme/node-build"]
label = "Node.js"
actions = ["actions/setup-node"]
urls = ["nodejs.org"]

[producers."acme/node-build".packages]
apt = ['nodejs', '^node@\d+(\.\d+)*$']

[producers."acme/llvm"]
label = "Clang and LLVM toolchains"

[producers."acme/llvm".packages]
apt = ['clang', '^clang-\d+$']

[producers."acme/ssh"]
label = "OpenSSH"
urls = ["cdn.openbsd.org/pub/openbsd/openssh"]

[producers."acme/pytest-parallel"]
label = "pytest-xdist"

[producers."acme/pytest-parallel".manifests]
pypi = ["pytest-xdist", "pytest_xdist"]

[producers."acme/rustybench"]
label = "criterion, divan"

[producers."acme/rustybench".manifests]
cargo = ["criterion", "divan"]

[producers."acme/kache"]
label = "sccache, ccache"

[producers."acme/kache".packages]
apt = ["sccache", "ccache"]

[producers."acme/kache".manifests]
cargo = ["sccache"]
"""


CLI = paths.ROOT / "xsh" / "repomod" / "cli.xsh"


@pytest.fixture
def substitute(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Callable[..., subprocess.CompletedProcess[str]]:
    executable = shutil.which("xsh")
    if executable is None:
        pytest.skip("install the pinned XSH release and add xsh to PATH")
    directory = tmp_path / "fleet" / "policy"
    directory.mkdir(parents=True)
    (directory / "owned-substitutes.toml").write_text(_POLICY, encoding="utf-8")
    monkeypatch.setattr(paths, "POLICY", directory)
    environment = {**os.environ, "REPOMOD_CATALOG": str(tmp_path / "fleet" / "catalog.toml")}

    def run(*arguments: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [executable, str(CLI), "tools", "substitute", *arguments],
            env=environment, capture_output=True, text=True, timeout=60, check=False,
        )

    return run


@pytest.mark.parametrize(("name", "expected"), [
    ("NINJA-BUILD", "acme/gluon\tpackage:apk\tninja-build\n"),
    ("clang-18", "acme/llvm\tpackage:apt\tclang-18\n"),
    ("Actions/Setup-Node@v4", "acme/node-build\taction\tactions/setup-node\n"),
    ("https://nodejs.org/dist/v22/node.tar.xz", "acme/node-build\turl\tnodejs.org\n"),
    ("openssh", "acme/ssh\tlabel\tOpenSSH\n"),
    ("pytest-xdist", "acme/pytest-parallel\tmanifest:pypi\tpytest-xdist\n"),
    ("Pytest_Xdist", "acme/pytest-parallel\tmanifest:pypi\tpytest-xdist\n"),
    ("CRITERION", "acme/rustybench\tmanifest:cargo\tcriterion\n"),
    ("sccache", "acme/kache\tpackage:apt\tsccache\n"),
])
def test_substitute_matches_and_agrees_with_the_python_library(
    substitute: Callable[..., subprocess.CompletedProcess[str]], name: str, expected: str
) -> None:
    result = substitute(name)
    assert (result.returncode, result.stdout, result.stderr) == (0, expected, "")
    assert [f"{match.producer}\t{match.kind}\t{match.matched}\n" for match in substitutes.lookup(name)] == [expected]


@pytest.mark.parametrize("name", ["definitely-not-a-substitute", "serde_derive"])
def test_no_match_exits_one_with_a_stderr_message(
    substitute: Callable[..., subprocess.CompletedProcess[str]], name: str
) -> None:
    result = substitute(name)
    assert (result.returncode, result.stdout) == (1, "")
    assert result.stderr == f"repomod: no owned substitute for '{name}'\n"
    assert substitutes.lookup(name) == []


@pytest.mark.parametrize(("name", "expected"), [
    ("actions/setup-node@v4", [{"kind": "action", "matched": "actions/setup-node", "producer": "acme/node-build"}]),
    ("divan", [{"kind": "manifest:cargo", "matched": "divan", "producer": "acme/rustybench"}]),
])
def test_json_shape(
    substitute: Callable[..., subprocess.CompletedProcess[str]], name: str, expected: list[dict[str, str]]
) -> None:
    result = substitute(name, "--json")
    assert result.returncode == 0
    assert json.loads(result.stdout) == expected


def test_fleet_doc_generated_table_matches_the_policy() -> None:
    text = substitutes.DOCS.read_text(encoding="utf-8")
    assert substitutes.substitution_table(text) == substitutes.render_substitution_table()


def test_update_fleet_doc_repairs_a_hand_edited_row(tmp_path: Path) -> None:
    target = tmp_path / "fleet.md"
    source = substitutes.DOCS.read_text(encoding="utf-8")
    target.write_text(
        source.replace("| Git | `laputa-systems/git-build` |", "| Git | `example/wrong` |", 1),
        encoding="utf-8",
    )

    assert substitutes.update_fleet_doc(target) is True

    assert substitutes.substitution_table(target.read_text(encoding="utf-8")) == (
        substitutes.render_substitution_table()
    )


def test_module_write_docs_uses_the_documented_entry_point(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    target = tmp_path / "fleet.md"
    source = substitutes.DOCS.read_text(encoding="utf-8")
    target.write_text(
        source.replace("| mold | `joshuarli/mold` |", "| mold | `example/wrong` |", 1),
        encoding="utf-8",
    )
    monkeypatch.setattr(substitutes, "DOCS", target)

    assert substitutes.main(["--write-docs"]) == 0

    assert "docs/fleet.md: updated" in capsys.readouterr().out
    assert substitutes.substitution_table(target.read_text(encoding="utf-8")) == (
        substitutes.render_substitution_table()
    )
