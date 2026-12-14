from __future__ import annotations

from pathlib import Path

import pytest
from fix_helpers import git

from repomod.cli import _parser
from repomod.cmd import fix as command
from repomod.fix import FixOutcome, unpublished_policy
from repomod.github import AutoMergeSkipped, FixPullRequest
from repomod.policy import PolicyError
from repomod.types import Catalog, RemoteRepository, RepoId, RepomodPullRequest, Repository


def _policy_checkout(tmp_path: Path) -> Path:
    origin = tmp_path / "origin.git"
    root = tmp_path / "stuff"
    git("init", "--bare", "--initial-branch=main", str(origin))
    git("init", "--initial-branch=main", str(root))
    for relative, content in {
        "repomod/rules/demo.py": "RULE = 1\n",
        "fleet/policy/demo.toml": "approved = []\n",
        "fleet/catalog.toml": "version = 3\n",
        "docs/fleet.md": "# Fleet\n",
    }.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    git("add", "-A", cwd=root)
    git("commit", "-q", "-m", "base", cwd=root)
    git("remote", "add", "origin", str(origin), cwd=root)
    git("push", "-q", "origin", "main", cwd=root)
    git("remote", "set-head", "origin", "main", cwd=root)
    return root


def test_policy_and_rule_sources_must_match_origin_default_branch(
    tmp_path: Path, git_environment: None
) -> None:
    root = _policy_checkout(tmp_path)

    assert unpublished_policy(root) == ("origin/main", ())

    (root / "docs" / "fleet.md").write_text("# Fleet\nmore\n", encoding="utf-8")
    (root / "fleet" / "catalog.toml").write_text("version = 3\n# edited\n", encoding="utf-8")
    assert unpublished_policy(root) == ("origin/main", ())

    (root / "fleet" / "policy" / "demo.toml").write_text('approved = ["new"]\n', encoding="utf-8")
    git("commit", "-q", "-am", "approve new", cwd=root)
    (root / "repomod" / "rules" / "demo.py").write_text("RULE = 2\n", encoding="utf-8")
    (root / "fleet" / "policy" / "extra.toml").write_text("x = 1\n", encoding="utf-8")

    assert unpublished_policy(root) == (
        "origin/main",
        ("fleet/policy/demo.toml", "fleet/policy/extra.toml", "repomod/rules/demo.py"),
    )


def test_policy_merged_after_the_last_fetch_is_published(tmp_path: Path, git_environment: None) -> None:
    root = _policy_checkout(tmp_path)
    other = tmp_path / "other"
    git("clone", "-q", str(tmp_path / "origin.git"), str(other))
    (other / "fleet" / "policy" / "demo.toml").write_text('approved = ["merged"]\n', encoding="utf-8")
    git("commit", "-q", "-am", "approve merged", cwd=other)
    git("push", "-q", "origin", "main", cwd=other)
    (root / "fleet" / "policy" / "demo.toml").write_text('approved = ["merged"]\n', encoding="utf-8")

    assert unpublished_policy(root) == ("origin/main", ())


def test_fix_refuses_before_any_work_when_policy_is_unmerged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    repository = Repository(RepoId("acme", "demo"), ("tool",))
    catalog = Catalog(tmp_path / "catalog.toml", tmp_path / "repos", "acme", (repository,))
    monkeypatch.setattr(
        command.fix_engine, "unpublished_policy", lambda root: ("origin/main", ("fleet/policy/buildlib.toml",))
    )

    def unexpected(*args: object, **kwargs: object) -> object:
        raise AssertionError("fix touched GitHub or checkouts before checking its policy")

    monkeypatch.setattr(command.github, "remote_metadata", unexpected)
    monkeypatch.setattr(command.checkout_sync, "sync_checkouts", unexpected)

    with pytest.raises(PolicyError) as raised:
        command.run_fixes(catalog, (repository,), (), workers=1, mirror=False, auto_merge=False, selected=True)

    assert str(raised.value) == (
        "refusing to fix: these policy and rule sources differ from origin/main: fleet/policy/buildlib.toml; "
        "merge the policy change to origin/main and sync this checkout before publishing fixes"
    )


def _branch(index: int) -> str:
    return f"repomod/fix/{index:032x}"


