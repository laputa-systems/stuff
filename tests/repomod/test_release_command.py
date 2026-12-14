from __future__ import annotations

import argparse
import shutil
from functools import partial
from pathlib import Path

import pytest
from github_fakes import UseGitHub, workflow_run_json

from repomod import github, handoff
from repomod.catalog import load_catalog
from repomod.cmd import release as release_cmd
from repomod.dependencies.model import Ecosystem
from repomod.mirror import Package, Report
from repomod.rules import tools_lock
from repomod.types import CiResult, CiState, RemoteRepository, RepoId, Repository, Rule

HANDOFF_FIXTURES = Path(__file__).resolve().parent / "fixtures" / "handoff"
APPROVED = "89abcdef0123456789abcdef0123456789abcdef"
NATIVE = "sparse+https://crates.17166969.xyz/current/registry/"


def _release_args(repo: list[str], **options: object) -> argparse.Namespace:
    values: dict[str, object] = {
        "propagate": False, "consumer": [], "workers": 4, "no_mirror": False, "no_auto_merge": False
    }
    values.update(options)
    return argparse.Namespace(repo=repo, tag=[], **values)


def repository(name: str) -> Repository:
    return Repository(RepoId("acme", name), ("tool",))


def release_status(name: str, state: str, commits: int | None) -> github.ReleaseStatus:
    return github.ReleaseStatus(
        name, "v1", None, None, None, "a" * 40, commits, state
    )


