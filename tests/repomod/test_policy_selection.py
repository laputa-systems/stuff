from __future__ import annotations

from collections.abc import Iterator
from pathlib import Path

import pytest

from repomod import policy
from repomod.policy import PolicyError, filter_repositories, selected_rules, validate_ignored_rules
from repomod.types import Finding, RepoId, Repository, Rule, TagPredicate

REMOTE_RULES = ("topics", "github-protection", "audit-upgrades", "audit-vuln", "conventional-commits")


def fake_rule(rule_id: str) -> Rule:
    def check(root: Path, repository: Repository) -> list[Finding]:
        return []

    return Rule(rule_id, rule_id, TagPredicate(), check, None, None, ())


@pytest.fixture
def catalogued_rules(monkeypatch: pytest.MonkeyPatch) -> tuple[Rule, ...]:
    available = tuple(fake_rule(rule_id) for rule_id in ("zeta", "alpha", *REMOTE_RULES, "mdtool", "local"))
    monkeypatch.setattr(policy, "rules", lambda: available)
    return available


def ids(values: tuple[Rule, ...]) -> list[str]:
    return [rule.id for rule in values]


def repository(owner: str, name: str, *tags: str, ignored: tuple[str, ...] = ()) -> Repository:
    return Repository(RepoId(owner, name), tags, ignored_rules=frozenset(ignored))


# Rule selection


def test_no_selection_returns_every_rule_in_registry_order(catalogued_rules: tuple[Rule, ...]) -> None:
    assert selected_rules() == catalogued_rules


def test_named_rules_are_returned_in_registry_order_not_request_order(catalogued_rules: tuple[Rule, ...]) -> None:
    assert ids(selected_rules(rule_ids=["local", "zeta", "alpha"])) == ["zeta", "alpha", "local"]


def test_rule_ids_may_be_a_single_use_iterator_and_repeat(catalogued_rules: tuple[Rule, ...]) -> None:
    requested: Iterator[str] = iter(["alpha", "alpha"])

    assert ids(selected_rules(rule_ids=requested)) == ["alpha"]


def test_unknown_rule_ids_are_listed_sorted_and_known_ones_are_not(catalogued_rules: tuple[Rule, ...]) -> None:
    with pytest.raises(PolicyError) as error:
        selected_rules(rule_ids=["zz", "alpha", "aa"])

    assert str(error.value) == "unknown rules: aa, zz"


def test_local_only_drops_exactly_the_remote_rules(catalogued_rules: tuple[Rule, ...]) -> None:
    assert ids(selected_rules(local_only=True)) == ["zeta", "alpha", "mdtool", "local"]


@pytest.mark.parametrize("rule_id", REMOTE_RULES)
def test_local_only_drops_each_remote_rule_even_when_named(catalogued_rules: tuple[Rule, ...], rule_id: str) -> None:
    assert selected_rules(rule_ids=[rule_id], local_only=True) == ()


def test_local_only_keeps_named_local_rules(catalogued_rules: tuple[Rule, ...]) -> None:
    assert ids(selected_rules(rule_ids=["local", "topics"], local_only=True)) == ["local"]


def test_remote_rules_are_selected_when_not_local_only(catalogued_rules: tuple[Rule, ...]) -> None:
    assert ids(selected_rules(rule_ids=REMOTE_RULES)) == list(REMOTE_RULES)


def test_the_real_registry_marks_every_remote_rule() -> None:
    from repomod.rules import rules

    registered = {rule.id for rule in rules()}

    assert set(REMOTE_RULES) <= registered
    assert not set(REMOTE_RULES) & {rule.id for rule in selected_rules(local_only=True)}


# Ignored rule codes


def test_ignored_rule_ids_known_to_the_registry_are_accepted(catalogued_rules: tuple[Rule, ...]) -> None:
    validate_ignored_rules([repository("acme", "tool", "tool", ignored=("alpha", "zeta"))])


@pytest.mark.parametrize(
    "code",
    [
        "mdtool:E001",
        "audit-upgrades:npm:left-pad",
        "audit-banned:transitive:tokio",
        "audit-banned:direct:tokio",
        "registry-sources:git:serde",
        "registry-sources:path:vendor/dep",
        "rust-project:lockfile:crates/app",
    ],
)
def test_ignored_code_families_are_accepted(catalogued_rules: tuple[Rule, ...], code: str) -> None:
    validate_ignored_rules([repository("acme", "tool", "tool", ignored=(code,))])


