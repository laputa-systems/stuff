#!/usr/bin/env python3
import hashlib
import os
import tarfile
import urllib.request
from pathlib import Path

URL = "https://github.com/WebAssembly/binaryen/releases/download/version_133/binaryen-version_133-x86_64-linux.tar.gz"
SHA256 = "2dc9c7813f5375db93d96ead4b78222fcc3e2677bbb832297af4797782a37489"


def install(archive: bytes, destination: Path, github_path: Path) -> None:
    if hashlib.sha256(archive).hexdigest() != SHA256:
        raise ValueError("Binaryen archive checksum mismatch")
    archive_path = destination / "binaryen.tar.gz"
    archive_path.write_bytes(archive)
    with tarfile.open(archive_path, "r:gz") as tar:
        tar.extractall(destination, filter="data")
    with github_path.open("a") as path:
        path.write(f"{destination / 'binaryen-version_133/bin'}\n")


def main() -> None:
    with urllib.request.urlopen(URL, timeout=60) as response:
        archive = response.read()
    install(archive, Path(os.environ["RUNNER_TEMP"]), Path(os.environ["GITHUB_PATH"]))


if __name__ == "__main__":
    main()
