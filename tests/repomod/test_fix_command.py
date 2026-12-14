from __future__ import annotations

import argparse
import threading
from pathlib import Path

import pytest
from fix_helpers import file_rule, git, initialize_repository

from repomod.cmd import fix as command
from repomod.github import AutoMergeHeld, AutoMergeSkipped, FixPullRequest
from repomod.policy import PolicyError
from repomod.types import Catalog, RemoteRepository, RepoId, Repository


@pytest.mark.parametrize("change_during_fix", [False, True])
def test_fix_publishes_only_from_unchanged_canonical_checkout(
    tmp_path: Path,
    git_environment: None,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    change_during_fix: bool,
) -> None:
    catalog, repository, path, base = initialize_repository(tmp_path)
    git("checkout", "-b", "user-feature", cwd=path)

    def commit_user_change(root: Path, repo: Repository) -> None:
        if not change_during_fix:
            return
        (path / "user.txt").write_text("user work\n", encoding="utf-8")
        git("add", "user.txt", cwd=path)
        git("commit", "-m", "user work", cwd=path)

    rule = file_rule("witness", "fix.txt", "fixed\n", on_fix=commit_user_change)
    remote = RemoteRepository(str(repository.id), "main", base, False)
    monkeypatch.setattr(command.common, "default_catalog", lambda: catalog)
    monkeypatch.setattr(command.common, "with_visibility", lambda repos: repos)
    monkeypatch.setattr(command.policy, "validate_ignored_rules", lambda repos: None)
    monkeypatch.setattr(command.policy, "selected_rules", lambda **kwargs: (rule,))
    monkeypatch.setattr(command.github, "remote_metadata", lambda repos: {str(repository.id): remote})
    monkeypatch.setattr(command.checkout_sync, "sync_checkouts", lambda *args, **kwargs: False)
    monkeypatch.setattr(
        command.fix_engine, "_policy_findings", lambda root, repo, extra: tuple(extra.check(root, repo))
    )
    monkeypatch.setattr(command.fix_engine, "unpublished_policy", lambda root: ("origin/main", ()))
    monkeypatch.setattr(command.github, "repomod_pull_requests", lambda repos, jobs: {})
    published: list[str] = []

    def create_pr(repo: object, branch: str, base_branch: str, *, auto_merge: bool) -> FixPullRequest:
        published.append(branch)
        return FixPullRequest("https://example.invalid/pr/1", AutoMergeSkipped("fixture"))

    monkeypatch.setattr(command.github, "ensure_fix_pull_request", create_pr)
    args = argparse.Namespace(
        workers=1, repo=["acme/demo"], tag=[], rule=["witness"], no_mirror=True, no_auto_merge=False,
        max_pull_requests=8,
    )

    assert command._fix(args) == int(change_during_fix)

    output = capsys.readouterr()
    branches = git("for-each-ref", "--format=%(refname:short)", "refs/heads/repomod/fix", cwd=path).stdout.splitlines()
    assert len(branches) == 1
    assert git("show", f"{branches[0]}:fix.txt", cwd=path).stdout == "fixed\n"
    assert git("branch", "--show-current", cwd=path).stdout.strip() == "user-feature"
    assert git("status", "--porcelain", cwd=path).stdout == ""
    remote_branches = git(
        "--git-dir", str(tmp_path / "remote.git"), "for-each-ref", "--format=%(refname:short)", "refs/heads/repomod/fix"
    ).stdout.splitlines()
    if change_during_fix:
        assert "canonical checkout changed during fixing" in output.err
        assert published == []
        assert remote_branches == []
        assert "pushed" not in output.out
        assert (path / "user.txt").read_text(encoding="utf-8") == "user work\n"
    else:
        assert output.err == ""
        assert published == branches
        assert remote_branches == branches
        assert "pushed; PR https://example.invalid/pr/1" in output.out


