from __future__ import annotations

import argparse
import json
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

from repomod import audit, checkout_sync, github, handoff, mirror, native
from repomod.catalog import repository_path
from repomod.dependencies.model import Ecosystem
from repomod.git import GitError
from repomod.rules.registry_sources import load_registry_policy
from repomod.types import Catalog, RemoteRepository, Repository

from . import common
from . import fix as fix_command

_STATE_EXISTS = "exists"
_STATE_PASSED = "passed"
_STATE_FAILED = "failed"
_STATE_SKIPPED = "skipped"
_STATE_ERROR = "error"
_STATE_BLOCKED = "blocked"
_FINISHED_STATES = frozenset(
    {_STATE_EXISTS, _STATE_PASSED, _STATE_FAILED, _STATE_SKIPPED, _STATE_ERROR, _STATE_BLOCKED}
)


@dataclass(slots=True)
class ReleaseTarget:
    repository: Repository
    workflow: str | None
    remote: RemoteRepository | None
    state: str

    @property
    def name(self) -> str:
        return str(self.repository.id)


def _ci_gate_detail(repository: Repository, remote: RemoteRepository) -> str | None:
    name = str(repository.id)
    ci = github.ci_status((repository,), {name: remote}, refresh=True)[name]
    if ci.error is not None:
        return f"CI unavailable: {ci.error}"
    if ci.sha != remote.sha:
        return "CI result is not for the default branch tip"
    if ci.state != "passed":
        return f"CI on {str(remote.sha)[:12]} is {ci.state}"
    return None


def _release(args: argparse.Namespace) -> int:
    if args.workers < 1:
        raise ValueError("release: --workers must be at least one; see repomod release -h")
    if args.propagate and not args.repo:
        raise ValueError("release: --propagate requires --repo; see repomod release -h")
    if not args.propagate and (args.consumer or args.no_mirror or args.no_auto_merge):
        raise ValueError(
            "release: --consumer, --no-mirror and --no-auto-merge require --propagate; see repomod release -h"
        )
    if not args.propagate:
        raise ValueError("release runs only in XSH: unset REPOMOD_ENGINE")
    catalog = common.default_catalog()
    repositories = common.select_repositories(catalog, args.repo, args.tag)
    targets = _native_releases(catalog, repositories, args)
    failed = any(target.state in {_STATE_FAILED, _STATE_ERROR, _STATE_BLOCKED} for target in targets)
    for target in targets:
        failed |= _hand_off(catalog, target, args)
    return int(failed)


def _native_releases(
    catalog: Catalog, repositories: tuple[Repository, ...], args: argparse.Namespace
) -> list[ReleaseTarget]:
    """Dispatch and wait in XSH, and read back each release for the hand-off."""
    selected = {str(repository.id): repository for repository in repositories}
    with tempfile.TemporaryDirectory(prefix="repomod-release-") as scratch:
        outcomes = Path(scratch) / "releases.json"
        native.run(
            "release",
            "release",
            f"--catalog={catalog.path}",
            f"--outcomes={outcomes}",
            *(f"--repo={value}" for value in args.repo),
            *(f"--tag={value}" for value in args.tag),
        )
        rows = json.loads(outcomes.read_text(encoding="utf-8"))
    unfinished = sorted({str(row["state"]) for row in rows} - _FINISHED_STATES)
    if unfinished:
        raise GitError(f"cannot release: XSH reported a release as {', '.join(unfinished)}")
    return [
        ReleaseTarget(
            repository=selected[row["repository"]],
            workflow=row["workflow"],
            remote=RemoteRepository(row["repository"], row["branch"], row["sha"], None, row["remote_error"]),
            state=row["state"],
        )
        for row in rows
    ]


def _released_revision(target: ReleaseTarget) -> str | None:
    remote = target.remote
    if remote is None or remote.sha is None or remote.error is not None:
        print(f"{target.name}: hand-off skipped: default branch HEAD unavailable", file=sys.stderr)
        return None
    if target.state in {_STATE_EXISTS, _STATE_PASSED}:
        return remote.sha
    if target.state == _STATE_SKIPPED and target.workflow is None:
        gate = _ci_gate_detail(target.repository, remote)
        if gate is not None:
            print(f"{target.name}: hand-off blocked: {gate}", file=sys.stderr)
            return None
        return remote.sha
    print(f"{target.name}: hand-off skipped: release {target.state}", file=sys.stderr)
    return None


