from __future__ import annotations

import http.server
import json
import os
import shutil
import ssl
import subprocess
import sys
import threading
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / ".github/workflows/scripts/require-green-ci.sh"
ARGS = {"GITHUB_REPOSITORY": "test/repo", "SHA": "commit", "WORKFLOW": "release"}

SUCCESS = {"name": "ci", "event": "push", "status": "completed", "conclusion": "success"}
OPTIONAL = {"name": "ci", "event": "workflow_dispatch", "status": "queued", "conclusion": None}
RELEASE = {"name": "release", "event": "workflow_dispatch", "status": "in_progress", "conclusion": None}


@pytest.mark.parametrize(("verdict", "status"), [
    ("green", 0),
    ("no CI runs on this commit", 1),
    ("red or incomplete CI", 1),
    ("", 1),
])
def test_release_preflight_needs_only_gh(tmp_path: Path, verdict: str, status: int) -> None:
    gh = tmp_path / "gh"
    gh.write_text(
        '#!/bin/sh\n'
        'test "$1" = api && test "$2" = --method && test "$3" = GET && '
        'test "$4" = repos/test/repo/actions/runs && test "$6" = head_sha=commit && '
        'test "$8" = per_page=100 && test "${10}" = exclude_pull_requests=true && '
        'test "${11}" = --jq || exit 98\n'
        'printf "%s\\n" "$FAKE_VERDICT"\n',
        encoding="utf-8",
    )
    gh.chmod(0o755)
    # No jq, Python, or other helper on the entrypoint's PATH.
    result = subprocess.run(
        ["/bin/sh", str(SCRIPT)], env=dict(ARGS, PATH=str(tmp_path), FAKE_VERDICT=verdict),
        capture_output=True, text=True, check=False, timeout=5,
    )
    assert result.returncode == status, result.stdout + result.stderr
    assert result.stdout == f"{verdict}\n"


@pytest.mark.skipif(sys.platform != "linux" or not shutil.which("gh") or not shutil.which("openssl"),
                    reason="requires existing hosted Linux gh and openssl binaries")
def test_real_gh_rejects_invalid_ci_and_ignores_only_optional_runs(tmp_path: Path) -> None:
    cert, key = tmp_path / "cert", tmp_path / "key"
    subprocess.run(
        ["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
         "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
         "-keyout", str(key), "-out", str(cert)],
        check=True, capture_output=True, timeout=15,
    )
    payload: bytes = b""
    requests: list[tuple[str, dict[str, list[str]], str | None]] = []

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            url = urlsplit(self.path)
            requests.append((url.path, parse_qs(url.query), self.headers.get("Authorization")))
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, _message: str, *args: object) -> None:
            pass

    with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
        transport = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        transport.load_cert_chain(cert, key)
        server.socket = transport.wrap_socket(server.socket, server_side=True)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            env = dict(
                ARGS, PATH=os.environ["PATH"], HOME=str(tmp_path), GH_CONFIG_DIR=str(tmp_path),
                GH_HOST=f"127.0.0.1:{server.server_port}", GH_PROMPT_DISABLED="1",
                GH_ENTERPRISE_TOKEN="fixture-only-token", SSL_CERT_FILE=str(cert),
            )
            cases = [
                ([SUCCESS, OPTIONAL, RELEASE], 0, "green"),
                ([{**OPTIONAL, "status": "completed", "conclusion": "failure"}], 1, "no CI runs on this commit"),
                (
                    [{**SUCCESS, "conclusion": "failure"}, {**OPTIONAL, "conclusion": "success"}],
                    1, "red or incomplete CI",
                ),
                ([{**OPTIONAL, "name": "other"}], 1, "red or incomplete CI"),
                ([{**SUCCESS, "conclusion": "skipped"}, {**SUCCESS, "conclusion": "neutral"}], 0, "green"),
                ([{**SUCCESS, "status": "queued", "conclusion": None}], 1, "red or incomplete CI"),
                ([], 1, "no CI runs on this commit"),
                ([SUCCESS, {"name": "release"}], 1, "invalid CI run record"),
                ([{**SUCCESS, "conclusion": True}], 1, "invalid CI run record"),
                ([{**SUCCESS, "name": 1}], 1, "invalid CI run record"),
                ([{**SUCCESS, "event": None}], 1, "invalid CI run record"),
                ([{**SUCCESS, "status": []}], 1, "invalid CI run record"),
                ([{k: v for k, v in SUCCESS.items() if k != "conclusion"}], 1, "invalid CI run record"),
                ([None], 1, "invalid CI run record"),
                (None, 1, "invalid CI run list"),
                ({}, 1, "invalid CI run list"),
                (b"{}", 1, "invalid CI run list"),
                ({"workflow_runs": [SUCCESS]}, 1, "invalid CI run count"),
                ({"total_count": "1", "workflow_runs": [SUCCESS]}, 1, "invalid CI run count"),
                ({"total_count": -1, "workflow_runs": []}, 1, "invalid CI run count"),
                ({"total_count": 1.5, "workflow_runs": [SUCCESS]}, 1, "invalid CI run count"),
                ({"total_count": 2, "workflow_runs": [SUCCESS]}, 1, "invalid incomplete CI run page"),
                ({"total_count": 101, "workflow_runs": [SUCCESS] * 100}, 0, "green"),
                (b"green", 1, "invalid character"),
            ]
            for data, expected, message in cases:
                if isinstance(data, bytes):
                    payload = data
                else:
                    body = data if isinstance(data, dict) and "workflow_runs" in data else {
                        "workflow_runs": data, "total_count": len(data) if isinstance(data, list) else 0,
                    }
                    payload = json.dumps(body).encode()
                result = subprocess.run(
                    ["/bin/sh", str(SCRIPT)], env=env, capture_output=True, text=True, timeout=10, check=False,
                )
                assert result.returncode == expected, (data, result.stdout, result.stderr)
                stream = result.stderr if message.startswith("invalid") else result.stdout
                assert message in stream, (data, result.stdout, result.stderr)
            assert requests == [
                ("/api/v3/repos/test/repo/actions/runs",
                 {"head_sha": ["commit"], "per_page": ["100"], "exclude_pull_requests": ["true"]},
                 "token fixture-only-token")
            ] * len(cases)
        finally:
            server.shutdown()
            thread.join(timeout=5)