@pytest.mark.parametrize("no_auto_merge", [False, True])
def test_fix_forwards_the_auto_merge_hold_to_pull_request_publication(
    tmp_path: Path,
    git_environment: None,
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    no_auto_merge: bool,
) -> None:
    catalog, repository, _path, base = initialize_repository(tmp_path)
    rule = file_rule("witness", "fix.txt", "fixed\n")
    remote = RemoteRepository(str(repository.id), "main", base, False)
    monkeypatch.setattr(command.common, "default_catalog", lambda: catalog)
    monkeypatch.setattr(command.common, "with_visibility", lambda repos: repos)
    monkeypatch.setattr(command.policy, "validate_ignored_rules", lambda repos: None)
    monkeypatch.setattr(command.policy, "selected_rules", lambda **kwargs: (rule,))
    monkeypatch.setattr(command.github, "remote_metadata", lambda repos: {str(repository.id): remote})
    monkeypatch.setattr(command.checkout_sync, "sync_checkouts", lambda *args, **kwargs: False)
    monkeypatch.setattr(
        command.fix_engine, "_policy_findings", lambda root, repo, extra: tuple(extra.check(root, repo))
    )
    monkeypatch.setattr(command.fix_engine, "unpublished_policy", lambda root: ("origin/main", ()))
    monkeypatch.setattr(command.github, "repomod_pull_requests", lambda repos, jobs: {})
    requested: list[bool] = []

    def create_pr(repo: object, branch: str, base_branch: str, *, auto_merge: bool) -> FixPullRequest:
        requested.append(auto_merge)
        outcome = AutoMergeHeld(disabled_existing=False) if not auto_merge else AutoMergeSkipped("fixture")
        return FixPullRequest("https://example.invalid/pr/1", outcome)

    monkeypatch.setattr(command.github, "ensure_fix_pull_request", create_pr)
    args = argparse.Namespace(
        workers=1, repo=["acme/demo"], tag=[], rule=["witness"], no_mirror=True, no_auto_merge=no_auto_merge,
        max_pull_requests=8,
    )

    assert command._fix(args) == 0

    assert requested == [not no_auto_merge]
    if no_auto_merge:
        assert "auto-merge held" in capsys.readouterr().out


def test_compile_cache_rollout_requires_explicit_rule(
    tmp_path: Path, git_environment: None, monkeypatch: pytest.MonkeyPatch,
) -> None:
    catalog, repository, _, _ = initialize_repository(tmp_path)
    monkeypatch.setattr(command.common, "default_catalog", lambda: catalog)
    monkeypatch.setattr(command.common, "with_visibility", lambda repos: repos)
    monkeypatch.setattr(command.policy, "selected_rules", lambda **kwargs: (
        file_rule("compile-cache", "fix.txt", "fixed\n"),
    ))
    repo = str(repository.id)
    with pytest.raises(PolicyError, match="no automatic fixer"):
        command._fix(argparse.Namespace(workers=1, repo=[repo], tag=[], rule=[]))


def test_an_interrupt_lets_running_fixes_finish_and_starts_no_others(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    repositories = tuple(Repository(RepoId("acme", name), ("tool",)) for name in ("one", "two", "three"))
    catalog = Catalog(tmp_path / "catalog.toml", tmp_path / "repos", "acme", repositories)
    remotes = {
        str(repository.id): RemoteRepository(str(repository.id), "main", "a" * 40, False)
        for repository in repositories
    }
    monkeypatch.setattr(command.github, "remote_metadata", lambda repos: remotes)
    monkeypatch.setattr(command.checkout_sync, "sync_checkouts", lambda *args, **kwargs: False)
    started = threading.Event()
    release = threading.Event()
    fixed: list[str] = []

    def fix_repository(catalog: Catalog, repository: Repository, *args: object) -> object:
        fixed.append(str(repository.id))
        started.set()
        assert release.wait(5)
        return command.fix_engine.FixOutcome(str(repository.id))

    def interrupted(futures: object) -> object:
        assert started.wait(5)
        threading.Timer(0.2, release.set).start()
        raise KeyboardInterrupt

    monkeypatch.setattr(command.fix_engine, "fix_repository", fix_repository)
    monkeypatch.setattr(command.fix_engine, "unpublished_policy", lambda root: ("origin/main", ()))
    monkeypatch.setattr(command, "as_completed", interrupted)

    with pytest.raises(KeyboardInterrupt):
        command.run_fixes(
            catalog, repositories, (), workers=1, mirror=False, auto_merge=False, selected=True
        )

    assert fixed == ["acme/one"]
