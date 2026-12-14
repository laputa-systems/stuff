"""A plain-HTTP GitHub origin that must never receive a token."""

from __future__ import annotations

from collections.abc import Generator
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
from typing import override

import pytest

# A spelling of 127.0.0.1 that resolves there but is not one of the loopback names a token may
# be sent to over plain HTTP, so a request that leaks still arrives at this server.
EXPOSED_HOST = "127.1"


@contextmanager
def exposed_origin(monkeypatch: pytest.MonkeyPatch) -> Generator[tuple[str, list[str]]]:
    """Configure a token and an exposed origin; yield the origin and every request it received."""
    received: list[str] = []

    class Handler(BaseHTTPRequestHandler):
        def record(self) -> None:
            received.append(f"{self.command} {self.path} {self.headers.get('Authorization')}")
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_GET(self) -> None:
            self.record()

        def do_POST(self) -> None:
            self.record()

        @override
        def log_message(self, format: str, *args: object) -> None:
            pass

    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server, monkeypatch.context() as context:
        origin = f"http://{EXPOSED_HOST}:{server.server_port}"
        context.setenv("GITHUB_API_URL", origin)
        context.setenv("GH_TOKEN", "synthetic-test-token")
        thread = Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield origin, received
        finally:
            server.shutdown()
            thread.join(timeout=5)
            assert not thread.is_alive()
