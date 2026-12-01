from __future__ import annotations

import json
import os
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / ".github/workflows/scripts/require-green-ci.sh"


@pytest.mark.parametrize(
    ("runs", "expected"),
    [
        ([{"name": "ci", "event": "push", "status": "completed", "conclusion": "success"},
          {"name": "ci", "event": "workflow_dispatch", "status": "queued", "conclusion": None}], 0),
        ([{"name": "ci", "event": "workflow_dispatch", "status": "completed", "conclusion": "failure"}], 1),
        ([{"name": "ci", "event": "push", "status": "completed", "conclusion": "failure"},
          {"name": "ci", "event": "workflow_dispatch", "status": "completed", "conclusion": "success"}], 1),
        ([{"name": "other", "event": "workflow_dispatch", "status": "in_progress", "conclusion": None}], 1),
    ],
)
def test_optional_mac_run_cannot_replace_or_block_required_ci(
    tmp_path: Path, runs: list[dict[str, str | None]], expected: int
) -> None:
    gh = tmp_path / "gh"
    gh.write_text('#!/bin/sh\nprintf "%s\\n" "$FAKE_RUNS"\n', encoding="utf-8")
    gh.chmod(0o755)
    env = dict(os.environ, PATH=f"{tmp_path}:{os.environ['PATH']}", FAKE_RUNS=json.dumps(runs),
               GITHUB_REPOSITORY="test/repo", SHA="commit", WORKFLOW="release")
    result = subprocess.run(["/bin/sh", str(SCRIPT)], env=env, capture_output=True, text=True, check=False)
    assert result.returncode == expected, result.stdout + result.stderr
