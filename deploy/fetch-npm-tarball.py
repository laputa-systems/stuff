#!/usr/bin/env python3
"""Download one npm registry tarball, check its integrity, and unpack it.

usage: fetch-npm-tarball.py URL INTEGRITY DESTINATION

INTEGRITY is the registry's `sha512-<base64>` value for the tarball. The tarball's
`package/` prefix is stripped, and DESTINATION must not exist yet.
"""

import base64
import hashlib
import io
import sys
import tarfile
import urllib.request
from pathlib import Path


def main(argv: list[str]) -> int:
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    url, integrity, destination = argv[1], argv[2], Path(argv[3])
    if not url.startswith("https://"):
        print(f"fetch-npm-tarball: refusing a non-HTTPS URL: {url}", file=sys.stderr)
        return 2
    algorithm, _, expected = integrity.partition("-")
    if algorithm != "sha512":
        print(f"fetch-npm-tarball: integrity must be sha512-...: {integrity}", file=sys.stderr)
        return 2
    with urllib.request.urlopen(url, timeout=120) as response:
        body = response.read()
    actual = base64.b64encode(hashlib.sha512(body).digest()).decode()
    if actual != expected:
        print(f"fetch-npm-tarball: {url} has integrity sha512-{actual}, not {integrity}", file=sys.stderr)
        return 1
    destination.mkdir(parents=True)
    with tarfile.open(fileobj=io.BytesIO(body), mode="r:gz") as archive:
        for member in archive.getmembers():
            prefix, _, name = member.name.partition("/")
            if prefix != "package" or not name:
                continue
            member.name = name
            archive.extract(member, destination, filter="data")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