def _hand_off(catalog: Catalog, target: ReleaseTarget, args: argparse.Namespace) -> bool:
    released = _released_revision(target)
    if released is None:
        return True
    producer_repository = target.repository
    try:
        tools = handoff.approved_tools(producer_repository.id)
        revision = handoff.handoff_revision(released, tools)
    except ValueError as error:
        print(f"{target.name}: hand-off failed: {error}", file=sys.stderr)
        return True
    if revision != released:
        print(
            f"{target.name}: fleet/policy/tools-lock.toml approves release-{revision}; "
            f"approve release-{released} there to hand it off",
            file=sys.stderr,
        )
    candidates = tuple(
        repository
        for repository in common.with_visibility(common.select_repositories(catalog, args.consumer, []))
        if repository.id != producer_repository.id
    )
    remotes = github.remote_metadata((producer_repository, *candidates))
    failed = checkout_sync.sync_checkouts(
        catalog, (producer_repository, *candidates), jobs=args.workers
    )
    try:
        producer = handoff.producer_of(repository_path(catalog, producer_repository), producer_repository, tools)
    except (OSError, UnicodeError, ValueError) as error:
        print(f"{target.name}: hand-off failed: {error}", file=sys.stderr)
        return True
    found: dict[Repository, handoff.Pins] = {}
    for repository in candidates:
        remote = remotes.get(str(repository.id))
        if remote is not None and remote.archived is True:
            continue
        root = repository_path(catalog, repository)
        if remote is None or remote.error is not None or not root.is_dir():
            reason = remote.error if remote is not None and remote.error is not None else "no synced checkout"
            print(f"{repository.id}: cannot read pins of {target.name}: {reason}", file=sys.stderr)
            failed = True
            continue
        try:
            pins = handoff.pins(root, producer)
        except (OSError, UnicodeError, ValueError) as error:
            print(f"{repository.id}: cannot read pins of {target.name}: {error}", file=sys.stderr)
            failed = True
            continue
        if pins:
            found[repository] = pins
    if not found:
        print(f"{target.name}: no catalogued repository pins it")
        return failed
    names = ", ".join(sorted(str(repository.id) for repository in found))
    print(f"{target.name}: handing off release-{revision[:12]} to {names}")
    try:
        resolved = handoff.resolve(
            producer, revision, found.values(), producer_root=repository_path(catalog, producer_repository)
        )
    except (OSError, ValueError, GitError, github.GitHubError) as error:
        print(f"{target.name}: hand-off failed: {error}", file=sys.stderr)
        return True
    failed |= _serve_crates(resolved, mirror_releases=not args.no_mirror)
    status = fix_command.run_fixes(
        catalog,
        tuple(found),
        (handoff.handoff_rule(resolved),),
        workers=args.workers,
        mirror=False,
        auto_merge=not args.no_auto_merge,
        selected=True,
    )
    return failed or status != 0


def _serve_crates(resolved: handoff.Handoff, *, mirror_releases: bool) -> bool:
    if not resolved.crate_versions:
        return False
    policy = load_registry_policy()
    failed = False
    crates_io = [
        mirror.Package(Ecosystem.CARGO, crate.name, version)
        for crate, version in resolved.crate_versions.items()
        if crate.index is None
    ]
    if crates_io and mirror_releases:
        try:
            report = mirror.mirror_crates(crates_io, policy=policy)
        except (OSError, RuntimeError) as error:
            report = mirror.Report(failures=[str(error)])
        for package in sorted(report.published, key=lambda item: item.label):
            print(f"mirror: published {package.label}")
        for problem in [*report.failures, *(f"{package.label} is not served" for package in report.unserved)]:
            print(f"mirror: {problem}", file=sys.stderr)
            failed = True
    audit.forget_latest(
        (policy.cargo_source, policy.cargo_native), names={crate.name for crate in resolved.crate_versions}
    )
    return failed
