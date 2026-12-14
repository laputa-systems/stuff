"""Bring selected checkouts up to date before a fix or release reads or changes them."""

from __future__ import annotations

import os
import subprocess
import sys

from repomod import paths, xsh_runtime
from repomod.git import GitError
from repomod.sync import sync_repositories
from repomod.types import Catalog, RemoteRepository, Repository


def sync_checkouts(
    catalog: Catalog,
    remotes: dict[str, RemoteRepository],
    repositories: tuple[Repository, ...],
    *,
    jobs: int,
) -> bool:
    """Synchronize `repositories`, report each result other than current, and return whether one failed.

    XSH synchronizes and reads its own GitHub metadata. `REPOMOD_ENGINE=python` keeps the Python
    synchronization, which uses `remotes`.
    """
    if not repositories:
        return False
    if os.environ.get("REPOMOD_ENGINE") == "python":
        failed = False
        for result in sync_repositories(catalog, remotes, repositories=repositories, jobs=jobs):
            if result.action != "current":
                print(f"{result.repository}: sync {result.action}: {result.message}", file=sys.stderr)
            failed |= result.failed
        return failed
    rollback = "set REPOMOD_ENGINE=python to roll back"
    try:
        executable = xsh_runtime.executable()
    except xsh_runtime.XshRuntimeError as error:
        raise GitError(f"cannot synchronize checkouts: {error}; {rollback}") from error
    command = [
        executable,
        paths.ROOT / "xsh" / "repomod" / "cli.xsh",
        "checkouts",
        f"--catalog={catalog.path}",
        f"--workers={jobs}",
        "--",
        *(str(repository.id) for repository in repositories),
    ]
    sys.stdout.flush()
    sys.stderr.flush()
    status = subprocess.run(command, check=False).returncode
    if status not in (0, 1):
        raise GitError(f"cannot synchronize checkouts: xsh exited {status}; {rollback}")
    return status == 1