@pytest.mark.parametrize(
    "code",
    [
        "mdtool:nope",
        "mdtool:E01",
        "audit-upgrades:swift:x",
        "audit-banned:transitive:",
        "audit-banned:direct:a b",
        "registry-sources:git:",
        "registry-sources:path:",
        "rust-project:lockfile:",
        "not-a-rule",
    ],
)
def test_unrecognised_codes_are_refused_with_the_repository_named(
    catalogued_rules: tuple[Rule, ...], code: str
) -> None:
    with pytest.raises(PolicyError) as error:
        validate_ignored_rules([repository("acme", "tool", "tool", ignored=(code,))])

    assert str(error.value) == f"unknown ignored rule codes for acme/tool: {code}"


def test_every_unknown_code_is_listed_sorted_and_known_ones_are_not(catalogued_rules: tuple[Rule, ...]) -> None:
    ignored = ("zz", "alpha", "aa", "mdtool:E001")

    with pytest.raises(PolicyError) as error:
        validate_ignored_rules([repository("acme", "tool", "tool", ignored=ignored)])

    assert str(error.value) == "unknown ignored rule codes for acme/tool: aa, zz"


def test_the_first_offending_repository_is_named_and_every_repository_is_checked(
    catalogued_rules: tuple[Rule, ...],
) -> None:
    clean = repository("acme", "clean", "tool", ignored=("alpha",))
    first = repository("acme", "first", "tool", ignored=("bad-one",))
    second = repository("acme", "second", "tool", ignored=("bad-two",))

    with pytest.raises(PolicyError) as error:
        validate_ignored_rules(iter([clean, first, second]))

    assert str(error.value) == "unknown ignored rule codes for acme/first: bad-one"


def test_repositories_that_ignore_nothing_are_accepted(catalogued_rules: tuple[Rule, ...]) -> None:
    validate_ignored_rules([repository("acme", "tool", "tool")])
    validate_ignored_rules([])


# Repository filtering


def sample() -> tuple[Repository, ...]:
    return (
        repository("acme", "Tool", "tool", "rust"),
        repository("beta", "tool", "tool", "python"),
        repository("acme", "lib", "library", "rust"),
        repository("beta", "app", "app"),
    )


def names(values: tuple[Repository, ...]) -> list[str]:
    return [str(repo.id) for repo in values]


def test_no_filter_returns_every_repository_in_order() -> None:
    assert names(filter_repositories(sample())) == ["acme/Tool", "beta/tool", "acme/lib", "beta/app"]


def test_filter_result_is_a_tuple_and_accepts_single_use_iterators() -> None:
    result = filter_repositories(iter(sample()), repo_values=iter(["lib"]), tags=iter(["rust"]))

    assert isinstance(result, tuple)
    assert names(result) == ["acme/lib"]


def test_bare_names_match_every_owner_without_regard_to_case() -> None:
    assert names(filter_repositories(sample(), repo_values=["TOOL"])) == ["acme/Tool", "beta/tool"]


def test_qualified_names_match_one_repository_without_regard_to_case() -> None:
    assert names(filter_repositories(sample(), repo_values=["ACME/tool"])) == ["acme/Tool"]


def test_several_names_select_the_union_in_catalog_order() -> None:
    assert names(filter_repositories(sample(), repo_values=["beta/app", "lib"])) == ["acme/lib", "beta/app"]


def test_an_owner_alone_matches_nothing() -> None:
    assert filter_repositories(sample(), repo_values=["acme"]) == ()


def test_tags_select_repositories_carrying_any_of_them() -> None:
    assert names(filter_repositories(sample(), tags=["python", "library"])) == ["beta/tool", "acme/lib"]


def test_tags_match_exactly_and_case_sensitively() -> None:
    assert filter_repositories(sample(), tags=["Rust"]) == ()
    assert filter_repositories(sample(), tags=["rus"]) == ()


def test_names_and_tags_both_have_to_match() -> None:
    assert names(filter_repositories(sample(), repo_values=["tool"], tags=["python"])) == ["beta/tool"]
    assert filter_repositories(sample(), repo_values=["app"], tags=["rust"]) == ()
