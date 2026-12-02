import http.client
import io
import json
import ssl
import threading
import urllib.error
import urllib.request
from collections.abc import Iterator
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import override

import pytest

from repomod import ghapi

REPO = "acme/widgets"
SHA = "a" * 40


def reply(status: int, body: object, headers: dict[str, str] | None = None) -> ghapi.Response:
    return ghapi.Response(status, headers or {}, json.dumps(body).encode())


class FakeTransport:
    def __init__(self, replies: list[ghapi.Response | ghapi.TransportError]) -> None:
        self.replies = replies
        self.calls: list[tuple[str, str, object]] = []

    @property
    def name(self) -> str:
        return "fake"

    @property
    def api_url(self) -> str:
        return ghapi.API_URL

    def send(self, method: str, path: str, body: bytes | None) -> ghapi.Response:
        self.calls.append((method, path, None if body is None else json.loads(body)))
        found = self.replies.pop(0)
        if isinstance(found, ghapi.TransportError):
            raise found
        return found


def client(replies: list[ghapi.Response | ghapi.TransportError]) -> tuple[ghapi.Client, FakeTransport, list[float]]:
    transport = FakeTransport(replies)
    sleeps: list[float] = []
    return ghapi.Client(transport, sleep=sleeps.append), transport, sleeps


def job(identity: int, name: str = "test") -> dict[str, object]:
    return {
        "id": identity,
        "run_id": 7,
        "run_attempt": 1,
        "run_url": f"https://api.github.com/repos/{REPO}/actions/runs/7",
        "head_sha": SHA,
        "name": name,
        "status": "completed",
        "conclusion": "success",
        "created_at": "2026-01-01T00:00:00Z",
        "started_at": "2026-01-01T00:00:05Z",
        "completed_at": "2026-01-01T00:01:00Z",
        "labels": ["ubuntu-latest"],
        "runner_name": "runner-1",
        "html_url": None,
        "steps": [],
    }


def check_run_node(identity: int, name: str) -> dict[str, object]:
    return {
        "__typename": "CheckRun",
        "databaseId": identity,
        "name": name,
        "status": "COMPLETED",
        "conclusion": "SUCCESS",
        "startedAt": "2026-01-01T00:00:05Z",
        "completedAt": "2026-01-01T00:01:00Z",
        "detailsUrl": None,
        "checkSuite": {
            "databaseId": 3,
            "app": {"databaseId": ghapi.GITHUB_ACTIONS_APP_ID, "slug": "github-actions", "name": "GitHub Actions"},
            "workflowRun": {"databaseId": 7, "runNumber": 1, "runAttempt": 1, "workflow": {"name": "ci"}},
        },
    }


def rollup_page(nodes: list[dict[str, object]], total: int, cursor: str | None) -> ghapi.Response:
    contexts = {
        "totalCount": total,
        "pageInfo": {"hasNextPage": cursor is not None, "endCursor": cursor},
        "nodes": nodes,
    }
    return reply(200, {"data": {"repository": {"object": {"statusCheckRollup": {"contexts": contexts}}}}})


def test_parses_gh_include_output_with_mixed_line_endings() -> None:
    output = (
        b"HTTP/2.0 404 Not Found\n"
        b"Content-Type: application/json\r\n"
        b'Link: <https://api.github.com/x?page=2>; rel="next"\r\n'
        b"\r\n"
        b'{"message":"Branch not protected"}'
    )

    response = ghapi.parse_http_response(output)

    assert response.status == 404
    assert response.headers["link"] == '<https://api.github.com/x?page=2>; rel="next"'
    assert response.message() == "Branch not protected"


def write_fake_gh(directory: Path, stdout: bytes, stderr: str, code: int) -> str:
    (directory / "stdout").write_bytes(stdout)
    script = directory / "gh"
    script.write_text(
        "#!/bin/sh\n"
        f'printf "%s\\n" "$*" >> "{directory}/argv"\n'
        f'cat > "{directory}/stdin"\n'
        f'cat "{directory}/stdout"\n'
        f"printf '%s' '{stderr}' >&2\n"
        f"exit {code}\n",
        encoding="utf-8",
    )
    script.chmod(0o755)
    return str(script)


