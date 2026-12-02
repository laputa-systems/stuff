from __future__ import annotations

import json
import threading
from collections.abc import Callable
from typing import NamedTuple, TypedDict

from repomod import ghapi


class GraphQLRequest(TypedDict):
    query: str
    variables: dict[str, object]


class Call(NamedTuple):
    method: str
    path: str
    body: object

    @property
    def query(self) -> str:
        return ghapi.parse(self.body, GraphQLRequest, "GraphQL request")["query"]

    @property
    def variables(self) -> dict[str, object]:
        return ghapi.parse(self.body, GraphQLRequest, "GraphQL request")["variables"]


type Handler = Callable[[Call], object]
type Replies = Handler | list[object]
type UseGitHub = Callable[[Replies], FakeTransport]


def reply(status: int, body: object = None, headers: dict[str, str] | None = None) -> ghapi.Response:
    return ghapi.Response(status, headers or {}, b"" if body is None else json.dumps(body).encode())


class FakeTransport:
    def __init__(self, replies: Replies) -> None:
        self._replies = replies
        self._lock = threading.Lock()
        self.calls: list[Call] = []

    @property
    def name(self) -> str:
        return "fake"

    @property
    def api_url(self) -> str:
        return ghapi.API_URL

    @property
    def queries(self) -> list[str]:
        return [call.query for call in self.calls]

    def send(self, method: str, path: str, body: bytes | None) -> ghapi.Response:
        call = Call(method, path, None if body is None else json.loads(body))
        with self._lock:
            self.calls.append(call)
            replies = self._replies
            found = replies.pop(0) if isinstance(replies, list) else None
        if not isinstance(replies, list):
            found = replies(call)
        if isinstance(found, ghapi.TransportError):
            raise found
        if isinstance(found, ghapi.Response):
            return found
        return reply(200, found)


def install(replies: Replies) -> tuple[ghapi.Client, FakeTransport]:
    transport = FakeTransport(replies)
    return ghapi.Client(transport, sleep=lambda _: None), transport


def failure(message: str) -> ghapi.TransportError:
    return ghapi.TransportError(message, transient=False)


def account_json(login: str, kind: str = "User") -> dict[str, object]:
    return {"login": login, "type": kind}


def repository_json(full_name: str = "acme/demo", **fields: object) -> dict[str, object]:
    owner, _, name = full_name.partition("/")
    value: dict[str, object] = {
        "id": 1,
        "name": name,
        "full_name": full_name,
        "owner": {"login": owner},
        "private": False,
        "default_branch": "main",
        "archived": False,
        "fork": False,
        "html_url": f"https://github.invalid/{full_name}",
    }
    value.update(fields)
    return value


def pull_request_json(
    number: int,
    ref: str,
    *,
    sha: str = "c" * 40,
    repository: str | None = "acme/demo",
    **fields: object,
) -> dict[str, object]:
    value: dict[str, object] = {
        "number": number,
        "node_id": f"PR_{number}",
        "html_url": f"https://github.invalid/acme/demo/pull/{number}",
        "draft": False,
        "merged_at": None,
        "auto_merge": None,
        "head": {"ref": ref, "sha": sha, "repo": None if repository is None else {"full_name": repository}},
    }
    value.update(fields)
    return value


def workflow_run_json(identity: int, **fields: object) -> dict[str, object]:
    value: dict[str, object] = {
        "id": identity,
        "name": "ci",
        "workflow_id": 1,
        "path": ".github/workflows/ci.yml",
        "run_number": identity,
        "run_attempt": 1,
        "event": "push",
        "status": "completed",
        "conclusion": "success",
        "head_sha": "a" * 40,
        "head_branch": "main",
        "created_at": "2026-01-01T00:00:00Z",
        "updated_at": "2026-01-01T00:01:00Z",
        "run_started_at": "2026-01-01T00:00:00Z",
        "html_url": f"https://github.invalid/acme/demo/actions/runs/{identity}",
        "url": f"https://api.github.invalid/repos/acme/demo/actions/runs/{identity}",
        "pull_requests": [],
    }
    value.update(fields)
    return value


def check_run_node(name: str, conclusion: str | None = "SUCCESS", **fields: object) -> dict[str, object]:
    value: dict[str, object] = {
        "__typename": "CheckRun",
        "databaseId": 1,
        "name": name,
        "status": "COMPLETED",
        "conclusion": conclusion,
        "startedAt": "2026-10-20T12:00:00Z",
        "completedAt": "2026-10-20T12:01:00Z",
        "detailsUrl": None,
        "checkSuite": {
            "databaseId": 10,
            "app": {"databaseId": ghapi.GITHUB_ACTIONS_APP_ID, "slug": "github-actions", "name": "GitHub Actions"},
            "workflowRun": {"databaseId": 100, "runNumber": 1, "runAttempt": 1, "workflow": {"name": "ci"}},
        },
    }
    value.update(fields)
    return value


def status_context_node(context: str, state: str, creator: str | None, **fields: object) -> dict[str, object]:
    value: dict[str, object] = {
        "__typename": "StatusContext",
        "context": context,
        "state": state,
        "targetUrl": None,
        "createdAt": "2026-10-21T12:00:00Z",
        "updatedAt": "2026-10-21T12:00:01Z",
        "creator": None if creator is None else {"__typename": "Bot", "login": creator},
    }
    value.update(fields)
    return value


def rollup_page(nodes: list[dict[str, object]], cursor: str | None = None) -> dict[str, object]:
    return {
        "object": {
            "statusCheckRollup": {
                "contexts": {
                    "totalCount": len(nodes),
                    "pageInfo": {"hasNextPage": cursor is not None, "endCursor": cursor},
                    "nodes": nodes,
                }
            }
        }
    }
