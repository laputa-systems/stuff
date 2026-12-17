from __future__ import annotations

import os
import shutil
from collections.abc import Callable, Generator
from pathlib import Path

import pytest
from action_lock_fakes import write_action_lock
from github_fakes import Call, FakeTransport, Replies, UseGitHub, install

from repomod import xsh_runtime


@pytest.fixture
def github_api(monkeypatch: pytest.MonkeyPatch) -> UseGitHub:
    def use(replies: Replies) -> FakeTransport:
        client, transport = install(replies)
        monkeypatch.setattr("repomod.github._default_client", lambda: client)
        return transport

    return use


@pytest.fixture(autouse=True)
def offline_github(github_api: UseGitHub) -> None:
    def refuse(call: Call) -> object:
        raise AssertionError(f"unexpected GitHub request: {call.method} {call.path}")

    github_api(refuse)


@pytest.fixture(autouse=True)
def public_repositories(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        "repomod.github.repository_visibility",
        lambda repositories, **_: {str(repository.id): False for repository in repositories},
    )


@pytest.fixture(autouse=True)
def unpaced_crates_io(monkeypatch: pytest.MonkeyPatch) -> None:
    from repomod import audit

    monkeypatch.setattr(audit, "_CRATES_PACER", audit._Pacer(0.0))


@pytest.fixture
def git_environment(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    global_config = tmp_path / "gitconfig"
    global_config.write_text(
        "[user]\n\tname = Test User\n\temail = test@example.invalid\n",
        encoding="utf-8",
    )
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", str(global_config))
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    monkeypatch.setenv("GIT_TERMINAL_PROMPT", "0")
    monkeypatch.setenv("HOME", str(home))


@pytest.fixture
def offline_action_lock(tmp_path_factory: pytest.TempPathFactory, monkeypatch: pytest.MonkeyPatch) -> None:
    from repomod.git import run_git
    from repomod.rules import actions

    scratch_plan = actions._scratch_action_plan
    monkeypatch.setenv("TMPDIR", str(tmp_path_factory.mktemp("action-lock-scratch")))

    def snapshot(root: Path, allowed: set[str], prepare: Callable[[Path], None]) -> dict[str, str]:
        fixture = tmp_path_factory.mktemp("action-lock") / "repo"
        shutil.copytree(root, fixture, symlinks=True, ignore=shutil.ignore_patterns(".git"))
        run_git(["init"], cwd=fixture)
        run_git(["add", "."], cwd=fixture)
        run_git(
            ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
             "commit", "--allow-empty", "-m", "fixture"],
            cwd=fixture,
        )
        return scratch_plan(fixture, allowed, prepare)

    def generate(
        root: Path, workflows: list[str], pins: dict[str, actions.Pin], *, migrate_local_actions: bool = False
    ) -> actions.ActionLock:
        lock = actions._read_action_lock(root)
        entries = {path: {key: lock.commits[key] for key in keys} for path, keys in lock.workflows.items()}
        for path in workflows:
            entries[path] = {}
            for use in actions.action_uses((root / path).read_text(encoding="utf-8"), workflow=True):
                reference = use.reference
                pin = pins.get(reference.action)
                if reference.lockable and pin is not None and pin.version == reference.ref:
                    entries[path][reference.lock_key] = pin.sha
        write_action_lock(root, entries)
        return actions._read_action_lock(root)

    monkeypatch.setattr(actions, "_scratch_action_plan", snapshot)
    monkeypatch.setattr(actions, "_generate_action_lock", generate)


@pytest.fixture(scope="session", autouse=True)
def pinned_xsh_cache(tmp_path_factory: pytest.TempPathFactory) -> Generator[None]:
    """Seed the runtime cache from a PATH xsh that is the pinned release, so tests need no download."""
    found = shutil.which("xsh")
    with pytest.MonkeyPatch.context() as context:
        if found is not None:
            asset = xsh_runtime.pinned_asset()
            if xsh_runtime.matches(Path(found), asset):
                cache = tmp_path_factory.mktemp("xsh-runtime")
                (cache / asset.sha256).mkdir()
                shutil.copy(found, cache / asset.sha256 / "xsh")
                context.setenv("REPOMOD_XSH_CACHE", str(cache))
        yield

@pytest.fixture
def workflow_checkout(
    tmp_path: Path, tmp_path_factory: pytest.TempPathFactory, monkeypatch: pytest.MonkeyPatch,
) -> None:
    from repomod import paths
    from repomod.git import run_git
    from repomod.rules.actions import load_pins

    run_git(["init"], cwd=tmp_path)
    run_git(
        ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false",
         "commit", "--allow-empty", "-m", "fixture"],
        cwd=tmp_path,
    )
    directory = tmp_path_factory.mktemp("workflow")
    monkeypatch.setenv("TMPDIR", str(directory))
    pins = load_pins(paths.CATALOG.parent / "policy/actions.toml")
    entries = {f"{key}@{pin.version}": pin.sha for key, pin in pins.items()}
    write_action_lock(directory, {f".github/workflows/{name}.yml": entries for name in ("ci", "lint", "pinned")})
    gh = directory / "gh"
    gh.write_text(
        '#!/bin/sh\nset -eu\nif [ "$*" = "auth token" ]; then echo fixture-token; exit; fi\n'
        '[ "$1" = actions-lock ]\ncp "$FAKE_LOCK" .github/workflows/actions.lock\n',
        encoding="utf-8",
    )
    gh.chmod(0o755)
    monkeypatch.setenv("FAKE_LOCK", str(directory / ".github/workflows/actions.lock"))
    monkeypatch.setenv("PATH", f"{directory}{os.pathsep}{os.environ['PATH']}")