def test_publication_stops_at_the_pull_request_cap_and_names_what_waits(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    selected = tuple(Repository(RepoId("acme", f"r{index:02}"), ("tool",)) for index in range(10))
    elsewhere = tuple(Repository(RepoId("acme", name), ("tool",)) for name in ("x1", "x2"))
    catalog = Catalog(tmp_path / "catalog.toml", tmp_path / "repos", "acme", (*selected, *elsewhere))
    remotes = {
        str(repository.id): RemoteRepository(str(repository.id), "main", "a" * 40, False)
        for repository in selected
    }
    monkeypatch.setattr(command.fix_engine, "unpublished_policy", lambda root: ("origin/main", ()))
    monkeypatch.setattr(command.github, "remote_metadata", lambda repos: remotes)
    monkeypatch.setattr(command.checkout_sync, "sync_checkouts", lambda *args, **kwargs: False)

    def fix_repository(catalog: Catalog, repository: Repository, *args: object) -> FixOutcome:
        index = selected.index(repository)
        return FixOutcome(
            str(repository.id),
            branch=_branch(index),
            base_head="a" * 40,
            branch_head="b" * 40,
            canonical_head="a" * 40,
            canonical_branch="main",
        )

    def pull_request(index: int, branch: str) -> RepomodPullRequest:
        return RepomodPullRequest(index, f"https://github.invalid/pull/{index}", branch, "c" * 40)

    listed = {str(repository.id): ([], None) for repository in catalog.repositories}
    listed["acme/x1"] = ([pull_request(1, _branch(100))], None)
    listed["acme/x2"] = ([pull_request(2, _branch(101))], None)
    listed["acme/r00"] = ([pull_request(3, _branch(0))], None)
    counted: list[tuple[str, ...]] = []

    def repomod_pull_requests(repositories: tuple[Repository, ...], jobs: int) -> object:
        counted.append(tuple(str(repository.id) for repository in repositories))
        return listed

    pushed: list[str] = []

    def push_fix_branch(repository: Repository, *args: object, **kwargs: object) -> tuple[str, None]:
        pushed.append(str(repository.id))
        return "pushed", None

    monkeypatch.setattr(command.fix_engine, "fix_repository", fix_repository)
    monkeypatch.setattr(command.github, "repomod_pull_requests", repomod_pull_requests)
    monkeypatch.setattr(command.fix_engine, "push_fix_branch", push_fix_branch)
    monkeypatch.setattr(
        command.github,
        "ensure_fix_pull_request",
        lambda *args, **kwargs: FixPullRequest("https://github.invalid/pull/new", AutoMergeSkipped("fixture")),
    )

    status = command.run_fixes(
        catalog, selected, (), workers=4, mirror=False, auto_merge=False, selected=True
    )

    output = capsys.readouterr()
    assert status == 1
    assert counted == [tuple(str(repository.id) for repository in catalog.repositories)]
    assert sorted(pushed) == [f"acme/r{index:02}" for index in range(6)]
    for index in range(6, 10):
        assert (
            f"acme/r{index:02}: held at the pull request cap: 3 repomod fix pull requests were open and a run "
            f"may leave at most 8; {_branch(index)} stays local, and the next repomod fix publishes it once "
            "open fix pull requests merge or close"
        ) in output.err

    pushed.clear()
    status = command.run_fixes(
        catalog, selected, (), workers=4, mirror=False, auto_merge=False, selected=True, pull_request_cap=2
    )

    assert status == 1
    assert pushed == []


def test_fix_cap_can_be_lowered_but_not_raised() -> None:
    parser = _parser()

    assert parser.parse_args(["fix"]).max_pull_requests == 8
    assert parser.parse_args(["fix", "--max-pull-requests", "3"]).max_pull_requests == 3
    for value in ("9", "0"):
        with pytest.raises(SystemExit):
            parser.parse_args(["fix", "--max-pull-requests", value])
    with pytest.raises(ValueError, match="between 1 and 8"):
        command.run_fixes(
            Catalog(Path("catalog.toml"), Path("repos"), "acme", ()),
            (),
            (),
            workers=1,
            mirror=False,
            auto_merge=False,
            selected=True,
            pull_request_cap=9,
        )



@pytest.mark.parametrize(
    ("case", "counted"),
    [
        ("ordinary catalog repository", True),
        ("archived repository", False),
        ("uncatalogued repository", False),
        ("IGNORE-tagged repository", False),
    ],
)
def test_pull_request_cap_counts_only_live_catalog_repositories(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, case: str, counted: bool
) -> None:
    target = Repository(RepoId("acme", "target"), ("tool",))
    holder = {
        "ordinary catalog repository": Repository(RepoId("acme", "live"), ("tool",)),
        "archived repository": Repository(RepoId("acme", "old"), ("tool",)),
        "uncatalogued repository": None,
        "IGNORE-tagged repository": Repository(RepoId("acme", "skip"), ("IGNORE", "tool")),
    }[case]
    catalog = Catalog(
        tmp_path / "catalog.toml",
        tmp_path / "repos",
        "acme",
        (target,) if holder is None else (target, holder),
    )
    holder_name = "acme/gone" if holder is None else str(holder.id)
    listed = {
        "acme/target": ([], None),
        holder_name: (
            [
                RepomodPullRequest(
                    4,
                    "https://github.invalid/pull/4",
                    _branch(200),
                    "c" * 40,
                    archived=case == "archived repository",
                )
            ],
            None,
        ),
    }
    monkeypatch.setattr(command.github, "repomod_pull_requests", lambda repositories, jobs: listed)
    branches = {"acme/target": FixOutcome("acme/target", branch=_branch(1))}

    published, held = command._publication_batch(catalog, branches, 1)

    if counted:
        assert published == frozenset()
        assert held["acme/target"].startswith(
            "held at the pull request cap: 1 repomod fix pull requests were open and a run may leave at most 1"
        )
    else:
        assert published == frozenset({"acme/target"})
        assert held == {}
