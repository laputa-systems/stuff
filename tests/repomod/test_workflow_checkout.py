from __future__ import annotations

import shutil
from pathlib import Path

import pytest
from fix_helpers import git, initialize_repository

from repomod.fix import fix_repository
from repomod.rules import rules
from repomod.types import Finding, RepoId, Repository

_RULE = "workflow-script-checkout"
_REVIEW = "; review repository, ref, path, conditions, workspace, and step effects before adding or changing checkout"
_ABSENT = "; no later checkout candidate was recognized in this job"
_LATER = "; a later checkout candidate is present in this job"
_MESSAGE = "workflow step runs a repository script before checkout" + _ABSENT + _REVIEW
_ACTION_MESSAGE = "workflow step uses a local action before checkout" + _ABSENT + _REVIEW
# Release workflows as they stood before and after joshuarli/shck#51 (merge e8dbe8f7) and
# laputa-systems/chromium-build e97ae9e: the preflight job ran the green-CI gate script with no checkout.
_FIXTURES = Path(__file__).parent / "fixtures" / "workflow_checkout"


def _findings(root: Path, *tags: str) -> list[Finding]:
    rule = next(rule for rule in rules() if rule.id == _RULE)
    repository = Repository(RepoId("owner", "repo"), tags or ("tool", "rust"))
    assert rule.applies_to.matches(repository.tags)
    return rule.check(root, repository)


def _install(root: Path, fixture: str, name: str) -> None:
    target = root / ".github" / "workflows" / name
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(_FIXTURES / fixture, target)


def _workflow(root: Path, jobs: str, *, name: str = "ci.yml") -> None:
    path = root / ".github" / "workflows" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("on: push\njobs:\n" + jobs, encoding="utf-8")


def _job(steps: str, *, name: str = "gate", extra: str = "") -> str:
    return f"  {name}:\n    runs-on: ubuntu-26.04\n{extra}    steps:\n{steps}"


def _lines(findings: list[Finding]) -> list[tuple[str | None, int | None, str]]:
    return [(finding.file, finding.line, finding.message) for finding in findings]


@pytest.mark.parametrize(
    ("fixture", "name", "line"),
    [
        ("shck-release-before.yml", "release.yml", 44),
        ("chromium-build-release-linux-before.yml", "release-linux.yml", 40),
    ],
)
def test_green_ci_gate_before_checkout_is_reported(tmp_path: Path, fixture: str, name: str, line: int) -> None:
    _install(tmp_path, fixture, name)

    assert _lines(_findings(tmp_path)) == [(f".github/workflows/{name}", line, _MESSAGE)]


@pytest.mark.parametrize(
    ("fixture", "name"),
    [
        ("shck-release-after.yml", "release.yml"),
        ("chromium-build-release-linux-after.yml", "release-linux.yml"),
    ],
)
def test_green_ci_gate_after_checkout_is_clean(tmp_path: Path, fixture: str, name: str) -> None:
    _install(tmp_path, fixture, name)

    assert _findings(tmp_path) == []


def test_fork_repository_is_reported_in_every_workflow(tmp_path: Path) -> None:
    _install(tmp_path, "shck-release-before.yml", "prerelease.yml")
    _install(tmp_path, "chromium-build-release-linux-before.yml", "upstream-release.yml")

    findings = _findings(tmp_path, "tool", "go", "fork")

    assert _lines(findings) == [
        (".github/workflows/prerelease.yml", 44, _MESSAGE),
        (".github/workflows/upstream-release.yml", 40, _MESSAGE),
    ]


@pytest.mark.parametrize(
    "command",
    [
        "./ci/gate",
        "scripts/check.py --strict",
        "sh .github/workflows/scripts/require-green-ci.sh",
        "bash -euo pipefail scripts/gate.sh",
        "bash -o pipefail scripts/gate.sh",
        "python3 tools/gate.py",
        "source ./env.sh",
        ". scripts/env.sh",
        "VAR=1 ./gate.sh",
        "set -e; ./gate.sh",
        "if ./gate.sh; then echo ok; fi",
        'bash "$GITHUB_WORKSPACE/scripts/gate.sh"',
        '"${GITHUB_WORKSPACE}/scripts/gate.sh"',
        "${{ github.workspace }}/scripts/gate.sh",
        "cd /tmp && $GITHUB_WORKSPACE/scripts/gate.sh",
    ],
)
def test_repository_script_forms_are_reported(tmp_path: Path, command: str) -> None:
    _workflow(tmp_path, _job(f"      - name: Gate\n        run: {command}\n"))

    assert _lines(_findings(tmp_path)) == [(".github/workflows/ci.yml", 6, _MESSAGE)]


