from __future__ import annotations

import json
import os
import shutil
import subprocess
from collections.abc import Mapping
from pathlib import Path
from typing import cast

import pytest
import tools_scenarios as scenarios

from repomod import paths

CLI = paths.ROOT / "xsh" / "repomod" / "cli.xsh"
GOLDEN = Path(__file__).with_name("tools-golden.json")
RECORDED = cast("Mapping[str, Mapping[str, object]]", json.loads(GOLDEN.read_text(encoding="utf-8")))
SCENARIOS = {scenario.name: scenario for scenario in scenarios.scenarios()}


@pytest.fixture
def xsh() -> str:
    executable = shutil.which("xsh")
    if executable is None:
        pytest.skip("install the pinned XSH release and add xsh to PATH")
    return executable


def test_golden_covers_exactly_the_scenarios() -> None:
    assert sorted(RECORDED) == sorted(SCENARIOS)


@pytest.mark.parametrize("name", sorted(SCENARIOS))
def test_tools_output_matches_the_recorded_python_oracle(name: str, xsh: str, tmp_path: Path) -> None:
    scenario = SCENARIOS[name]
    root = tmp_path / "w"
    root.mkdir()
    world = scenarios.World(root)
    scenario.setup(world)
    environment = world.env(scenarios.expand(world, scenario))
    environment["PATH"] += os.pathsep + str(Path(xsh).parent)
    result = subprocess.run(
        [xsh, str(CLI), *scenario.args], env=environment, capture_output=True, text=True, timeout=120, check=False,
    )
    actual = {
        "exit": result.returncode,
        "stdout": result.stdout.replace(str(root), "<ROOT>"),
        "stderr": result.stderr.replace(str(root), "<ROOT>"),
    }
    recorded = RECORDED[name]
    assert scenarios.matches(
        {key: recorded[key] for key in ("exit", "stdout", "stderr")}, actual, bool(recorded["loose"]),
    ), (recorded, actual)

