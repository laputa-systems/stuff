"""Record the Python engine's findings for each parity case, as the golden the XSH port must match.

Each case is tests/parity/<rule>/<case>/ with a case.toml (repository, tags, git,
[symlinks] of link = target), a tree/ copied as the checkout, an optional outside/ copied beside
it, and the recorded findings.json. Recording refuses a rule that already runs natively, because
its findings would come from XSH and prove nothing.

Usage: uv run python tests/parity/record.py [RULE ...]
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
import tomllib
from dataclasses import asdict
from pathlib import Path

from repomod.rules import rules
from repomod.rules.native_bridge import is_native
from repomod.types import RepoId, Repository, Rule

CASES = Path(__file__).resolve().parent


def materialize(case: Path, scratch: Path) -> tuple[Path, Repository]:
    """Build the case's checkout under scratch and return it with the case's repository."""
    spec = tomllib.loads((case / "case.toml").read_text(encoding="utf-8"))
    root = scratch / "repo"
    shutil.copytree(case / "tree", root, symlinks=True)
    if (case / "outside").is_dir():
        shutil.copytree(case / "outside", scratch / "outside", symlinks=True)
    if spec.get("git", False):
        subprocess.run(["git", "init", "-q", str(root)], check=True)
        subprocess.run(["git", "add", "--", "."], cwd=root, check=True)
    for link, target in spec.get("symlinks", {}).items():
        path = root / link
        path.parent.mkdir(parents=True, exist_ok=True)
        path.symlink_to(target)
    return root, Repository(RepoId.parse(spec["repository"]), tuple(spec["tags"]))


def record(rule: Rule, case: Path) -> None:
    with tempfile.TemporaryDirectory() as scratch:
        root, repository = materialize(case, Path(scratch))
        findings = [asdict(finding) for finding in rule.check(root, repository)]
    text = json.dumps(findings, indent=2, sort_keys=True) + "\n"
    (case / "findings.json").write_text(text, encoding="utf-8")


def main(selected: list[str]) -> int:
    registry = {rule.id: rule for rule in rules()}
    names = selected or sorted(path.name for path in CASES.iterdir() if path.is_dir())
    for name in names:
        rule = registry.get(name)
        if rule is None:
            print(f"record: no Python rule {name}", file=sys.stderr)
            return 2
        if is_native(rule):
            print(f"record: {name} already runs natively; its goldens stay as recorded", file=sys.stderr)
            return 2
        for case in sorted(path for path in (CASES / name).iterdir() if path.is_dir()):
            record(rule, case)
            print(f"recorded {name}/{case.name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
