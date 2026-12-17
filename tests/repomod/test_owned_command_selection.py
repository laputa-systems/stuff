from __future__ import annotations

import json
from pathlib import Path

import pytest
from action_lock_fakes import write_action_lock

from repomod import paths
from repomod.rules import actions, rules
from repomod.rules.actions import Pin
from repomod.rules.tools_lock import _load_policy
from repomod.types import Finding, RepoId, Repository, Rule

_SHA = "a" * 40
_WORKFLOW = "on: pull_request\njobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n"
_SETUP = (
    f"      - uses: laputa-systems/buildlib/setup@{_SHA}\n"
    "        with:\n"
    "          tools: git llvm cpython\n"
    "          lock: .github/tools.lock.json\n"
)
_COMMANDS = "      - run: |\n          git rev-parse HEAD\n          clang --version\n          python3 -V\n"
_TEST_REPOSITORY = RepoId("owner", "repo")


@pytest.fixture(autouse=True)
def buildlib_action_pin(tmp_path_factory: pytest.TempPathFactory, monkeypatch: pytest.MonkeyPatch) -> None:
    directory = tmp_path_factory.mktemp("policies")
    policy = directory / "policy"
    policy.mkdir()
    for name in ("tools-lock.toml", "owned-tools.toml"):
        (policy / name).write_bytes((paths.POLICY / name).read_bytes())
    (policy / "actions.toml").write_text(
        f'[actions."laputa-systems/buildlib"]\nchannel = "v0"\nversion = "v0.15.0"\nsha = "{_SHA}"\n'
    )
    monkeypatch.setattr(paths, "CATALOG", directory / "catalog.toml")


pytestmark = pytest.mark.usefixtures("workflow_checkout")


def _findings(
    root: Path, steps: str, *, lock: bool = False, repo: RepoId = _TEST_REPOSITORY,
) -> list[Finding]:
    path = root / ".github" / "workflows" / "ci.yml"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(_WORKFLOW + steps, encoding="utf-8")
    if lock:
        approved = _load_policy()
        document = {"schema": 1, "tools": {tool: approved[tool] for tool in ("git", "llvm", "cpython")}}
        (root / ".github" / "tools.lock.json").write_text(json.dumps(document), encoding="utf-8")
    rule = next(rule for rule in rules() if rule.id == "owned-command-selection")
    return rule.check(root, Repository(repo, ("tool",)))


def test_pinned_buildlib_setup_must_precede_owned_command(tmp_path: Path) -> None:
    assert _findings(tmp_path, _SETUP + _COMMANDS, lock=True) == []
    findings = _findings(tmp_path, _COMMANDS + _SETUP)
    assert [finding.message.split()[3] for finding in findings] == ["clang", "git", "python3"]
    assert all(finding.severity == "warning" for finding in findings)


@pytest.mark.parametrize("uses", ["./setup", "$/setup"])
def test_buildlib_can_select_its_own_setup_action(tmp_path: Path, uses: str) -> None:
    steps = _SETUP.replace(f"laputa-systems/buildlib/setup@{_SHA}", uses) + _COMMANDS

    assert _findings(tmp_path, steps, lock=True, repo=RepoId("laputa-systems", "buildlib")) == []
    assert len(_findings(tmp_path, steps, lock=True)) == 3


@pytest.mark.parametrize(
    ("ref", "locked", "accepted"),
    [("v0.15.0", _SHA, True), ("v0.15.0", "b" * 40, False), ("v0.15.0", None, False), (_SHA, None, True)],
)
def test_setup_requires_the_approved_action_commit(
    tmp_path: Path, ref: str, locked: str | None, accepted: bool
) -> None:
    if locked is not None:
        write_action_lock(tmp_path, {".github/workflows/ci.yml": {"laputa-systems/buildlib@v0.15.0": locked}})

    findings = _findings(tmp_path, _SETUP.replace(_SHA, ref) + _COMMANDS, lock=True)

    assert len(findings) == (0 if accepted else 3)


@pytest.mark.parametrize("setup", [
    _SETUP.replace(_SHA, "main"),
    _SETUP.replace("        with:", "        if: false\n        with:"),
    _SETUP.replace(".github/tools.lock.json", "../tools.lock.json"),
])
def test_only_unconditional_pinned_setup_with_repo_lock_counts(tmp_path: Path, setup: str) -> None:
    assert len(_findings(tmp_path, setup + _COMMANDS, lock=True)) == 3


