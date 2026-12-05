import importlib.util
import json
import subprocess
from pathlib import Path
from unittest.mock import patch

import pytest

spec = importlib.util.spec_from_file_location(
    "check_worker_readiness", Path(__file__).resolve().parents[2] / "scripts/check-worker-readiness.py"
)
assert spec
assert spec.loader
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


@pytest.mark.parametrize("selected", [True, False])
def test_requires_pnpm_child_to_use_locked_node(tmp_path, monkeypatch, selected):
    lock = tmp_path / ".github/tools.lock.json"
    lock.parent.mkdir()
    lock.write_text(json.dumps({"tools": {"node": {"assets": {"target": {"sha256": "digest"}}}}}))
    worker = tmp_path / "crates/stuff-worker"
    worker.mkdir(parents=True)
    monkeypatch.chdir(worker)
    monkeypatch.setenv("RUNNER_TEMP", str(tmp_path))
    expected = tmp_path / "laputa-tools/node/digest/bin/node"
    actual = str(expected if selected else tmp_path / "other/node")
    report = json.dumps({"target": {"tool_target": "target"}})
    with patch.object(subprocess, "check_output", side_effect=[report, actual]):
        if selected:
            module.main()
        else:
            with pytest.raises(SystemExit, match="pnpm node does not match"):
                module.main()
