from __future__ import annotations

import sys
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from repomod import mirror as mirror_module


def print_mirror_failure(failure: str) -> None:
    print(f"failed {failure}", file=sys.stderr, flush=True)


def print_mirror_report(report: mirror_module.Report) -> None:
    """Print what was published and what is still not served; failures were printed as they happened."""
    if report.published:
        print(f"published {len(report.published)} versions to stuff")
    for package in sorted(
        report.unserved,
        key=lambda package: (package.ecosystem.value, package.name, package.version),
    ):
        print(f"not served after publishing: {package.label}", file=sys.stderr)
