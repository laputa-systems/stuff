#!/usr/bin/env python3
"""Install the XSH release pinned in fleet/xsh-runtime.toml onto PATH for CI."""

from __future__ import annotations

import os
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from repomod import xsh_runtime


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: install-xsh.py DESTINATION")
    destination = Path(sys.argv[1]).absolute()
    destination.mkdir(parents=True, exist_ok=True)
    source = xsh_runtime.executable()
    descriptor, staged_name = tempfile.mkstemp(prefix=".xsh-", dir=destination)
    staged = Path(staged_name)
    try:
        with os.fdopen(descriptor, "wb") as output, source.open("rb") as runtime:
            shutil.copyfileobj(runtime, output)
        staged.chmod(0o755)
        staged.replace(destination / "xsh")
    finally:
        staged.unlink(missing_ok=True)
    github_path = os.environ.get("GITHUB_PATH")
    if github_path:
        with open(github_path, "a", encoding="utf-8") as path:
            path.write(f"{destination}\n")
    print(f"installed XSH release into {destination}", file=sys.stderr)


if __name__ == "__main__":
    main()