def test_block_run_is_reported_at_its_step(tmp_path: Path) -> None:
    _workflow(tmp_path, _job("      - name: Gate\n        run: |\n          echo start\n          ./gate.sh\n"))

    assert _lines(_findings(tmp_path)) == [(".github/workflows/ci.yml", 6, _MESSAGE)]


def test_checkout_in_another_job_does_not_count(tmp_path: Path) -> None:
    _workflow(
        tmp_path,
        _job("      - uses: actions/checkout@pin\n      - run: ./gate.sh\n", name="build")
        + _job("      - run: ./gate.sh\n", name="publish"),
    )

    assert _lines(_findings(tmp_path)) == [(".github/workflows/ci.yml", 11, _MESSAGE)]


@pytest.mark.parametrize("checkout", ["before", "after", "absent"])
def test_local_action_needs_workspace_checkout(tmp_path: Path, checkout: str) -> None:
    local = "      - run: echo gate\n      - name: Local gate\n        uses: './gate'\n"
    checkout_step = "      - uses: actions/checkout@pin\n"
    steps = (checkout_step if checkout == "before" else "") + local
    if checkout == "after":
        steps += checkout_step
    _workflow(tmp_path, _job(steps))

    findings = _findings(tmp_path)
    message = _ACTION_MESSAGE.replace(_ABSENT, _LATER) if checkout == "after" else _ACTION_MESSAGE
    assert _lines(findings) == ([] if checkout == "before" else [(".github/workflows/ci.yml", 7, message)])
    assert all(not finding.fixable for finding in findings)


@pytest.mark.parametrize(
    "steps",
    [
        "      - uses: $/.github/actions/gate\n"
        "      - uses: owner/repo/path/to/action@pin\n"
        "      - uses: docker://alpine:3.23\n",
        "      - uses: actions/download-artifact@pin\n"
        "      - uses: ./.github/actions/gate\n",
        "      - run: |\n"
        "          mkdir -p .github/actions/gate\n"
        "          printf '%s\\n' '{runs: {using: composite, steps: []}}' > .github/actions/gate/action.yml\n"
        "      - uses: ./.github/actions/gate\n",
        "      - run: printf '%s\\n' '{\"runs\":{\"using\":\"composite\",\"steps\":[]}}' > ./action.yaml\n"
        "      - uses: ./\n",
    ],
    ids=["checkout-free-actions", "downloaded-action", "generated-action", "generated-root-action"],
)
def test_actions_without_a_checkout_requirement_are_clean(tmp_path: Path, steps: str) -> None:
    _workflow(tmp_path, _job(steps))

    assert _findings(tmp_path) == []


@pytest.mark.parametrize(
    "earlier",
    [
        "      - run: echo 'using .github/actions/gate/ later'\n",
        "      - run: printf '%s' 'example > .github/actions/gate/action.yml'\n",
        "      - run: printf '%s' 'test' > .github/actions/gate/readme.txt\n",
        "      - run: printf '%s' 'test' > .github/actions/gate/child/action.yml\n",
        "      - run: printf '%s' 'test' > .github/actions/gate/action.yml\n"
        "        working-directory: elsewhere\n",
        "      - if: ${{ false }}\n"
        "        run: printf '%s' 'test' > .github/actions/gate/action.yml\n",
        "      - run: >\n"
        "          mkdir -p .github/actions/gate\n"
        "          printf '%s' 'test' > .github/actions/gate/action.yml\n",
    ],
    ids=["log", "quoted-redirection", "wrong-file", "child-action", "other-directory", "conditional", "folded-run"],
)
def test_earlier_step_without_a_manifest_write_still_reports(tmp_path: Path, earlier: str) -> None:
    _workflow(tmp_path, _job(earlier + "      - uses: ./.github/actions/gate\n"))

    assert _lines(_findings(tmp_path)) == [(".github/workflows/ci.yml", 6 + earlier.count("\n"), _ACTION_MESSAGE)]


@pytest.mark.parametrize(
    "command",
    [
        "echo ./gate.sh",
        "gh api repos/owner/repo --jq .default_branch",
        "sh -c './gate.sh'",
        "bash -ec ./gate.sh",
        "python3 -m pip install tools/gate.py",
        "python3 -c 'print(1)'",
        "/usr/local/bin/entrypoint.sh",
        "sh /opt/tool/run.sh",
        "source ~/.cargo/env",
        ". /etc/os-release",
        "../outside.sh",
        "./$TOOL",
        "cd /tmp && ./configure",
        "cat > note.txt <<'EOF'\n          ./gate.sh\n          EOF",
    ],
)
def test_commands_that_run_no_repository_script_are_clean(tmp_path: Path, command: str) -> None:
    _workflow(tmp_path, _job(f"      - run: |\n          {command}\n"))

    assert _findings(tmp_path) == []


