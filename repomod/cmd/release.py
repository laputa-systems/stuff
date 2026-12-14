from __future__ import annotations

import argparse
import json
import os
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path

from repomod import audit, checkout_sync, ghapi, github, handoff, mirror, native
from repomod.catalog import repository_path
from repomod.dependencies.model import Ecosystem
from repomod.git import GitError
from repomod.rules.registry_sources import load_registry_policy
from repomod.types import Catalog, RemoteRepository, Repository
from repomod.workflow_policy import has_sha_release_tag

from . import common
from . import fix as fix_command

_POLL_INTERVAL_SECONDS = 15
_RUN_APPEAR_TIMEOUT_SECONDS = 180
_RUN_APPEAR_POLL_SECONDS = 5
_WORKFLOW_FILES = ("release.yml", "release.yaml", "prerelease.yml", "prerelease.yaml")

RepoState = str

_STATE_EXISTS = "exists"
_STATE_DISPATCHED = "dispatched"
_STATE_RUNNING = "running"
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
    tag: str | None
    state: RepoState
    detail: str
    run_id: int | None = None
    run_url: str | None = None

    @property
    def name(self) -> str:
        return str(self.repository.id)

    @property
    def done(self) -> bool:
        return self.state in _FINISHED_STATES


def _release_workflow(catalog, repository: Repository) -> str | None:
    try:
        root = repository_path(catalog, repository)
    except (OSError, ValueError):
        return None
    workflows = root / ".github" / "workflows"
    if not workflows.is_dir():
        return None
    for name in _WORKFLOW_FILES:
        path = workflows / name
        if not path.is_file() or path.is_symlink():
            continue
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            continue
        lowered = source.casefold()
        if "workflow_dispatch" in lowered and has_sha_release_tag(source):
            return name
    return None


def _release_is_stale(status: github.ReleaseStatus | None) -> bool:
    if status is None:
        return False
    commits = status.commits_since
    return (
        status.state in {"behind", "diverged"}
        and isinstance(commits, int)
        and not isinstance(commits, bool)
        and commits >= github.RELEASE_STALE_COMMITS
    )


def _stale_repositories(
    repositories: tuple[Repository, ...], releases: dict[str, github.ReleaseStatus]
) -> tuple[Repository, ...]:
    return tuple(
        repository
        for repository in repositories
        if _release_is_stale(releases.get(str(repository.id)))
    )


def _color(state: RepoState) -> str:
    return {
        _STATE_EXISTS: "32",
        _STATE_PASSED: "32",
        _STATE_RUNNING: "33",
        _STATE_DISPATCHED: "33",
        _STATE_FAILED: "31",
        _STATE_ERROR: "31",
        _STATE_BLOCKED: "31",
        _STATE_SKIPPED: "90",
    }.get(state, "90")


def _label(target: ReleaseTarget) -> str:
    base = f"{target.state:<10} {target.name}"
    if target.detail:
        base += f"  {target.detail}"
    if target.run_url is not None and target.run_url != "":
        base += f"  {target.run_url}"
    return base


def _render(targets: list[ReleaseTarget], *, previous: int, tty: bool) -> int:
    lines = [common._paint(_label(target), _color(target.state)) for target in targets]
    if tty and previous:
        sys.stdout.write(f"\033[{previous}A")
    for line in lines:
        if tty:
            sys.stdout.write(f"\r\033[K{line}\n")
        else:
            sys.stdout.write(f"{line}\n")
    sys.stdout.flush()
    return len(lines)


def _attach_run(target: ReleaseTarget) -> bool:
    try:
        run = _find_run(target)
    except github.GitHubError:
        return False
    if run is None:
        return False
    status = run["status"]
    conclusion = run["conclusion"]
    target.run_id = run["id"]
    target.run_url = run["html_url"]
    if status != "completed":
        target.state = _STATE_RUNNING
        target.detail = f"{target.tag} {status}"
        return True
    lowered = "" if conclusion is None else conclusion.casefold()
    if lowered == "success":
        target.state = _STATE_RUNNING
        target.detail = f"{target.tag} run completed"
        return True
    return False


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


def _dispatch_target(catalog, target: ReleaseTarget) -> None:
    target.workflow = _release_workflow(catalog, target.repository)
    if target.workflow is None:
        target.state = _STATE_SKIPPED
        target.detail = "no dispatchable release workflow"
        return
    remote = target.remote
    if (
        remote is None
        or (remote.error is not None and remote.error != "")
        or remote.default_branch is None
        or remote.default_branch == ""
        or remote.sha is None
        or remote.sha == ""
    ):
        target.state = _STATE_ERROR
        target.detail = (
            remote.error
            if remote is not None and remote.error is not None and remote.error != ""
            else "default branch HEAD unavailable"
        )
        return
    gate = _ci_gate_detail(target.repository, remote)
    if gate is not None:
        target.state = _STATE_BLOCKED
        target.detail = gate
        return
    target.tag = f"release-{remote.sha}"
    try:
        if github.release_tag_exists(target.repository.id, target.tag):
            target.state = _STATE_EXISTS
            target.detail = target.tag
            return
    except github.GitHubError as error:
        target.state = _STATE_ERROR
        target.detail = str(error)
        return
    if _attach_run(target):
        return
    try:
        github.dispatch_workflow(target.repository.id, target.workflow, remote.default_branch)
    except github.GitHubError as error:
        target.state = _STATE_ERROR
        target.detail = str(error)
        return
    target.state = _STATE_DISPATCHED
    target.detail = f"{target.tag} on {remote.default_branch}"


