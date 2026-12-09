from __future__ import annotations

import json
import math
import re
import time
from collections.abc import Callable, Collection, Generator
from concurrent.futures import Future, ThreadPoolExecutor, as_completed
from contextlib import contextmanager
from contextvars import ContextVar, copy_context
from dataclasses import dataclass, field, replace
from functools import cache
from pathlib import Path
from typing import Any, cast, get_args, override
from urllib.parse import quote, urlencode

from repomod import ghapi
from repomod.catalog import atomic_write
from repomod.ghapi import GitHubError
from repomod.io import cache_file
from repomod.types import (
    CheckResult,
    CiResult,
    CiState,
    OpenPullRequest,
    RemoteRepository,
    RepoId,
    RepomodPullRequest,
    Repository,
    WorkflowStatus,
)
from repomod.workflow_policy import FORK_WORKFLOW_NAMES, is_fork_workflow

CACHE_TTL_SECONDS = 300
VISIBILITY_CACHE_TTL_SECONDS = 3600
_REPOSITORY_INACCESSIBLE = "repository not found or not accessible"
GRAPHQL_BATCH_SIZE = 20
MAX_API_WORKERS = 24
ACTION_TAG_PAGE_SIZE = 100
ACTION_TAG_RESOLUTION_DEPTH = 6
_WORKFLOW_CACHE_SOURCE = "actions-runs-v4"
_FORK_CHECK_CACHE_SOURCE = "fork-workflows-v2"
_FIX_BRANCH = re.compile(r"repomod/fix/[0-9a-f]{32}\Z")
_COMMIT_SHA = re.compile(r"[0-9a-f]{40}\Z", re.IGNORECASE)
_ENABLE_AUTO_MERGE = (
    "mutation($pullRequestId: ID!) { enablePullRequestAutoMerge(input: "
    "{ pullRequestId: $pullRequestId, mergeMethod: REBASE }) { pullRequest { url autoMergeRequest { enabledAt } } } }"
)
_DISABLE_AUTO_MERGE = (
    "mutation($pullRequestId: ID!) { disablePullRequestAutoMerge(input: { pullRequestId: $pullRequestId }) "
    "{ pullRequest { url } } }"
)


@dataclass(frozen=True, slots=True)
class AutoMergeEnabled:
    pass


@dataclass(frozen=True, slots=True)
class AutoMergeSkipped:
    reason: str


@dataclass(frozen=True, slots=True)
class AutoMergeFailed:
    error: str


@dataclass(frozen=True, slots=True)
class AutoMergeHeld:
    disabled_existing: bool


type AutoMergeOutcome = AutoMergeEnabled | AutoMergeSkipped | AutoMergeFailed | AutoMergeHeld


@dataclass(frozen=True, slots=True)
class FixPullRequest:
    url: str
    auto_merge: AutoMergeOutcome


@cache
def _default_client() -> ghapi.Client:
    return ghapi.default_client()


_REQUEST_CLIENT: ContextVar[ghapi.Client | None] = ContextVar("github_request_client", default=None)


def _client() -> ghapi.Client:
    return _REQUEST_CLIENT.get() or _default_client()


@contextmanager
def request_client(client: ghapi.Client) -> Generator[None]:
    token = _REQUEST_CLIENT.set(client)
    try:
        yield
    finally:
        _REQUEST_CLIENT.reset(token)


class RequestPool(ThreadPoolExecutor):
    @override
    def submit[T, **P](self, fn: Callable[P, T], /, *args: P.args, **kwargs: P.kwargs) -> Future[T]:
        context = copy_context()

        def invoke() -> T:
            return context.run(fn, *args, **kwargs)

        return super().submit(invoke)


def _repo_path(repository: RepoId) -> str:
    return ghapi.repo_path(str(repository))


@dataclass(slots=True)
class _Query:
    declarations: list[str] = field(default_factory=list)
    fields: list[str] = field(default_factory=list)
    variables: dict[str, object] = field(default_factory=dict)

    def variable(self, name: str, kind: str, value: object) -> str:
        self.declarations.append(f"${name}: {kind}")
        self.variables[name] = value
        return f"${name}"

    def repository(self, alias: str, owner: str, name: str, selection: str) -> None:
        owner_variable = self.variable(f"{alias}_owner", "String!", owner)
        name_variable = self.variable(f"{alias}_name", "String!", name)
        self.fields.append(f"{alias}: repository(owner: {owner_variable}, name: {name_variable}) {{ {selection} }}")

    def send(self) -> ghapi.GraphQLResult:
        query = f"query({', '.join(self.declarations)}) {{ {' '.join(self.fields)} }}"
        return _client().graphql(query, self.variables)


def _graphql_errors(
    result: ghapi.GraphQLResult, aliases: Collection[str]
) -> tuple[dict[str, list[str]], list[str]]:
    by_alias: dict[str, list[str]] = {}
    unrooted: list[str] = []
    for error in result.errors:
        path = error.get("path")
        root = path[0] if path is not None and len(path) > 0 else None
        message = ghapi.redact(error["message"])
        if isinstance(root, str) and root in aliases:
            by_alias.setdefault(root, []).append(message)
        else:
            unrooted.append(message)
    return by_alias, unrooted


def _has_required_status_checks(repository: RepoId, base_branch: str) -> tuple[bool, str | None]:
    api = _client()
    endpoint = f"{_repo_path(repository)}/branches/{quote(base_branch, safe='')}/protection"
    protection: ghapi.BranchProtection | None = None
    protection_error: GitHubError | None = None
    try:
        protection = ghapi.parse(api.get(endpoint), ghapi.BranchProtection, "branch protection")
    except GitHubError as error:
        protection_error = error
    required = protection.get("required_status_checks") if protection is not None else None
    if required is not None and (any(required["contexts"]) or required["checks"]):
        return True, None
    try:
        rules = ghapi.branch_rules(api, str(repository), base_branch)
        checked = [
            ghapi.parse(rule, ghapi.RequiredStatusChecksRule, f"branch rules[{index}]")
            for index, rule in enumerate(rules)
            if rule["type"] == "required_status_checks"
        ]
    except GitHubError as error:
        details = "; ".join(
            str(problem) for problem in (protection_error, error) if problem is not None
        )
        return False, f"cannot verify required status checks: {details}"
    if any(rule["parameters"]["required_status_checks"] for rule in checked):
        return True, None
    return False, "the default branch has no required status checks"


def _auto_merge_outcome(
    repository: RepoId,
    pull_request_id: str,
    base_branch: str,
    *,
    already_enabled: bool,
    auto_merge: bool,
) -> AutoMergeOutcome:
    if auto_merge:
        return _enable_fix_pull_request_auto_merge(
            repository, pull_request_id, base_branch, already_enabled=already_enabled
        )
    if not already_enabled:
        return AutoMergeHeld(disabled_existing=False)
    try:
        result = _client().graphql(_DISABLE_AUTO_MERGE, {"pullRequestId": pull_request_id})
    except GitHubError as error:
        return AutoMergeFailed(f"cannot disable the existing auto-merge request: {error}")
    if result.errors:
        return AutoMergeFailed("GitHub refused to disable the existing auto-merge request")
    return AutoMergeHeld(disabled_existing=True)


def _enable_fix_pull_request_auto_merge(
    repository: RepoId,
    pull_request_id: str,
    base_branch: str,
    *,
    already_enabled: bool,
) -> AutoMergeOutcome:
    if already_enabled:
        return AutoMergeEnabled()
    api = _client()
    try:
        metadata = ghapi.repository(api, str(repository))
        if not metadata.get("allow_auto_merge", False):
            return AutoMergeSkipped("repository setting is disabled")
        has_checks, reason = _has_required_status_checks(repository, base_branch)
        if not has_checks:
            return AutoMergeSkipped(reason or "required status checks could not be confirmed")
        result = api.graphql(_ENABLE_AUTO_MERGE, {"pullRequestId": pull_request_id})
    except GitHubError as error:
        return AutoMergeFailed(str(error))
    if result.errors:
        return AutoMergeFailed(ghapi.redact(result.errors[0]["message"]))
    try:
        ghapi.parse(result.data, ghapi.EnablePullRequestAutoMerge, "auto-merge response")
    except GitHubError:
        return AutoMergeFailed("GitHub returned an invalid auto-merge response")
    return AutoMergeEnabled()


@dataclass(frozen=True, slots=True)
class FixBranchMerged:
    pass


@dataclass(frozen=True, slots=True)
class FixBranchOpen:
    url: str


@dataclass(frozen=True, slots=True)
class FixBranchClosed:
    url: str


@dataclass(frozen=True, slots=True)
class FixBranchUnpublished:
    pass


type FixBranchReview = FixBranchMerged | FixBranchOpen | FixBranchClosed | FixBranchUnpublished


def fix_branch_review(repository: RepoId, branch: str) -> FixBranchReview:
    if _FIX_BRANCH.fullmatch(branch) is None:
        raise GitHubError("fix branch name is invalid")
    query = urlencode({"state": "all", "head": f"{repository.owner}:{branch}", "per_page": 100})
    pulls = [
        item
        for item in ghapi.parse_list(
            _client().get(f"{_repo_path(repository)}/pulls?{query}"), ghapi.PullRequest, "pull request list"
        )
        if item["head"]["ref"] == branch
    ]
    if any(item["merged_at"] is not None for item in pulls):
        return FixBranchMerged()
    states = []
    for item in pulls:
        state = item.get("state")
        if state is None:
            raise GitHubError("GitHub returned a pull request without a state")
        states.append((state, item["html_url"]))
    if opened := [url for state, url in states if state == "open"]:
        return FixBranchOpen(opened[0])
    if states:
        return FixBranchClosed(states[0][1])
    return FixBranchUnpublished()


