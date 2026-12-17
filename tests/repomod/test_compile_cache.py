from __future__ import annotations

from collections.abc import Callable
from pathlib import Path

import pytest
from action_lock_fakes import write_action_lock

from repomod.rules import actions, rules
from repomod.rules.actions import ACTION_LOCK_PATH, Pin
from repomod.types import Finding, FixPlan, RepoId, Repository

pytestmark = pytest.mark.usefixtures("offline_action_lock")

_PIN_SHA = "b" * 40
_VERSION = "v0.5.0"
_RESTORE = f"      - uses: laputa-systems/buildlib/kache-restore@{_PIN_SHA}\n"
_SAVE = f"      - uses: laputa-systems/buildlib/kache-save@{_PIN_SHA}\n"
_OLD_SHA = "c" * 40
_CHECKOUT_SHA = "d" * 40
_CHECKOUT = f"actions/checkout@{_CHECKOUT_SHA}"
_LOCK = ".github/tools.lock.json"
_PINS = {
    "kache": {"repository": "joshuarli/kache", "tag": "release-pair", "product": "kache"},
    "kache-engine": {"repository": "joshuarli/kache", "tag": "release-pair", "product": "kache-engine"},
}


@pytest.fixture(autouse=True)
def cache_action_pin(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(actions, "load_pins", lambda: {"laputa-systems/buildlib": Pin("v0", _VERSION, _PIN_SHA)})


def _pin_fixer(monkeypatch: pytest.MonkeyPatch) -> Callable[[Path, Repository], FixPlan]:
    from repomod.rules import compile_cache

    monkeypatch.setattr(compile_cache, "_approved_tools", lambda: _PINS)
    fix = next(rule for rule in rules() if rule.id == "compile-cache").fix
    assert fix is not None
    return fix


def _write_workflows(root: Path, workflows: dict[str, str]) -> None:
    (root / "Cargo.toml").touch()
    for name, source in workflows.items():
        path = root / ".github" / "workflows" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source, encoding="utf-8")


def _compile_workflow() -> str:
    return (
        "on: pull_request\n"
        "jobs:\n"
        "  compile:\n"
        "    runs-on: ubuntu-26.04\n"
        "    steps:\n"
        f"      - uses: {_CHECKOUT}\n"
        "      - run: cargo test --locked\n"
    )


def _setup_workflow(setup: str) -> str:
    return (
        "on: pull_request\n"
        "jobs:\n"
        "  build:\n"
        "    runs-on: ubuntu-26.04\n"
        "    steps:\n"
        f"{setup}"
        f"      - uses: {_CHECKOUT}\n"
        "      - run: cargo test --locked\n"
    )


def _findings(root: Path, steps: str, *, makefile: str = "") -> list[Finding]:
    (root / "Cargo.toml").touch()
    (root / "Makefile").write_text(makefile, encoding="utf-8")
    workflow = root / ".github" / "workflows" / "ci.yml"
    workflow.parent.mkdir(parents=True, exist_ok=True)
    workflow.write_text(
        "on: pull_request\njobs:\n  compile:\n    runs-on: ubuntu-26.04\n    steps:\n" + steps,
        encoding="utf-8",
    )
    rule = next(rule for rule in rules() if rule.id == "compile-cache")
    return rule.check(root, Repository(RepoId("owner", "repo"), ("tool", "rust")))


def _policy(monkeypatch: pytest.MonkeyPatch, tmp_path: Path, source: str) -> None:
    from repomod import paths

    directory = tmp_path / "policy"
    directory.mkdir()
    (directory / "compile-cache.toml").write_text(source, encoding="utf-8")
    monkeypatch.setattr(paths, "POLICY", directory)


def _exempt(*lines: str) -> str:
    return "\n".join(
        [
            "version = 1",
            "[[exempt]]",
            'repository = "owner/repo"',
            'reason = "release builds cannot be tested before publication"',
            'reassess = "when the release workflow gains a dry run"',
            *lines,
        ],
    ) + "\n"


_WORKFLOW = ".github/workflows/ci.yml"
_BUILD = "      - run: cargo build\n"


