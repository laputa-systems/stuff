"""Serve GitHub REST documents that match GraphQL repository nodes, for GraphQL fallback tests.

A node is the GraphQL repository object that a test already serves. It may also hold two
fields that only this module reads: `pullRequests`, a list of GraphQL pull request nodes,
and `statusCheckRollup`, the rollup state of the node's default branch tip or None.
"""

from __future__ import annotations

from typing import Any
from urllib.parse import parse_qs, urlsplit

REFUSED = {"message": "GitHub GraphQL is not available from this environment; use the REST API."}
NOT_FOUND = {"message": "Not Found"}
DEFAULT_DATE = "2026-01-01T00:00:00Z"

type Node = dict[str, Any]


def repository_document(name: str, node: Node) -> dict[str, object]:
    branch = node.get("defaultBranchRef") or {"name": "main"}
    document: dict[str, object] = {
        "full_name": name, "archived": node["isArchived"], "private": node["isPrivate"],
        "default_branch": branch["name"],
    }
    if parent := node.get("parent"):
        document["parent"] = {
            "full_name": parent["nameWithOwner"], "default_branch": parent["defaultBranchRef"]["name"],
        }
    return document


def commit_list(branch: Node | None) -> tuple[int, object]:
    if branch is None:
        return 409, {"message": "Git Repository is empty."}
    target = branch["target"]
    date = target.get("committedDate", DEFAULT_DATE)
    return 200, [{"sha": target["oid"], "commit": {"committer": {"date": date}}}]


def pull_item(pull: Node) -> dict[str, object]:
    return {"number": pull["number"], "html_url": pull["url"], "title": pull["title"], "draft": pull["isDraft"]}


def pull_detail(pull: Node) -> dict[str, object]:
    mergeable = {"MERGEABLE": True, "CONFLICTING": False}.get(pull["mergeable"])
    return {**pull_item(pull), "mergeable": mergeable, "mergeable_state": pull["mergeStateStatus"].lower()}


def check_runs(state: str | None) -> dict[str, object]:
    runs = {
        None: [],
        "SUCCESS": [{"status": "completed", "conclusion": "success"}],
        "FAILURE": [{"status": "completed", "conclusion": "failure"}],
        "PENDING": [{"status": "in_progress", "conclusion": None}],
    }[state]
    return {"total_count": len(runs), "check_runs": runs}


def rest_reply(path: str, repositories: dict[str, Node]) -> tuple[int, object]:
    """Answer one REST GET path from GraphQL-shaped repository nodes."""
    url = urlsplit(path)
    parts = url.path.strip("/").split("/")
    if len(parts) < 3 or parts[0] != "repos" or f"{parts[1]}/{parts[2]}" not in repositories:
        return 404, NOT_FOUND
    name = f"{parts[1]}/{parts[2]}"
    node, rest = repositories[name], parts[3:]
    pulls = {pull["number"]: pull for pull in node.get("pullRequests", [])}
    if not rest:
        return 200, repository_document(name, node)
    if rest == ["commits"]:
        return commit_list(node.get("defaultBranchRef"))
    if rest == ["pulls"]:
        query = parse_qs(url.query)
        assert (query["state"], query["sort"], query["direction"]) == (["open"], ["created"], ["asc"])
        limit = int(query["per_page"][0])
        return 200, [pull_item(pull) for pull in node.get("pullRequests", [])][:limit]
    if len(rest) == 2 and rest[0] == "pulls" and int(rest[1]) in pulls:
        return 200, pull_detail(pulls[int(rest[1])])
    if len(rest) == 3 and rest[0] == "commits" and rest[2] in {"status", "check-runs"}:
        tip = node["defaultBranchRef"]["target"]["oid"]
        if rest[1] != tip:
            return 404, NOT_FOUND
        if rest[2] == "status":
            return 200, {"state": "pending", "total_count": 0, "statuses": []}
        return 200, check_runs(node.get("statusCheckRollup"))
    return 404, NOT_FOUND