def ensure_fix_pull_request(
    repository: RepoId, branch: str, base_branch: str, *, auto_merge: bool
) -> FixPullRequest:
    if _FIX_BRANCH.fullmatch(branch) is None:
        raise GitHubError("fix branch name is invalid")
    api = _client()
    endpoint = f"{_repo_path(repository)}/pulls"
    head = f"{repository.owner}:{branch}"

    def existing_pull_request() -> tuple[str, str, bool] | None:
        query = urlencode({"state": "open", "head": head, "base": base_branch, "per_page": 100})
        pulls = ghapi.parse_list(api.get(f"{endpoint}?{query}"), ghapi.PullRequest, "pull request list")
        if len(pulls) > 1:
            raise GitHubError("GitHub returned multiple open pull requests for one fix branch")
        if not pulls:
            return None
        item = pulls[0]
        return item["html_url"], item["node_id"], item["auto_merge"] is not None

    existing = existing_pull_request()
    if existing is not None:
        url, node_id, already_enabled = existing
        return FixPullRequest(
            url,
            _auto_merge_outcome(
                repository, node_id, base_branch, already_enabled=already_enabled, auto_merge=auto_merge
            ),
        )
    body = {
        "title": "chore(repomod): apply automatic fixes",
        "head": head,
        "base": base_branch,
        "body": "repomod applied automatic fixes on this branch. "
        "Each successful fixer has its own commit. Review the changes before merging.",
    }
    try:
        response = api.call("POST", endpoint, body)
    except GitHubError:
        existing = existing_pull_request()
        if existing is not None:
            url, node_id, already_enabled = existing
            return FixPullRequest(
                url,
                _auto_merge_outcome(
                    repository, node_id, base_branch, already_enabled=already_enabled, auto_merge=auto_merge
                ),
            )
        raise
    created = ghapi.parse(response.json(), ghapi.PullRequest, "created pull request")
    return FixPullRequest(
        created["html_url"],
        _auto_merge_outcome(
            repository, created["node_id"], base_branch, already_enabled=False, auto_merge=auto_merge
        ),
    )


def _batches(items: tuple[Repository, ...], size: int = GRAPHQL_BATCH_SIZE) -> list[tuple[Repository, ...]]:
    return [items[offset : offset + size] for offset in range(0, len(items), size)]


_BRANCH_TARGET = "name target { ... on Commit { oid committedDate } }"
_REPOSITORY_METADATA = (
    f"isArchived isPrivate defaultBranchRef {{ {_BRANCH_TARGET} }} "
    f"parent {{ nameWithOwner defaultBranchRef {{ {_BRANCH_TARGET} }} }}"
)


def _repository_query(repositories: tuple[Repository, ...]) -> tuple[_Query, dict[str, str]]:
    aliases: dict[str, str] = {}
    query = _Query()
    for index, repo in enumerate(repositories):
        alias = f"r{index}"
        aliases[alias] = str(repo.id)
        query.repository(alias, repo.id.owner, repo.id.name, _REPOSITORY_METADATA)
    return query, aliases


def remote_metadata(
    repositories: tuple[Repository, ...],
    *,
    on_batch_complete: Callable[[int, int], None] | None = None,
) -> dict[str, RemoteRepository]:
    found: dict[str, RemoteRepository] = {}
    batches = _batches(repositories)
    if not batches:
        return found
    if len(batches) == 1:
        found = _remote_metadata_batch(batches[0])
        if on_batch_complete is not None:
            on_batch_complete(1, 1)
        return found
    completed = 0
    with RequestPool(
        max_workers=min(MAX_API_WORKERS, len(batches)), thread_name_prefix="repomod-github"
    ) as pool:
        for offset in range(0, len(batches), MAX_API_WORKERS):
            futures = [
                pool.submit(_remote_metadata_batch, batch)
                for batch in batches[offset : offset + MAX_API_WORKERS]
            ]
            for future in as_completed(futures):
                found.update(future.result())
                completed += 1
                if on_batch_complete is not None:
                    on_batch_complete(completed, len(batches))
    return found


def _remote_metadata_batch(batch: tuple[Repository, ...]) -> dict[str, RemoteRepository]:
    query, aliases = _repository_query(batch)
    found: dict[str, RemoteRepository] = {}
    try:
        result = query.send()
        data = result.data
    except GitHubError as error:
        return {
            name: RemoteRepository(name, None, None, None, str(error))
            for name in aliases.values()
        }
    alias_errors, global_errors = _graphql_errors(result, aliases)
    for alias, name in aliases.items():
        failure = "; ".join(dict.fromkeys([*global_errors, *alias_errors.get(alias, [])])) or None
        value = data.get(alias)
        if value is None:
            unavailable = failure if _REQUEST_CLIENT.get() is not None else None
            found[name] = RemoteRepository(
                name, None, None, None, unavailable or _REPOSITORY_INACCESSIBLE
            )
            continue
        try:
            repository = ghapi.parse(value, ghapi.RepositoryMetadata, f"repository {name}")
        except GitHubError as error:
            found[name] = RemoteRepository(name, None, None, None, str(error))
            continue
        parent, parent_branch, parent_sha = _parent_reference(repository.get("parent"))
        branch = repository["defaultBranchRef"]
        private = repository.get("isPrivate")
        if branch is None:
            found[name] = RemoteRepository(
                name,
                None,
                None,
                bool(repository.get("isArchived")),
                "GitHub did not report a default branch",
                parent,
                parent_branch,
                parent_sha,
                private,
            )
            continue
        target = branch["target"]
        found[name] = RemoteRepository(
            name,
            branch["name"],
            _commit_oid(branch),
            repository.get("isArchived"),
            error=failure,
            parent=parent,
            parent_branch=parent_branch,
            parent_sha=parent_sha,
            private=private,
            committed_at=target.get("committedDate") if target is not None else None,
        )
    return found


def _commit_oid(branch: ghapi.DefaultBranchRef) -> str | None:
    target = branch["target"]
    oid = target.get("oid") if target is not None else None
    return oid if oid is not None and _COMMIT_SHA.fullmatch(oid) else None


def repository_visibility(
    repositories: tuple[Repository, ...],
    *,
    offline: bool = False,
    cache_path: Path | None = None,
    now: float | None = None,
) -> dict[str, bool]:
    current_time = time.time() if now is None else now
    path = cache_path or cache_file("visibility.json")
    cache, cache_error = _read_cache(path)
    visibility: dict[str, bool] = {}
    expired: list[Repository] = []
    for repository in repositories:
        name = str(repository.id)
        cached = _cached_visibility(cache, name)
        if cached is not None and (offline or current_time - cached[1] < VISIBILITY_CACHE_TTL_SECONDS):
            visibility[name] = cached[0]
        else:
            expired.append(repository)
    if not expired:
        return visibility
    if offline:
        names = ", ".join(str(repository.id) for repository in expired)
        reason = "" if cache_error is None else f" ({cache_error})"
        raise GitHubError(f"visibility is not cached for {names}{reason}; run once without --offline")
    remotes = remote_metadata(tuple(expired))
    entries = dict(cache)
    for repository in expired:
        name = str(repository.id)
        remote = remotes[name]
        cached = _cached_visibility(cache, name)
        if remote.private is not None:
            visibility[name] = remote.private
            entries[name] = {"private": remote.private, "fetched_at": current_time}
        elif cached is not None:
            visibility[name] = cached[0]
        elif remote.error == _REPOSITORY_INACCESSIBLE:
            visibility[name] = False
        else:
            raise GitHubError(f"cannot read the visibility of {name}: {remote.error or 'GitHub did not report it'}")
    _write_cache(path, entries)
    return visibility


def _cached_visibility(entries: dict[str, dict[str, Any]], name: str) -> tuple[bool, float] | None:
    entry = entries.get(name)
    if entry is None:
        return None
    private = entry.get("private")
    fetched = entry.get("fetched_at")
    if (
        not isinstance(private, bool)
        or not isinstance(fetched, (int, float))
        or isinstance(fetched, bool)
        or not math.isfinite(fetched)
    ):
        return None
    return private, float(fetched)


def _parent_reference(value: ghapi.ParentRepository | None) -> tuple[str | None, str | None, str | None]:
    if value is None:
        return None, None, None
    parent = value["nameWithOwner"]
    branch = value["defaultBranchRef"]
    if not parent or branch is None or not branch["name"]:
        return None, None, None
    return parent, branch["name"], _commit_oid(branch)


def _collect_discover_items(path: str, owners: set[str], owner_name: str) -> list[str]:
    repositories: list[str] = []
    for page in _client().pages(path):
        for item in ghapi.parse_list(page.json(), ghapi.ListedRepository, f"repository page for {owner_name}"):
            full_name = item.get("full_name")
            login = item["owner"].get("login")
            if (
                full_name is not None
                and login is not None
                and login.casefold() in owners
                and not item["archived"]
            ):
                repositories.append(full_name)
    return repositories


def discover_owner(owner_name: str, owners: set[str]) -> list[str]:
    api = _client()
    account = ghapi.parse(api.get(f"users/{owner_name}"), ghapi.Account, f"account {owner_name}")
    endpoint = "orgs" if account["type"] == "Organization" else "users"
    repositories = _collect_discover_items(
        f"{endpoint}/{owner_name}/repos?type=all&per_page=100", owners, owner_name
    )
    if endpoint == "users":
        try:
            viewer = ghapi.parse(api.get("user"), ghapi.Account, "authenticated user")
        except GitHubError:
            return repositories
        if viewer["login"].casefold() == owner_name.casefold():
            repositories.extend(
                _collect_discover_items("user/repos?type=all&per_page=100", owners, owner_name)
            )
    return repositories