def test_gh_transport_returns_http_errors_as_responses(tmp_path: Path) -> None:
    executable = write_fake_gh(
        tmp_path,
        b'HTTP/2.0 404 Not Found\nContent-Type: application/json\r\n\r\n{"message":"Not Found"}',
        "gh: Not Found (HTTP 404)",
        1,
    )

    response = ghapi.GhTransport(executable).send("POST", "graphql", b'{"query":"q"}')

    assert response.status == 404
    assert (tmp_path / "argv").read_text() == "api --include --method POST graphql --input -\n"
    assert (tmp_path / "stdin").read_bytes() == b'{"query":"q"}'


def test_gh_transport_classifies_failures_without_a_response(tmp_path: Path) -> None:
    transient = write_fake_gh(tmp_path, b"", "error connecting: i/o timeout", 1)

    with pytest.raises(ghapi.TransportError) as caught:
        ghapi.GhTransport(transient).send("GET", "user", None)

    assert caught.value.transient


def test_client_retries_transient_failures_and_secondary_rate_limits() -> None:
    api, transport, sleeps = client(
        [
            ghapi.TransportError("timed out", transient=True),
            reply(502, {"message": "Bad Gateway"}),
            reply(200, {"ok": True}),
        ]
    )

    assert api.get("user") == {"ok": True}
    assert len(transport.calls) == 3
    assert sleeps == [0.25, 0.5]

    limited, _, waits = client(
        [reply(403, {"message": "You have exceeded a secondary rate limit"}, {"retry-after": "2"}), reply(200, [])]
    )
    assert limited.get("user") == []
    assert waits == [2.0]


def test_client_does_not_wait_out_a_long_rate_limit_reset() -> None:
    api, transport, sleeps = client([reply(403, {"message": "API rate limit exceeded"}, {"retry-after": "3600"})])

    with pytest.raises(ghapi.GitHubError) as caught:
        api.get("user")

    assert caught.value.status == 403
    assert len(transport.calls) == 1
    assert sleeps == []


def test_client_raises_permanent_errors_with_status() -> None:
    api, transport, _ = client([reply(404, {"message": "Not Found"})])

    with pytest.raises(ghapi.GitHubError) as caught:
        api.get("repos/acme/widgets")

    assert caught.value.status == 404
    assert len(transport.calls) == 1


def test_pages_follow_link_headers_and_refuse_other_hosts() -> None:
    next_link = {"link": '<https://api.github.com/repositories/1/jobs?page=2&per_page=100>; rel="next"'}
    api, transport, _ = client(
        [
            reply(200, {"total_count": 2, "jobs": [job(1)]}, next_link),
            reply(200, {"total_count": 2, "jobs": [job(2)]}),
        ]
    )

    jobs = ghapi.workflow_jobs(api, REPO, 7)

    assert [item["id"] for item in jobs["jobs"]] == [1, 2]
    assert [path for _, path, _ in transport.calls] == [
        f"repos/{REPO}/actions/runs/7/jobs?filter=all&per_page=100",
        "repositories/1/jobs?page=2&per_page=100",
    ]

    hostile, _, _ = client([reply(200, [], {"link": '<https://attacker.example/steal>; rel="next"'})])
    with pytest.raises(ghapi.GitHubError, match="outside the API host"):
        hostile.pages("repos/acme/widgets/rules/branches/main")


def test_workflow_jobs_rejects_an_incomplete_collection() -> None:
    api, _, _ = client([reply(200, {"total_count": 3, "jobs": [job(1), job(2)]})])

    with pytest.raises(ghapi.GitHubError, match="returned 2 jobs for total_count 3"):
        ghapi.workflow_jobs(api, REPO, 7)


def test_schema_errors_name_the_invalid_field() -> None:
    broken = job(1)
    broken["run_attempt"] = "1"
    api, _, _ = client([reply(200, {"total_count": 1, "jobs": [broken]})])

    with pytest.raises(ghapi.GitHubError, match=r"jobs\[0\]\.run_attempt: expected an integer"):
        ghapi.workflow_jobs(api, REPO, 7)


