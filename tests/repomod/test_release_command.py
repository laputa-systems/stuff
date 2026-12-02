from __future__ import annotations

import argparse
from pathlib import Path

import pytest
from github_fakes import UseGitHub, workflow_run_json

from repomod import github
from repomod.catalog import load_catalog
from repomod.cmd import release as release_cmd
from repomod.types import CiResult, CiState, RemoteRepository, RepoId, Repository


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

    assert release_cmd._release(argparse.Namespace(repo=[], tag=[])) == 0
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

    assert release_cmd._release(argparse.Namespace(repo=["acme/fresh"], tag=[])) == 0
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