def discover(owner_names: tuple[str, ...]) -> list[str]:
    if not owner_names:
        return []
    owners = {owner.casefold() for owner in owner_names}
    if len(owner_names) == 1:
        return sorted(set(discover_owner(owner_names[0], owners)), key=str.casefold)
    repositories: list[str] = []
    with ThreadPoolExecutor(
        max_workers=min(MAX_API_WORKERS, len(owner_names)), thread_name_prefix="repomod-discover"
    ) as pool:
        futures = [pool.submit(discover_owner, owner, owners) for owner in owner_names]
        for future in as_completed(futures):
            repositories.extend(future.result())
    return sorted(set(repositories), key=str.casefold)


def _state_for_checks(checks: tuple[CheckResult, ...], complete: bool) -> CiState:
    if not complete:
        return "unknown"
    latest_statuses: dict[tuple[str, str], CheckResult] = {}
    attempts: dict[str, int] = {}
    for check in checks:
        if check.check_suite_id is not None and check.run_attempt is not None:
            identity = check.workflow_run_id or check.check_suite_id
            attempts[identity] = max(
                check.run_attempt, attempts.get(identity, 0)
            )
    independent_checks: list[CheckResult] = []
    severity = {
        "failure": 5,
        "failed": 5,
        "error": 5,
        "timed_out": 5,
        "action_required": 5,
        "startup_failure": 5,
        "queued": 4,
        "requested": 4,
        "waiting": 4,
        "pending": 4,
        "expected": 4,
        "in_progress": 4,
        "cancelled": 3,
    }
    for check in checks:
        if check.source is not None and check.source.startswith("status:"):
            if check.updated_at is None:
                independent_checks.append(check)
                continue
            key = (check.name.casefold(), check.source.casefold())
            previous = latest_statuses.get(key)
            newer = (
                previous is None
                or previous.updated_at is None
                or check.updated_at > previous.updated_at
            )
            same_time_failure = (
                previous is not None
                and check.updated_at == previous.updated_at
                and severity.get(check.state.casefold(), 0)
                > severity.get(previous.state.casefold(), 0)
            )
            if newer or same_time_failure:
                latest_statuses[key] = check
            continue
        if (
            check.check_suite_id is not None
            and check.run_attempt is not None
            and check.run_attempt
            < attempts[check.workflow_run_id or check.check_suite_id]
        ):
            continue
        independent_checks.append(check)
    current = (*latest_statuses.values(), *independent_checks)
    if not current:
        return "none"
    states = {check.state.casefold() for check in current}
    if states & {"failure", "failed", "error", "timed_out", "action_required", "startup_failure"}:
        return "failed"
    if states & {"queued", "requested", "waiting", "pending", "expected", "in_progress"}:
        return "pending"
    if "cancelled" in states:
        return "cancelled"
    if states <= {"skipped", "neutral"}:
        return "neutral" if states == {"neutral"} else "skipped"
    if states <= {"success", "passed", "neutral", "skipped"}:
        return "passed"
    if "stale" in states:
        return "stale"
    return "unknown"


def _check_result(node: ghapi.RollupContext) -> CheckResult:
    if node["__typename"] == "CheckRun":
        suite = node["checkSuite"]
        app = suite["app"] if suite is not None else None
        workflow_run = suite["workflowRun"] if suite is not None else None
        conclusion = node["conclusion"]
        return CheckResult(
            node["name"],
            (conclusion if conclusion is not None else node["status"]).casefold(),
            node["detailsUrl"],
            app["name"] if app is not None else None,
            node["completedAt"] or node["startedAt"],
            _database_id(suite),
            _database_id(workflow_run),
            workflow_run["runAttempt"] if workflow_run is not None else None,
            workflow_run["workflow"]["name"] if workflow_run is not None else None,
        )
    creator = node["creator"]
    return CheckResult(
        node["context"],
        node["state"].casefold(),
        node["targetUrl"],
        f"status:{creator['login']}" if creator is not None else "status:unknown",
        node["updatedAt"] or node["createdAt"],
    )


def _database_id(node: ghapi.RollupCheckSuite | ghapi.RollupWorkflowRun | None) -> str | None:
    identity = node["databaseId"] if node is not None else None
    return str(identity) if identity is not None else None


def _status_check_page(
    pending: dict[str, tuple[RepoId, str]],
) -> tuple[dict[str, tuple[tuple[CheckResult, ...], bool]], dict[str, str]]:
    collected: dict[str, list[CheckResult]] = {alias: [] for alias in pending}
    cursors = cast(dict[str, str | None], dict.fromkeys(pending))
    complete = dict.fromkeys(pending, False)
    errors: dict[str, str] = {}
    page = 0
    while any(
        not complete[alias] and alias not in errors for alias in pending
    ) and page < 20:
        query = _Query()
        active: set[str] = set()
        for alias, (repo_id, sha) in pending.items():
            if complete[alias] or alias in errors:
                continue
            oid = query.variable(f"{alias}_oid", "GitObjectID!", sha)
            after = query.variable(f"{alias}_after", "String", cursors[alias])
            query.repository(
                alias,
                repo_id.owner,
                repo_id.name,
                f"object(oid: {oid}) {{ ... on Commit {{ statusCheckRollup "
                f"{{ contexts(first: 100, after: {after}) {{ {ghapi.ROLLUP_CONTEXT_FIELDS} }} }} }} }}",
            )
            active.add(alias)
        if not active:
            break
        try:
            result = query.send()
        except GitHubError as error:
            errors.update({alias: str(error) for alias in active})
            break
        page_errors = {
            alias: ghapi.redact(message) for alias, message in result.errors_by_root(active).items()
        }
        errors.update(page_errors)
        for alias in active:
            if alias in page_errors:
                continue
            value = result.data.get(alias)
            try:
                repository = (
                    None
                    if value is None
                    else ghapi.parse(value, ghapi.RollupRepository, f"status checks for {pending[alias][0]}")
                )
            except GitHubError as error:
                errors[alias] = str(error)
                continue
            commit = repository["object"] if repository is not None else None
            if commit is None:
                errors[alias] = "GitHub did not return the requested commit"
                continue
            rollup = commit["statusCheckRollup"]
            if rollup is None:
                complete[alias] = True
                continue
            connection = rollup["contexts"]
            collected[alias].extend(_check_result(node) for node in connection["nodes"])
            page_info = connection["pageInfo"]
            if page_info["hasNextPage"]:
                cursor = page_info["endCursor"]
                if cursor is None or cursor == "":
                    errors[alias] = "GitHub returned an invalid check pagination cursor"
                else:
                    cursors[alias] = cursor
            else:
                complete[alias] = True
        page += 1
    for alias in pending:
        if not complete[alias] and alias not in errors:
            errors[alias] = "GitHub check pagination exceeded 2,000 results"
    return (
        {
            alias: (
                tuple(
                    sorted(
                        checks,
                        key=lambda item: (
                            item.name.casefold(),
                            item.state,
                            item.updated_at or "",
                        ),
                    )
                ),
                complete[alias],
            )
            for alias, checks in collected.items()
        },
        errors,
    )


def _status_check_pages(
    pending: dict[str, tuple[RepoId, str]],
) -> tuple[dict[str, tuple[tuple[CheckResult, ...], bool]], dict[str, str]]:
    items = tuple(pending.items())
    results: dict[str, tuple[tuple[CheckResult, ...], bool]] = {}
    errors: dict[str, str] = {}
    batches = [
        dict(items[offset : offset + GRAPHQL_BATCH_SIZE])
        for offset in range(0, len(items), GRAPHQL_BATCH_SIZE)
    ]
    if not batches:
        return results, errors
    if len(batches) == 1:
        return _status_check_page(batches[0])
    with RequestPool(
        max_workers=min(MAX_API_WORKERS, len(batches)), thread_name_prefix="repomod-ci"
    ) as pool:
        for offset in range(0, len(batches), MAX_API_WORKERS):
            futures = [
                pool.submit(_status_check_page, batch)
                for batch in batches[offset : offset + MAX_API_WORKERS]
            ]
            for future in as_completed(futures):
                checks, failures = future.result()
                results.update(checks)
                errors.update(failures)
    return results, errors


def _workflow_run_state(run: ghapi.WorkflowRun) -> CiState:
    status_value = run["status"]
    conclusion = run["conclusion"]
    if status_value is not None and status_value.casefold() != "completed":
        states: dict[str, CiState] = {
            "queued": "pending",
            "requested": "pending",
            "waiting": "pending",
            "pending": "pending",
            "in_progress": "pending",
        }
        return states.get(status_value.casefold(), "unknown")
    if conclusion is None:
        return "unknown"
    states: dict[str, CiState] = {
        "success": "passed",
        "failure": "failed",
        "timed_out": "failed",
        "action_required": "failed",
        "startup_failure": "failed",
        "cancelled": "cancelled",
        "skipped": "skipped",
        "neutral": "neutral",
        "stale": "stale",
    }
    return states.get(conclusion.casefold(), "unknown")


def _workflow_runs(
    repository: Repository, default_branch: str | None = None
) -> tuple[WorkflowStatus, ...]:
    runs = ghapi.parse(
        _client().get(f"{_repo_path(repository.id)}/actions/runs?per_page=100"),
        ghapi.WorkflowRuns,
        f"workflow runs for {repository.id}",
    )
    latest: dict[str, tuple[tuple[int, int, str, str], WorkflowStatus]] = {}
    for run in runs["workflow_runs"]:
        if default_branch is not None and run["head_branch"] != default_branch:
            continue
        name = run["name"]
        if name is None or name == "":
            continue
        path = run["path"]
        if "fork" in repository.tags and not is_fork_workflow(path or name):
            continue
        identity = str(run["workflow_id"])
        order = (run["run_number"], run["run_attempt"], run["created_at"], str(run["id"]))
        status = WorkflowStatus(name, _workflow_run_state(run), run["html_url"], path)
        previous = latest.get(identity)
        if previous is None or order > previous[0]:
            latest[identity] = (order, status)
    return tuple(
        sorted(
            (status for _, status in latest.values()),
            key=lambda workflow: workflow.name.casefold(),
        )
    )


