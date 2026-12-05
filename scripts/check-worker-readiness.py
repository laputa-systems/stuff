#!/usr/bin/env python3
import json
import os
import subprocess
import sys
from pathlib import Path


def main() -> None:
    report = subprocess.check_output(
        [sys.executable, "-m", "buildlib", "check", "dev", "--json"], text=True
    )
    print(report, end="")
    target = json.loads(report)["target"]["tool_target"]
    lock = json.loads(Path("../../.github/tools.lock.json").read_text())
    digest = lock["tools"]["node"]["assets"][target]["sha256"]
    expected = Path(os.environ["RUNNER_TEMP"]) / "laputa-tools" / "node" / digest / "bin" / "node"
    actual_path = subprocess.check_output(
        [sys.executable, "-m", "buildlib", "exec", "--require", "dev", "--",
         "pnpm", "exec", "node", "-p", "process.execPath"],
        text=True,
    ).strip()
    print(f"pnpm node: {actual_path}")
    if actual_path != str(expected):
        raise SystemExit(f"pnpm node does not match {expected}")


if __name__ == "__main__":
    main()
