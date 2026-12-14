"""Run the XSH commands that the Python fix and release flows depend on."""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

from repomod import paths, xsh_runtime
from repomod.git import GitError

_ROLLBACK = "set REPOMOD_ENGINE=python to roll back"


def rolled_back() -> bool:
    """Whether the Python engine was asked for, so a flow keeps its Python steps."""
    return os.environ.get("REPOMOD_ENGINE") == "python"


def run(purpose: str, command: str, *options: str) -> int:
    """Run `repomod <command>` in XSH and return its exit code, 0 or 1; anything else stops the flow."""
    try:
        executable = xsh_runtime.executable()
    except xsh_runtime.XshRuntimeError as error:
        raise GitError(f"cannot {purpose}: {error}; {_ROLLBACK}") from error
    sys.stdout.flush()
    sys.stderr.flush()
    script: Path = paths.ROOT / "xsh" / "repomod" / "cli.xsh"
    status = subprocess.run([executable, script, command, *options], check=False).returncode
    if status not in (0, 1):
        raise GitError(f"cannot {purpose}: xsh exited {status}; {_ROLLBACK}")
    return status
