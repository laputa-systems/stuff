from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from repomod.fleet_intent import fingerprint, record, strings

VIEWS = ("brief", "repositories", "campaigns", "ready", "blockers", "conflicts", "status")
EXTRA_VIEWS = ("dependencies", "upgrades")
SCHEMA = "stuff.fleet.request.v1"
RESPONSE = "stuff.fleet.response.v1"


@dataclass(frozen=True, slots=True)
class Snapshot:
    repositories: tuple[str, ...]
    views: tuple[str, ...]
    freshness: str
    offset: int = 0
    limit: int | None = None


def inventory(intent: dict[str, Any]) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}
    overrides = {name.casefold(): value for name, value in intent.get("overrides", {}).items()}
    for owner, entries in intent["repos"].items():
        for name, tags in entries.items():
            repo = f"{owner}/{name}"
            policy = intent.get("policy", {}).get(repo, {})
            management = "ignored" if "IGNORE" in tags else "managed" if tags else "pending"
            default = "continuous" if "build" in tags and management == "managed" else "unclassified"
            result[repo] = {
                "id": repo,
                "management": management,
                "recorded_archived": repo in intent.get("archived", {}),
                "tags": sorted(set(tags) - {"IGNORE"}),
                "standing": policy.get("standing", default),
                "pause": policy.get("pause"),
                "overrides": overrides.get(repo.casefold(), {}),
            }
            if management == "ignored" and "management_exclusion" in policy:
                result[repo]["management_exclusion"] = policy["management_exclusion"]
    return result


def normalize_snapshot(request: dict[str, Any], repos: dict[str, dict[str, Any]]) -> Snapshot:
    record(request, "snapshot", {"schema", "op", "select", "views", "freshness", "limit", "offset"})
    selection = record(request.get("select", {}), "select", {"inventory", "repos", "owners", "tags"})
    kind = selection.get("inventory", "all")
    if kind not in ("all", "managed", "ignored", "pending", "archived"):
        raise ValueError("invalid inventory selector")
    by_id = {repo.casefold(): repo for repo in repos}
    requested = {
        by_id.get(value.casefold())
        for value in strings(selection.get("repos", []), "select.repos")
    }
    if None in requested:
        raise ValueError("select.repos contains an unknown repository ID")
    owners = {owner.casefold() for owner in strings(selection.get("owners", []), "select.owners")}
    tags = set(strings(selection.get("tags", []), "select.tags"))
    selected = tuple(
        repo for repo, row in sorted(repos.items(), key=lambda item: item[0].casefold())
        if (
            kind == "all"
            or (kind == "archived" and row["recorded_archived"])
            or (kind == row["management"] and not row["recorded_archived"])
        )
        and (not requested or repo in requested)
        and (not owners or repo.partition("/")[0].casefold() in owners)
        and tags <= set(row["tags"])
    )
    views = strings(request.get("views", ["brief"]), "views")
    if not views or set(views) - set(VIEWS + EXTRA_VIEWS):
        raise ValueError("views must name one or more supported views")
    freshness = request.get("freshness", "cached")
    if freshness not in ("refresh", "cached", "offline"):
        raise ValueError("invalid freshness")
    offset, limit = request.get("offset", 0), request.get("limit")
    if type(offset) is not int or offset < 0 or (limit is not None and (type(limit) is not int or limit < 1)):
        raise ValueError("offset must be nonnegative and limit must be positive")
    return Snapshot(selected, tuple(views), freshness, offset, limit)


def _campaign(
    name: str,
    data: dict[str, Any],
    all_campaigns: dict[str, Any],
    repos: dict[str, dict[str, Any]],
    environments: dict[str, Any],
    conflict: bool,
    drift: list[dict[str, str]],
    pull_requests: list[str],
    active_agent: bool,
) -> dict[str, Any]:
    state = data["disposition"]
    blocked = []
    assignment = data.get("assignment")
    liveness = "active" if active_agent else "unknown"
    if state == "active":
        for repo in data["repositories"]:
            info = repos[repo]
            if info["management"] != "managed" or info["archived"] is True:
                blocked.append({"code": "management_excluded", "ref": repo})
            elif info["pause"]:
                blocked.append({"code": "scope_review_required", "ref": repo})
            elif info["archived"] is None:
                blocked.append({"code": "repository_unverified", "ref": repo})
        for dependency in sorted(data.get("requires", [])):
            prerequisite = all_campaigns[dependency]
            if prerequisite["disposition"] != "completed" or prerequisite.get("outcome") != "accepted":
                blocked.append({"code": "dependency_blocked", "ref": dependency})
        environment = data.get("environment")
        if environment and environments.get(environment) is not True:
            blocked.append({"code": "environment_required", "ref": environment})
        if conflict:
            blocked.append({"code": "decision_needed", "ref": name})
        if drift:
            blocked.append({"code": "source_review_required", "ref": name})
        if assignment:
            blocked.append({"code": "coordinate_assignment", "ref": assignment})
        if active_agent:
            blocked.append({"code": "coordinate_agent", "ref": name})
        if pull_requests:
            blocked.extend({"code": "coordinate_pull_request", "ref": url} for url in pull_requests)
        readiness = blocked[0]["code"] if blocked else "ready"
    else:
        readiness = "decision_needed" if state == "proposed" else state
        blocked.append({"code": readiness, "ref": name})
        environment = data.get("environment")
        if state == "proposed" and environment and environments.get(environment) is not True:
            blocked.append({"code": "environment_required", "ref": environment})
    return {
        **data, "id": name, "readiness": readiness, "reasons": blocked, "liveness": liveness,
        "source_drift": drift, "overlapping_pull_requests": pull_requests,
    }