def test_ignores_local_paths_and_printed_words(tmp_path: Path) -> None:
    steps = "      - run: |\n          echo 'git status'\n          ./git --help\n          command -v git\n"
    assert _findings(tmp_path, steps) == []


def test_meson_and_ninja_are_selected_by_the_gluon_pin(tmp_path: Path) -> None:
    steps = "      - run: |\n          meson setup build\n          ninja -C build\n"
    setup = _SETUP.replace("tools: git llvm cpython", "tools: gluon")
    path = tmp_path / ".github" / "tools.lock.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"schema": 1, "tools": {"gluon": _load_policy()["gluon"]}}), encoding="utf-8")

    assert _findings(tmp_path, setup + steps) == []
    findings = _findings(tmp_path, steps + setup)
    assert [finding.message for finding in findings] == [
        "job 'verify' runs meson before buildlib/setup selects the approved release from laputa-systems/gluon; "
        "manual: the job's buildlib/setup step runs after the command; move it by hand",
        "job 'verify' runs ninja before buildlib/setup selects the approved release from laputa-systems/gluon; "
        "manual: the job's buildlib/setup step runs after the command; move it by hand",
    ]


def test_shellcheck_is_selected_by_the_shuck_pin(tmp_path: Path) -> None:
    steps = "      - run: shellcheck scripts/*.sh\n"
    setup = _SETUP.replace("tools: git llvm cpython", "tools: shuck")
    path = tmp_path / ".github" / "tools.lock.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"schema": 1, "tools": {"shuck": _load_policy()["shuck"]}}), encoding="utf-8")

    assert _findings(tmp_path, setup + steps) == []
    findings = _findings(tmp_path, steps + setup)
    assert [finding.message for finding in findings] == [
        "job 'verify' runs shellcheck before buildlib/setup selects the approved release from joshuarli/shck; "
        "manual: the job's buildlib/setup step runs after the command; move it by hand",
    ]


def test_host_launchers_from_usr_are_not_hosted_runner_commands(tmp_path: Path) -> None:
    steps = "      - run: |\n          sh -c true\n          bash -c true\n          docker version\n"

    assert _findings(tmp_path, steps) == []


def test_setup_with_a_different_release_still_reports_the_command(tmp_path: Path) -> None:
    assert _findings(tmp_path, _SETUP + _COMMANDS, lock=True) == []
    lock = tmp_path / ".github" / "tools.lock.json"
    document = json.loads(lock.read_text(encoding="utf-8"))
    document["tools"]["git"]["tag"] = "release-other"
    lock.write_text(json.dumps(document), encoding="utf-8")
    findings = _findings(tmp_path, _SETUP + _COMMANDS)
    assert len(findings) == 1
    assert "runs git before buildlib/setup selects the approved release" in findings[0].message



def _rule() -> Rule:
    return next(rule for rule in rules() if rule.id == "owned-command-selection")


def _buildlib_pin() -> Pin:
    return actions.load_pins(paths.CATALOG.parent / "policy/actions.toml")["laputa-systems/buildlib"]


def _write(root: Path, files: dict[str, str]) -> None:
    for relative, text in files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")


def _plan(root: Path) -> dict[str, str]:
    fix = _rule().fix
    assert fix is not None
    return fix(root, _REPOSITORY)


def _apply(root: Path) -> dict[str, str]:
    plan = _plan(root)
    _write(root, plan)
    return plan


_REPOSITORY = Repository(RepoId("owner", "repo"), ("tool",))
_CHECKOUT = "      - uses: actions/checkout@" + _SHA + "\n"
_PR = "on:\n  pull_request:\n  push:\n    branches: [main]\n"


def _lock(*tools: str) -> str:
    approved = _load_policy()
    return json.dumps({"schema": 1, "tools": {tool: approved[tool] for tool in tools}}, indent=2, sort_keys=True) + "\n"