def _latest_workflow_statuses(
    repositories: tuple[Repository, ...],
    remotes: dict[str, RemoteRepository] | None = None,
) -> tuple[dict[str, tuple[WorkflowStatus, ...]], dict[str, str]]:
    results: dict[str, tuple[WorkflowStatus, ...]] = {}
    errors: dict[str, str] = {}
    if not repositories:
        return results, errors

    def branch_of(repository: Repository) -> str | None:
        if remotes is None:
            return None
        remote = remotes.get(str(repository.id))
        return remote.default_branch if remote is not None else None

    branches = {str(repository.id): branch_of(repository) for repository in repositories}
    with RequestPool(
        max_workers=min(MAX_API_WORKERS, len(repositories)), thread_name_prefix="repomod-workflows"
    ) as pool:
        futures = {
            pool.submit(_workflow_runs, repository, branches[str(repository.id)]): str(repository.id)
            for repository in repositories
        }
        for future in as_completed(futures):
            name = futures[future]
            try:
                results[name] = future.result()
            except GitHubError as error:
                errors[name] = str(error)
    return results, errors


def _cache_path() -> Path:
    return cache_file("ci.json")


def _read_cache(path: Path) -> tuple[dict[str, dict[str, Any]], str | None]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}, None
    except (OSError, json.JSONDecodeError) as error:
        return {}, f"CI cache is unreadable: {error}"
    if not isinstance(data, dict) or data.get("version") != 1 or not isinstance(data.get("entries"), dict):
        return {}, "CI cache has an unsupported format"
    return {key: value for key, value in data["entries"].items() if isinstance(value, dict)}, None


def _write_cache(path: Path, entries: dict[str, dict[str, Any]]) -> None:
    atomic_write(path, json.dumps({"version": 1, "entries": entries}, sort_keys=True, separators=(",", ":")) + "\n")


def _cached_for(entries: dict[str, dict[str, Any]], name: str) -> tuple[str, dict[str, Any]] | None:
    prefix = f"{name}@"
    candidates = [
        (key, item)
        for key, item in entries.items()
        if key.startswith(prefix)
        and isinstance(item.get("fetched_at"), (int, float))
        and not isinstance(item.get("fetched_at"), bool)
        and math.isfinite(item["fetched_at"])
    ]
    if not candidates:
        return None
    return max(candidates, key=lambda pair: float(pair[1].get("fetched_at", 0)))


def _result_from_cache(
    repository: str,
    entry: dict[str, Any],
    now: float,
    *,
    stale: bool = False,
    error: str | None = None,
) -> CiResult:
    raw_checks = entry.get("checks", [])
    if not isinstance(raw_checks, list):
        raw_checks = []
    checks = tuple(
        CheckResult(
            item["name"],
            item["state"],
            item.get("url") if isinstance(item.get("url"), str) else None,
            item.get("source") if isinstance(item.get("source"), str) else None,
            item.get("updated_at") if isinstance(item.get("updated_at"), str) else None,
            workflow_name=(
                item.get("workflow_name") if isinstance(item.get("workflow_name"), str) else None
            ),
        )
        for item in raw_checks
        if isinstance(item, dict) and isinstance(item.get("name"), str) and isinstance(item.get("state"), str)
    )
    raw_workflows = (
        entry.get("workflows")
        if entry.get("workflow_source") == _WORKFLOW_CACHE_SOURCE
        else None
    )
    workflows: tuple[WorkflowStatus, ...] | None = None
    if isinstance(raw_workflows, list):
        workflows = tuple(
            WorkflowStatus(
                item["name"],
                item["state"],
                item.get("url"),
                item.get("path") if isinstance(item.get("path"), str) else None,
            )
            for item in raw_workflows
            if isinstance(item, dict)
            and isinstance(item.get("name"), str)
            and item.get("state") in get_args(CiState.__value__)
            and (item.get("url") is None or isinstance(item.get("url"), str))
        )
    fetched = entry.get("fetched_at")
    fetched_at = (
        fetched
        if isinstance(fetched, (int, float))
        and not isinstance(fetched, bool)
        and math.isfinite(fetched)
        else now
    )
    age = max(0, int(now - fetched_at))
    state = "stale" if stale else entry.get("state", "unknown")
    if state not in {"passed", "failed", "pending", "cancelled", "skipped", "neutral", "none", "unknown", "stale"}:
        state = "unknown"
    return CiResult(
        repository,
        entry.get("default_branch") if isinstance(entry.get("default_branch"), str) else None,
        entry.get("sha") if isinstance(entry.get("sha"), str) else None,
        state,
        checks,
        True,
        age,
        error,
        workflows,
    )


def _fork_check_allowed(check: CheckResult) -> bool:
    if check.workflow_name is not None:
        return check.workflow_name.casefold() in FORK_WORKFLOW_NAMES
    return check.source is None or check.source.casefold() != "github actions"


def ci_status(
    repositories: tuple[Repository, ...],
    remotes: dict[str, RemoteRepository] | None = None,
    *,
    offline: bool = False,
    refresh: bool = False,
    cache_path: Path | None = None,
    now: float | None = None,
) -> dict[str, CiResult]:
    current_time = time.time() if now is None else now
    path = cache_path or _cache_path()
    cache, cache_error = _read_cache(path)
    if offline:
        results: dict[str, CiResult] = {}
        for repo in repositories:
            name = str(repo.id)
            cached = None if refresh else _cached_for(cache, name)
            if (
                cached is not None
                and "fork" in repo.tags
                and cached[1].get("fork_check_source") != _FORK_CHECK_CACHE_SOURCE
            ):
                cached = None
            if cached:
                results[name] = _result_from_cache(name, cached[1], current_time)
            else:
                results[name] = CiResult(name, None, None, "unknown", (), error=cache_error or "no cached CI result")
        _filter_fork_workflows(repositories, results)
        return results

    remote_values = remote_metadata(repositories) if remotes is None else remotes
    results = {}
    query: list[Repository] = []
    selected: dict[str, tuple[Repository, RemoteRepository, dict[str, Any] | None]] = {}
    for repo in repositories:
        name = str(repo.id)
        remote = remote_values.get(name)
        cached_pair = _cached_for(cache, name)
        cached = cached_pair[1] if cached_pair else None
        if (
            cached is not None
            and "fork" in repo.tags
            and cached.get("fork_check_source") != _FORK_CHECK_CACHE_SOURCE
        ):
            cached = None
        if (
            remote is None
            or remote.error is not None
            or remote.default_branch is None
            or remote.sha is None
            or _COMMIT_SHA.fullmatch(remote.sha) is None
        ):
            remote_error = (
                remote.error
                if remote is not None and remote.error is not None
                else "current remote default branch or HEAD is unavailable"
            )
            if cached is not None:
                results[name] = _result_from_cache(
                    name, cached, current_time, stale=True, error=remote_error
                )
            else:
                results[name] = CiResult(name, None, None, "unknown", (), error=remote_error)
            continue
        if (
            cached is not None
            and not refresh
            and cached.get("workflow_source") == _WORKFLOW_CACHE_SOURCE
            and cached.get("sha") == remote.sha
            and isinstance(cached.get("fetched_at"), (int, float))
            and not isinstance(cached.get("fetched_at"), bool)
            and math.isfinite(cached["fetched_at"])
            and current_time - cached["fetched_at"] < CACHE_TTL_SECONDS
        ):
            results[name] = _result_from_cache(name, cached, current_time)
            continue
        query.append(repo)
        selected[name] = (repo, remote, cached)

    pending = {
        f"r{index}": (repo.id, remote.sha or "")
        for index, repo in enumerate(query)
        if (remote := remote_values.get(str(repo.id))) is not None and remote.sha is not None
    }
    if pending:
        with RequestPool(max_workers=4, thread_name_prefix="repomod-status-api") as pool:
            checks_future = pool.submit(_status_check_pages, pending)
            workflows_future = pool.submit(_latest_workflow_statuses, tuple(query), remote_values)
            try:
                pages, errors = checks_future.result()
            except GitHubError as error:
                pages = {}
                errors = {alias: str(error) for alias in pending}
            workflow_values, workflow_errors = workflows_future.result()
        fetched: dict[str, dict[str, Any]] = {}
        for index, repo in enumerate(query):
            alias = f"r{index}"
            name = str(repo.id)
            _, remote, old_cache = selected[name]
            page_data = pages.get(alias)
            error = errors.get(alias)
            workflow_error = workflow_errors.get(name)
            latest_workflows = workflow_values.get(name)
            combined_error = "; ".join(
                message
                for message in (
                    error or ("check rollup unavailable" if page_data is None else None),
                    workflow_error,
                )
                if message is not None
            ) or None
            if page_data is None or error is not None:
                if old_cache is not None:
                    cached_result = _result_from_cache(
                        name, old_cache, current_time, stale=True, error=combined_error
                    )
                    results[name] = replace(
                        cached_result,
                        workflows=(
                            latest_workflows
                            if latest_workflows is not None
                            else cached_result.workflows
                        ),
                    )
                else:
                    results[name] = CiResult(
                        name,
                        remote.default_branch,
                        remote.sha,
                        "unknown",
                        (),
                        error=combined_error,
                        workflows=latest_workflows,
                    )
                continue
            checks, complete = page_data
            if "fork" in repo.tags:
                checks = tuple(check for check in checks if _fork_check_allowed(check))
            state = _state_for_checks(checks, complete)
            state_error = "check rollup was incomplete" if state == "unknown" else None
            result_error = "; ".join(
                message for message in (state_error, workflow_error) if message is not None
            ) or None
            result = CiResult(
                name,
                remote.default_branch,
                remote.sha,
                state,
                checks,
                False,
                0,
                result_error,
                latest_workflows,
            )
            results[name] = result
            cache_entry: dict[str, Any] = {
                "default_branch": remote.default_branch,
                "sha": remote.sha,
                "state": state,
                "checks": [
                    {
                        "name": check.name,
                        "state": check.state,
                        "url": check.url,
                        "source": check.source,
                        "updated_at": check.updated_at,
                        "workflow_name": check.workflow_name,
                    }
                    for check in checks
                ],
                "fetched_at": current_time,
            }
            if latest_workflows is not None:
                cache_entry.update(
                    {
                        "workflow_source": _WORKFLOW_CACHE_SOURCE,
                        "workflows": (
                            [
                                {
                                    "name": workflow.name,
                                    "state": workflow.state,
                                    "url": workflow.url,
                                    "path": workflow.path,
                                }
                                for workflow in latest_workflows
                            ]
                        ),
                    }
                )
            if "fork" in repo.tags:
                cache_entry["fork_check_source"] = _FORK_CHECK_CACHE_SOURCE
            fetched[f"{name}@{remote.sha}"] = cache_entry
        if fetched:
            cache.update(fetched)
            _write_cache(path, cache)
    _filter_fork_workflows(repositories, results)
    return results


