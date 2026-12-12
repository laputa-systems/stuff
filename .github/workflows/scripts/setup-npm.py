#!/usr/bin/env python3
"""Install the npm release the musl image pins, for a host whose Node ships no npm.

usage: setup-npm.py DESTINATION

The version and registry integrity come from deploy/musl-linux.Dockerfile, so macOS and the
musl image run the same npm. The tarball is checked and unpacked by deploy/fetch-npm-tarball.py
into DESTINATION/npm, and DESTINATION/bin/npm runs it on the node first on PATH. The bin
directory is printed, and appended to GITHUB_PATH when that is set.
"""

import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
DOCKERFILE = ROOT / "deploy/musl-linux.Dockerfile"
FETCH = ROOT / "deploy/fetch-npm-tarball.py"


def pins(dockerfile: str) -> tuple[str, str]:
    """Return the npm version and integrity the musl image's ARG lines pin."""
    found = dict(re.findall(r"^ARG (NPM_VERSION|NPM_INTEGRITY)=(\S+)$", dockerfile, re.MULTILINE))
    if set(found) != {"NPM_VERSION", "NPM_INTEGRITY"}:
        raise ValueError(f"{DOCKERFILE} must pin NPM_VERSION and NPM_INTEGRITY")
    return found["NPM_VERSION"], found["NPM_INTEGRITY"]


def write_launcher(package: Path, bin_dir: Path) -> Path:
    bin_dir.mkdir(parents=True)
    launcher = bin_dir / "npm"
    launcher.write_text(f'#!/bin/sh\nexec node "{package}/bin/npm-cli.js" "$@"\n')
    launcher.chmod(0o755)
    return launcher


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    destination = Path(argv[1]).resolve()
    version, integrity = pins(DOCKERFILE.read_text())
    package = destination / "npm"
    url = f"https://registry.npmjs.org/npm/-/npm-{version}.tgz"
    subprocess.run([sys.executable, str(FETCH), url, integrity, str(package)], check=True)
    launcher = write_launcher(package, destination / "bin")
    reported = subprocess.run([str(launcher), "--version"], check=True, capture_output=True, text=True).stdout.strip()
    if reported != version:
        print(f"setup-npm: {launcher} reports {reported!r}, want {version}", file=sys.stderr)
        return 1
    github_path = os.environ.get("GITHUB_PATH")
    if github_path:
        with open(github_path, "a") as path:
            path.write(f"{launcher.parent}\n")
    print(launcher.parent)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