def use_catalog(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    catalog_path = tmp_path / "catalog.toml"
    catalog_path.write_text(
        'version = 1\n\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n\n'
        '[repos."acme"]\nold = ["tool"]\nfresh = ["tool"]\nempty = ["tool"]\n',
        encoding="utf-8",
    )
    loaded = load_catalog(catalog_path, {"HOME": str(tmp_path)})
    monkeypatch.setattr("repomod.cmd.common.default_catalog", lambda: loaded)


def use_dispatch(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    dispatched: list[str] = []

    def dispatch(catalog, target: release_cmd.ReleaseTarget) -> None:
        dispatched.append(target.name)
        target.state = release_cmd._STATE_PASSED
        target.detail = "ok"

    monkeypatch.setattr(release_cmd, "_dispatch_target", dispatch)
    return dispatched


def test_release_is_stale_only_at_the_status_age_threshold() -> None:
    assert release_cmd._release_is_stale(release_status("acme/demo", "behind", 10))
    assert release_cmd._release_is_stale(release_status("acme/demo", "diverged", 64))
    assert not release_cmd._release_is_stale(release_status("acme/demo", "behind", 9))
    assert not release_cmd._release_is_stale(release_status("acme/demo", "up-to-date", 0))
    assert not release_cmd._release_is_stale(release_status("acme/demo", "no-releases", None))
    assert not release_cmd._release_is_stale(None)


def test_stale_repositories_keeps_only_stale_release_statuses() -> None:
    old, fresh, empty = (repository(name) for name in ("old", "fresh", "empty"))
    releases = {
        "acme/old": release_status("acme/old", "behind", 12),
        "acme/fresh": release_status("acme/fresh", "up-to-date", 0),
        "acme/empty": release_status("acme/empty", "no-releases", None),
    }
    assert release_cmd._stale_repositories((old, fresh, empty), releases) == (old,)


def test_release_without_selectors_targets_only_stale_repositories(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    use_catalog(tmp_path, monkeypatch)
    remotes = {
        name: RemoteRepository(name, "main", "a" * 40, False)
        for name in ("acme/old", "acme/fresh", "acme/empty")
    }
    monkeypatch.setattr(github, "remote_metadata", lambda repositories: remotes)
    releases = {
        "acme/old": release_status("acme/old", "behind", 12),
        "acme/fresh": release_status("acme/fresh", "up-to-date", 0),
        "acme/empty": release_status("acme/empty", "no-releases", None),
    }
    monkeypatch.setattr(github, "release_status", lambda repositories, remotes: releases)
    dispatched = use_dispatch(monkeypatch)

    assert release_cmd._release(_release_args([])) == 0
    assert dispatched == ["acme/old"]
    assert "1 of 3 repositories" in capsys.readouterr().err


@pytest.mark.parametrize(
    ("state", "sha", "error", "expected"),
    [
        ("passed", "a" * 40, None, None),
        ("failed", "a" * 40, None, "CI on aaaaaaaaaaaa is failed"),
        ("pending", "a" * 40, None, "CI on aaaaaaaaaaaa is pending"),
        ("none", "a" * 40, None, "CI on aaaaaaaaaaaa is none"),
        ("passed", "b" * 40, None, "CI result is not for the default branch tip"),
        ("passed", "a" * 40, "API down", "CI unavailable: API down"),
    ],
)
def test_ci_gate_requires_passed_results_on_the_tip(
    monkeypatch: pytest.MonkeyPatch,
    state: CiState,
    sha: str,
    error: str | None,
    expected: str | None,
) -> None:
    remote = RemoteRepository("acme/old", "main", "a" * 40, False)
    result = CiResult("acme/old", "main", sha, state, (), error=error)
    monkeypatch.setattr(
        github, "ci_status", lambda repositories, remotes, **kwargs: {"acme/old": result}
    )

    assert release_cmd._ci_gate_detail(repository("old"), remote) == expected


def test_dispatch_is_blocked_when_ci_is_red(monkeypatch: pytest.MonkeyPatch) -> None:
    remote = RemoteRepository("acme/old", "main", "a" * 40, False)
    target = release_cmd.ReleaseTarget(
        repository=repository("old"),
        workflow=None,
        remote=remote,
        tag=None,
        state=release_cmd._STATE_SKIPPED,
        detail="pending",
    )
    result = CiResult("acme/old", "main", "a" * 40, "failed", ())
    monkeypatch.setattr(release_cmd, "_release_workflow", lambda catalog, repository: "release.yml")
    monkeypatch.setattr(
        github, "ci_status", lambda repositories, remotes, **kwargs: {"acme/old": result}
    )

    def forbidden(*args: object, **kwargs: object) -> None:
        pytest.fail("a red commit must not reach dispatch or tag checks")

    monkeypatch.setattr(github, "dispatch_workflow", forbidden)
    monkeypatch.setattr(github, "release_tag_exists", forbidden)

    release_cmd._dispatch_target(None, target)

    assert target.state == release_cmd._STATE_BLOCKED
    assert target.detail == "CI on aaaaaaaaaaaa is failed"


@pytest.mark.parametrize(
    ("workflow_body", "expected"),
    [
        ("run: gh release create \"$GITHUB_REF_NAME\" --notes-file release-notes.md", None),
        ("env: {RELEASE_TAG: 'release-${{ github.sha }}'}", "release.yml"),
        ("run: gh release create \"release-${GITHUB_SHA}\" --prerelease", "release.yml"),
    ],
)
def test_release_requires_a_commit_tag(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, workflow_body: str, expected: str | None
) -> None:
    use_catalog(tmp_path, monkeypatch)
    workflows = tmp_path / "repos" / "old" / ".github" / "workflows"
    workflows.mkdir(parents=True)
    (workflows / "release.yml").write_text(
        f"on:\n  workflow_dispatch:\njobs:\n  release:\n    steps:\n      - {workflow_body}\n",
        encoding="utf-8",
    )

    catalog = release_cmd.common.default_catalog()
    assert release_cmd._release_workflow(catalog, repository("old")) == expected


def test_release_with_explicit_repo_bypasses_release_age_filter(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    use_catalog(tmp_path, monkeypatch)
    remotes = {
        name: RemoteRepository(name, "main", "a" * 40, False)
        for name in ("acme/old", "acme/fresh", "acme/empty")
    }
    monkeypatch.setattr(github, "remote_metadata", lambda repositories: remotes)

    def forbidden(*args: object, **kwargs: object) -> None:
        pytest.fail("release status must not be queried for explicit selectors")

    monkeypatch.setattr(github, "release_status", forbidden)
    dispatched = use_dispatch(monkeypatch)

    assert release_cmd._release(_release_args(["acme/fresh"])) == 0
    assert dispatched == ["acme/fresh"]


def test_release_attaches_the_run_for_the_tip_and_polls_it(github_api: UseGitHub) -> None:
    tip = "a" * 40
    target = release_cmd.ReleaseTarget(
        repository=repository("old"),
        workflow="release.yml",
        remote=RemoteRepository("acme/old", "main", tip, False),
        tag=f"release-{tip}",
        state=release_cmd._STATE_SKIPPED,
        detail="pending",
    )
    transport = github_api([
        {
            "total_count": 2,
            "workflow_runs": [
                workflow_run_json(8, head_sha="b" * 40),
                workflow_run_json(7, head_sha=tip, status="in_progress", conclusion=None),
            ],
        },
        workflow_run_json(7, head_sha=tip, conclusion="failure"),
    ])

    assert release_cmd._attach_run(target)
    assert (target.state, target.detail) == (release_cmd._STATE_RUNNING, f"release-{tip} in_progress")
    assert (target.run_id, target.run_url) == (7, "https://github.invalid/acme/demo/actions/runs/7")

    assert release_cmd._poll_run(target)
    assert (target.state, target.detail) == (release_cmd._STATE_FAILED, f"release-{tip} failure")
    assert [call.path for call in transport.calls] == [
        "repos/acme/old/actions/workflows/release.yml/runs?per_page=15&branch=main&event=workflow_dispatch",
        "repos/acme/old/actions/runs/7",
    ]


class Propagation:
    """Records what a hand-off asks the mirror, the audit cache and the fix flow to do."""

    def __init__(self) -> None:
        self.synced: list[str] = []
        self.mirrored: list[Package] = []
        self.forgotten: list[tuple[tuple[str, ...], frozenset[str]]] = []
        self.fixes: list[tuple[tuple[Repository, ...], tuple[Rule, ...], dict[str, object]]] = []


def use_fleet(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, *, ci: CiState = "passed") -> Propagation:
    catalog_path = tmp_path / "catalog.toml"
    catalog_path.write_text(
        'version = 1\n\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n\n'
        '[repos."acme"]\nptytest = ["library", "crates-io", "rust"]\n'
        'consumer = ["tool", "rust"]\nbystander = ["tool", "rust"]\n\n'
        '[repos."laputa-systems"]\ngluon = ["build"]\n',
        encoding="utf-8",
    )
    loaded = load_catalog(catalog_path, {"HOME": str(tmp_path)})
    monkeypatch.setattr("repomod.cmd.common.default_catalog", lambda: loaded)
    monkeypatch.setattr(tools_lock.paths, "POLICY", HANDOFF_FIXTURES / "policy")
    repos = tmp_path / "repos"
    (repos / "ptytest" / "support").mkdir(parents=True)
    (repos / "ptytest" / "Cargo.toml").write_text(
        '[workspace]\nmembers = ["support"]\n\n[package]\nname = "laputa-ptytest"\nversion = "0.5.1"\n',
        encoding="utf-8",
    )
    (repos / "ptytest" / "support" / "Cargo.toml").write_text(
        '[package]\nname = "laputa-ptytest-support"\nversion = "0.5.1"\n', encoding="utf-8"
    )
    shutil.copytree(HANDOFF_FIXTURES / "before" / "crates", repos / "consumer")
    (repos / "bystander").mkdir()
    (repos / "bystander" / "Cargo.toml").write_text(
        '[package]\nname = "bystander"\nversion = "0.1.0"\n\n[dependencies]\nserde = "1"\n', encoding="utf-8"
    )
    (repos / "laputa-systems" / "gluon").mkdir(parents=True)
    # These cover the hand-off and the rollback dispatch; test_repomod_xsh covers dispatch in XSH.
    monkeypatch.setenv("REPOMOD_ENGINE", "python")
    names = ("acme/ptytest", "acme/consumer", "acme/bystander", "laputa-systems/gluon")
    remotes = {name: RemoteRepository(name, "main", "a" * 40, False) for name in names}
    monkeypatch.setattr(github, "remote_metadata", lambda repositories: remotes)
    monkeypatch.setattr(
        github,
        "ci_status",
        lambda repositories, remotes, **_: {
            str(repository.id): CiResult(str(repository.id), "main", "a" * 40, ci, ()) for repository in repositories
        },
    )
    recorded = Propagation()

    def sync(catalog, remotes, repositories, *, jobs):
        recorded.synced.extend(str(repository.id) for repository in repositories)
        return False

    def mirror_crates(packages, **_):
        recorded.mirrored.extend(packages)
        return Report(published=set(packages))

    def run_fixes(catalog, repositories, fixers, **options):
        recorded.fixes.append((repositories, fixers, options))
        return 0

    monkeypatch.setattr(release_cmd.checkout_sync, "sync_checkouts", sync)
    monkeypatch.setattr(release_cmd.mirror, "mirror_crates", mirror_crates)
    monkeypatch.setattr(
        release_cmd.audit,
        "forget_latest",
        lambda sources, names: recorded.forgotten.append((tuple(sources), frozenset(names))),
    )
    monkeypatch.setattr(release_cmd.fix_command, "run_fixes", run_fixes)
    monkeypatch.setattr(
        handoff, "resolve", partial(handoff.resolve, latest=lambda name, index: "0.5.1")
    )
    return recorded


def test_propagate_hands_a_crate_release_to_the_repositories_that_pin_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    recorded = use_fleet(tmp_path, monkeypatch)

    status = release_cmd._release(_release_args(["acme/ptytest"], propagate=True, workers=2, no_auto_merge=True))

    output = capsys.readouterr()
    assert status == 0, output.err
    assert "acme/ptytest: handing off release-aaaaaaaaaaaa to acme/consumer" in output.out
    assert sorted(recorded.synced) == ["acme/bystander", "acme/consumer", "acme/ptytest", "laputa-systems/gluon"]
    assert recorded.mirrored == [Package(Ecosystem.CARGO, "laputa-ptytest", "0.5.1")]
    assert [names for _sources, names in recorded.forgotten] == [
        frozenset({"laputa-ptytest", "laputa-ptytest-support"})
    ]
    [(repositories, fixers, options)] = recorded.fixes
    assert [str(repository.id) for repository in repositories] == ["acme/consumer"]
    assert options == {"workers": 2, "mirror": False, "auto_merge": False, "selected": True}
    [rule] = fixers
    consumer = tmp_path / "repos" / "consumer"
    messages = {finding.message for finding in rule.check(consumer, repositories[0])}
    assert "Cargo.toml requires laputa-ptytest 0.4; acme/ptytest released 0.5.1" in messages
    assert (
        "crates/macros/Cargo.toml pins laputa-ptytest-proc at 0123456789ab; acme/ptytest released aaaaaaaaaaaa"
        not in messages
    )
    assert rule.commit_message == "build(deps): adopt ptytest aaaaaaaaaaaa"


def test_propagate_fails_when_a_consumer_checkout_is_missing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    recorded = use_fleet(tmp_path, monkeypatch)
    shutil.rmtree(tmp_path / "repos" / "bystander")

    assert release_cmd._release(_release_args(["acme/ptytest"], propagate=True)) == 1

    assert "acme/bystander: cannot read pins of acme/ptytest: no synced checkout" in capsys.readouterr().err
    [(repositories, _fixers, _options)] = recorded.fixes
    assert [str(repository.id) for repository in repositories] == ["acme/consumer"]


def test_propagate_waits_for_green_ci_on_a_producer_without_a_release_workflow(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    recorded = use_fleet(tmp_path, monkeypatch, ci="failed")

    assert release_cmd._release(_release_args(["acme/ptytest"], propagate=True)) == 1

    assert "acme/ptytest: hand-off blocked: CI on aaaaaaaaaaaa is failed" in capsys.readouterr().err
    assert (recorded.synced, recorded.fixes) == ([], [])


def test_propagate_skips_a_release_that_did_not_pass(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    recorded = use_fleet(tmp_path, monkeypatch)

    def fail(catalog, target: release_cmd.ReleaseTarget) -> None:
        target.workflow = "release.yml"
        target.state = release_cmd._STATE_FAILED
        target.detail = "release run failed"

    monkeypatch.setattr(release_cmd, "_dispatch_target", fail)

    assert release_cmd._release(_release_args(["acme/ptytest"], propagate=True)) == 1

    assert "acme/ptytest: hand-off skipped: release failed" in capsys.readouterr().err
    assert recorded.fixes == []


def test_propagate_hands_off_the_approved_tools_lock_release(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    recorded = use_fleet(tmp_path, monkeypatch)
    shutil.copytree(HANDOFF_FIXTURES / "before" / "assets", tmp_path / "repos" / "bystander", dirs_exist_ok=True)
    requested: list[str] = []

    def resolve(producer, revision, found, **_):
        requested.append(revision)
        return handoff.Handoff(producer, revision, None, {}, {}, None)

    monkeypatch.setattr(handoff, "resolve", resolve)
    use_dispatch(monkeypatch)

    status = release_cmd._release(_release_args(["laputa-systems/gluon"], propagate=True, no_mirror=True))

    output = capsys.readouterr()
    assert status == 0, output.err
    assert (
        f"fleet/policy/tools-lock.toml approves release-{APPROVED}; approve release-{'a' * 40} there to hand it off"
        in output.err
    )
    assert requested == [APPROVED]
    [(repositories, _fixers, _options)] = recorded.fixes
    assert [str(repository.id) for repository in repositories] == ["acme/bystander"]
    assert recorded.mirrored == []


@pytest.mark.parametrize(
    ("repo", "options", "error"),
    [
        ([], {"propagate": True}, "--propagate requires --repo"),
        (["acme/old"], {"consumer": ["acme/fresh"]}, "--consumer, --no-mirror and --no-auto-merge require --propagate"),
        (["acme/old"], {"no_mirror": True}, "--consumer, --no-mirror and --no-auto-merge require --propagate"),
        (["acme/old"], {"workers": 0}, "--workers must be at least one"),
    ],
)
def test_release_rejects_hand_off_options_it_would_ignore(
    repo: list[str], options: dict[str, object], error: str
) -> None:
    with pytest.raises(ValueError, match=error):
        release_cmd._release(_release_args(repo, **options))
