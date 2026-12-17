from __future__ import annotations

import os
import shutil
from pathlib import Path

import pytest
from action_lock_fakes import write_action_lock

from repomod import paths
from repomod.fix import _fix_one_rule
from repomod.git import run_git
from repomod.rules import actions
from repomod.rules.workflows import workflow_files
from repomod.types import RepoId, Repository


def repository(tags: tuple[str, ...] = ("tool",)) -> Repository:
    return Repository(RepoId("acme", "demo"), tags)


def fake_lock(
    root: Path, monkeypatch: pytest.MonkeyPatch, relative: str, entries: dict[str, str], *, migrate: bool = False,
) -> None:
    fake = root / "bin"
    fake.mkdir()
    write_action_lock(fake, {relative: entries})
    monkeypatch.setenv("FAKE_LOCK", str(fake / actions.ACTION_LOCK_PATH))
    monkeypatch.setenv("FAKE_WORKFLOW", relative)
    monkeypatch.setenv("PATH", f"{fake}{os.pathsep}{os.environ['PATH']}")
    if migrate:
        monkeypatch.setenv("FAKE_MIGRATE", "yes")
    gh = fake / "gh"
    gh.write_text(
        r"""#!/bin/sh
set -eu
if [ "$*" = 'auth token' ]; then printf 'fixture-token\n'; exit; fi
[ "$*" = "actions-lock --no-narrow --no-interactive --migrate-local-actions $FAKE_WORKFLOW" ]
if [ "${FAKE_MIGRATE:-}" = yes ]; then
    cp "$FAKE_UPDATED" "$FAKE_WORKFLOW"
fi
cp "$FAKE_LOCK" .github/workflows/actions.lock
""",
        encoding="utf-8",
    )
    gh.chmod(0o755)


def native_plan(root: Path) -> dict[str, str]:
    fix = actions.action_rules()[0].fix
    assert fix is not None
    return fix(root, repository())


def write_pins(path: Path) -> None:
    path.write_text(
        '[actions."actions/checkout"]\nchannel = "v4"\nversion = "v4.4.0"\n'
        'sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"\n\n'
        '[actions."actions/setup-python"]\nchannel = "v5"\nversion = "v5.6.0"\n'
        'sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"\n',
        encoding="utf-8",
    )


def write_workflow(root: Path, contents: str) -> Path:
    workflows = root / ".github" / "workflows"
    workflows.mkdir(parents=True, exist_ok=True)
    path = workflows / "ci.yaml"
    path.write_text(contents, encoding="utf-8")
    return path


def test_action_symlink_parent_and_dynamic_reference_are_reported(
    tmp_path: Path,
) -> None:
    outside = tmp_path / "outside"
    outside.mkdir()
    write_workflow(outside, "jobs: {}\n")
    (tmp_path / ".github").symlink_to(outside / ".github", target_is_directory=True)

    files, problems = workflow_files(tmp_path)

    assert files == []
    assert problems == [(".github", "workflow parent directory is a symlink")]