def test_status_check_rollup_follows_cursors_and_validates_both_node_kinds() -> None:
    status: dict[str, object] = {
        "__typename": "StatusContext",
        "context": "deploy",
        "state": "SUCCESS",
        "targetUrl": None,
        "createdAt": "2026-01-01T00:00:00Z",
        "updatedAt": "2026-01-01T00:00:01Z",
        "creator": {"__typename": "Bot", "login": "deployer"},
    }
    api, transport, _ = client([rollup_page([check_run_node(1, "test")], 2, "c1"), rollup_page([status], 2, None)])

    rollup = ghapi.status_check_rollup(api, REPO, SHA)

    assert rollup["complete"]
    assert [node["__typename"] for node in rollup["nodes"]] == ["CheckRun", "StatusContext"]
    assert [json.dumps(body).count('"after": null') for _, _, body in transport.calls] == [1, 0]
    assert '"after": "c1"' in json.dumps(transport.calls[1][2])


def test_status_check_rollup_rejects_unknown_node_shapes() -> None:
    node = check_run_node(1, "test")
    node["__typename"] = "Deployment"
    api, _, _ = client([rollup_page([node], 1, None)])

    with pytest.raises(ghapi.GitHubError, match=r"nodes\[0\]"):
        ghapi.status_check_rollup(api, REPO, SHA)


def test_graphql_errors_without_data_raise() -> None:
    api, _, _ = client([reply(200, {"data": None, "errors": [{"message": "Could not resolve to a Repository"}]})])

    with pytest.raises(ghapi.GitHubError, match="Could not resolve"):
        api.graphql("query { viewer { login } }")


def test_graphql_partial_errors_are_attributed_to_their_root() -> None:
    result = ghapi.GraphQLResult(
        {"r0": None, "r1": {}},
        ({"message": "not found", "path": ["r0", "object"]}, {"message": "server", "path": None}),
    )

    assert result.errors_by_root({"r0", "r1"}) == {"r0": "not found; server", "r1": "server"}


def test_required_checks_merge_rulesets_and_classic_protection() -> None:
    rules: list[ghapi.BranchRule] = [
        {"type": "deletion"},
        ghapi.parse(
            {
                "type": "required_status_checks",
                "parameters": {
                    "required_status_checks": [
                        {"context": "Backend", "integration_id": ghapi.GITHUB_ACTIONS_APP_ID},
                        {"context": "deploy"},
                    ],
                    "strict_required_status_checks_policy": False,
                },
            },
            ghapi.BranchRule,
            "rule",
        ),
    ]
    protection = ghapi.parse(
        {
            "name": "main",
            "protected": True,
            "protection": {
                "enabled": True,
                "required_status_checks": {
                    "enforcement_level": "everyone",
                    "contexts": ["Backend", "legacy"],
                    "checks": [
                        {"context": "Backend", "app_id": ghapi.GITHUB_ACTIONS_APP_ID},
                        {"context": "lint", "app_id": ghapi.ANY_APP_ID},
                    ],
                },
            },
        },
        ghapi.Branch,
        "branch",
    )

    assert ghapi.required_checks(rules, protection) == [
        {"context": "Backend", "app_id": ghapi.GITHUB_ACTIONS_APP_ID, "source": "ruleset"},
        {"context": "deploy", "app_id": None, "source": "ruleset"},
        {"context": "lint", "app_id": None, "source": "protection"},
        {"context": "legacy", "app_id": None, "source": "protection"},
    ]


def test_required_checks_ignore_disabled_protection() -> None:
    protection = ghapi.parse(
        {
            "name": "main",
            "protected": True,
            "protection": {
                "enabled": False,
                "required_status_checks": {"enforcement_level": "off", "contexts": ["x"], "checks": []},
            },
        },
        ghapi.Branch,
        "branch",
    )

    assert ghapi.required_checks([], protection) == []


class Recorder(BaseHTTPRequestHandler):
    seen: list[tuple[str, str | None]]
    redirect_to: str | None

    def do_GET(self) -> None:
        self.seen.append((self.path, self.headers.get("Authorization")))
        if self.redirect_to is not None:
            self.send_response(301)
            self.send_header("Location", self.redirect_to + self.path)
            self.end_headers()
            return
        status = 404 if self.path.endswith("/missing") else 200
        body = json.dumps({"message": "Not Found"} if status == 404 else {"login": "octo"}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body)

    @override
    def log_message(self, format: str, *args: object) -> None:
        pass


def serve(redirect_to: str | None) -> tuple[ThreadingHTTPServer, list[tuple[str, str | None]]]:
    seen: list[tuple[str, str | None]] = []
    handler = type("Handler", (Recorder,), {"seen": seen, "redirect_to": redirect_to})
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server, seen


