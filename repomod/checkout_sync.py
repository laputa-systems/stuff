"""Bring selected checkouts up to date before a fix or release reads or changes them."""

from __future__ import annotations

from repomod import native
from repomod.types import Catalog, Repository


def sync_checkouts(
    catalog: Catalog,
    repositories: tuple[Repository, ...],
    *,
    jobs: int,
) -> bool:
    """Synchronize `repositories`, report changes and return whether any failed."""
    if not repositories:
        return False
    status = native.run(
        "synchronize checkouts",
        "checkouts",
        f"--catalog={catalog.path}",
        f"--workers={jobs}",
        "--",
        *(str(repository.id) for repository in repositories),
    )
    return status == 1
