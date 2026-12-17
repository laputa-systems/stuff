from __future__ import annotations

from github_fakes import UseGitHub, failure, pull_request_json, reply

from repomod import github
from repomod.types import RepoId, Repository


def repo(name: str = "demo") -> Repository:
    return Repository(RepoId("acme", name), ("tool",))


def test_repomod_pull_requests_selects_fix_branches_from_the_same_repository(github_api: UseGitHub) -> None:
    branch = "repomod/fix/" + "a" * 32
    draft_branch = "repomod/fix/" + "b" * 32
    sha = "c" * 40
    transport = github_api([
        [
            pull_request_json(7, branch, sha=sha.upper(), title="chore(repomod): apply automatic fixes"),
            pull_request_json(8, "feature/manual", sha=sha, title="manual branch"),
            pull_request_json(9, draft_branch, sha=sha, repository="acme/fork", title="fork branch"),
            pull_request_json(10, draft_branch, sha=sha, title="draft work", draft=True),
        ]
    ])

    requests, error = github.repomod_pull_requests((repo(),))["acme/demo"]

    assert error is None
    assert [(request.number, request.branch, request.head_sha, request.draft) for request in requests] == [
        (7, branch, sha, False),
        (10, draft_branch, sha, True),
    ]
    assert transport.calls == [("GET", "repos/acme/demo/pulls?state=open&per_page=100", None)]


def test_repomod_pull_requests_records_an_archived_repository(github_api: UseGitHub) -> None:
    branch = "repomod/fix/" + "a" * 32
    github_api([
        [
            pull_request_json(
                4,
                branch,
                head={"ref": branch, "sha": "c" * 40, "repo": {"full_name": "acme/demo", "archived": True}},
            ),
        ]
    ])

    requests, error = github.repomod_pull_requests((repo(),))["acme/demo"]

    assert error is None
    assert [(request.number, request.archived) for request in requests] == [(4, True)]


def test_repomod_pull_requests_follows_every_page(github_api: UseGitHub) -> None:
    first, second = "repomod/fix/" + "a" * 32, "repomod/fix/" + "b" * 32
    next_page = '<https://api.github.com/repositories/1/pulls?state=open&per_page=100&page=2>; rel="next"'
    transport = github_api([
        reply(200, [pull_request_json(7, first)], {"link": next_page}),
        [pull_request_json(8, second)],
    ])

    requests, error = github.repomod_pull_requests((repo(),))["acme/demo"]

    assert error is None
    assert [request.number for request in requests] == [7, 8]
    assert [call.path for call in transport.calls] == [
        "repos/acme/demo/pulls?state=open&per_page=100",
        "repositories/1/pulls?state=open&per_page=100&page=2",
    ]


def test_repomod_pull_requests_reports_listing_progress(github_api: UseGitHub) -> None:
    github_api(lambda call: [])
    progress: list[tuple[int, int]] = []

    github.repomod_pull_requests(
        (repo("demo"), repo("other")),
        jobs=1,
        on_complete=lambda completed, total: progress.append((completed, total)),
    )

    assert sorted(progress) == [(1, 2), (2, 2)]


def test_repomod_pull_requests_reports_listing_errors(github_api: UseGitHub) -> None:
    github_api([{"not": "a page"}])
    assert github.repomod_pull_requests((repo(),)) == {
        "acme/demo": ([], "GitHub returned an invalid pull request page")
    }

    github_api([failure("boom")])
    assert github.repomod_pull_requests((repo(),)) == {"acme/demo": ([], "boom")}
    assert github.repomod_pull_requests(()) == {}