@pytest.fixture
def workflow_log(tmp_path_factory: pytest.TempPathFactory, monkeypatch: pytest.MonkeyPatch) -> Path:
    directory = tmp_path_factory.mktemp("workflow-lint")
    executable = directory / "workflow-lint"
    executable.write_text(
        "#!/bin/sh\n"
        'printf "%s\\n" "$*" >> "$WORKFLOW_LOG"\n'
        "printf '[]\\n'\n",
        encoding="utf-8",
    )
    executable.chmod(0o755)
    log = directory / "invocations"
    monkeypatch.setenv("PATH", f"{directory}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setenv("WORKFLOW_LOG", str(log))
    return log


@pytest.fixture
def approved_catalog(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    catalog = tmp_path / "policy/actions.toml"
    shutil.copytree(paths.POLICY, catalog.parent)
    monkeypatch.setattr(paths, "CATALOG", tmp_path / "catalog.toml")
    write_pins(catalog)
    monkeypatch.setattr(actions, "actions_file", lambda: catalog)


def _checkout_workflow(ref: str, *, action: str = "actions/checkout") -> str:
    return (
        "name: CI\non: push\njobs:\n  test:\n    runs-on: ubuntu-26.04\n    steps:\n"
        f"      - uses: {action}@{ref}\n"
        "        with:\n          persist-credentials: false\n"
    )


def _checkout_lock(commit: str, *, workflow: str = "ci.yaml") -> str:
    return (
        "version: 'v0.0.3'\nworkflows:\n"
        f"    '.github/workflows/{workflow}':\n        - 'actions/checkout@v4.4.0'\n"
        "dependencies:\n    'actions/checkout@v4.4.0':\n"
        f"        ref: 'v4.4.0'\n        commit: 'sha1-{commit}'\n"
        "        owner_id: 44036562\n        repo_id: 197814629\n"
    )


def _write_local_action(root: Path, relative: str, step: str) -> Path:
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"name: Local\nruns:\n  using: composite\n  steps:\n    - {step}\n", encoding="utf-8")
    return path


@pytest.mark.parametrize(("locked", "remote"), [(True, True), (True, False), (False, True)])
def test_gha_local_actions_require_migration_only_for_locked_remote_dependencies(
    tmp_path: Path, approved_catalog: None, workflow_log: Path, locked: bool, remote: bool,
) -> None:
    workflow = _checkout_workflow("a" * 40) + "      - uses: ./.github/actions/outer\n"
    path = write_workflow(tmp_path, workflow)
    outer = ".github/actions/outer/action.yml"
    _write_local_action(tmp_path, outer, 'uses: "./.github/actions/inner"')
    inner = ".github/actions/inner/action.yaml"
    step = f"uses: actions/setup-python@{'b' * 40}" if remote else "run: echo local\n      shell: sh"
    member = _write_local_action(tmp_path, inner, step)
    if locked:
        write_action_lock(tmp_path, {})

    findings = actions.action_rules()[0].check(tmp_path, repository())

    if locked and remote:
        assert {(item.file, item.code, item.fixable) for item in findings} == {
            (path.relative_to(tmp_path).as_posix(), "unmigrated-local-action", True),
            (outer, "unmigrated-local-action", True),
        }
        assert all("Migrate to $/.github/actions/" in item.message for item in findings)
        member.write_text(member.read_text(encoding="utf-8").replace("b" * 40, "c" * 40), encoding="utf-8")
        assert any(
            item.file == inner and item.code == "mismatched-pin"
            for item in actions.action_rules()[0].check(tmp_path, repository())
        )
    else:
        assert findings == []


@pytest.mark.usefixtures("git_environment")
@pytest.mark.parametrize("prefix", ["./", "$/"])
def test_gha_fixer_migrates_workflow_and_nested_local_action_in_one_plan(
    tmp_path: Path, approved_catalog: None, monkeypatch: pytest.MonkeyPatch, prefix: str, workflow_log: Path,
) -> None:
    root = tmp_path / "repo"
    workflow = write_workflow(
        root, _checkout_workflow("a" * 40) + f"      - uses: {prefix}.github/actions/outer\n",
    )
    relative = workflow.relative_to(root).as_posix()
    outer = ".github/actions/outer/action.yml"
    _write_local_action(root, outer, 'uses: "./.github/actions/inner" # nested')
    _write_local_action(root, ".github/actions/inner/action.yaml", "uses: actions/setup-python@v5")
    write_action_lock(root, {})
    run_git(["init"], cwd=root)
    run_git(["add", "."], cwd=root)
    run_git(["commit", "-m", "fixture"], cwd=root)
    monkeypatch.setenv("TMPDIR", str(tmp_path / "scratch"))
    nested_sha = "b" * 40
    nested_key = f"actions/setup-python@{nested_sha}"
    migrated_workflow = workflow.read_text(encoding="utf-8").replace("./.github/actions/", "$/.github/actions/")

    updated = tmp_path / "updated"
    updated.write_text(migrated_workflow, encoding="utf-8")
    monkeypatch.setenv("FAKE_UPDATED", str(updated))
    fake_lock(tmp_path, monkeypatch, relative, {nested_key: nested_sha}, migrate=True)
    commit, error = _fix_one_rule(root, repository(), actions.action_rules()[0])

    assert error is None
    assert commit is not None
    assert workflow.read_text(encoding="utf-8") == migrated_workflow
    assert 'uses: "$/.github/actions/inner" # nested' in (root / outer).read_text(encoding="utf-8")
    assert f"uses: {nested_key}" in (root / ".github/actions/inner/action.yaml").read_text(encoding="utf-8")
    calls = workflow_log.read_text().splitlines()
    correctness = [call.split()[3:] for call in calls if call.startswith("--profile=correctness ")]
    assert correctness == [sorted([relative, outer, ".github/actions/inner/action.yaml"])]
    assert actions._read_action_lock(root).workflows[relative] == {nested_key}
    assert actions.action_rules()[0].check(root, repository()) == []


def test_commit_relative_uses_are_excluded_from_remote_pin_rewrites() -> None:
    value = "$/owner/action@local"
    source = f"runs:\n  steps:\n    - uses: {value}\n"

    assert actions.parse_action_ref(value, lockable=True) is None
    assert list(actions.action_uses(source, workflow=False)) == []
    assert actions.rewrite_action_uses(source, False, {"owner/action": actions.Pin("v1", "v1", "a" * 40)}) == (
        source, False,
    )


@pytest.mark.parametrize(
    ("action", "ref", "lock", "expected"),
    [
        ("actions/checkout", "v4.4.0", _checkout_lock("a" * 40), None),
        ("actions/checkout", "v4.4.0", _checkout_lock("c" * 40), actions.ApprovalFinding.MISMATCHED_PIN),
        ("actions/checkout", "v4.4.0", _checkout_lock("a" * 40, workflow="other.yml"),
         actions.ApprovalFinding.MISSING_LOCK_PIN),
        ("actions/checkout", "a" * 40, None, None),
        ("other/action", "a" * 40, None, actions.ApprovalFinding.UNKNOWN_ACTION),
    ],
)
def test_gha_catalog_approval(
    tmp_path: Path, approved_catalog: None, action: str, ref: str, lock: str | None,
    expected: actions.ApprovalFinding | None, workflow_log: Path,
) -> None:
    workflow = write_workflow(tmp_path, _checkout_workflow(ref, action=action))
    if lock is not None:
        (workflow.parent / "actions.lock").write_text(lock, encoding="utf-8")

    findings = actions.action_rules()[0].check(tmp_path, repository())

    if expected is None:
        assert findings == []
    else:
        assert len(findings) == 1
        assert findings[0].code == expected.value
        assert findings[0].line == 7
        assert findings[0].fixable is (expected != actions.ApprovalFinding.UNKNOWN_ACTION)


def test_gha_syntax_with_real_workflow_lint(
    tmp_path: Path, approved_catalog: None, monkeypatch: pytest.MonkeyPatch
) -> None:
    launcher = os.environ.get("WORKFLOW_LINT_LAUNCHER")
    if launcher is None:
        pytest.skip("set WORKFLOW_LINT_LAUNCHER to the lock-aware workflow-lint executable")
    monkeypatch.setenv("PATH", f"{Path(launcher).parent}{os.pathsep}{os.environ['PATH']}")
    run_git(["init"], cwd=tmp_path)
    workflow = write_workflow(tmp_path, _checkout_workflow("v4.4.0"))
    lock = workflow.parent / "actions.lock"
    lock.write_text(_checkout_lock("a" * 40), encoding="utf-8")

    assert actions.action_rules()[0].check(tmp_path, repository()) == []

    lock.write_text(_checkout_lock("c" * 40), encoding="utf-8")
    assert [finding.code for finding in actions.action_rules()[0].check(tmp_path, repository())] == [
        "mismatched-pin"
    ]

    lock.unlink()
    assert {finding.code for finding in actions.action_rules()[0].check(tmp_path, repository())} == {
        "unpinned-uses", "missing-lock-pin",
    }
    workflow.write_text(
        _checkout_workflow("a" * 40).replace("on: push", "on: pull_request_target"),
        encoding="utf-8",
    )
    assert actions.action_rules()[0].check(tmp_path, repository()) == []
    workflow.write_text(
        workflow.read_text(encoding="utf-8").replace("persist-credentials: false", "persist-credentials: true"),
        encoding="utf-8",
    )
    assert "checkout-credentials" in {
        finding.code for finding in actions.action_rules()[0].check(tmp_path, repository())
    }


@pytest.mark.parametrize("drift", [None, "direct", "transitive", "unrelated-coverage", "undeclared-file"])
def test_gha_fixer_rewrites_workflows_and_composites_in_scratch(
    tmp_path: Path, approved_catalog: None, monkeypatch: pytest.MonkeyPatch, drift: str | None
) -> None:
    root = tmp_path / "repo"
    root.mkdir()
    original = _checkout_workflow("c" * 40).replace(
        "actions/checkout@" + "c" * 40, f"'actions/checkout@{'c' * 40}' # v4.2.0"
    )
    reusable = "actions/setup-python/.github/workflows/ci.yml@v5"
    original += f"  reusable:\n    uses: {reusable}\n"
    workflow = write_workflow(root, original)
    composite = root / "action.yml"
    composite.write_text(
        "name: composite\nruns:\n  using: composite\n  steps:\n"
        "    - uses: actions/setup-python/path@v5\n"
        "    - uses: docker://example/image\n"
        "    - uses: ./local\n"
        "    - run: |\n        uses: actions/setup-python@v5\n"
        "      shell: sh\n",
        encoding="utf-8",
    )
    scratch = tmp_path / "scratch"
    monkeypatch.setenv("TMPDIR", str(scratch))
    binary = tmp_path / "bin"
    binary.mkdir()
    gh = binary / "gh"
    lockfile = workflow.parent / "actions.lock"
    previous_lock = None
    generated_lock = _checkout_lock("c" * 40 if drift == "direct" else "a" * 40)
    if drift == "transitive":
        sha = "c" * 40
        key = f"actions/setup-python@{sha}"
        generated_lock += (
            f"        uses: ['{key}']\n"
            f"    '{key}':\n"
            f"        ref: '{sha}'\n"
            f"        commit: 'sha1-{sha}'\n"
            "        owner_id: 44036562\n        repo_id: 1\n"
        )
        previous_lock = generated_lock
    elif drift == "unrelated-coverage":
        previous_lock = _checkout_lock("a" * 40, workflow="untouched.yml")
    if previous_lock is not None:
        lockfile.write_text(previous_lock, encoding="utf-8")
    run_git(["init"], cwd=root)
    run_git(["add", "."], cwd=root)
    run_git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             "commit", "-m", "fixture"], cwd=root)
    gh.write_text(
        "#!/bin/sh\nset -eu\n"
        "if [ \"$*\" = 'auth token' ]; then printf '%s\\n' fixture-token; exit; fi\n"
        "[ \"$GH_TOKEN\" = fixture-token ]\n"
        "[ \"$*\" = 'actions-lock --no-narrow --no-interactive --migrate-local-actions .github/workflows/ci.yaml' ]\n"
        "[ \"$PWD\" != \"$FIXTURE_ROOT\" ]\n"
        "[ \"$GH_ACTIONS_LOCK_REPO_ROOT\" = \"$PWD\" ]\n"
        "cat > .github/workflows/actions.lock <<'LOCK'\n"
        + generated_lock
        + "LOCK\n"
        + ("printf '%s\\n' surprise > undeclared.txt\n" if drift == "undeclared-file" else ""),
        encoding="utf-8",
    )
    gh.chmod(0o755)
    monkeypatch.setenv("PATH", f"{binary}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setenv("FIXTURE_ROOT", str(root))

    if drift in (None, "transitive"):
        plan = native_plan(root)

        assert plan == {
            ".github/workflows/ci.yaml": original.replace(
                f"'actions/checkout@{'c' * 40}' # v4.2.0", "'actions/checkout@v4.4.0'"
            ).replace(
                reusable, "actions/setup-python/.github/workflows/ci.yml@" + "b" * 40
            ),
            "action.yml": composite.read_text(encoding="utf-8").replace(
                "actions/setup-python/path@v5", "actions/setup-python/path@" + "b" * 40
            ),
            **({actions.ACTION_LOCK_PATH: generated_lock} if previous_lock is None else {}),
        }
    else:
        message = {
            "direct": "expected approved SHA",
            "unrelated-coverage": "changed lock coverage for",
            "undeclared-file": "changed an undeclared file",
        }[drift]
        with pytest.raises(RuntimeError, match=message):
            native_plan(root)

    assert run_git(["status", "--porcelain"], cwd=root).stdout == ""
    assert list(scratch.iterdir()) == []
    assert workflow.read_text(encoding="utf-8") == original
    assert (lockfile.read_text(encoding="utf-8") if lockfile.exists() else None) == previous_lock


@pytest.mark.usefixtures("git_environment")
def test_gha_fix_passes_buildlib_post_fix_policy(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, workflow_log: Path
) -> None:
    repo = Repository(RepoId("joshuarli", "bleep"), ("app", "cloudflare", "typescript"))
    pins = {
        "actions/checkout": actions.Pin("v4", "v4.4.0", "a" * 40),
        "laputa-systems/buildlib": actions.Pin("v0", "v0.15.0", "b" * 40),
    }
    monkeypatch.setattr(actions, "load_pins", lambda: pins)
    policy = tmp_path / "policy"
    shutil.copytree(paths.POLICY, policy)
    (policy / "actions.toml").write_text(
        "".join(
            f'[actions."{key}"]\nchannel = "{pin.channel}"\nversion = "{pin.version}"\nsha = "{pin.sha}"\n'
            for key, pin in pins.items()
        ),
        encoding="utf-8",
    )
    monkeypatch.setattr(paths, "CATALOG", tmp_path / "catalog.toml")
    fake_lock(tmp_path, monkeypatch, ".github/workflows/lint.yml", {
        f"{key}@{pin.version}": pin.sha for key, pin in pins.items()
    })
    root = tmp_path / "bleep"
    checkout = _checkout_workflow("c" * 40)
    buildlib = (
        "      - uses: laputa-systems/buildlib/setup@" + "b" * 40 + " # v0.15.0\n"
        "        with:\n          tools: node\n          lock: .github/tools.lock.json\n"
    )
    workflow = write_workflow(root, checkout + buildlib)
    workflow = workflow.rename(workflow.with_name("lint.yml"))
    (root / ".github" / "tools.lock.json").write_text('{"schema": 1, "tools": {}}\n', encoding="utf-8")
    run_git(["init"], cwd=root)
    run_git(["add", "."], cwd=root)
    run_git(["commit", "-m", "fixture"], cwd=root)

    commit, error = _fix_one_rule(root, repo, actions.action_rules()[0])

    assert error is None
    assert commit is not None
    assert "uses: laputa-systems/buildlib/setup@v0.15.0\n" in workflow.read_text(encoding="utf-8")
    lock = actions._read_action_lock(root)
    assert lock.commits["laputa-systems/buildlib@v0.15.0"] == "b" * 40
    assert "laputa-systems/buildlib@v0.15.0" in lock.workflows[".github/workflows/lint.yml"]


@pytest.mark.parametrize(
    ("before", "after"),
    [
        ("", "        with:\n          toolchain: nightly\n"),
        ("        with:\n          components: clippy\n",
         "        with:\n          toolchain: nightly\n          components: clippy\n"),
        ("        with: {components: clippy}\n",
         "        with: {toolchain: nightly, components: clippy}\n"),
        ("        with: {toolchain: stable}\n", "        with: {toolchain: stable}\n"),
    ],
)
def test_rewrite_preserves_rust_toolchain_selection(tmp_path: Path, before: str, after: str) -> None:
    workflow = write_workflow(
        tmp_path, _checkout_workflow("nightly", action="dtolnay/rust-toolchain").split("        with:")[0] + before
    )
    pins = {"dtolnay/rust-toolchain": actions.Pin("v1", "v1", "a" * 40)}

    rewritten, lock_needed = actions.rewrite_action_uses(workflow.read_text(encoding="utf-8"), True, pins)
    assert not lock_needed
    assert rewritten.endswith(
        f"      - uses: dtolnay/rust-toolchain@{'a' * 40}\n{after}"
    )


@pytest.mark.parametrize("version", ["v1", "v1.2"])
def test_moving_catalog_tags_require_inline_shas_even_in_a_matching_lock(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, version: str, workflow_log: Path,
) -> None:
    action = "dtolnay/rust-toolchain"
    sha = "a" * 40
    catalog = tmp_path / "policy/actions.toml"
    shutil.copytree(paths.POLICY, catalog.parent)
    monkeypatch.setattr(paths, "CATALOG", tmp_path / "catalog.toml")
    catalog.write_text(
        f'[actions."{action}"]\nchannel = "v1"\nversion = "{version}"\nsha = "{sha}"\n',
        encoding="utf-8",
    )
    monkeypatch.setattr(actions, "actions_file", lambda: catalog)
    workflow = write_workflow(tmp_path, _checkout_workflow(version, action=action))
    (workflow.parent / "actions.lock").write_text(
        _checkout_lock(sha).replace("actions/checkout", action).replace("v4.4.0", version),
        encoding="utf-8",
    )
    pins = actions.load_pins()
    pin = pins[action]
    assert pin.lock_policy is actions.LockPolicy.INLINE_SHA
    assert actions.workflow_action(action, pin) == f"{action}@{sha}"
    [finding] = actions.action_rules()[0].check(tmp_path, repository())
    assert finding.fixable
    assert finding.message == f"{action}@{version} requires an inline SHA"

    rewritten, lock_needed = actions.rewrite_action_uses(workflow.read_text(encoding="utf-8"), True, pins)
    assert not lock_needed
    assert rewritten == _checkout_workflow(sha, action=action)
    workflow.write_text(rewritten, encoding="utf-8")
    assert actions.action_rules()[0].check(tmp_path, repository()) == []


def test_gha_syntax_validates_owned_fork_workflows(tmp_path: Path, workflow_log: Path) -> None:
    path = write_workflow(tmp_path, "invalid")
    owned = path.with_name("ci.yml")
    path.rename(owned)
    path.with_name("release.yml").write_text("on: workflow_dispatch\n", encoding="utf-8")
    assert actions.action_rules()[0].check(tmp_path, repository(("tool", "fork"))) == []
    assert workflow_log.read_text().splitlines() == ["--profile=default --format=json -- .github/workflows/ci.yml"]