def test_fixer_inserts_setup_before_the_first_command_and_locks_the_tool(tmp_path: Path) -> None:
    pin = _buildlib_pin()
    workflow = (
        _PR + "jobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + _CHECKOUT
        + "      - run: make build\n"
        + "      # The node tests\n"
        + "      - run: node --test\n"
        + "      - run: python3 -V\n"
    )
    _write(tmp_path, {".github/workflows/ci.yml": workflow})

    findings = _rule().check(tmp_path, _REPOSITORY)
    assert [(finding.message, finding.fixable) for finding in findings] == [
        ("job 'verify' runs node before buildlib/setup selects the approved release from laputa-systems/node-build",
         True),
        ("job 'verify' runs python3 before buildlib/setup selects the approved release "
         "from laputa-systems/python-build", True),
    ]
    plan = _apply(tmp_path)

    assert plan == {
        ".github/workflows/ci.yml": workflow.replace(
            "      # The node tests\n",
            f"      - uses: laputa-systems/buildlib/setup@{pin.version}\n"
            "        with:\n"
            "          tools: cpython node\n"
            "          lock: .github/tools.lock.json\n"
            "      # The node tests\n",
        ),
        ".github/tools.lock.json": _lock("cpython", "node"),
        actions.ACTION_LOCK_PATH: plan[actions.ACTION_LOCK_PATH],
    }
    assert _rule().check(tmp_path, _REPOSITORY) == []
    assert _plan(tmp_path) == {}


def test_fixer_extends_an_earlier_setup_and_bumps_its_pin_across_jobs(tmp_path: Path) -> None:
    pin = _buildlib_pin()
    old = "b" * 40
    selected = (
        f"      - uses: laputa-systems/buildlib/setup@{old} # v0.1.0\n"
        "        with:\n"
        "          tools: kache\n"
        "          lock: .github/tools.lock.json\n"
    )
    workflow = (
        _PR + "jobs:\n"
        "  extend:\n    runs-on: ubuntu-26.04-arm\n    steps:\n" + _CHECKOUT + selected
        + "      - run: git describe\n"
        "  insert:\n    runs-on: xcode-27\n    steps:\n" + _CHECKOUT
        + "      - run: jaq . file.json\n"
        "  selected:\n    runs-on: ubuntu-26.04\n    steps:\n" + _CHECKOUT
        + selected.replace("tools: kache", "tools: git")
        + "      - run: git status\n"
        "  unpinned:\n    runs-on: ubuntu-26.04\n    steps:\n" + _CHECKOUT
        + "      - run: gh pr list\n"
    )
    _write(tmp_path, {".github/workflows/ci.yml": workflow, ".github/tools.lock.json": _lock("git", "kache")})

    findings = _rule().check(tmp_path, _REPOSITORY)
    assert [(finding.message.split()[1], finding.message.split()[3], finding.fixable) for finding in findings] == [
        ("'extend'", "git", True),
        ("'insert'", "jaq", True),
        ("'selected'", "git", True),
        ("'unpinned'", "gh", False),
    ]
    assert findings[-1].message.endswith(
        "with no approved buildlib pin for joshuarli/gh; "
        "manual: buildlib has no gh tool; add one and approve a joshuarli/gh release first"
    )
    plan = _apply(tmp_path)

    expected = (
        workflow.replace(f"{old} # v0.1.0", pin.version)
        .replace("tools: kache\n", "tools: kache git\n", 1)
        .replace(
            "      - run: jaq",
            f"      - uses: laputa-systems/buildlib/setup@{pin.version}\n"
            "        with:\n"
            "          tools: jaq\n"
            "          lock: .github/tools.lock.json\n"
            "      - run: jaq",
        )
    )
    assert plan[".github/workflows/ci.yml"] == expected
    assert plan[".github/tools.lock.json"] == _lock("git", "jaq", "kache")
    assert set(plan) == {".github/workflows/ci.yml", ".github/tools.lock.json", actions.ACTION_LOCK_PATH}
    assert [finding.message.split()[3] for finding in _rule().check(tmp_path, _REPOSITORY)] == ["gh"]
    assert _plan(tmp_path) == {}


def test_job_that_already_selects_the_tool_is_left_alone(tmp_path: Path) -> None:
    workflow = _PR + "jobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + _CHECKOUT + _SETUP + _COMMANDS
    _write(tmp_path, {".github/workflows/ci.yml": workflow, ".github/tools.lock.json": _lock("git", "llvm", "cpython")})

    assert _rule().check(tmp_path, _REPOSITORY) == []
    assert _plan(tmp_path) == {}


