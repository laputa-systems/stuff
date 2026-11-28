from __future__ import annotations

import argparse
from pathlib import Path

import pytest

from repomod import github
from repomod.catalog import load_catalog
from repomod.cmd import release as release_cmd
from repomod.types import RemoteRepository, RepoId, Repository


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
