#!/opt/laputa/cpython/bin/python3.15
from __future__ import annotations

import http.server
import ssl
import sys
from pathlib import Path


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, format: str, *args: object) -> None:
        pass


if not ssl.OPENSSL_VERSION.startswith("Rustls "):
    raise SystemExit(f"verification peer did not use owned Rustls: {ssl.OPENSSL_VERSION}")

server = http.server.HTTPServer(("127.0.0.1", 18443), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/tls-fixtures/server-chain.pem")
server.socket = context.wrap_socket(server.socket, server_side=True)
Path(sys.argv[1]).touch()
print(f"TLS peer backend: {ssl.OPENSSL_VERSION}", flush=True)
server.serve_forever(poll_interval=0.05)