UPSTREAM_CACHE_TTL_SECONDS = 3600
_UPSTREAM_STATES = ("identical", "ahead", "behind", "diverged", "unknown")


@dataclass(frozen=True, slots=True)
class UpstreamStatus:
    repository: str
    parent: str | None
    parent_branch: str | None
    parent_sha: str | None
    fork_sha: str | None
    behind_by: int | None
    ahead_by: int | None
    state: str
    cached: bool = False
    age_seconds: int | None = None
    error: str | None = None


def _upstream_cache_path() -> Path:
    return cache_file("upstream.json")


def _upstream_from_cache(
    repository: str, entry: dict[str, Any], now: float
) -> UpstreamStatus | None:
    parent = entry.get("parent")
    behind = entry.get("behind_by")
    ahead = entry.get("ahead_by")
    state = entry.get("state")
    fetched = entry.get("fetched_at")
    if not isinstance(parent, str) or not parent:
        return None
    if not isinstance(behind, int) or isinstance(behind, bool):
        return None
    if not isinstance(ahead, int) or isinstance(ahead, bool):
        return None
    if state not in _UPSTREAM_STATES:
        return None
    if (
        not isinstance(fetched, (int, float))
        or isinstance(fetched, bool)
        or not math.isfinite(fetched)
    ):
        return None
    parent_branch = entry.get("parent_branch")
    parent_sha = entry.get("parent_sha")
    fork_sha = entry.get("fork_sha")
    return UpstreamStatus(
        repository,
        parent,
        parent_branch if isinstance(parent_branch, str) else None,
        parent_sha if isinstance(parent_sha, str) else None,
        fork_sha if isinstance(fork_sha, str) else None,
        behind,
        ahead,
        state,
        True,
        max(0, int(now - fetched)),
    )


def _upstream_entry_fresh(entry: dict[str, Any], fork_sha: str, parent_sha: str, now: float) -> bool:
    fetched = entry.get("fetched_at")
    if not isinstance(fetched, (int, float)) or isinstance(fetched, bool):
        return False
    if not math.isfinite(fetched):
        return False
    fork_match = entry.get("fork_sha")
    parent_match = entry.get("parent_sha")
    return (
        now - fetched < UPSTREAM_CACHE_TTL_SECONDS
        and isinstance(fork_match, str)
        and isinstance(parent_match, str)
        and fork_match == fork_sha
        and parent_match == parent_sha
    )


def _compare_fork_with_upstream(
    parent: str, parent_branch: str, fork_owner: str, fork_branch: str
) -> tuple[str, int, int]:
    base = quote(parent_branch, safe="")
    head = f"{quote(fork_owner, safe='')}:{quote(fork_branch, safe='')}"
    comparison = ghapi.parse(
        _client().get(f"{ghapi.repo_path(parent)}/compare/{base}...{head}"),
        ghapi.Comparison,
        f"comparison for {parent}",
    )
    return comparison["status"], comparison["ahead_by"], comparison["behind_by"]


def _compare_many(
    pending: dict[str, tuple[str, str, str, str]],
) -> tuple[dict[str, tuple[str, int, int]], dict[str, str]]:
    results: dict[str, tuple[str, int, int]] = {}
    errors: dict[str, str] = {}
    if not pending:
        return results, errors
    with RequestPool(
        max_workers=min(MAX_API_WORKERS, len(pending)), thread_name_prefix="repomod-upstream"
    ) as pool:
        futures = {
            pool.submit(_compare_fork_with_upstream, *spec): name
            for name, spec in pending.items()
        }
        for future in as_completed(futures):
            name = futures[future]
            try:
                results[name] = future.result()
            except GitHubError as error:
                errors[name] = str(error)
    return results, errors


def upstream_status(
    repositories: tuple[Repository, ...],
    remotes: dict[str, RemoteRepository] | None = None,
    *,
    offline: bool = False,
    refresh: bool = False,
    cache_path: Path | None = None,
    now: float | None = None,
) -> dict[str, UpstreamStatus]:
    current_time = time.time() if now is None else now
    path = cache_path or _upstream_cache_path()
    cache, _ = _read_cache(path)
    remote_values = remote_metadata(repositories) if remotes is None and not offline else (remotes or {})
    found: dict[str, UpstreamStatus] = {}
    pending: dict[str, tuple[str, str, str, str]] = {}
    contexts: dict[str, tuple[str, str, str, str]] = {}
    for repository in repositories:
        name = str(repository.id)
        remote = remote_values.get(name)
        candidates = _cached_for(cache, name)
        entry = candidates[1] if candidates is not None else None
        if offline:
            if isinstance(entry, dict):
                status = _upstream_from_cache(name, entry, current_time)
                if status is not None:
                    found[name] = status
            continue
        if remote is None or remote.error is not None:
            continue
        if (
            remote.parent is None
            or remote.parent_branch is None
            or remote.default_branch is None
            or remote.sha is None
        ):
            continue
        parent_sha = remote.parent_sha
        if (
            not refresh
            and isinstance(entry, dict)
            and parent_sha is not None
            and _upstream_entry_fresh(entry, remote.sha, parent_sha, current_time)
        ):
            status = _upstream_from_cache(name, entry, current_time)
            if status is not None:
                found[name] = status
                continue
        pending[name] = (remote.parent, remote.parent_branch, repository.id.owner, remote.default_branch)
        contexts[name] = (remote.parent, remote.parent_branch, remote.parent_sha or "", remote.sha)
    if pending:
        try:
            comparisons, errors = _compare_many(pending)
        except GitHubError as error:
            comparisons, errors = {}, {name: str(error) for name in pending}
        fetched: dict[str, dict[str, Any]] = {}
        for name in pending:
            parent, parent_branch, parent_sha, fork_sha = contexts[name]
            if name in errors:
                found[name] = UpstreamStatus(
                    name, parent, parent_branch, parent_sha or None, fork_sha,
                    None, None, "unknown", error=errors[name],
                )
                continue
            state, ahead, behind = comparisons[name]
            found[name] = UpstreamStatus(
                name, parent, parent_branch, parent_sha or None, fork_sha,
                behind, ahead, state,
            )
            fetched[f"{name}@{fork_sha}"] = {
                "parent": parent,
                "parent_branch": parent_branch,
                "parent_sha": parent_sha,
                "fork_sha": fork_sha,
                "behind_by": behind,
                "ahead_by": ahead,
                "state": state,
                "fetched_at": current_time,
            }
        if fetched:
            cache.update(fetched)
            _write_cache(path, cache)
    return found


RELEASE_CACHE_TTL_SECONDS = 3600
RELEASE_STALE_COMMITS = 10
_RELEASE_STATES = ("up-to-date", "behind", "diverged", "no-releases", "unknown")


@dataclass(frozen=True, slots=True)
class ReleaseStatus:
    repository: str
    tag: str | None
    release_sha: str | None
    url: str | None
    published_at: str | None
    head_sha: str | None
    commits_since: int | None
    state: str
    cached: bool = False
    age_seconds: int | None = None
    error: str | None = None
    prerelease: bool = False


def _release_cache_path() -> Path:
    return cache_file("releases-v2.json")


def _release_from_cache(
    repository: str, entry: dict[str, Any], now: float
) -> ReleaseStatus | None:
    state = entry.get("state")
    fetched = entry.get("fetched_at")
    if state not in _RELEASE_STATES:
        return None
    if (
        not isinstance(fetched, (int, float))
        or isinstance(fetched, bool)
        or not math.isfinite(fetched)
    ):
        return None
    commits_since = entry.get("commits_since")
    if commits_since is not None and (
        not isinstance(commits_since, int) or isinstance(commits_since, bool)
    ):
        return None
    tag = entry.get("tag")
    release_sha = entry.get("release_sha")
    url = entry.get("url")
    published_at = entry.get("published_at")
    head_sha = entry.get("head_sha")
    prerelease = entry.get("prerelease")
    return ReleaseStatus(
        repository,
        tag if isinstance(tag, str) else None,
        release_sha if isinstance(release_sha, str) else None,
        url if isinstance(url, str) else None,
        published_at if isinstance(published_at, str) else None,
        head_sha if isinstance(head_sha, str) else None,
        commits_since,
        state,
        True,
        max(0, int(now - fetched)),
        entry.get("error") if isinstance(entry.get("error"), str) else None,
        prerelease is True,
    )


