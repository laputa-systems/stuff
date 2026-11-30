from __future__ import annotations

import hashlib
import json
from collections.abc import Mapping
from dataclasses import dataclass
from enum import Enum
from pathlib import Path

from repomod.upgrades.values import integer, items, table, text

SCHEMA_VERSION = 1


class CheckState(Enum):
    GREEN = "green"
    FAILING = "failing"
    HISTORICAL_FAILURE = "historical-failure"
    STALE = "stale"
    PENDING = "pending"
    MISSING = "missing"
    UNAVAILABLE = "unavailable"
    EXEMPT = "exempt"


@dataclass(frozen=True, slots=True)
class Workflow:
    name: str
    state: str
    url: str | None


@dataclass(frozen=True, slots=True)
class Upstream:
    parent: str
    branch: str | None
    sha: str | None
    ahead: int | None
    behind: int | None
    state: str


@dataclass(frozen=True, slots=True)
class RepositoryBaseline:
    repository: str
    default_sha: str | None
    ci_sha: str | None
    state: CheckState
    detail: str
    workflows: tuple[Workflow, ...]
    conflicts: tuple[int, ...]
    upstream: Upstream | None

    def qualified(self, alternative_validation: str | None) -> bool:
        if self.state is CheckState.GREEN:
            return True
        return self.state is CheckState.EXEMPT and alternative_validation is not None

    def to_json(self) -> dict[str, object]:
        return {
            "default_sha": self.default_sha,
            "ci_sha": self.ci_sha,
            "state": self.state.value,
            "detail": self.detail,
            "workflows": [{"name": item.name, "state": item.state, "url": item.url} for item in self.workflows],
            "conflicts": list(self.conflicts),
            "upstream": None
            if self.upstream is None
            else {
                "parent": self.upstream.parent,
                "branch": self.upstream.branch,
                "sha": self.upstream.sha,
                "ahead": self.upstream.ahead,
                "behind": self.upstream.behind,
                "state": self.upstream.state,
            },
        }


@dataclass(frozen=True, slots=True)
class Baseline:
    repositories: Mapping[str, RepositoryBaseline]

    @property
    def fingerprint(self) -> str:
        return hashlib.sha256(json.dumps(self.to_json(), sort_keys=True, separators=(",", ":")).encode()).hexdigest()

    def get(self, repository: str) -> RepositoryBaseline | None:
        return self.repositories.get(repository)

    def to_json(self) -> dict[str, object]:
        return {
            "schema": SCHEMA_VERSION,
            "repositories": {name: self.repositories[name].to_json() for name in sorted(self.repositories)},
        }


def from_status(rows: object) -> Baseline:
    if not isinstance(rows, list):
        raise ValueError("status JSON must be the list that `repomod status --json` prints")
    result: dict[str, RepositoryBaseline] = {}
    for index, row in enumerate(items(rows)):
        entry = table(row)
        if text(entry.get("repository")) is None:
            raise ValueError(f"status row {index} has no repository")
        entry = _classify(entry)
        result[entry.repository] = entry
    return Baseline(result)


def _classify(row: Mapping[str, object]) -> RepositoryBaseline:
    repository = str(row["repository"])
    default_sha = text(row.get("default_sha"))
    ci_sha = text(row.get("ci_sha"))
    ci_state = text(row.get("ci_state")) or text(row.get("ci")) or "none"
    workflows = _workflows(row.get("workflows"))
    conflicts = tuple(
        sorted(
            number
            for item in items(row.get("open_prs"))
            if table(item).get("mergeable") == "CONFLICTING"
            and (number := integer(table(item).get("number"))) is not None
        )
    )
    upstream = _upstream(row.get("upstream"))
    error = text(row.get("ci_error"))
    pending = [item.name for item in workflows if item.state in {"pending", "queued", "in_progress", "cancelled"}]
    if row.get("ci_exempt") is True:
        state, detail = CheckState.EXEMPT, "catalogued CI exemption"
    elif error is not None:
        state, detail = CheckState.UNAVAILABLE, f"CI data unavailable: {error}"
    elif default_sha is None:
        state, detail = CheckState.UNAVAILABLE, "default-branch head unknown"
    elif ci_state in {"none", "missing"} or ci_sha is None:
        state, detail = CheckState.MISSING, "no CI result for the default branch"
    elif ci_sha != default_sha:
        if ci_state == "failed":
            state = CheckState.HISTORICAL_FAILURE
            detail = f"failure recorded on {ci_sha[:12]}; current tip {default_sha[:12]} is unvalidated"
        else:
            state = CheckState.STALE
            detail = f"CI result is for {ci_sha[:12]}, not the current tip {default_sha[:12]}"
    elif ci_state == "pending" or pending:
        state, detail = CheckState.PENDING, "pending: " + ", ".join(pending or ["ci"])
    elif ci_state == "failed":
        failed = [item.name for item in workflows if item.state == "failed"]
        state, detail = CheckState.FAILING, "failing on the current tip: " + ", ".join(failed or ["ci"])
    elif ci_state == "passed":
        state, detail = CheckState.GREEN, "passed on the current tip"
    else:
        state, detail = CheckState.UNAVAILABLE, f"unrecognized CI state {ci_state!r}"
    return RepositoryBaseline(repository, default_sha, ci_sha, state, detail, workflows, conflicts, upstream)


def _upstream(value: object) -> Upstream | None:
    entry = table(value)
    parent = text(entry.get("parent"))
    if parent is None:
        return None
    return Upstream(
        parent=parent,
        branch=text(entry.get("parent_branch")),
        sha=text(entry.get("parent_sha")),
        ahead=integer(entry.get("ahead_by")),
        behind=integer(entry.get("behind_by")),
        state=text(entry.get("state")) or "unknown",
    )


def _workflows(value: object) -> tuple[Workflow, ...]:
    return tuple(
        Workflow(
            text(table(item).get("name")) or "", text(table(item).get("state")) or "", text(table(item).get("url"))
        )
        for item in items(value)
    )


def load(path: Path) -> Baseline:
    document = table(json.loads(path.read_text(encoding="utf-8")))
    if document.get("schema") != SCHEMA_VERSION:
        raise ValueError(f"{path}: not an upgrade baseline (expected schema {SCHEMA_VERSION})")
    raw = document.get("repositories")
    if not isinstance(raw, dict):
        raise ValueError(f"{path}: baseline has no repositories table")
    result: dict[str, RepositoryBaseline] = {}
    for name, value in table(raw).items():
        entry = table(value)
        try:
            state = CheckState(entry.get("state"))
        except ValueError as error:
            raise ValueError(f"{path}: baseline entry {name} has an unknown state") from error
        upstream = table(entry.get("upstream"))
        result[name] = RepositoryBaseline(
            repository=name,
            default_sha=text(entry.get("default_sha")),
            ci_sha=text(entry.get("ci_sha")),
            state=state,
            detail=text(entry.get("detail")) or "",
            workflows=_workflows(entry.get("workflows")),
            conflicts=tuple(number for item in items(entry.get("conflicts")) if (number := integer(item)) is not None),
            upstream=_upstream(
                {
                    "parent": upstream.get("parent"),
                    "parent_branch": upstream.get("branch"),
                    "parent_sha": upstream.get("sha"),
                    "ahead_by": upstream.get("ahead"),
                    "behind_by": upstream.get("behind"),
                    "state": upstream.get("state"),
                }
            ),
        )
    return Baseline(result)
