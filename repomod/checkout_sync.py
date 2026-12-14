"""Bring selected checkouts up to date before a fix or release reads or changes them."""

from __future__ import annotations

import sys

from repomod import native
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

    XSH synchronizes and reads its own GitHub metadata. The Python rollback uses `remotes`.
    """
    if not repositories:
        return False
    if native.rolled_back():
        failed = False
        for result in sync_repositories(catalog, remotes, repositories=repositories, jobs=jobs):
            if result.action != "current":
                print(f"{result.repository}: sync {result.action}: {result.message}", file=sys.stderr)
            failed |= result.failed
        return failed
    status = native.run(
        "synchronize checkouts",
        "checkouts",
        f"--catalog={catalog.path}",
        f"--workers={jobs}",
        "--",
        *(str(repository.id) for repository in repositories),
    )
    return status == 1