def _release_entry_fresh(entry: dict[str, Any], head_sha: str, now: float) -> bool:
    fetched = entry.get("fetched_at")
    if not isinstance(fetched, (int, float)) or isinstance(fetched, bool):
        return False
    if not math.isfinite(fetched):
        return False
    cached_head = entry.get("head_sha")
    return (
        now - fetched < RELEASE_CACHE_TTL_SECONDS
        and isinstance(cached_head, str)
        and cached_head == head_sha
    )


_VERSION_TAG = re.compile(r"v?\d+\.\d+\.\d+")


def _latest_release(repository: Repository) -> ghapi.Release | None:
    releases = ghapi.parse_list(
        _client().get(f"{_repo_path(repository.id)}/releases?per_page=20"),
        ghapi.Release,
        f"releases for {repository.id}",
    )
    for item in releases:
        if item["draft"]:
            continue
        if not item["tag_name"]:
            raise GitHubError(f"GitHub returned invalid release data for {repository.id}")
        return item
    return None


def _latest_version_tag(repository: Repository) -> str | None:
    tags = ghapi.parse_list(
        _client().get(f"{_repo_path(repository.id)}/tags?per_page=30"), ghapi.Tag, f"tags for {repository.id}"
    )
    for item in tags:
        name = item["name"]
        if name and _VERSION_TAG.search(name) is not None:
            return name
    return None


def _release_commit_sha(repository: Repository, tag: str, target: str | None) -> str | None:
    if target is not None and _COMMIT_SHA.fullmatch(target) is not None:
        return target
    try:
        commit = ghapi.parse(
            _client().get(f"{_repo_path(repository.id)}/commits/{quote(tag, safe='')}"),
            ghapi.Commit,
            f"commit {tag}",
        )
    except GitHubError:
        return None
    sha = commit["sha"]
    return sha if _COMMIT_SHA.fullmatch(sha) is not None else None


def _compare_release_with_head(
    owner: str, name: str, release_ref: str, head_sha: str
) -> tuple[str, int, int]:
    base = quote(release_ref, safe="")
    head = quote(head_sha, safe="")
    comparison = ghapi.parse(
        _client().get(f"{ghapi.repo_path(f'{owner}/{name}')}/compare/{base}...{head}"),
        ghapi.Comparison,
        f"comparison for {owner}/{name}",
    )
    ahead = comparison["ahead_by"]
    behind = comparison["behind_by"]
    if ahead == 0 and behind == 0:
        state = "up-to-date"
    elif behind == 0:
        state = "behind"
    else:
        state = "diverged"
    return state, ahead, behind


def _release_status_for(
    repository: Repository, remote: RemoteRepository, current_time: float
) -> tuple[ReleaseStatus, dict[str, Any] | None]:
    name = str(repository.id)
    head_sha = remote.sha
    assert head_sha is not None
    release = _latest_release(repository)
    tag_fallback = _latest_version_tag(repository) if release is None else None
    if release is None and tag_fallback is None:
        status = ReleaseStatus(name, None, None, None, None, head_sha, None, "no-releases")
        entry: dict[str, Any] = {
            "tag": None,
            "release_sha": None,
            "url": None,
            "published_at": None,
            "head_sha": head_sha,
            "commits_since": None,
            "state": "no-releases",
            "fetched_at": current_time,
            "prerelease": False,
        }
        return status, entry
    url: str | None
    published_at: str | None
    if release is not None:
        tag = release["tag_name"]
        release_sha = _release_commit_sha(repository, tag, release["target_commitish"])
        url = release["html_url"]
        published_at = release["published_at"]
        prerelease = release["prerelease"]
    else:
        assert tag_fallback is not None
        tag = tag_fallback
        release_sha = _release_commit_sha(repository, tag, None)
        url = None
        published_at = None
        prerelease = False
    compare_ref = release_sha if release_sha is not None else tag
    state, ahead, _behind = _compare_release_with_head(
        repository.id.owner, repository.id.name, compare_ref, head_sha
    )
    status = ReleaseStatus(
        name,
        tag,
        release_sha,
        url,
        published_at,
        head_sha,
        ahead,
        state,
        prerelease=prerelease,
    )
    entry = {
        "tag": tag,
        "release_sha": release_sha,
        "url": url,
        "published_at": published_at,
        "head_sha": head_sha,
        "commits_since": ahead,
        "state": state,
        "fetched_at": current_time,
        "prerelease": prerelease,
    }
    return status, entry


def release_status(
    repositories: tuple[Repository, ...],
    remotes: dict[str, RemoteRepository] | None = None,
    *,
    offline: bool = False,
    refresh: bool = False,
    cache_path: Path | None = None,
    now: float | None = None,
) -> dict[str, ReleaseStatus]:
    current_time = time.time() if now is None else now
    path = cache_path or _release_cache_path()
    cache, _ = _read_cache(path)
    remote_values = remote_metadata(repositories) if remotes is None and not offline else (remotes or {})
    found: dict[str, ReleaseStatus] = {}
    pending: list[tuple[Repository, RemoteRepository]] = []
    for repository in repositories:
        name = str(repository.id)
        remote = remote_values.get(name)
        candidates = _cached_for(cache, name)
        entry = candidates[1] if candidates is not None else None
        if offline:
            if isinstance(entry, dict):
                status = _release_from_cache(name, entry, current_time)
                if status is not None:
                    found[name] = status
                    continue
            found[name] = ReleaseStatus(
                name, None, None, None, None, None, None, "unknown", error="no cached release result"
            )
            continue
        if (
            remote is None
            or remote.error is not None
            or remote.default_branch is None
            or remote.sha is None
            or _COMMIT_SHA.fullmatch(remote.sha) is None
        ):
            if isinstance(entry, dict):
                cached_status = _release_from_cache(name, entry, current_time)
                if cached_status is not None:
                    found[name] = replace(
                        cached_status,
                        error=(
                            remote.error
                            if remote is not None and remote.error is not None
                            else "current remote default branch or HEAD is unavailable"
                        ),
                    )
                    continue
            found[name] = ReleaseStatus(
                name,
                None,
                None,
                None,
                None,
                remote.sha if remote is not None else None,
                None,
                "unknown",
                error=(
                    remote.error
                    if remote is not None and remote.error is not None
                    else "current remote default branch or HEAD is unavailable"
                ),
            )
            continue
        if not refresh and isinstance(entry, dict) and _release_entry_fresh(
            entry, remote.sha, current_time
        ):
            status = _release_from_cache(name, entry, current_time)
            if status is not None:
                found[name] = status
                continue
        pending.append((repository, remote))
    if pending:
        fetched: dict[str, dict[str, Any]] = {}
        with RequestPool(
            max_workers=min(MAX_API_WORKERS, len(pending)), thread_name_prefix="repomod-release"
        ) as pool:
            futures = {
                pool.submit(_release_status_for, repository, remote, current_time): str(repository.id)
                for repository, remote in pending
            }
            for future in as_completed(futures):
                name = futures[future]
                try:
                    status, entry = future.result()
                    found[name] = status
                    if entry is not None:
                        fetched[f"{name}@{status.head_sha}"] = entry
                except GitHubError as error:
                    repository, remote = next(item for item in pending if str(item[0].id) == name)
                    found[name] = ReleaseStatus(
                        name, None, None, None, None, remote.sha, None, "unknown", error=str(error)
                    )
        if fetched:
            cache.update(fetched)
            _write_cache(path, cache)
    return found


def _filter_fork_workflows(
    repositories: tuple[Repository, ...], results: dict[str, CiResult]
) -> None:
    for repository in repositories:
        if "fork" not in repository.tags:
            continue
        name = str(repository.id)
        result = results.get(name)
        if result is None or result.workflows is None:
            continue
        workflows = tuple(
            workflow
            for workflow in result.workflows
            if is_fork_workflow(workflow.path or workflow.name)
        )
        checks = tuple(check for check in result.checks if _fork_check_allowed(check))
        results[name] = replace(result, checks=checks, workflows=workflows)


def _topics_get(repo: RepoId) -> tuple[str, ...]:
    topics = ghapi.parse(_client().get(f"{_repo_path(repo)}/topics"), ghapi.Topics, f"topics for {repo}")
    return tuple(sorted(set(topics["names"]), key=str.casefold))


def topics_diff(repo: Repository) -> tuple[tuple[str, ...], tuple[str, ...]]:
    actual = set(_topics_get(repo.id))
    desired = set(repo.tags)
    return tuple(sorted(desired - actual)), tuple(sorted(actual - desired))


def topics_apply(repo: Repository) -> tuple[bool, tuple[str, ...], tuple[str, ...]]:
    additions, removals = topics_diff(repo)
    if not additions and not removals:
        return False, additions, removals
    _client().call("PUT", f"{_repo_path(repo.id)}/topics", {"names": list(repo.tags)})
    return True, additions, removals


type TopicResult = tuple[str, bool, tuple[str, ...], tuple[str, ...], str | None]


def _topics_query(repositories: tuple[Repository, ...]) -> tuple[_Query, dict[str, Repository]]:
    aliases: dict[str, Repository] = {}
    query = _Query()
    for index, repository in enumerate(repositories):
        alias = f"r{index}"
        aliases[alias] = repository
        query.repository(
            alias, repository.id.owner, repository.id.name, "repositoryTopics(first: 20) { nodes { topic { name } } }"
        )
    return query, aliases