@pytest.mark.parametrize(
    "earlier",
    [
        "      - run: printf 'exit 0\\n' > gate.sh\n",
        "      - run: curl -fsSL -o tools/gate.sh https://example.test/gate.sh\n",
        "      - uses: actions/download-artifact@pin\n",
        "      - uses: actions/download-artifact@pin\n        with:\n          name: dist\n",
        "      - uses: actions/cache/restore@pin\n        with:\n          path: other\n          key: k\n",
        "      - run: gh release download v1 --pattern '*.tar.xz'\n",
        "      - run: tar -xf bundle.tar\n",
        "      - run: git clone --depth=1 \"$GITHUB_SERVER_URL/$GITHUB_REPOSITORY.git\" .\n",
        "      - uses: actions/checkout@pin\n",
        "      - uses: laputa-systems/checkout@pin\n",
    ],
)
def test_scripts_an_earlier_step_provides_are_clean(tmp_path: Path, earlier: str) -> None:
    _workflow(tmp_path, _job(earlier + "      - run: sh tools/gate.sh && ./gate.sh\n"))

    assert _findings(tmp_path) == []


def test_script_created_earlier_in_the_same_run_is_clean(tmp_path: Path) -> None:
    _workflow(
        tmp_path,
        _job("      - run: |\n          curl -fsSL -o gate.sh https://example.test/gate.sh\n          sh gate.sh\n"),
    )

    assert _findings(tmp_path) == []


def test_reusable_workflow_job_is_clean(tmp_path: Path) -> None:
    _workflow(
        tmp_path,
        "  call:\n    uses: ./.github/workflows/release.yml\n    with:\n      run: ./gate.sh\n",
    )

    assert _findings(tmp_path) == []


@pytest.mark.parametrize(
    ("extra", "step_keys"),
    [
        ("", "        working-directory: /opt/tool\n"),
        ("    defaults:\n      run:\n        working-directory: build\n", ""),
        ("", "        shell: python\n"),
        ("", "        shell: pwsh\n"),
    ],
)
def test_unknown_base_or_non_shell_steps_are_clean(tmp_path: Path, extra: str, step_keys: str) -> None:
    _workflow(tmp_path, _job(f"      - run: ./gate.sh\n{step_keys}", extra=extra))

    assert _findings(tmp_path) == []


def test_workspace_working_directory_still_reports(tmp_path: Path) -> None:
    _workflow(tmp_path, _job("      - run: ./gate.sh\n        working-directory: ${{ github.workspace }}\n"))

    assert _lines(_findings(tmp_path)) == [(".github/workflows/ci.yml", 6, _MESSAGE)]


def test_workflow_symlink_is_operational(tmp_path: Path) -> None:
    workflows = tmp_path / ".github" / "workflows"
    workflows.mkdir(parents=True)
    (workflows / "ci.yml").symlink_to(tmp_path / "elsewhere.yml")

    findings = _findings(tmp_path)

    assert [(finding.kind, finding.file) for finding in findings] == [("operational", ".github/workflows/ci.yml")]


@pytest.mark.parametrize("intervening", [
    "      - run: echo secret >> $GITHUB_ENV\n",
    "      - id: config\n        run: echo ref=other >> $GITHUB_OUTPUT\n",
    "      - uses: third-party/action@pin\n",
    "      - if: ${{ always() }}\n        run: echo conditional\n",
])
def test_later_checkout_is_only_a_manual_candidate(tmp_path: Path, intervening: str) -> None:
    _workflow(tmp_path, _job(
        "      - run: ./gate.sh\n" + intervening
        + "      - uses: actions/checkout@pin\n"
          "        if: ${{ steps.config.outputs.ref != '' }}\n"
          "        with:\n          repository: other/repo\n          ref: ${{ steps.config.outputs.ref }}\n"
          "          path: nested\n"
    ))
    before = (tmp_path / ".github/workflows/ci.yml").read_bytes()
    rule = next(rule for rule in rules() if rule.id == _RULE)
    findings = _findings(tmp_path)
    assert _lines(findings) == [(".github/workflows/ci.yml", 6, _MESSAGE.replace(_ABSENT, _LATER))]
    assert all(not finding.fixable for finding in findings)
    assert rule.fix is None
    assert _findings(tmp_path) == findings
    assert (tmp_path / ".github/workflows/ci.yml").read_bytes() == before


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


def test_guidance_is_stable_when_step_lines_shift(tmp_path: Path) -> None:
    steps = "      - run: ./gate.sh\n      - uses: actions/checkout@pin\n"
    _workflow(tmp_path, _job(steps))
    before = _findings(tmp_path)[0]
    _workflow(tmp_path, _job("      - run: echo unrelated\n" + steps))
    after = _findings(tmp_path)[0]
    assert before.line is not None
    assert after.line == before.line + 1
    assert after.message == before.message == _MESSAGE.replace(_ABSENT, _LATER)
    assert not after.fixable