def _find_run(target: ReleaseTarget) -> ghapi.WorkflowRun | None:
    if target.workflow is None or target.remote is None or target.remote.sha is None:
        return None
    runs = github.workflow_runs(
        target.repository.id,
        target.workflow,
        branch=target.remote.default_branch,
        event="workflow_dispatch",
        limit=15,
    )
    for run in runs:
        if run["head_sha"] == target.remote.sha:
            return run
    return None


def _check_for_run(target: ReleaseTarget, deadline: float) -> bool:
    try:
        run = _find_run(target)
    except github.GitHubError as error:
        target.state = _STATE_ERROR
        target.detail = str(error)
        return True
    if run is not None:
        target.run_id = run["id"]
        target.run_url = run["html_url"]
        target.state = _STATE_RUNNING
        target.detail = f"{target.tag} run {target.run_id}"
        return True
    if time.time() >= deadline:
        target.state = _STATE_ERROR
        target.detail = "dispatched but workflow run did not appear"
        return True
    return False


def _poll_run(target: ReleaseTarget) -> bool:
    if target.run_id is None:
        target.state = _STATE_ERROR
        target.detail = "missing workflow run id"
        return True
    try:
        run = github.workflow_run(target.repository.id, target.run_id)
    except github.GitHubError as error:
        target.state = _STATE_ERROR
        target.detail = str(error)
        return True
    status = run["status"]
    conclusion = run["conclusion"]
    target.run_url = run["html_url"]
    if status != "completed":
        detail = f"{target.tag} {status}"
        changed = detail != target.detail or target.state != _STATE_RUNNING
        target.state = _STATE_RUNNING
        target.detail = detail
        return changed
    lowered = "unknown" if conclusion is None else conclusion.casefold()
    if lowered == "success":
        target.state = _STATE_PASSED
        target.detail = str(target.tag)
    else:
        target.state = _STATE_FAILED
        target.detail = f"{target.tag} {lowered}"
    return True


def _release(args: argparse.Namespace) -> int:
    if args.workers < 1:
        raise ValueError("release: --workers must be at least one; see repomod release -h")
    if args.propagate and not args.repo:
        raise ValueError("release: --propagate requires --repo; see repomod release -h")
    if not args.propagate and (args.consumer or args.no_mirror or args.no_auto_merge):
        raise ValueError(
            "release: --consumer, --no-mirror and --no-auto-merge require --propagate; see repomod release -h"
        )
    catalog = common.default_catalog()
    repositories = common.select_repositories(catalog, args.repo, args.tag)
    # XSH owns dispatch; a release without --propagate reaches this only under the rollback.
    if args.propagate and not native.rolled_back():
        targets = _native_releases(catalog, repositories, args)
    else:
        targets = _dispatch_releases(catalog, repositories, args)
    failed = any(target.state in {_STATE_FAILED, _STATE_ERROR, _STATE_BLOCKED} for target in targets)
    handoff_failed = False
    if args.propagate:
        for target in targets:
            handoff_failed |= _hand_off(catalog, target, args)
    return 1 if failed or handoff_failed else 0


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
            tag=None if row["sha"] is None else f"release-{row['sha']}",
            state=row["state"],
            detail=row["detail"],
            run_id=row["run_id"],
            run_url=row["run_url"],
        )
        for row in rows
    ]


def _dispatch_releases(
    catalog: Catalog, repositories: tuple[Repository, ...], args: argparse.Namespace
) -> list[ReleaseTarget]:
    remotes = github.remote_metadata(repositories)
    if not args.repo and not args.tag:
        releases = github.release_status(repositories, remotes)
        selected = _stale_repositories(repositories, releases)
        print(
            f"release: {len(selected)} of {len(repositories)} repositories have a release "
            f"at least {github.RELEASE_STALE_COMMITS} commits behind",
            file=sys.stderr,
        )
        repositories = selected
    targets = [
        ReleaseTarget(
            repository=repository,
            workflow=None,
            remote=remotes.get(str(repository.id)),
            tag=None,
            state=_STATE_SKIPPED,
            detail="pending",
        )
        for repository in repositories
    ]

    tty = sys.stdout.isatty() and "NO_COLOR" not in os.environ
    rendered = 0
    for target in targets:
        _dispatch_target(catalog, target)
    rendered = _render(targets, previous=rendered, tty=tty)

    appear_deadlines = {
        target.name: time.time() + _RUN_APPEAR_TIMEOUT_SECONDS
        for target in targets
        if target.state == _STATE_DISPATCHED
    }
    while not all(target.done for target in targets):
        changed = False
        for target in targets:
            if (
                target.state == _STATE_DISPATCHED
                and _check_for_run(target, appear_deadlines[target.name])
            ) or (target.state == _STATE_RUNNING and _poll_run(target)):
                changed = True
        if changed:
            rendered = _render(targets, previous=rendered, tty=tty)
        if not all(target.done for target in targets):
            time.sleep(_POLL_INTERVAL_SECONDS)

    passed = sum(1 for target in targets if target.state in {_STATE_EXISTS, _STATE_PASSED})
    failed = sum(
        1
        for target in targets
        if target.state in {_STATE_FAILED, _STATE_ERROR, _STATE_BLOCKED}
    )
    skipped = sum(1 for target in targets if target.state == _STATE_SKIPPED)
    print(f"summary: ok {passed}; failed {failed}; skipped {skipped}")
    return targets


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
        catalog, remotes, (producer_repository, *candidates), jobs=args.workers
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