def _topics_diff_batch(repositories: tuple[Repository, ...]) -> list[TopicResult]:
    query, aliases = _topics_query(repositories)

    def failed(message: str) -> list[TopicResult]:
        return [(str(repository.id), False, (), (), message) for repository in repositories]

    try:
        result = query.send()
    except GitHubError as error:
        return failed(str(error))
    alias_errors, global_errors = _graphql_errors(result, aliases)
    if global_errors:
        return failed("; ".join(dict.fromkeys(global_errors)))

    results: list[TopicResult] = []
    for alias, repository in aliases.items():
        if alias in alias_errors:
            results.append(
                (str(repository.id), False, (), (), "; ".join(dict.fromkeys(alias_errors[alias])))
            )
            continue
        value = result.data.get(alias)
        if value is None:
            results.append(
                (str(repository.id), False, (), (), "repository not found or not accessible")
            )
            continue
        try:
            topics = ghapi.parse(value, ghapi.TopicsRepository, f"topics for {repository.id}")
        except GitHubError:
            results.append((str(repository.id), False, (), (), "GitHub returned invalid topics"))
            continue
        actual = {node["topic"]["name"] for node in topics["repositoryTopics"]["nodes"]}
        desired = set(repository.tags)
        additions = tuple(sorted(desired - actual, key=str.casefold))
        removals = tuple(sorted(actual - desired, key=str.casefold))
        results.append((str(repository.id), False, additions, removals, None))
    return results


def _topics_diff_many(repositories: tuple[Repository, ...], jobs: int) -> list[TopicResult]:
    batches = _batches(repositories)
    if not batches:
        return []
    output: list[TopicResult] = []
    with ThreadPoolExecutor(
        max_workers=min(jobs, 16, len(batches)), thread_name_prefix="repomod-topics"
    ) as pool:
        futures = [pool.submit(_topics_diff_batch, batch) for batch in batches]
        for future in as_completed(futures):
            output.extend(future.result())
    return sorted(output, key=lambda item: item[0].casefold())


def topics_many(
    repositories: tuple[Repository, ...], *, apply: bool, jobs: int = 4
) -> list[TopicResult]:
    if jobs < 1:
        raise ValueError("jobs must be at least one")
    if not apply:
        return _topics_diff_many(repositories, jobs)

    def one(repo: Repository) -> TopicResult:
        try:
            changed, additions, removals = topics_apply(repo)
            return str(repo.id), changed, additions, removals, None
        except GitHubError as error:
            return str(repo.id), False, (), (), str(error)

    if not repositories:
        return []
    output: list[TopicResult] = []
    with ThreadPoolExecutor(max_workers=min(jobs, 16, len(repositories)), thread_name_prefix="repomod-topics") as pool:
        futures = [pool.submit(one, repo) for repo in repositories]
        output = [future.result() for future in as_completed(futures)]
    return sorted(output, key=lambda item: item[0].casefold())


type ProtectionResult = tuple[str, bool, int, tuple[str, ...], str | None]

_PROTECTION_UNAVAILABLE = (
    "branch not protected",
    "protection has been disabled",
    "upgrade to github pro",
)


class _ProtectionUnavailableError(Exception):
    pass


def _protection_get(api: ghapi.Client, path: str) -> object | None:
    response = api.request("GET", path)
    if response.status == 404:
        return None
    if response.ok:
        return response.json()
    message = response.message().casefold()
    if any(marker in message for marker in _PROTECTION_UNAVAILABLE):
        raise _ProtectionUnavailableError
    raise ghapi.status_error("GET", path, response)


def _required_actions_contexts(api: ghapi.Client, endpoint: str) -> tuple[str, ...]:
    value = _protection_get(api, f"{endpoint}/required_status_checks")
    if value is None:
        return ()
    try:
        checks = ghapi.parse(value, ghapi.ProtectionStatusChecks, "status check protection")["checks"]
    except GitHubError as error:
        raise GitHubError("GitHub returned invalid status check protection") from error
    if any(not check["context"] for check in checks):
        raise GitHubError("GitHub returned invalid status check protection")
    return tuple(
        check["context"] for check in checks if check["app_id"] in (ghapi.GITHUB_ACTIONS_APP_ID, ghapi.ANY_APP_ID)
    )


def _protection_reviews_one(repository: Repository) -> ProtectionResult:
    name = str(repository.id)
    unprotected: ProtectionResult = (name, False, 0, (), None)
    api = _client()
    try:
        branch = ghapi.repository(api, name)["default_branch"]
        if not branch:
            raise GitHubError("GitHub returned invalid repository metadata")
        endpoint = f"{ghapi.repo_path(name)}/branches/{quote(branch, safe='')}/protection"
        reviews = _protection_get(api, f"{endpoint}/required_pull_request_reviews")
        if reviews is None:
            return unprotected
        contexts = _required_actions_contexts(api, endpoint)
    except _ProtectionUnavailableError:
        return unprotected
    except GitHubError as error:
        return unprotected if error.status == 404 else (name, False, 0, (), str(error))
    try:
        protection = ghapi.parse(reviews, ghapi.ReviewProtection, "review protection")
    except GitHubError:
        return name, False, 0, (), "GitHub returned invalid review protection"
    count = protection["required_approving_review_count"]
    if count < 0:
        return name, False, 0, (), "GitHub returned invalid review protection"
    return name, True, count, contexts, None


def protection_many(
    repositories: tuple[Repository, ...], jobs: int = 4
) -> list[ProtectionResult]:
    if jobs < 1:
        raise ValueError("jobs must be at least one")
    if not repositories:
        return []
    with ThreadPoolExecutor(
        max_workers=min(jobs, 16, len(repositories)), thread_name_prefix="repomod-protection"
    ) as pool:
        futures = [pool.submit(_protection_reviews_one, repository) for repository in repositories]
        output = [future.result() for future in as_completed(futures)]
    return sorted(output, key=lambda item: item[0].casefold())


def _open_pull_requests_batch(
    batch: tuple[Repository, ...],
) -> dict[str, tuple[list[OpenPullRequest], str | None]]:
    aliases = {f"r{index}": str(repository.id) for index, repository in enumerate(batch)}
    by_alias = {f"r{index}": repository for index, repository in enumerate(batch)}
    query = _Query()
    for alias, repository in by_alias.items():
        query.repository(
            alias,
            repository.id.owner,
            repository.id.name,
            "pullRequests(states: OPEN, first: 20, orderBy: {field: CREATED_AT, direction: ASC}) "
            "{ pageInfo { hasNextPage endCursor } nodes { number url mergeable mergeStateStatus title isDraft } }",
        )
    try:
        result = query.send()
    except GitHubError as error:
        return {str(repository.id): ([], str(error)) for repository in batch }
    found: dict[str, tuple[list[OpenPullRequest], str | None]] = {}
    alias_errors, global_errors = _graphql_errors(result, aliases)
    for alias, repository in by_alias.items():
        name = str(repository.id)
        errors = [*global_errors, *alias_errors.get(alias, [])]
        try:
            value = ghapi.parse(result.data.get(alias), ghapi.OpenPullRequestsRepository, f"pull requests for {name}")
        except GitHubError:
            found[name] = ([], "; ".join([*errors, "GitHub returned invalid pull request data"]))
            continue
        page = value["pullRequests"].get("pageInfo")
        if page is not None and page["hasNextPage"]:
            errors.append("open pull request coverage is partial (first 20)")
        elif page is None and _REQUEST_CLIENT.get() is not None:
            errors.append("open pull request pagination is unverified")
        found[name] = (
            [
                OpenPullRequest(
                    node["number"],
                    node["url"],
                    node["mergeable"] if node["mergeable"] in {"MERGEABLE", "CONFLICTING"} else "UNKNOWN",
                    node["mergeStateStatus"] or "UNKNOWN",
                    node["title"],
                    node["isDraft"],
                )
                for node in value["pullRequests"]["nodes"]
            ],
            "; ".join(dict.fromkeys(errors)) or None,
        )
    return found


def open_pull_requests(
    repositories: tuple[Repository, ...],
) -> dict[str, tuple[list[OpenPullRequest], str | None]]:
    found: dict[str, tuple[list[OpenPullRequest], str | None]] = {}
    batches = _batches(repositories)
    if not batches:
        return found
    if len(batches) == 1:
        return _open_pull_requests_batch(batches[0])
    with RequestPool(
        max_workers=min(MAX_API_WORKERS, len(batches)), thread_name_prefix="repomod-github"
    ) as pool:
        futures = [pool.submit(_open_pull_requests_batch, batch) for batch in batches]
        for future in as_completed(futures):
            found.update(future.result())
    return found


def _repomod_pull_requests_one(
    repository: Repository,
) -> tuple[list[RepomodPullRequest], str | None]:
    name = str(repository.id)
    pulls: list[ghapi.PullRequest] = []
    try:
        for page in _client().pages(f"{_repo_path(repository.id)}/pulls?state=open&per_page=100"):
            value = page.json()
            if not isinstance(value, list):
                return [], "GitHub returned an invalid pull request page"
            pulls.extend(ghapi.parse_list(value, ghapi.PullRequest, "pull request page"))
    except GitHubError as error:
        return [], str(error)
    requests: list[RepomodPullRequest] = []
    for item in pulls:
        head = item["head"]
        if _FIX_BRANCH.fullmatch(head["ref"]) is None:
            continue
        if head["repo"] is None or head["repo"]["full_name"].casefold() != name.casefold():
            continue
        if item["number"] < 1 or _COMMIT_SHA.fullmatch(head["sha"]) is None:
            return [], "GitHub returned an invalid repomod pull request"
        requests.append(
            RepomodPullRequest(
                item["number"],
                item["html_url"],
                head["ref"],
                head["sha"].lower(),
                item.get("draft", False),
                head["repo"].get("archived", False),
            )
        )
    return sorted(requests, key=lambda request: request.number), None