def project(
    intent: dict[str, Any],
    revision: str,
    facts: dict[str, Any],
    request: Snapshot,
    as_of: str,
) -> dict[str, Any]:
    repos = inventory(intent)
    for repo, row in repos.items():
        remote = facts.get("metadata", {}).get(repo, {})
        observed = remote.get("archived")
        git_remote = facts.get("git_availability", {}).get(repo)
        row.update(
            archived=True if row["recorded_archived"] else observed,
            private=remote.get("private"),
            head=remote.get("sha") or (git_remote or {}).get("sha"),
            head_committed_at=remote.get("committed_at"),
            observed_at=remote.get("observed_at"),
            age_seconds=remote.get("age_seconds"),
        )
        if "management_exclusion" in row:
            row["metadata_state"] = "excluded"
        elif observed is not None:
            row["metadata_state"] = "observed"
        elif git_remote is not None:
            row["metadata_state"] = "git_only"
        elif remote.get("error"):
            row["metadata_state"] = "access_error"
        else:
            row["metadata_state"] = "unknown"
        if row["archived"] is True:
            readiness = "archived"
        elif row["management"] != "managed":
            readiness = row["management"]
        elif row["standing"] == "scoped-hold":
            readiness = "paused"
        else:
            readiness = {
                "continuous": "continuous_without_task",
                "demand-driven": "demand_driven_without_task",
                "campaign-led": "campaign_led",
            }.get(row["standing"], "unknown")
        row["readiness"] = readiness

    selected = set(request.repositories)
    campaigns = intent.get("campaigns", {})
    relevant = {
        name for name, data in campaigns.items() if selected.intersection(data["repositories"])
    }
    conflicts = [
        entry for entry in facts.get("conflicts", [])
        if entry.get("campaign") in relevant or entry.get("repository") in selected
    ]
    conflicts.extend(
        {"code": "archive_disagreement", "repository": repo, "sources": ["catalog", "github.metadata"]}
        for repo in request.repositories
        if repos[repo]["recorded_archived"] and facts.get("metadata", {}).get(repo, {}).get("archived") is False
    )
    conflicts.sort(key=lambda entry: (
        entry.get("repository", ""), entry.get("campaign", ""), entry["code"], fingerprint(entry),
    ))
    conflicted = {row.get("campaign") for row in conflicts}
    active_agents = set(facts.get("active_agents", []))
    campaign_rows = [
        _campaign(
            name, campaigns[name], campaigns, repos, facts.get("environments", {}), name in conflicted,
            facts.get("source_drift", {}).get(name, []), facts.get("campaign_prs", {}).get(name, []),
            name in active_agents,
        )
        for name in sorted(relevant, key=lambda name: (campaigns[name].get("priority", 100), name))
    ]
    ready = [row for row in campaign_rows if row["readiness"] == "ready"]
    blockers = [row for row in campaign_rows if row["disposition"] in {"active", "proposed"} and row["reasons"]]
    repo_rows = [repos[repo] for repo in request.repositories]
    all_results = {
        "repositories": repo_rows,
        "campaigns": campaign_rows,
        "ready": ready,
        "blockers": blockers,
        "conflicts": conflicts,
        "status": facts.get("status", []),
        "dependencies": facts.get("dependencies", []),
        "upgrades": facts.get("upgrades", []),
    }
    ready_ids = [row["id"] for row in ready]
    all_results["brief"] = {
        "repositories": dict(Counter(row["readiness"] for row in repo_rows)),
        "management": dict(Counter(row["management"] for row in repo_rows)),
        "standing": dict(Counter(row["standing"] for row in repo_rows)),
        "campaigns": dict(Counter(row["disposition"] for row in campaign_rows)),
        "ready": ready_ids[:5],
        "blocked": len(blockers),
        "conflicts": len(conflicts),
        "staffed": [row["id"] for row in campaign_rows if row.get("assignment") or row["liveness"] == "active"],
    }
    results: dict[str, Any] = {}
    for view in request.views:
        values = all_results[view]
        if isinstance(values, list):
            end = None if request.limit is None else request.offset + request.limit
            rows = values[request.offset:end]
            next_offset = request.offset + len(rows)
            results[view] = {
                "items": rows,
                "total": len(values),
                "next_offset": next_offset if next_offset < len(values) else None,
            }
        else:
            results[view] = values
    sources = facts.get("sources", {})
    observed = sorted(
        {when for source in sources.values() for when in source.get("observations", [])},
        key=datetime.fromisoformat,
    )
    identity = fingerprint({
        "intent_revision": revision,
        "repositories": list(request.repositories),
        "views": sorted(request.views),
        "freshness": request.freshness,
        "offset": request.offset,
        "limit": request.limit,
        "as_of": as_of,
        "facts": facts,
    })
    return {
        "schema": RESPONSE,
        "op": "snapshot",
        "intent_revision": revision,
        "snapshot_id": identity,
        "as_of": as_of,
        "observation_window": {"oldest": observed[0], "newest": observed[-1]} if observed else None,
        "sources": sources,
        "results": results,
    }
