from __future__ import annotations

from pathlib import Path

from repomod.git import repository_removal_state, stash_count, status, unpublished_ref
from repomod.types import GitStatus, RepoId


def _checkout_removal_blocker(current: GitStatus, stashes: int) -> str | None:
    if current.dirty:
        return "checkout has uncommitted changes"
    if current.detached:
        return "HEAD is detached"
    if current.branch is None:
        return "no branch is checked out"
    if current.upstream is None:
        return f"branch {current.branch} has no upstream"
    if current.ahead is None:
        return f"branch {current.branch} has an unknown number of unpushed commits"
    if current.ahead:
        return f"branch {current.branch} is {current.ahead} commits ahead of {current.upstream}"
    if stashes:
        noun = "entry" if stashes == 1 else "entries"
        return f"repository has {stashes} stash {noun}"
    return None


def removal_blocker(path: Path, current: GitStatus) -> str | None:
    before = repository_removal_state(path)
    if before.storage_blocker is not None:
        return before.storage_blocker
    for ref, _ in before.refs:
        if ref != "refs/stash" and not ref.startswith(("refs/heads/", "refs/tags/", "refs/remotes/")):
            return f"repository has recovery or unpublished ref {ref}"
    blocker = _checkout_removal_blocker(current, stash_count(path))
    if blocker is not None:
        return blocker
    blocker = unpublished_ref(path, before)
    if blocker is not None:
        return blocker
    if status(path, RepoId.parse(current.repository)) != current or repository_removal_state(path) != before:
        return "repository changed during removal inspection"
    return None
