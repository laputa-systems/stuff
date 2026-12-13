from __future__ import annotations

import json
import os
from pathlib import Path
from types import SimpleNamespace

import pytest
from action_lock_fakes import write_action_lock
from github_fakes import UseGitHub

from repomod import github
from repomod.fix import _fix_one_rule
from repomod.git import GitError, run_git
from repomod.rules import actions, release
from repomod.rules.workflows import workflow_files
from repomod.types import Finding, RepoId, Repository


def repository(tags: tuple[str, ...] = ("tool",)) -> Repository:
    return Repository(RepoId("acme", "demo"), tags)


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


def write_cargo_release_script(root: Path) -> None:
    script = root / "tools" / "bump_minor_release.sh"
    script.parent.mkdir(parents=True, exist_ok=True)
    script.write_text(
        "#!/bin/sh\n"
        "cargo owner --list\n"
        "cargo search demo --limit 1\n"
        "cargo publish --dry-run\n"
        "git commit -m release\n"
        "git tag -a demo-v1.2.3\n"
        "cargo publish\n",
        encoding="utf-8",
    )
    script.chmod(0o755)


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


def test_workflow_lint_validation_blocks_only_errors(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    path = write_workflow(tmp_path, "jobs: {}\n")
    relative = path.relative_to(tmp_path).as_posix()
    monkeypatch.setattr(actions.shutil, "which", lambda _: "/bin/workflow-lint")

    def lint(argv: list[str], **_kwargs: object) -> SimpleNamespace:
        assert argv == ["/bin/workflow-lint", "--profile=correctness", "--format=json", "--", relative]
        return SimpleNamespace(
            returncode=1,
            stdout=json.dumps([
                {"filepath": relative, "line": 1, "column": 1, "id": "warning",
                 "severity": "warning", "message": "review", "fixable": False},
                {"filepath": relative, "line": 2, "column": 3, "id": "invalid-uses",
                 "severity": "error", "message": "bad reference", "fixable": False},
            ]),
        )

    monkeypatch.setattr(actions.subprocess, "run", lint)

    assert actions._validate_workflows(tmp_path, repository(), (relative,)) == [
        f"{relative}:2: workflow-lint invalid-uses: bad reference"
    ]


@pytest.mark.parametrize(
    ("status", "output"), [(2, ""), (1, "{}"), (1, "[]"), (0, "not JSON")]
)
def test_workflow_lint_operational_failures(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, status: int, output: str
) -> None:
    path = write_workflow(tmp_path, "jobs: {}\n")
    monkeypatch.setattr(actions.shutil, "which", lambda _: "/bin/workflow-lint")
    monkeypatch.setattr(
        actions.subprocess, "run",
        lambda *_, **__: SimpleNamespace(returncode=status, stdout=output, stderr=""),
    )

    findings = actions._workflow_lint_findings(tmp_path, repository(), [path])

    assert len(findings) == 1
    assert findings[0].kind == "operational"
    assert not findings[0].fixable


@pytest.fixture
def approved_catalog(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    catalog = tmp_path / "actions.toml"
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
    tmp_path: Path, approved_catalog: None, monkeypatch: pytest.MonkeyPatch, locked: bool, remote: bool,
) -> None:
    monkeypatch.setattr(actions, "_workflow_lint_findings", lambda *args, **kwargs: [])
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
    tmp_path: Path, approved_catalog: None, monkeypatch: pytest.MonkeyPatch, prefix: str,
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

    def generate(
        scratch: Path, workflows: list[str], pins: dict[str, actions.Pin], *, migrate_local_actions: bool = False
    ) -> actions.ActionLock:
        assert workflows == [relative]
        assert migrate_local_actions
        assert 'uses: "$/.github/actions/inner" # nested' in (scratch / outer).read_text(encoding="utf-8")
        assert f"uses: {nested_key}" in (scratch / ".github/actions/inner/action.yaml").read_text(encoding="utf-8")
        (scratch / relative).write_text(migrated_workflow, encoding="utf-8")
        write_action_lock(scratch, {relative: {nested_key: pins["actions/setup-python"].sha}})
        return actions._read_action_lock(scratch)

    validated = set()

    def lint(
        root: Path, _repository: Repository, files: list[Path], *,
        profile: actions.LintProfile = actions.LintProfile.DEFAULT,
    ) -> list[Finding]:
        if profile is actions.LintProfile.CORRECTNESS:
            validated.update(path.relative_to(root).as_posix() for path in files)
        return []

    monkeypatch.setattr(actions, "_generate_action_lock", generate)
    monkeypatch.setattr(actions, "_workflow_lint_findings", lint)
    commit, error = _fix_one_rule(root, repository(), actions.action_rules()[0])

    assert error is None
    assert commit is not None
    assert workflow.read_text(encoding="utf-8") == migrated_workflow
    assert validated == {relative, outer, ".github/actions/inner/action.yaml"}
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
    expected: actions.ApprovalFinding | None,
) -> None:
    workflow = write_workflow(tmp_path, _checkout_workflow(ref, action=action))
    if lock is not None:
        (workflow.parent / "actions.lock").write_text(lock, encoding="utf-8")

    findings = actions._approval_findings(tmp_path, repository(), [workflow])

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

    assert actions._syntax_findings(tmp_path, repository()) == []

    lock.write_text(_checkout_lock("c" * 40), encoding="utf-8")
    assert [finding.code for finding in actions._syntax_findings(tmp_path, repository())] == [
        "mismatched-pin"
    ]

    lock.unlink()
    assert {finding.code for finding in actions._syntax_findings(tmp_path, repository())} == {
        "unpinned-uses", "missing-lock-pin",
    }
    workflow.write_text(
        _checkout_workflow("a" * 40).replace("on: push", "on: pull_request_target"),
        encoding="utf-8",
    )
    assert actions._syntax_findings(tmp_path, repository()) == []
    workflow.write_text(
        workflow.read_text(encoding="utf-8").replace("persist-credentials: false", "persist-credentials: true"),
        encoding="utf-8",
    )
    assert "checkout-credentials" in {
        finding.code for finding in actions._syntax_findings(tmp_path, repository())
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
        plan = actions._general_actions_fix(root, repository())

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
        with pytest.raises(GitError, match=message):
            actions._general_actions_fix(root, repository())

    assert run_git(["status", "--porcelain"], cwd=root).stdout == ""
    assert list(scratch.iterdir()) == []
    assert workflow.read_text(encoding="utf-8") == original
    assert (lockfile.read_text(encoding="utf-8") if lockfile.exists() else None) == previous_lock


@pytest.mark.usefixtures("offline_action_lock", "git_environment")
def test_gha_fix_passes_buildlib_post_fix_policy(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    repo = Repository(RepoId("joshuarli", "bleep"), ("app", "cloudflare", "typescript"))
    pins = {
        "actions/checkout": actions.Pin("v4", "v4.4.0", "a" * 40),
        "laputa-systems/buildlib": actions.Pin("v0", "v0.15.0", "b" * 40),
    }
    monkeypatch.setattr(actions, "load_pins", lambda: pins)
    monkeypatch.setattr(actions, "_workflow_lint_findings", lambda *args, **kwargs: [])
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
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, version: str,
) -> None:
    action = "dtolnay/rust-toolchain"
    sha = "a" * 40
    catalog = tmp_path / "actions.toml"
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
    [finding] = actions._approval_findings(tmp_path, repository(), [workflow])
    assert finding.fixable
    assert finding.message == f"{action}@{version} requires an inline SHA"

    rewritten, lock_needed = actions.rewrite_action_uses(workflow.read_text(encoding="utf-8"), True, pins)
    assert not lock_needed
    assert rewritten == _checkout_workflow(sha, action=action)
    workflow.write_text(rewritten, encoding="utf-8")
    assert actions._approval_findings(tmp_path, repository(), [workflow]) == []


def test_pin_refresh_selects_latest_major_channel(
    tmp_path: Path,
    monkeypatch,
) -> None:
    pins_path = tmp_path / "actions.toml"
    write_pins(pins_path)
    monkeypatch.setattr(
        actions,
        "action_tags_many",
        lambda repositories, _prefix: {
            action: (
                ("v4.3.0", "v4.5.0", "v5.0.0")
                if action == "actions/checkout"
                else ("v5.6.0", "v5.7.0", "v6.0.0")
            )
            for action in repositories
        },
    )
    monkeypatch.setattr(
        actions,
        "resolve_tags_many",
        lambda tags: {
            action: "c" * 40 if tag == "v4.5.0" else "d" * 40
            for action, tag in tags.items()
        },
    )

    assert actions.refresh_pins(pins_path)
    pins = actions.load_pins(pins_path)
    assert pins["actions/checkout"].version == "v5.0.0"
    assert pins["actions/checkout"].sha == "d" * 40
    assert pins["actions/checkout"].channel == "v5"
    assert pins["actions/setup-python"].version == "v6.0.0"
    assert pins["actions/setup-python"].channel == "v6"
    assert not actions.refresh_pins(pins_path)


def test_pin_refresh_accepts_stable_major_minor_tags(tmp_path: Path, monkeypatch) -> None:
    pins_path = tmp_path / "actions.toml"
    pins_path.write_text(
        '[actions."obi1kenobi/cargo-semver-checks-action"]\n'
        'channel = "v2"\n'
        'version = "v2.8"\n'
        'sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"\n\n'
        '[actions."dtolnay/rust-toolchain"]\n'
        'channel = "v1"\n'
        'version = "v1"\n'
        'sha = "cccccccccccccccccccccccccccccccccccccccc"\n',
        encoding="utf-8",
    )
    monkeypatch.setattr(
        actions,
        "action_tags_many",
        lambda repositories, _prefix: {
            "obi1kenobi/cargo-semver-checks-action": ("v2.8", "v2.10", "v2.9.1"),
            "dtolnay/rust-toolchain": ("v1",),
        },
    )
    monkeypatch.setattr(
        actions,
        "resolve_tags_many",
        lambda tags: dict.fromkeys(tags, "b" * 40),
    )

    assert actions.refresh_pins(pins_path)
    pin = actions.load_pins(pins_path)["obi1kenobi/cargo-semver-checks-action"]
    assert pin.version == "v2.10"
    assert pin.channel == "v2"
    assert actions.load_pins(pins_path)["dtolnay/rust-toolchain"].version == "v1"


def test_pin_refresh_batches_tag_and_commit_reads(tmp_path: Path, github_api: UseGitHub) -> None:
    pins_path = tmp_path / "actions.toml"
    write_pins(pins_path)

    def graphql(query: str) -> object:
        if "refs(first:" in query:
            return {
                "data": {
                    "a0": {
                        "refs": {
                            "nodes": [{"name": "v4.5.0"}],
                            "pageInfo": {"hasNextPage": False, "endCursor": None},
                        }
                    },
                    "a1": {
                        "refs": {
                            "nodes": [{"name": "v5.7.0"}],
                            "pageInfo": {"hasNextPage": False, "endCursor": None},
                        }
                    },
                }
            }
        return {
            "data": {
                "a0": {"ref": {"target": {"__typename": "Commit", "oid": "c" * 40}}},
                "a1": {"ref": {"target": {"__typename": "Commit", "oid": "d" * 40}}},
            }
        }

    transport = github_api(lambda call: graphql(call.query))

    assert actions.refresh_pins(pins_path)
    assert len(transport.queries) == 2
    pins = actions.load_pins(pins_path)
    assert pins["actions/checkout"].sha == "c" * 40
    assert pins["actions/setup-python"].sha == "d" * 40


def test_action_tag_lookup_filters_names_after_querying_tag_namespace(github_api: UseGitHub) -> None:
    transport = github_api([
        {
            "data": {
                "a0": {
                    "refs": {
                        "nodes": [
                            {"name": "v4.5.0"},
                            {"name": "v5.0.0-rc.1"},
                            {"name": "release/v6.0.0"},
                        ],
                        "pageInfo": {"hasNextPage": False, "endCursor": None},
                    }
                }
            }
        }
    ])

    tags = github.action_tags_many(("actions/checkout",), "v")

    assert tags == {"actions/checkout": ("v4.5.0", "v5.0.0-rc.1")}
    assert 'refPrefix: "refs/tags/"' in transport.queries[0]


def test_pin_refresh_refuses_to_downgrade_when_upstream_tags_are_incomplete(
    tmp_path: Path, monkeypatch
) -> None:
    pins_path = tmp_path / "actions.toml"
    write_pins(pins_path)
    monkeypatch.setattr(
        actions,
        "action_tags_many",
        lambda repositories, _prefix: dict.fromkeys(repositories, ("v4.3.0",)),
    )

    with pytest.raises(ValueError, match="refusing to replace"):
        actions.refresh_pins(pins_path)


def test_cargo_single_crate_metadata_fix_is_safe_and_multi_crate_versions_are_explicit(
    tmp_path: Path,
) -> None:
    single = tmp_path / "single"
    single.mkdir()
    (single / "README.md").write_text("# demo\n", encoding="utf-8")
    (single / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "1.2.3"\n'
        'license = "MIT"\nreadme = "README.md"\n',
        encoding="utf-8",
    )
    write_cargo_release_script(single)
    repo = repository(("library", "crates-io"))

    findings = release._cargo_findings(single, repo)
    plan = release._cargo_fix(single, repo)
    assert any(finding.fixable for finding in findings)
    updated = single / "Cargo.toml"
    updated.write_text(plan["Cargo.toml"], encoding="utf-8")
    assert release._cargo_findings(single, repo) == []

    workspace = tmp_path / "workspace"
    member = workspace / "crates" / "one"
    independent_member = workspace / "crates" / "two"
    member.mkdir(parents=True)
    independent_member.mkdir()
    (workspace / "README.md").write_text("# workspace\n", encoding="utf-8")
    (workspace / "Cargo.toml").write_text(
        '[workspace]\nmembers = ["crates/*"]\n'
        '[workspace.package]\nversion = "2.0.0"\n'
        'license = "MIT"\nrepository = "https://github.com/acme/demo"\n'
        'readme = "README.md"\n',
        encoding="utf-8",
    )
    (member / "Cargo.toml").write_text(
        '[package]\nname = "one"\nversion.workspace = true\nlicense.workspace = true\n'
        'repository.workspace = true\nreadme.workspace = true\n',
        encoding="utf-8",
    )
    (independent_member / "Cargo.toml").write_text(
        '[package]\nname = "two"\nversion = "0.6.0"\nlicense.workspace = true\n'
        'repository.workspace = true\nreadme.workspace = true\n',
        encoding="utf-8",
    )
    internal_member = workspace / "crates" / "internal"
    internal_member.mkdir()
    (internal_member / "Cargo.toml").write_text(
        '[package]\nname = "internal-test-fixture"\npublish = false\n',
        encoding="utf-8",
    )
    write_cargo_release_script(workspace)
    assert release._cargo_findings(workspace, repo) == []


def test_cargo_conflicting_origin_and_outside_readme_need_review(
    tmp_path: Path,
) -> None:
    (tmp_path / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "1.2.3"\nlicense = "MIT"\n'
        'repository = "https://github.com/someone-else/demo"\n'
        'readme = "../../outside.md"\n',
        encoding="utf-8",
    )

    findings = release._cargo_findings(
        tmp_path, repository(("library", "crates-io"))
    )

    assert any(
        "points outside" in finding.message and not finding.fixable
        for finding in findings
    )
    assert any(
        "README" in finding.message and not finding.fixable for finding in findings
    )


def test_cargo_release_requires_a_reproducible_bump_procedure(tmp_path: Path) -> None:
    (tmp_path / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "1.2.3"\nlicense = "MIT"\n'
        'repository = "https://github.com/acme/demo"\nreadme = "README.md"\n',
        encoding="utf-8",
    )
    (tmp_path / "README.md").write_text("# demo\n", encoding="utf-8")

    findings = release._cargo_findings(tmp_path, repository(("library", "crates-io")))

    assert any("version-controlled Cargo registry bump procedure" in item.message for item in findings)


def test_unpublished_workspace_inheritance_skips_release_policy_and_fixes(
    tmp_path: Path,
) -> None:
    member = tmp_path / "crates" / "internal"
    member.mkdir(parents=True)
    (tmp_path / "Cargo.toml").write_text(
        '[workspace]\nmembers = ["crates/internal"]\n'
        '[workspace.package]\npublish = false\n',
        encoding="utf-8",
    )
    (member / "Cargo.toml").write_text(
        '[package]\nname = "internal-test"\npublish.workspace = true\n',
        encoding="utf-8",
    )

    registry_library = repository(("library", "crates-io"))
    assert release._cargo_findings(tmp_path, registry_library) == []
    assert release._cargo_fix(tmp_path, registry_library) == {}


def test_pypi_uv_metadata_fix_and_dynamic_version_diagnostic(tmp_path: Path) -> None:
    (tmp_path / "README.md").write_text("# demo\n", encoding="utf-8")
    pyproject = tmp_path / "pyproject.toml"
    pyproject.write_text(
        '[build-system]\nrequires = ["uv_build"]\nbuild-backend = "uv_build"\n\n'
        '[project]\nname = "demo"\nversion = "1.2.3"\n',
        encoding="utf-8",
    )
    repo = repository(("library", "pypi"))

    findings = release._python_findings(tmp_path, repo)
    assert any(finding.fixable for finding in findings)
    pyproject.write_text(
        release._python_fix(tmp_path, repo)["pyproject.toml"], encoding="utf-8"
    )
    assert not any(
        finding.fixable for finding in release._python_findings(tmp_path, repo)
    )

    pyproject.write_text(
        '[build-system]\nbuild-backend = "uv_build"\n\n'
        '[project]\nname = "demo"\ndynamic = ["version"]\n',
        encoding="utf-8",
    )
    assert any(
        "dynamic" in finding.message
        for finding in release._python_findings(tmp_path, repo)
    )


def test_pypi_does_not_require_a_release_workflow(tmp_path: Path) -> None:
    (tmp_path / "pyproject.toml").write_text(
        '[build-system]\nbuild-backend = "uv_build"\n\n'
        '[project]\nname = "demo"\nversion = "1.2.3"\n',
        encoding="utf-8",
    )

    findings = release._python_findings(tmp_path, repository(("library", "pypi")))

    assert not any("release workflow" in finding.message for finding in findings)


def test_npm_lockfile_version_drift_is_detected_and_repaired(tmp_path: Path) -> None:
    package = {"name": "demo", "version": "2.0.0", "packageManager": "npm@10.0.0"}
    lock = {
        "name": "demo",
        "version": "1.0.0",
        "lockfileVersion": 3,
        "packages": {"": {"name": "demo", "version": "1.0.0"}},
    }
    (tmp_path / "package.json").write_text(
        json.dumps(package, indent=2) + "\n", encoding="utf-8"
    )
    lock_path = tmp_path / "package-lock.json"
    lock_path.write_text(json.dumps(lock, indent=2) + "\n", encoding="utf-8")

    findings = release._npm_findings(tmp_path, repository(("tool", "npm")))
    assert any(finding.fixable for finding in findings)
    lock_path.write_text(
        release._npm_fix(tmp_path, repository())["package-lock.json"],
        encoding="utf-8",
    )
    fixed = json.loads(lock_path.read_text(encoding="utf-8"))
    assert fixed["version"] == "2.0.0"
    assert fixed["packages"][""]["version"] == "2.0.0"
    assert release._npm_findings(tmp_path, repository(("tool", "npm"))) == []


def test_npm_lockfile_without_root_version_is_not_claimed_fixable(
    tmp_path: Path,
) -> None:
    (tmp_path / "package.json").write_text(
        '{"name":"demo","version":"2.0.0"}\n', encoding="utf-8"
    )
    (tmp_path / "package-lock.json").write_text(
        '{"name":"demo","version":"2.0.0","lockfileVersion":3,'
        '"packages":{"":{"name":"demo"}}}\n',
        encoding="utf-8",
    )

    findings = release._npm_findings(tmp_path, repository(("tool", "npm")))

    assert any(
        "root version" in finding.message and not finding.fixable
        for finding in findings
    )
    assert release._npm_fix(tmp_path, repository(("tool", "npm"))) == {}


def test_npm_v1_lockfile_version_drift_can_be_repaired(tmp_path: Path) -> None:
    (tmp_path / "package.json").write_text(
        '{"name":"demo","version":"2.0.0"}\n', encoding="utf-8"
    )
    (tmp_path / "package-lock.json").write_text(
        '{"name":"demo","version":"1.0.0","lockfileVersion":1,"dependencies":{}}\n',
        encoding="utf-8",
    )

    plan = release._npm_fix(tmp_path, repository(("tool", "npm")))

    assert "package-lock.json" in plan
    assert json.loads(plan["package-lock.json"])["version"] == "2.0.0"


def test_private_npm_workspace_checks_public_package_lock_versions(
    tmp_path: Path,
) -> None:
    (tmp_path / "package.json").write_text(
        '{"name":"workspace","private":true,"workspaces":["packages/*",'
        '"!packages/internal"],'
        '"packageManager":"npm@10.0.0"}\n',
        encoding="utf-8",
    )
    package_dir = tmp_path / "packages" / "public"
    package_dir.mkdir(parents=True)
    (package_dir / "package.json").write_text(
        '{"name":"public","version":"1.2.3"}\n', encoding="utf-8"
    )
    internal_dir = tmp_path / "packages" / "internal"
    internal_dir.mkdir(parents=True)
    (internal_dir / "package.json").write_text(
        '{"name":"internal"}\n', encoding="utf-8"
    )
    lock = {
        "name": "workspace",
        "version": "1.0.0",
        "lockfileVersion": 3,
        "packages": {
            "": {"name": "workspace"},
            "packages/public": {"name": "public", "version": "1.2.3"},
        },
    }
    (tmp_path / "package-lock.json").write_text(
        json.dumps(lock) + "\n", encoding="utf-8"
    )

    assert release._npm_findings(tmp_path, repository(("tool", "npm"))) == []

    lock["packages"].pop("packages/public")
    (tmp_path / "package-lock.json").write_text(
        json.dumps(lock) + "\n", encoding="utf-8"
    )
    findings = release._npm_findings(tmp_path, repository(("tool", "npm")))
    assert any("no entry for public workspace package" in item.message for item in findings)


def test_private_npm_package_without_public_workspaces_is_not_published(
    tmp_path: Path,
) -> None:
    (tmp_path / "package.json").write_text(
        '{"name":"internal-tools","private":true}\n', encoding="utf-8"
    )

    assert release._npm_findings(tmp_path, repository(("tool", "npm"))) == []


def test_gha_syntax_validates_owned_fork_workflows(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    path = write_workflow(tmp_path, "invalid")
    owned = path.with_name("ci.yml")
    path.rename(owned)
    path.with_name("release.yml").write_text("on: workflow_dispatch\n", encoding="utf-8")
    validated: list[Path] = []

    def lint(_root: Path, _repo: Repository, files: list[Path]) -> list[Finding]:
        validated.extend(files)
        return []

    monkeypatch.setattr(actions, "_workflow_lint_findings", lint)
    assert actions._syntax_findings(tmp_path, repository(("tool", "fork"))) == []
    assert validated == [owned]