@pytest.fixture
def servers() -> Iterator[tuple[str, list[tuple[str, str | None]], str, list[tuple[str, str | None]]]]:
    target, target_seen = serve(None)
    target_url = f"http://127.0.0.1:{target.server_address[1]}"
    origin, origin_seen = serve(target_url)
    yield f"http://127.0.0.1:{origin.server_address[1]}", origin_seen, target_url, target_seen
    origin.shutdown()
    target.shutdown()


def test_http_transport_sends_the_token_and_returns_error_responses(
    servers: tuple[str, list[tuple[str, str | None]], str, list[tuple[str, str | None]]],
) -> None:
    _, _, target_url, target_seen = servers
    transport = ghapi.HttpTransport("secret", api_url=target_url)

    assert ghapi.Client(transport).get("user") == {"login": "octo"}
    missing = transport.send("GET", "repos/acme/missing", None)

    assert missing.status == 404
    assert missing.message() == "Not Found"
    assert target_seen == [("/user", "Bearer secret"), ("/repos/acme/missing", "Bearer secret")]


def test_http_transport_reads_the_actions_api_url(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("GITHUB_API_URL", "https://ghe.example/api/v3")
    monkeypatch.setenv("GH_TOKEN", "secret")
    transport = ghapi.HttpTransport.from_environment()
    pages = FakeTransport(
        [
            reply(200, [], {"link": '<https://ghe.example/api/v3/repositories/1/rules?page=2>; rel="next"'}),
            reply(200, []),
        ]
    )
    pages_api = ghapi.Client(pages)
    monkeypatch.setattr(FakeTransport, "api_url", property(lambda _: transport.api_url))

    pages_api.pages("repos/acme/widgets/rules/branches/main")

    assert transport.api_url == "https://ghe.example/api/v3"
    assert transport.token == "secret"
    assert pages.calls[1][1] == "repositories/1/rules?page=2"


def test_http_transport_drops_the_token_on_cross_host_redirects(
    servers: tuple[str, list[tuple[str, str | None]], str, list[tuple[str, str | None]]],
) -> None:
    origin_url, origin_seen, _, target_seen = servers

    response = ghapi.HttpTransport("secret", api_url=origin_url).send("GET", "user", None)

    assert response.status == 200
    assert origin_seen == [("/user", "Bearer secret")]
    assert target_seen == [("/user", None)]


def test_gh_auth_failure_is_not_retried(tmp_path: Path) -> None:
    executable = write_fake_gh(tmp_path, b"", "To get started with GitHub CLI, please run: gh auth login", 4)

    with pytest.raises(ghapi.TransportError) as caught:
        ghapi.GhTransport(executable).send("GET", "user", None)

    assert not caught.value.transient


def test_forbidden_without_rate_limit_headers_is_not_retried() -> None:
    api, transport, sleeps = client([reply(403, {"message": "rate limit words in an ordinary refusal"})])

    with pytest.raises(ghapi.GitHubError) as caught:
        api.get("repos/acme/widgets")

    assert caught.value.status == 403
    assert len(transport.calls) == 1
    assert sleeps == []


def test_http_transport_refuses_to_send_a_token_in_cleartext() -> None:
    with pytest.raises(ghapi.GitHubError, match="must use https"):
        ghapi.HttpTransport("secret", api_url="http://ghe.example/api/v3")

    assert ghapi.HttpTransport(None, api_url="http://ghe.example/api/v3").token is None


def test_https_redirect_to_cleartext_drops_the_token() -> None:
    handler = ghapi._SameHostCredentials()
    request = urllib.request.Request("https://api.github.com/user", headers={"Authorization": "Bearer secret"})

    redirected = handler.redirect_request(
        request, io.BytesIO(), 301, "Moved", http.client.HTTPMessage(), "http://api.github.com/user"
    )

    assert redirected is not None
    assert not redirected.has_header("Authorization")


def test_certificate_failures_are_not_transient(monkeypatch: pytest.MonkeyPatch) -> None:
    def refuse(*_: object, **__: object) -> object:
        raise urllib.error.URLError(ssl.SSLCertVerificationError("certificate verify failed"))

    monkeypatch.setattr(ghapi._OPENER, "open", refuse)

    with pytest.raises(ghapi.TransportError) as caught:
        ghapi.HttpTransport("secret").send("GET", "user", None)

    assert not caught.value.transient
