"""A loopback GitHub serving one fleet's open pull requests to `fleet prs`.

The same world answers GraphQL and the REST routes, so both transports can be compared. Claims
are v2 claim comments on labeled issues and pull requests, and pushes are repository activity,
as GitHub serves them.
"""

from __future__ import annotations

import json
import re
from collections.abc import Generator
from contextlib import contextmanager
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from typing import Any, override
from urllib.parse import parse_qs, urlsplit

import pytest

TOKEN = "synthetic-test-token"
_ALIAS = re.compile(r'(r\d+): repository\(owner: "([^"]+)", name: "([^"]+)"\) \{ (\w+)')


def ago(**delta: float) -> str:
    return (datetime.now(UTC) - timedelta(**delta)).strftime("%Y-%m-%dT%H:%M:%SZ")


@dataclass
class Pull:
    number: int
    rollup: str | None = "SUCCESS"
    mergeable: str = "MERGEABLE"
    draft: bool = False
    pushed_hours: float = 1
    recorded_push: bool = True
    title: str = ""
    created: str | None = None
    # Answers for successive GraphQL reads before `mergeable`; GitHub computes it lazily.
    first_mergeable: str | None = None
    # The repository the branch lives in, when it is not the one the pull request targets.
    fork: str | None = None

    @property
    def branch(self) -> str:
        return f"lane/{self.number}"

    @property
    def sha(self) -> str:
        return f"{self.number:040x}"


def claim(number: int, *, kind: str = "pull", claimant: str = "claude:host:one", hours: float = 5,
          branch: str | None = None, state: str = "held") -> dict[str, Any]:
    return {
        "schema": "stuff.fleet.claim.v2", "target": {"repository": "acme/tool", "kind": kind, "number": number},
        "state": state, "claimant": claimant, "branch": branch, "summary": None,
        "acquired_at": ago(hours=30), "renewed_at": ago(hours=6 - hours), "expires_at": ago(hours=-hours),
    }


def claim_body(item: dict[str, Any]) -> str:
    record = {key: value for key, value in item.items() if key != "target"}
    headline = f"**Claimed** by `{item['claimant']}` until `{item['expires_at']}`."
    return f"<!-- stuff-fleet-claim v2 -->\n{headline}\n\n```json\n{json.dumps(record, sort_keys=True)}\n```\n"


