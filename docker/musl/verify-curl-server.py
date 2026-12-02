#!/opt/laputa/cpython/bin/python3.15
from __future__ import annotations

import functools
import http.server
import ssl
import sys
from pathlib import Path


if not ssl.OPENSSL_VERSION.startswith("Rustls "):
    raise SystemExit(f"verification peer did not use owned Rustls: {ssl.OPENSSL_VERSION}")

handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[2])
server = http.server.HTTPServer(("127.0.0.1", 18443), handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/tls-fixtures/server-chain.pem")
server.socket = context.wrap_socket(server.socket, server_side=True)
Path(sys.argv[1]).touch()
print(f"TLS peer backend: {ssl.OPENSSL_VERSION}", flush=True)
server.serve_forever(poll_interval=0.05)