def repomod_pull_requests(
    repositories: tuple[Repository, ...],
    jobs: int = 4,
    *,
    on_complete: Callable[[int, int], None] | None = None,
) -> dict[str, tuple[list[RepomodPullRequest], str | None]]:
    if jobs < 1:
        raise ValueError("jobs must be at least one")
    found: dict[str, tuple[list[RepomodPullRequest], str | None]] = {}
    if not repositories:
        return found
    with ThreadPoolExecutor(
        max_workers=min(jobs, MAX_API_WORKERS, len(repositories)),
        thread_name_prefix="repomod-merge-list",
    ) as pool:
        futures = {
            pool.submit(_repomod_pull_requests_one, repository): repository
            for repository in repositories
        }
        for completed, future in enumerate(as_completed(futures), start=1):
            repository = futures[future]
            found[str(repository.id)] = future.result()
            if on_complete is not None:
                on_complete(completed, len(repositories))
    return found


def merge_repomod_pull_request(repository: RepoId, number: int, head_sha: str) -> str:
    if number < 1:
        raise GitHubError("pull request number is invalid")
    if _COMMIT_SHA.fullmatch(head_sha) is None:
        raise GitHubError("pull request head SHA is invalid")
    response = _client().call(
        "PUT",
        f"{_repo_path(repository)}/pulls/{number}/merge",
        {"merge_method": "rebase", "sha": head_sha},
    )
    merge = ghapi.parse(response.json(), ghapi.PullRequestMerge, "pull request merge")
    if not merge["merged"]:
        raise GitHubError("GitHub did not confirm the merge")
    sha = merge.get("sha")
    if sha is None or _COMMIT_SHA.fullmatch(sha) is None:
        raise GitHubError("GitHub merged the pull request without a commit SHA")
    return sha


def _graphql_batch_data(result: ghapi.GraphQLResult, aliases: dict[str, str]) -> dict[str, object]:
    alias_errors, global_errors = _graphql_errors(result, aliases)
    if global_errors:
        raise GitHubError("; ".join(dict.fromkeys(global_errors)))
    if alias_errors:
        raise GitHubError(
            "; ".join(
                f"{aliases[alias]}: {'; '.join(dict.fromkeys(messages))}"
                for alias, messages in alias_errors.items()
            )
        )
    return result.data


def _action_repository_parts(repository: str) -> tuple[str, str]:
    owner, separator, name = repository.partition("/")
    if not owner or not separator or not name or "/" in name:
        raise GitHubError(f"invalid GitHub Action repository {repository}")
    return owner, name


def _action_tags_batch(repositories: tuple[str, ...], prefix: str) -> dict[str, tuple[str, ...]]:
    aliases = {f"a{index}": repository for index, repository in enumerate(repositories)}
    cursors = cast(dict[str, str | None], dict.fromkeys(aliases))
    seen_cursors: dict[str, set[str]] = {alias: set() for alias in aliases}
    complete = dict.fromkeys(aliases, False)
    tags: dict[str, list[str]] = {alias: [] for alias in aliases}
    while any(not complete[alias] for alias in aliases):
        query = _Query()
        for alias, repository in aliases.items():
            if complete[alias]:
                continue
            owner, name = _action_repository_parts(repository)
            after = query.variable(f"{alias}_after", "String", cursors[alias])
            query.repository(
                alias,
                owner,
                name,
                f'refs(first: {ACTION_TAG_PAGE_SIZE}, refPrefix: "refs/tags/", after: {after}) '
                "{ nodes { name } pageInfo { hasNextPage endCursor } }",
            )
        data = _graphql_batch_data(query.send(), aliases)
        for alias, repository in aliases.items():
            if complete[alias]:
                continue
            refs = ghapi.parse(data.get(alias), ghapi.RefsRepository, f"tag refs for {repository}")["refs"]
            tags[alias].extend(node["name"] for node in refs["nodes"])
            if not refs["pageInfo"]["hasNextPage"]:
                complete[alias] = True
                continue
            cursor = refs["pageInfo"]["endCursor"]
            if cursor is None or cursor == "" or cursor in seen_cursors[alias]:
                raise GitHubError(f"GitHub returned an invalid tag pagination cursor for {repository}")
            seen_cursors[alias].add(cursor)
            cursors[alias] = cursor
    return {
        repository: tuple(tag for tag in tags[alias] if tag.startswith(prefix))
        for alias, repository in aliases.items()
    }


def action_tags_many(repositories: tuple[str, ...], prefix: str) -> dict[str, tuple[str, ...]]:
    batches = [
        repositories[offset : offset + GRAPHQL_BATCH_SIZE]
        for offset in range(0, len(repositories), GRAPHQL_BATCH_SIZE)
    ]
    found: dict[str, tuple[str, ...]] = {}
    if not batches:
        return found
    if len(batches) == 1:
        return _action_tags_batch(batches[0], prefix)
    with ThreadPoolExecutor(
        max_workers=min(MAX_API_WORKERS, len(batches)), thread_name_prefix="repomod-action-refs"
    ) as pool:
        for offset in range(0, len(batches), MAX_API_WORKERS):
            futures = [
                pool.submit(_action_tags_batch, batch, prefix)
                for batch in batches[offset : offset + MAX_API_WORKERS]
            ]
            for future in as_completed(futures):
                found.update(future.result())
    return found


def _tag_target_selection(depth: int) -> str:
    selection = "__typename oid"
    for _ in range(depth - 1):
        selection = f"__typename oid ... on Tag {{ target {{ {selection} }} }}"
    return selection


def _tag_commit_sha(target: object, where: str) -> str | None:
    for _ in range(ACTION_TAG_RESOLUTION_DEPTH):
        if target is None:
            return None
        node = ghapi.parse(target, ghapi.RefTarget, where)
        if node["__typename"] == "Commit":
            return node["oid"] if re.fullmatch(r"[0-9a-f]{40}", node["oid"]) else None
        if node["__typename"] != "Tag":
            return None
        target = node.get("target")
    return None


def _resolve_tags_batch(tags: tuple[tuple[str, str], ...]) -> dict[str, str]:
    aliases = {f"a{index}": action for index, (action, _) in enumerate(tags)}
    query = _Query()
    for alias, (action, tag) in zip(aliases, tags, strict=True):
        owner, name = _action_repository_parts(action)
        ref = query.variable(f"{alias}_ref", "String!", f"refs/tags/{tag}")
        query.repository(
            alias,
            owner,
            name,
            f"ref(qualifiedName: {ref}) {{ target {{ {_tag_target_selection(ACTION_TAG_RESOLUTION_DEPTH)} }} }}",
        )
    data = _graphql_batch_data(query.send(), aliases)
    resolved: dict[str, str] = {}
    for alias, (action, tag) in zip(aliases, tags, strict=True):
        where = f"tag {action}@{tag}"
        ref = ghapi.parse(data.get(alias), ghapi.TagRefRepository, where)["ref"]
        sha = _tag_commit_sha(ref["target"] if ref is not None else None, where)
        if sha is None:
            raise GitHubError(f"GitHub tag {action}@{tag} did not resolve to a commit")
        resolved[action] = sha
    return resolved


def resolve_tags_many(tags: dict[str, str]) -> dict[str, str]:
    items = tuple(sorted(tags.items()))
    batches = [
        items[offset : offset + GRAPHQL_BATCH_SIZE]
        for offset in range(0, len(items), GRAPHQL_BATCH_SIZE)
    ]
    found: dict[str, str] = {}
    if not batches:
        return found
    if len(batches) == 1:
        return _resolve_tags_batch(batches[0])
    with ThreadPoolExecutor(
        max_workers=min(MAX_API_WORKERS, len(batches)), thread_name_prefix="repomod-action-tags"
    ) as pool:
        for offset in range(0, len(batches), MAX_API_WORKERS):
            futures = [
                pool.submit(_resolve_tags_batch, batch)
                for batch in batches[offset : offset + MAX_API_WORKERS]
            ]
            for future in as_completed(futures):
                found.update(future.result())
    return found


def release_tag_exists(repository: RepoId, tag: str) -> bool:
    try:
        _client().call("GET", f"{_repo_path(repository)}/releases/tags/{quote(tag, safe='')}")
    except GitHubError as error:
        if error.status == 404:
            return False
        raise
    return True


def release_assets(repository: RepoId, tag: str) -> list[ghapi.ReleaseAssetRecord] | None:
    try:
        value = _client().get(f"{_repo_path(repository)}/releases/tags/{quote(tag, safe='')}")
    except GitHubError as error:
        if error.status == 404:
            return None
        raise
    return ghapi.parse(value, ghapi.ReleaseWithAssets, f"release {tag} of {repository}")["assets"]


def _workflow_path(repository: RepoId, workflow: str) -> str:
    return f"{_repo_path(repository)}/actions/workflows/{quote(workflow, safe='')}"


def dispatch_workflow(repository: RepoId, workflow: str, ref: str) -> None:
    once = ghapi.Client(_client().transport, attempts=1)
    once.call("POST", f"{_workflow_path(repository, workflow)}/dispatches", {"ref": ref})


def workflow_runs(
    repository: RepoId,
    workflow: str,
    *,
    branch: str | None = None,
    event: str | None = None,
    limit: int = 20,
) -> list[ghapi.WorkflowRun]:
    if not 1 <= limit <= 100:
        raise ValueError("limit must be between 1 and 100")
    parameters: dict[str, str | int] = {"per_page": limit}
    if branch is not None:
        parameters["branch"] = branch
    if event is not None:
        parameters["event"] = event
    runs = ghapi.parse(
        _client().get(f"{_workflow_path(repository, workflow)}/runs?{urlencode(parameters)}"),
        ghapi.WorkflowRuns,
        f"{workflow} runs for {repository}",
    )
    return runs["workflow_runs"]


def workflow_run(repository: RepoId, run_id: int) -> ghapi.WorkflowRun:
    return ghapi.workflow_run(_client(), str(repository), run_id)


def workflow_job(repository: RepoId, job_id: int) -> ghapi.WorkflowJob:
    return ghapi.parse(
        _client().get(f"{_repo_path(repository)}/actions/jobs/{job_id}"), ghapi.WorkflowJob, "workflow job"
    )