@dataclass
class World:
    pulls: dict[str, list[Pull]]
    claims: dict[str, list[dict[str, Any]]] = field(default_factory=dict)
    refuse_graphql: bool = False
    broken: bool = False
    broken_claims: bool = False
    broken_checks: bool = False
    # A field-level GraphQL refusal: the check rollup comes back null beside an error.
    hidden_checks: bool = False
    requests: list[tuple[str, str, str | None]] = field(default_factory=list)
    queries: list[str] = field(default_factory=list)

    def node(self, name: str, pull: Pull) -> dict[str, Any]:
        mergeable, pull.first_mergeable = pull.first_mergeable or pull.mergeable, None
        rollup = None if pull.rollup is None or self.hidden_checks else {"state": pull.rollup}
        return {
            "number": pull.number, "url": f"https://github.com/{name}/pull/{pull.number}",
            "title": pull.title or f"Change {pull.number}", "isDraft": pull.draft, "mergeable": mergeable,
            "mergeStateStatus": "CLEAN", "baseRefName": "main",
            "createdAt": pull.created or ago(hours=pull.pushed_hours + 1),
            "headRefName": pull.branch, "headRepository": {"nameWithOwner": pull.fork or name},
            "author": {"login": "writer"},
            "commits": {"nodes": [{"commit": {
                "oid": pull.sha, "committedDate": ago(hours=pull.pushed_hours), "statusCheckRollup": rollup,
            }}]},
        }

    def graphql(self, query: str) -> dict[str, Any]:
        self.queries.append(query)
        data: dict[str, Any] = {}
        errors: list[dict[str, Any]] = []
        for alias, owner, repo, selection in _ALIAS.findall(query):
            name = f"{owner}/{repo}"
            if selection != "pullRequests":
                data[alias] = {
                    "isArchived": False, "isPrivate": False, "parent": None,
                    "defaultBranchRef": {"name": "main", "target": {"oid": "a" * 40, "committedDate": ago(hours=1)}},
                }
                continue
            nodes = [self.node(name, pull) for pull in self.pulls.get(name, [])]
            data[alias] = {"pullRequests": {"pageInfo": {"hasNextPage": len(nodes) > 50}, "nodes": nodes[:50]}}
            if self.hidden_checks and nodes:
                errors.append({"path": [alias, "pullRequests"], "message": "checks are not accessible"})
        return {"data": data, **({"errors": errors} if errors else {})}

    def search_claims(self, url: Any) -> tuple[int, object]:
        query = parse_qs(url.query).get("q", [""])[0]
        owner_match = re.search(r"user:([^\s]+)", query)
        label_match = re.search(r"label:([^\s]+)", query)
        if label_match is None or label_match.group(1) != "claimed" or owner_match is None:
            return 200, {"total_count": 0, "incomplete_results": False, "items": []}
        owner = owner_match.group(1)
        items: list[dict[str, Any]] = []
        for name, records in self.claims.items():
            if not name.startswith(f"{owner}/"):
                continue
            for item in records:
                if item.get("state") == "released":
                    continue
                target = item["target"]
                number = target["number"]
                pull = target["kind"] == "pull"
                row: dict[str, Any] = {
                    "number": number,
                    "title": f"Claimed {number}",
                    "html_url": f"https://github.com/{name}/{'pull' if pull else 'issues'}/{number}",
                    "repository_url": f"http://127.0.0.1/repos/{name}",
                    "url": f"http://127.0.0.1/repos/{name}/issues/{number}",
                    "created_at": item["acquired_at"],
                    "updated_at": item["renewed_at"],
                }
                if pull:
                    row["pull_request"] = {
                        "url": f"http://127.0.0.1/repos/{name}/pulls/{number}",
                        "html_url": row["html_url"],
                        "merged_at": None,
                    }
                items.append(row)
        return 200, {"total_count": len(items), "incomplete_results": False, "items": items}

    def rest(self, path: str) -> tuple[int, object]:
        url = urlsplit(path)
        if url.path == "/user":
            return 200, {"login": "fleet-bot"}
        if url.path == "/search/issues":
            if self.broken_claims:
                return 500, {"message": "unavailable"}
            return self.search_claims(url)
        _, _, owner, repo, *rest = url.path.split("/")
        name = f"{owner}/{repo}"
        pulls = {pull.number: pull for pull in self.pulls.get(name, [])}
        by_sha = {pull.sha: pull for pull in pulls.values()}
        match rest:
            case ["issues", number, "comments"]:
                rows = [
                    {
                        "id": index + 1, "body": claim_body(item), "created_at": item["acquired_at"],
                        "author_association": "MEMBER", "user": {"login": "fleet-bot"},
                    }
                    for index, item in enumerate(self.claims.get(name, []))
                    if str(item["target"]["number"]) == number
                ]
                return 200, rows
            case ["pulls"]:
                return 200, [{
                    "number": pull.number, "html_url": f"https://github.com/{name}/pull/{pull.number}",
                    "title": pull.title or f"Change {pull.number}", "draft": pull.draft, "user": {"login": "writer"},
                    "base": {"ref": "main"}, "created_at": ago(hours=pull.pushed_hours + 1),
                    "head": {"ref": pull.branch, "sha": pull.sha, "repo": {"full_name": name}},
                } for pull in pulls.values()]
            case ["pulls", number]:
                pull = pulls[int(number)]
                merged = {"MERGEABLE": True, "CONFLICTING": False}.get(pull.mergeable)
                return 200, {"mergeable": merged, "mergeable_state": "clean"}
            case ["commits", _, "status"] if self.broken_checks:
                return 500, {"message": "unavailable"}
            case ["commits", sha, "status"]:
                return 200, {"state": "pending", "total_count": 0}
            case ["commits", sha, "check-runs"]:
                state = by_sha[sha].rollup
                runs = [] if state is None else [{
                    "status": "queued" if state == "PENDING" else "completed",
                    "conclusion": None if state == "PENDING" else state.lower(),
                }]
                return 200, {"total_count": len(runs), "check_runs": runs}
            case ["commits", sha]:
                return 200, {"commit": {"committer": {"date": ago(hours=by_sha[sha].pushed_hours)}}}
            case ["activity"]:
                branch = parse_qs(url.query)["ref"][0].removeprefix("refs/heads/")
                pull = next((pull for pull in pulls.values() if pull.branch == branch), None)
                if pull is None or not pull.recorded_push:
                    return 404, {"message": "Not Found"}
                return 200, [{"activity_type": "push", "after": pull.sha, "timestamp": ago(hours=pull.pushed_hours)}]
        return 404, {"message": "Not Found"}


@contextmanager
def serve(world: World, monkeypatch: pytest.MonkeyPatch) -> Generator[World]:
    class Handler(BaseHTTPRequestHandler):
        def respond(self, status: int, body: object) -> None:
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def record(self) -> bool:
            world.requests.append((self.command, self.path, self.headers.get("Authorization")))
            if world.broken:
                self.respond(500, {"message": "unavailable"})
            return not world.broken

        def do_GET(self) -> None:
            if self.record():
                self.respond(*world.rest(self.path))

        def do_POST(self) -> None:
            query = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["query"]
            if not self.record():
                return
            if world.refuse_graphql:
                self.respond(403, {"message": "GraphQL is not enabled for this session"})
            else:
                self.respond(200, world.graphql(query))

        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server, monkeypatch.context() as context:
        context.setenv("GITHUB_API_URL", f"http://127.0.0.1:{server.server_port}")
        context.setenv("GH_TOKEN", TOKEN)
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield world
        finally:
            server.shutdown()
            thread.join(timeout=5)