def test_tool_with_no_approved_pin_stays_manual(tmp_path: Path) -> None:
    job = "jobs:\n  lint:\n    runs-on: ubuntu-26.04\n    steps:\n"
    workflow = _PR + job + _CHECKOUT + "      - run: gh pr list\n"
    _write(tmp_path, {".github/workflows/ci.yml": workflow})

    findings = _rule().check(tmp_path, _REPOSITORY)
    assert [(finding.message, finding.fixable) for finding in findings] == [(
        "job 'lint' runs gh with no approved buildlib pin for joshuarli/gh; "
        "manual: buildlib has no gh tool; add one and approve a joshuarli/gh release first",
        False,
    )]
    assert _plan(tmp_path) == {}


def test_shellcheck_is_fixed_with_the_approved_shuck_release(tmp_path: Path) -> None:
    job = "jobs:\n  lint:\n    runs-on: ubuntu-26.04\n    steps:\n"
    workflow = _PR + job + _CHECKOUT + "      - run: shellcheck x.sh\n"
    _write(tmp_path, {".github/workflows/ci.yml": workflow})

    assert [finding.fixable for finding in _rule().check(tmp_path, _REPOSITORY)] == [True]
    plan = _plan(tmp_path)
    assert json.loads(plan[".github/tools.lock.json"])["tools"] == {"shuck": _load_policy()["shuck"]}
    assert "          tools: shuck\n" in plan[".github/workflows/ci.yml"]


@pytest.mark.parametrize(("change", "reason"), [
    (lambda text: text.replace(_PR, "on:\n  workflow_dispatch:\n"),
     "the workflow does not run on pull_request, so the fix PR cannot exercise the job"),
    (lambda text: text.replace("  pull_request:\n", "  pull_request:\n    paths: ['src/**']\n"),
     "the workflow's pull_request path filters skip the files the fix PR changes"),
    (lambda text: text.replace("    runs-on:", "    if: github.ref == 'refs/heads/main'\n    runs-on:"),
     "the job is conditional, so the fix PR may not run it"),
    (lambda text: text.replace("runs-on: ubuntu-26.04", "runs-on: ${{ matrix.os }}"),
     "runs-on is not one literal runner of ubuntu-26.04, ubuntu-26.04-arm, xcode-27, xcode-27-xlarge"),
    (lambda text: text.replace(_CHECKOUT, ""),
     "no unconditional actions/checkout of this repository precedes the first step that runs it"),
])
def test_unprovable_or_unsafe_jobs_stay_manual(tmp_path: Path, change, reason: str) -> None:
    workflow = _PR + "jobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + _CHECKOUT + "      - run: git log\n"
    _write(tmp_path, {".github/workflows/ci.yml": change(workflow)})

    findings = _rule().check(tmp_path, _REPOSITORY)
    assert [(finding.message.partition("; manual: ")[2], finding.fixable) for finding in findings] == [(reason, False)]
    assert _plan(tmp_path) == {}


def test_a_lock_pinning_another_release_stays_manual(tmp_path: Path) -> None:
    workflow = _PR + "jobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + _CHECKOUT + "      - run: git log\n"
    lock = json.loads(_lock("git"))
    lock["tools"]["git"]["tag"] = "release-other"
    _write(tmp_path, {".github/workflows/ci.yml": workflow, ".github/tools.lock.json": json.dumps(lock)})

    findings = _rule().check(tmp_path, _REPOSITORY)
    assert [finding.fixable for finding in findings] == [False]
    assert findings[0].message.endswith(
        "manual: .github/tools.lock.json pins another git release; run the tools-lock fixer first"
    )
    assert _plan(tmp_path) == {}


def test_fixer_refuses_a_repository_with_an_unparseable_workflow(tmp_path: Path) -> None:
    workflow = _PR + "jobs:\n  verify:\n    runs-on: ubuntu-26.04\n    steps:\n" + _CHECKOUT + "      - run: git log\n"
    _write(tmp_path, {".github/workflows/ci.yml": workflow, ".github/workflows/broken.yml": "jobs: [\n"})

    findings = _rule().check(tmp_path, _REPOSITORY)
    assert [(finding.kind, finding.file, finding.fixable) for finding in findings] == [
        ("operational", ".github/workflows/broken.yml", False),
        ("violation", ".github/workflows/ci.yml", False),
    ]
    assert findings[1].message.endswith(
        "manual: a workflow in this repository cannot be read or parsed, so the fixer refuses to plan any change"
    )
    assert _plan(tmp_path) == {}
