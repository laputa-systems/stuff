from __future__ import annotations

from pathlib import Path

from fix_helpers import git, initialize_repository

from repomod.fix import fix_repository
from repomod.rules import rules

_RULE = "workflow-script-checkout"
_REVIEW = "; review repository, ref, path, conditions, workspace, and step effects before adding or changing checkout"
_ABSENT = "; no later checkout candidate was recognized in this job"
_LATER = "; a later checkout candidate is present in this job"
_MESSAGE = "workflow step runs a repository script before checkout" + _ABSENT + _REVIEW


def _workflow(root: Path, jobs: str, *, name: str = "ci.yml") -> None:
    path = root / ".github" / "workflows" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("on: push\njobs:\n" + jobs, encoding="utf-8")


def _job(steps: str, *, name: str = "gate", extra: str = "") -> str:
    return f"  {name}:\n    runs-on: ubuntu-26.04\n{extra}    steps:\n{steps}"


def test_manual_fix_roundtrip_preserves_workflow(tmp_path: Path, git_environment: None) -> None:
    catalog, repository, path, _ = initialize_repository(tmp_path)
    _workflow(path, _job("      - run: ./gate.sh\n      - uses: actions/checkout@pin\n"))
    workflow = path / ".github/workflows/ci.yml"
    git("add", ".github/workflows/ci.yml", cwd=path)
    git("commit", "-m", "add fixture", cwd=path)
    git("push", cwd=path)
    base = git("rev-parse", "HEAD", cwd=path).stdout.strip()
    before = workflow.read_bytes()
    rule = next(rule for rule in rules() if rule.id == _RULE)
    for _ in range(2):
        outcome = fix_repository(catalog, repository, (rule,), "main")
        assert outcome.commits == []
        assert outcome.branch is None
        assert outcome.failures == [(_RULE, "policy violations need manual review: .github/workflows/ci.yml: "
                                    + _MESSAGE.replace(_ABSENT, _LATER))]
        assert workflow.read_bytes() == before
        assert git("rev-parse", "HEAD", cwd=path).stdout.strip() == base
        assert git("status", "--porcelain", cwd=path).stdout == ""
