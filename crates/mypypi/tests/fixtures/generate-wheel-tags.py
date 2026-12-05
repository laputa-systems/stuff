#!/usr/bin/env python3
"""Regenerate wheel_tags.json from packaging.tags (packaging 25.0).

Usage: uv run --with packaging==25.0 --python 3.15 python generate-wheel-tags.py > wheel_tags.json
"""

import json
import sys

from packaging.tags import compatible_tags, cpython_tags, mac_platforms

# The fleet platform floor: musl Linux on x86-64 and aarch64, and macOS on Apple silicon.
CASES = [
    ("3.15", "linux-musl-x86_64"),
    ("3.15", "linux-musl-aarch64"),
    ("3.15", "macos-arm64"),
    ("3.11", "linux-musl-x86_64"),
]


def musl_platforms(arch: str) -> list[str]:
    return [f"musllinux_1_{minor}_{arch}" for minor in (2, 1, 0)]


def main() -> None:
    cases = []
    for python, platform in CASES:
        major, minor = map(int, python.split("."))
        arch = platform.rsplit("-", 1)[1]
        if platform.startswith("macos-"):
            platforms = list(mac_platforms((15, 0), arch))
        else:
            platforms = musl_platforms(arch)
        tags = [str(tag) for tag in cpython_tags((major, minor), abis=[f"cp{major}{minor}"], platforms=platforms)]
        tags += [str(tag) for tag in compatible_tags((major, minor), interpreter=f"cp{major}{minor}", platforms=platforms)]
        cases.append(
            {
                "python": python,
                "platform": platform,
                "platforms": platforms,
                "tags": tags,
            }
        )
    json.dump({"packaging": "25.0", "cases": cases}, sys.stdout, indent=2)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