@pytest.mark.parametrize(
    "scope",
    [(), (f'file = "{_WORKFLOW}"',), (f'file = "{_WORKFLOW}"', 'job = "compile"')],
    ids=["repository", "file", "job"],
)
def test_compile_cache_exemption_suppresses_the_job_it_covers(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, scope: tuple[str, ...],
) -> None:
    _policy(monkeypatch, tmp_path, _exempt(*scope))
    assert _findings(tmp_path, _BUILD) == []


@pytest.mark.parametrize(
    "scope",
    [(f'file = "{_WORKFLOW}"', 'job = "other"'), ('file = ".github/workflows/release.yml"',)],
    ids=["job", "file"],
)
def test_compile_cache_exemption_leaves_other_jobs_reported_and_is_stale(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, scope: tuple[str, ...],
) -> None:
    _policy(monkeypatch, tmp_path, _exempt(*scope))
    findings = _findings(tmp_path, _BUILD)
    assert [(item.file, item.severity) for item in findings] == [
        (_WORKFLOW, "warning"),
        ("fleet/policy/compile-cache.toml", "error"),
    ]
    assert "stale exemption" in findings[1].message


def test_compile_cache_exemption_is_stale_once_the_job_persists_its_cache(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    _policy(monkeypatch, tmp_path, _exempt())
    findings = _findings(tmp_path, _RESTORE + _BUILD + _SAVE)
    assert [item.file for item in findings] == ["fleet/policy/compile-cache.toml"]


def test_compile_cache_exemption_only_covers_its_repository(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    _policy(monkeypatch, tmp_path, _exempt().replace("owner/repo", "owner/elsewhere"))
    assert [item.file for item in _findings(tmp_path, _BUILD)] == [_WORKFLOW]


@pytest.mark.parametrize(
    "source",
    [
        "version = 2\n",
        "version = 1\n[[exempt]]\nrepository = \"owner/repo\"\nreason = \"r\"\n",
        _exempt('job = "compile"'),
        _exempt('flavor = "x"'),
        _exempt() + _exempt()[len("version = 1\n"):],
        "not toml [",
    ],
    ids=["version", "reassess", "job-without-file", "unknown-key", "repeated-scope", "syntax"],
)
def test_compile_cache_rejects_a_malformed_exemption_policy(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, source: str,
) -> None:
    _policy(monkeypatch, tmp_path, source)
    findings = _findings(tmp_path, _BUILD)
    assert [(item.kind, item.file) for item in findings] == [("operational", "fleet/policy/compile-cache.toml")]


def test_compile_cache_accepts_restore_before_and_save_after_all_builds(tmp_path: Path) -> None:
    steps = _RESTORE + "      - run: cargo +nightly test\n      - run: make build\n" + _SAVE
    assert _findings(tmp_path, steps, makefile="build:\n\tcargo build\n") == []


@pytest.mark.parametrize(
    ("ref", "locked", "accepted"),
    [(_VERSION, _PIN_SHA, True), (_VERSION, _OLD_SHA, False), (_VERSION, None, False), (_PIN_SHA, None, True)],
)
def test_compile_cache_requires_approved_restore_and_save(
    tmp_path: Path, ref: str, locked: str | None, accepted: bool
) -> None:
    if locked is not None:
        write_action_lock(tmp_path, {".github/workflows/ci.yml": {f"laputa-systems/buildlib@{_VERSION}": locked}})
    steps = _RESTORE + "      - run: cargo test --locked\n" + _SAVE

    findings = _findings(tmp_path, steps.replace(_PIN_SHA, ref))

    assert len(findings) == (0 if accepted else 1)


@pytest.mark.parametrize("save", ["", _SAVE + "        if: ${{ false }}\n"])
def test_compile_cache_reports_a_make_build_without_an_unconditional_save(tmp_path: Path, save: str) -> None:
    steps = _RESTORE + "      - run: make test\n" + save
    findings = _findings(tmp_path, steps, makefile="test: build\nbuild:\n\t$(CARGO) build\n")
    assert [(item.file, item.severity) for item in findings] == [(".github/workflows/ci.yml", "warning")]
    assert "job 'compile'" in findings[0].message


def test_a_make_help_comment_is_not_a_prerequisite(tmp_path: Path) -> None:
    makefile = (
        "test-oci-publish: ## Check OCI publication\n\tcargo build -p stuff\n"
        "test-oci-publish-linux: ## Run test-oci-publish inside the musl Linux image\n"
        "\tdeploy/test-linux.sh deploy/test-oci-publish.sh\n"
    )

    assert _findings(tmp_path, "      - run: make test-oci-publish-linux\n", makefile=makefile) == []
    assert len(_findings(tmp_path, "      - run: make test-oci-publish\n", makefile=makefile)) == 1


def test_compile_cache_reports_an_early_build_and_ignores_non_compiling_commands(tmp_path: Path) -> None:
    assert _findings(tmp_path, "      - run: cargo fmt --check\n      - run: cargo fetch\n") == []
    findings = _findings(tmp_path, "      - run: cargo build\n" + _RESTORE + _SAVE)
    assert len(findings) == 1


def test_compile_cache_fixer_pins_actions_and_tools_and_preserves_order(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    import json

    from repomod.rules import compile_cache

    pins = {
        "kache": {"repository": "joshuarli/kache", "tag": "release-pair", "product": "kache"},
        "kache-engine": {"repository": "joshuarli/kache", "tag": "release-pair", "product": "kache-engine"},
    }
    monkeypatch.setattr(compile_cache, "_approved_tools", lambda: pins)
    checkout = "      - uses: actions/checkout@pin\n"
    cargo = "      - run: cargo test --locked\n"
    path = ".github/workflows/ci.yml"
    assert _findings(tmp_path, checkout + cargo)[0].fixable
    rule = next(rule for rule in rules() if rule.id == "compile-cache")
    assert rule.fix is not None
    repo = Repository(RepoId("owner", "repo"), ("tool", "rust"))
    plan = rule.fix(tmp_path, repo)

    lock = ".github/tools.lock.json"
    assert set(plan) == {path, lock, ACTION_LOCK_PATH}
    assert json.loads(plan[lock]) == {"schema": 1, "tools": pins}
    assert plan[path].index(checkout) < plan[path].index(f"setup@{_VERSION}")
    assert plan[path].index(f"kache-restore@{_VERSION}") < plan[path].index(cargo)
    assert plan[path].index(cargo) < plan[path].index(f"kache-save@{_VERSION}")
    for action in ("setup", "kache-restore", "kache-save"):
        assert f"buildlib/{action}@{_VERSION}" in plan[path]
    assert "steps.repomod-kache.outputs.key" in plan[path]
    for filename, content in plan.items():
        (tmp_path / filename).write_text(content, encoding="utf-8")
    assert rule.check(tmp_path, repo) == []
    assert rule.fix(tmp_path, repo) == {}
    assert rule.fix(tmp_path, Repository(RepoId("joshuarli", "ctrs"), ("tool", "rust"))) == {}

    make = "      - run: make test\n"
    assert _findings(tmp_path, checkout + make, makefile="test:\n\tcargo test --locked\n")[0].fixable
    make_plan = rule.fix(tmp_path, repo)[path]
    assert make_plan.index(f"kache-restore@{_VERSION}") < make_plan.index(make)

    cross_target = "      - run: cargo test --target x86_64-unknown-linux-musl\n"
    assert not _findings(tmp_path, checkout + cross_target)[0].fixable
    assert rule.fix(tmp_path, repo) == {}


def test_compile_cache_fixer_bumps_a_stale_setup_pin_when_it_writes_the_lock(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    fix = _pin_fixer(monkeypatch)
    pinned = _setup_workflow(f"      - uses: laputa-systems/buildlib/setup@{_OLD_SHA} # v0.3.2\n")
    _write_workflows(tmp_path, {"ci.yml": _compile_workflow(), "pinned.yml": pinned})
    plan = fix(tmp_path, Repository(RepoId("owner", "repo"), ("tool", "rust")))
    updated = plan[".github/workflows/pinned.yml"]

    assert set(plan) == {".github/workflows/ci.yml", ".github/workflows/pinned.yml", _LOCK, ACTION_LOCK_PATH}
    assert f"      - uses: laputa-systems/buildlib/setup@{_VERSION}\n" in updated
    assert _OLD_SHA not in updated


def test_compile_cache_fixer_leaves_setup_pins_alone_without_a_lock_plan(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    fix = _pin_fixer(monkeypatch)
    _write_workflows(
        tmp_path,
        {"pinned.yml": _setup_workflow(f"      - uses: laputa-systems/buildlib/setup@{_OLD_SHA} # v0.3.2\n")},
    )
    assert fix(tmp_path, Repository(RepoId("owner", "repo"), ("tool", "rust"))) == {}


def test_compile_cache_fixer_bumps_only_the_setup_action(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    fix = _pin_fixer(monkeypatch)
    setup = "      - uses: laputa-systems/buildlib/setup@" + _OLD_SHA + " # v0.3.2\n"
    restore = "      - uses: laputa-systems/buildlib/kache-restore@" + _OLD_SHA + " # v0.3.2\n"
    other = (
        "on: pull_request\n"
        "jobs:\n"
        "  manual:\n"
        "    runs-on: ubuntu-26.04\n"
        "    steps:\n"
        "      # keep this comment\n"
        "      - run: cargo test --target x86_64-unknown-linux-musl\n"
    )
    _write_workflows(
        tmp_path,
        {"ci.yml": _compile_workflow(), "pinned.yml": _setup_workflow(setup + restore), "other.yml": other},
    )
    plan = fix(tmp_path, Repository(RepoId("owner", "repo"), ("tool", "rust")))
    updated = plan[".github/workflows/pinned.yml"]

    assert set(plan) == {".github/workflows/ci.yml", ".github/workflows/pinned.yml", _LOCK, ACTION_LOCK_PATH}
    assert f"laputa-systems/buildlib/setup@{_VERSION}" in updated
    assert f"laputa-systems/buildlib/kache-restore@{_OLD_SHA} # v0.3.2" in updated
    assert f"      - uses: {_CHECKOUT}\n" in updated


def test_compile_cache_fixer_rewrites_a_bare_setup_sha_to_a_locked_tag(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    fix = _pin_fixer(monkeypatch)
    bare = f"      - uses: laputa-systems/buildlib/setup@{_OLD_SHA}\n"
    _write_workflows(tmp_path, {"ci.yml": _compile_workflow(), "pinned.yml": _setup_workflow(bare)})
    updated = fix(tmp_path, Repository(RepoId("owner", "repo"), ("tool", "rust")))[
        ".github/workflows/pinned.yml"
    ]

    assert f"      - uses: laputa-systems/buildlib/setup@{_VERSION}\n" in updated
    assert f"setup@{_VERSION} #" not in updated
    assert _OLD_SHA not in updated


def test_a_make_recipe_that_runs_a_compiling_script_compiles(tmp_path: Path) -> None:
    makefile = (
        "test-smoke-linux: ## Run the smoke inside the musl Linux image\n"
        "\tdeploy/test-linux.sh deploy/smoke.sh\n"
        "lint-linux:\n"
        "\tdeploy/test-linux.sh deploy/lint.sh\n"
    )
    deploy = tmp_path / "deploy"
    deploy.mkdir()
    (deploy / "test-linux.sh").write_text("#!/bin/sh\ndocker run image \"$@\"\n", encoding="utf-8")
    (deploy / "smoke.sh").write_text("#!/bin/sh\ncargo build --locked -p stuff\n", encoding="utf-8")
    (deploy / "lint.sh").write_text("#!/bin/sh\ncargo fmt --check\n", encoding="utf-8")

    findings = _findings(tmp_path, "      - run: make test-smoke-linux\n", makefile=makefile)
    assert [(item.file, item.severity) for item in findings] == [(".github/workflows/ci.yml", "warning")]
    assert _findings(tmp_path, _RESTORE + "      - run: make test-smoke-linux\n" + _SAVE, makefile=makefile) == []
    assert _findings(tmp_path, "      - run: make lint-linux\n", makefile=makefile) == []
