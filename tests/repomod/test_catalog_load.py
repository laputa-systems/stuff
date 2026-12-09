from __future__ import annotations

from collections.abc import Iterable, Iterator
from pathlib import Path
from typing import override

import pytest

from repomod import catalog as catalog_module
from repomod.catalog import (
    CatalogError,
    _validate_checkout_collisions,
    find_repository,
    load_catalog,
)
from repomod.types import Catalog, RepoId, Repository

HEAD = 'version = 3\n[workspace]\nroot = "~/repos"\npersonal_owner = "me"\n'


def load(tmp_path: Path, body: str, head: str = HEAD, environ: dict[str, str] | None = None) -> Catalog:
    path = tmp_path / "catalog.toml"
    path.write_text(head + body, encoding="utf-8")
    return load_catalog(path, {"HOME": str(tmp_path)} if environ is None else environ)


def refusal(tmp_path: Path, body: str, head: str = HEAD) -> str:
    with pytest.raises(CatalogError) as error:
        load(tmp_path, body, head)
    return str(error.value)


def with_override(tmp_path: Path, fields: str, *, version: int = 3) -> Repository:
    head = HEAD.replace("version = 3", f"version = {version}")
    body = f'[repos.acme]\ntool = ["tool"]\n[overrides."acme/tool"]\n{fields}\n'
    return find_repository(load(tmp_path, body, head), "acme/tool")


def override_refusal(tmp_path: Path, fields: str, *, version: int = 3) -> str:
    head = HEAD.replace("version = 3", f"version = {version}")
    return refusal(tmp_path, f'[repos.acme]\ntool = ["tool"]\n[overrides."acme/tool"]\n{fields}\n', head)


@pytest.fixture
def ordered_rules(monkeypatch: pytest.MonkeyPatch) -> None:
    class InsertionOrder(frozenset[str]):
        order: list[str]

        def __new__(cls, values: Iterable[str] = ()) -> InsertionOrder:
            ordered = list(dict.fromkeys(values))
            instance = super().__new__(cls, ordered)
            instance.order = ordered
            return instance

        @override
        def __iter__(self) -> Iterator[str]:
            return iter(self.order)

    monkeypatch.setattr(catalog_module, "frozenset", InsertionOrder, raising=False)


# Document structure


def test_unreadable_catalog_names_the_file(tmp_path: Path) -> None:
    path = tmp_path / "absent.toml"

    with pytest.raises(CatalogError) as error:
        load_catalog(path, {})

    assert str(error.value).startswith(f"cannot read catalog {path}: ")


def test_malformed_toml_is_reported_as_unreadable(tmp_path: Path) -> None:
    path = tmp_path / "catalog.toml"
    path.write_text("version = [", encoding="utf-8")

    with pytest.raises(CatalogError) as error:
        load_catalog(path, {})

    assert str(error.value).startswith(f"cannot read catalog {path}: ")


def test_unknown_top_level_keys_are_listed_sorted_and_known_keys_are_not(tmp_path: Path) -> None:
    body = '[repos.acme]\ntool = ["tool"]\n[overrides."acme/tool"]\nautofix = false\nreason = "x"\n'

    assert refusal(tmp_path, body + "[zeta]\n[alpha]\n") == "unknown catalog keys: alpha, zeta"


@pytest.mark.parametrize(
    ("version", "accepted"),
    [
        ("1", True), ("2", True), ("3", True), ("0", False),
        ("4", True), ("5", False), ('"1"', False), ("true", False), ("1.0", False),
    ],
)
def test_only_integer_versions_one_to_four_load(tmp_path: Path, version: str, accepted: bool) -> None:
    head = f'version = {version}\n[workspace]\nroot = "~/repos"\npersonal_owner = "me"\n'
    body = '[repos.acme]\ntool = ["tool"]\n'

    if accepted:
        assert len(load(tmp_path, body, head).repositories) == 1
    else:
        assert refusal(tmp_path, body, head) == "catalog version must be 1, 2, 3, or 4"


def test_missing_version_is_refused(tmp_path: Path) -> None:
    head = '[workspace]\nroot = "~/repos"\npersonal_owner = "me"\n'

    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool"]\n', head) == "catalog version must be 1, 2, 3, or 4"


@pytest.mark.parametrize(
    "head",
    [
        "version = 3\nworkspace = 3\n",
        'version = 3\n[workspace]\npersonal_owner = "me"\n',
        'version = 3\n[workspace]\nroot = "~/repos"\n',
        'version = 3\n[workspace]\nroot = "~/repos"\npersonal_owner = "me"\nextra = 1\n',
    ],
)
def test_workspace_must_hold_exactly_root_and_personal_owner(tmp_path: Path, head: str) -> None:
    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool"]\n', head) == (
        "[workspace] must contain only root and personal_owner"
    )


def test_missing_workspace_is_refused(tmp_path: Path) -> None:
    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool"]\n', "version = 3\n") == (
        "[workspace] must contain only root and personal_owner"
    )


@pytest.mark.parametrize(
    "workspace",
    ['root = 3\npersonal_owner = "me"', 'root = "~/repos"\npersonal_owner = 3'],
)
def test_workspace_values_must_be_strings(tmp_path: Path, workspace: str) -> None:
    head = f"version = 3\n[workspace]\n{workspace}\n"

    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool"]\n', head) == (
        "workspace root and personal_owner must be strings"
    )


def test_personal_owner_must_be_a_valid_identifier(tmp_path: Path) -> None:
    head = 'version = 3\n[workspace]\nroot = "~/repos"\npersonal_owner = "not valid"\n'

    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool"]\n', head) == "invalid owner 'not valid'"


@pytest.mark.parametrize("head", [HEAD, HEAD.replace("version = 3\n", "version = 3\nrepos = 3\n"), HEAD + "[repos]\n"])
def test_repos_must_be_a_non_empty_table(tmp_path: Path, head: str) -> None:
    assert refusal(tmp_path, "", head) == "[repos] must contain at least one owner"


def test_loaded_catalog_reports_its_resolved_path_root_and_owner(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (tmp_path / "catalog.toml").write_text(HEAD + '[repos.acme]\ntool = ["tool"]\n', encoding="utf-8")
    monkeypatch.chdir(tmp_path)

    catalog = load_catalog(Path("catalog.toml"), {"HOME": str(tmp_path)})

    assert catalog.path == (tmp_path / "catalog.toml").resolve()
    assert catalog.path.is_absolute()
    assert catalog.root == (tmp_path / "repos").resolve()
    assert catalog.personal_owner == "me"


def test_environment_defaults_to_the_process_environment(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = tmp_path / "elsewhere"
    monkeypatch.setenv("REPOMOD_ROOT", str(root))
    path = tmp_path / "catalog.toml"
    path.write_text(HEAD + '[repos.acme]\ntool = ["tool"]\n', encoding="utf-8")

    assert load_catalog(path).root == root.resolve()


def test_explicit_empty_environment_is_not_replaced_by_the_process_environment(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path / "elsewhere"))
    monkeypatch.setenv("HOME", str(tmp_path / "ignored"))
    path = tmp_path / "catalog.toml"
    path.write_text(HEAD.replace("~/repos", "/absolute/root") + '[repos.acme]\ntool = ["tool"]\n', encoding="utf-8")

    assert load_catalog(path, {}).root == Path("/absolute/root").resolve()


# Owners, repositories and tags


def test_repositories_sort_by_casefolded_owner_then_name_while_pending_and_ignored_keep_file_order(
    tmp_path: Path,
) -> None:
    body = (
        '[repos.Zed]\nBeta = ["tool"]\nalpha = ["tool"]\nzpend = []\nzign = ["tool", "IGNORE"]\n'
        '[repos.acme]\nCharlie = ["tool"]\napend = []\naign = ["library", "IGNORE"]\n'
    )

    catalog = load(tmp_path, body)

    assert [str(repo.id) for repo in catalog.repositories] == [
        "acme/Charlie", "Zed/alpha", "Zed/Beta",
    ]
    assert catalog.pending == (RepoId("Zed", "zpend"), RepoId("acme", "apend"))
    assert [str(repo.id) for repo in catalog.ignored] == ["Zed/zign", "acme/aign"]
    assert [repo.tags for repo in catalog.ignored] == [("tool",), ("library",)]


def test_repositories_keep_their_tags_in_file_order_with_default_override_state(tmp_path: Path) -> None:
    repository = load(tmp_path, '[repos.acme]\ntool = ["rust", "tool", "linux"]\n').repositories[0]

    assert repository == Repository(RepoId("acme", "tool"), ("rust", "tool", "linux"))
    assert repository.autofix is True
    assert repository.autofix_reason is None
    assert repository.ignored_rules == frozenset()
    assert repository.ignore_reason is None


def test_owner_identifiers_are_validated(tmp_path: Path) -> None:
    assert refusal(tmp_path, '[repos."a b"]\ntool = ["tool"]\n') == "invalid owner 'a b'"


def test_repository_identifiers_are_validated(tmp_path: Path) -> None:
    assert refusal(tmp_path, '[repos.acme]\n"a b" = ["tool"]\n') == "invalid repository 'a b'"


def test_owners_differing_only_by_case_name_the_later_then_the_earlier(tmp_path: Path) -> None:
    body = '[repos.acme]\na = ["tool"]\n[repos.ACME]\nb = ["tool"]\n'

    assert refusal(tmp_path, body) == "duplicate owner ignoring case: 'ACME' and 'acme'"


def test_owner_table_must_be_a_table(tmp_path: Path) -> None:
    assert refusal(tmp_path, '[repos]\nacme = ["tool"]\n') == "repositories for 'acme' must be a table"


def test_repositories_differing_only_by_case_name_the_later_then_the_earlier(tmp_path: Path) -> None:
    body = '[repos.acme]\nTool = ["tool"]\ntool = ["library"]\n'

    assert refusal(tmp_path, body) == "duplicate repository ignoring case under acme: 'tool' and 'Tool'"


def test_repositories_with_the_same_name_under_different_owners_are_distinct(tmp_path: Path) -> None:
    catalog = load(tmp_path, '[repos.acme]\ntool = ["tool"]\n[repos.beta]\ntool = ["tool"]\n')

    assert [str(repo.id) for repo in catalog.repositories] == ["acme/tool", "beta/tool"]


@pytest.mark.parametrize("tags", ['"tool"', "3", '{ a = "tool" }'])
def test_tags_must_be_an_array(tmp_path: Path, tags: str) -> None:
    assert refusal(tmp_path, f"[repos.acme]\ntool = {tags}\n") == "tags for acme/tool must be an array"


def test_empty_tags_make_a_pending_repository_not_a_checkout(tmp_path: Path) -> None:
    catalog = load(tmp_path, '[repos.acme]\nnew = []\ntool = ["tool"]\n')

    assert catalog.pending == (RepoId("acme", "new"),)
    assert [str(repo.id) for repo in catalog.repositories] == ["acme/tool"]
    assert catalog.ignored == ()


@pytest.mark.parametrize("tags", ['["tool", 3]', '[3]', '["tool", ["x"]]'])
def test_tags_must_all_be_strings(tmp_path: Path, tags: str) -> None:
    assert refusal(tmp_path, f"[repos.acme]\ntool = {tags}\n") == "tags for acme/tool must be strings"


def test_duplicate_tags_are_refused(tmp_path: Path) -> None:
    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool", "rust", "tool"]\n') == "duplicate tags for acme/tool"


def test_unknown_tags_are_listed_sorted_and_known_tags_are_not(tmp_path: Path) -> None:
    body = '[repos.acme]\ntool = ["tool", "zebra", "apple", "rust"]\n'

    assert refusal(tmp_path, body) == "unknown tags for acme/tool: apple, zebra"


def test_every_documented_tag_is_accepted(tmp_path: Path) -> None:
    tags = sorted(catalog_module.TAGS - {"fork-diverged"})
    entries = "\n".join(
        f"r{index} = {sorted({'tool', tag})!r}".replace("'", '"') for index, tag in enumerate(tags)
    )

    catalog = load(tmp_path, f"[repos.acme]\n{entries}\n")

    assert len(catalog.repositories) == len(tags)


def test_fork_diverged_requires_fork_and_a_fork_pair_loads(tmp_path: Path) -> None:
    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool", "fork-diverged"]\n') == (
        "acme/tool: fork-diverged requires the fork tag"
    )
    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool", "fork-diverged", "IGNORE"]\n') == (
        "acme/tool: fork-diverged requires the fork tag"
    )
    pair = load(tmp_path, '[repos.acme]\ntool = ["tool", "fork-diverged", "fork"]\n').repositories[0]
    assert pair.tags == ("tool", "fork-diverged", "fork")


def test_ignore_tag_moves_the_repository_to_ignored_with_the_remaining_tags(tmp_path: Path) -> None:
    catalog = load(tmp_path, '[repos.acme]\ntool = ["IGNORE", "rust"]\nkeep = ["tool"]\n')

    assert catalog.ignored == (Repository(RepoId("acme", "tool"), ("rust",)),)
    assert [str(repo.id) for repo in catalog.repositories] == ["acme/keep"]


def test_ignored_repository_is_not_required_to_have_a_primary_tag(tmp_path: Path) -> None:
    catalog = load(tmp_path, '[repos.acme]\ntool = ["IGNORE"]\nother = ["IGNORE", "rust"]\nkeep = ["tool"]\n')

    assert [repo.tags for repo in catalog.ignored] == [(), ("rust",)]


def test_every_repository_without_a_primary_tag_is_reported_in_file_order(tmp_path: Path) -> None:
    body = '[repos.acme]\nb = ["rust"]\nok = ["tool"]\na = ["linux"]\n'

    assert refusal(tmp_path, body) == (
        "acme/b must have at least one primary tag\nacme/a must have at least one primary tag"
    )


def test_a_single_repository_without_a_primary_tag_is_refused_alone(tmp_path: Path) -> None:
    assert refusal(tmp_path, '[repos.acme]\nb = ["rust"]\n') == "acme/b must have at least one primary tag"


# Overrides


def test_overrides_must_be_a_table(tmp_path: Path) -> None:
    head = HEAD.replace("version = 3\n", "version = 3\noverrides = 3\n")

    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool"]\n', head) == "[overrides] must be a table"


def test_catalog_without_overrides_loads(tmp_path: Path) -> None:
    assert len(load(tmp_path, '[repos.acme]\ntool = ["tool"]\n').repositories) == 1


@pytest.mark.parametrize(
    ("key", "message"),
    [
        ("acme", "expected OWNER/REPO, got 'acme'"),
        ("a/b/c", "expected OWNER/REPO, got 'a/b/c'"),
        ("../tool", "invalid owner '..'"),
        ("acme/..", "invalid repository '..'"),
        ("acme/bad name", "invalid repository 'bad name'"),
        ("acme/other", "override refers to uncatalogued repository acme/other"),
    ],
)
def test_override_keys_must_name_a_catalogued_repository(tmp_path: Path, key: str, message: str) -> None:
    body = f'[repos.acme]\ntool = ["tool"]\n[overrides."{key}"]\nautofix = false\nreason = "x"\n'

    assert refusal(tmp_path, body) == message


def test_pending_repositories_cannot_carry_overrides(tmp_path: Path) -> None:
    body = '[repos.acme]\nnew = []\ntool = ["tool"]\n[overrides."acme/new"]\nautofix = false\nreason = "x"\n'

    assert refusal(tmp_path, body) == "override refers to uncatalogued repository acme/new"


def test_override_keys_match_without_regard_to_case(tmp_path: Path) -> None:
    body = '[repos.acme]\nTool = ["tool"]\n[overrides."ACME/tool"]\nautofix = false\nreason = "why"\n'

    repository = load(tmp_path, body).repositories[0]

    assert repository.id == RepoId("acme", "Tool")
    assert repository.autofix is False


@pytest.mark.parametrize("value", ["3", "[]", '"x"'])
def test_override_must_be_a_table(tmp_path: Path, value: str) -> None:
    body = f'[repos.acme]\ntool = ["tool"]\n[overrides]\n"acme/tool" = {value}\n'

    assert refusal(tmp_path, body) == "override for acme/tool must be a non-empty table"


def test_override_table_must_not_be_empty(tmp_path: Path) -> None:
    assert override_refusal(tmp_path, "") == "override for acme/tool must be a non-empty table"


def test_override_keys_are_listed_sorted_and_known_keys_are_not(tmp_path: Path) -> None:
    fields = 'zeta = 1\nalpha = 2\nautofix = false\nreason = "x"\nignore = ["a"]\nignore_reason = "y"'

    assert override_refusal(tmp_path, fields) == "override for acme/tool has unknown keys: alpha, zeta"


@pytest.mark.parametrize("version", [1, 2])
def test_ignore_keys_need_catalog_version_three(tmp_path: Path, version: int) -> None:
    message = override_refusal(tmp_path, 'ignore = ["a"]\nignore_reason = "y"', version=version)

    assert message == "override for acme/tool has unknown keys: ignore, ignore_reason"


@pytest.mark.parametrize("version", [1, 2, 3])
def test_autofix_override_loads_in_every_version(tmp_path: Path, version: int) -> None:
    repository = with_override(tmp_path, 'autofix = false\nreason = "kept by hand"', version=version)

    assert repository.autofix is False
    assert repository.autofix_reason == "kept by hand"


def test_autofix_reason_is_trimmed(tmp_path: Path) -> None:
    assert with_override(tmp_path, 'autofix = false\nreason = "  padded  "').autofix_reason == "padded"


@pytest.mark.parametrize(
    "fields", ["autofix = true", "autofix = 0", 'reason = "why"', 'autofix = true\nreason = "why"']
)
def test_autofix_can_only_be_disabled_with_a_reason(tmp_path: Path, fields: str) -> None:
    assert override_refusal(tmp_path, fields) == "override for acme/tool can only disable autofix with a reason"


@pytest.mark.parametrize("fields", ["autofix = false", "autofix = false\nreason = 3", 'autofix = false\nreason = "  "'])
def test_disabling_autofix_needs_a_non_blank_reason(tmp_path: Path, fields: str) -> None:
    assert override_refusal(tmp_path, fields) == "override for acme/tool must disable autofix with a reason"


def test_override_applies_to_ignored_repositories_and_leaves_checkouts_alone(tmp_path: Path) -> None:
    body = (
        '[repos.acme]\nkeep = ["tool"]\nskip = ["tool", "IGNORE"]\n'
        '[overrides."acme/skip"]\nautofix = false\nreason = "why"\n'
    )

    catalog = load(tmp_path, body)

    assert catalog.ignored == (
        Repository(RepoId("acme", "skip"), ("tool",), False, "why"),
    )
    assert catalog.repositories == (Repository(RepoId("acme", "keep"), ("tool",)),)


def test_each_override_lands_on_its_own_repository(tmp_path: Path) -> None:
    body = (
        '[repos.acme]\na = ["tool"]\nb = ["tool"]\nc = ["tool"]\n'
        '[overrides."acme/c"]\nautofix = false\nreason = "c"\n'
        '[overrides."acme/a"]\nautofix = false\nreason = "a"\n'
    )

    catalog = load(tmp_path, body)

    assert [(repo.id.name, repo.autofix, repo.autofix_reason) for repo in catalog.repositories] == [
        ("a", False, "a"), ("b", True, None), ("c", False, "c"),
    ]


def test_override_keeps_the_repository_tags(tmp_path: Path) -> None:
    body = (
        '[repos.acme]\na = ["rust", "tool"]\n[overrides."acme/a"]\nignore = ["x-y"]\nignore_reason = "why"\n'
    )

    assert load(tmp_path, body).repositories[0].tags == ("rust", "tool")


# Ignored rule codes


def test_ignored_rule_codes_and_reason_are_kept(tmp_path: Path) -> None:
    repository = with_override(tmp_path, 'ignore = ["make-lint-target", "x-y"]\nignore_reason = "  vendored  "')

    assert repository.ignored_rules == frozenset({"make-lint-target", "x-y"})
    assert repository.ignore_reason == "vendored"
    assert repository.autofix is True
    assert repository.autofix_reason is None


@pytest.mark.parametrize("value", ['"make-lint-target"', "3", "{ a = 1 }"])
def test_ignore_must_be_an_array(tmp_path: Path, value: str) -> None:
    message = override_refusal(tmp_path, f'ignore = {value}\nignore_reason = "y"')

    assert message == "ignored rule codes for acme/tool must be an array of strings"


@pytest.mark.parametrize("value", ['["a", 3]', "[3]", '["a", ["b"]]'])
def test_ignore_entries_must_be_strings(tmp_path: Path, value: str) -> None:
    message = override_refusal(tmp_path, f'ignore = {value}\nignore_reason = "y"')

    assert message == "ignored rule codes for acme/tool must be an array of strings"


def test_duplicate_ignored_rule_codes_are_refused(tmp_path: Path) -> None:
    message = override_refusal(tmp_path, 'ignore = ["a-b", "a-b"]\nignore_reason = "y"')

    assert message == "duplicate ignored rule codes for acme/tool"


def test_empty_ignore_is_refused(tmp_path: Path) -> None:
    assert override_refusal(tmp_path, "ignore = []") == "override for acme/tool must ignore at least one rule code"


@pytest.mark.parametrize("reason", ["", 'ignore_reason = "  "', "ignore_reason = 3"])
def test_ignored_rules_need_a_non_blank_reason(tmp_path: Path, reason: str) -> None:
    message = override_refusal(tmp_path, f'ignore = ["a-b"]\n{reason}')

    assert message == "override for acme/tool must explain ignored rules with ignore_reason"


def test_ignore_reason_without_rules_is_refused(tmp_path: Path) -> None:
    message = override_refusal(tmp_path, 'autofix = false\nreason = "x"\nignore_reason = "y"')

    assert message == "override for acme/tool has ignore_reason without ignore"


@pytest.mark.parametrize(
    "code",
    [
        "audit-upgrades:pypi:requests",
        "audit-upgrades:npm:@types/node",
        "audit-upgrades:crates:getrandom",
        "audit-upgrades:go:golang.org/x/sys",
        "audit-banned:transitive:tokio-macros",
        "audit-banned:direct:tokio",
        "registry-sources:git:serde",
        "registry-sources:path:local/dep",
        "rust-project:lockfile:crates/app",
        "make-lint-target",
        "scope:code",
    ],
)
def test_every_ignore_family_accepts_its_documented_form(tmp_path: Path, code: str) -> None:
    repository = with_override(tmp_path, f'ignore = ["{code}"]\nignore_reason = "y"')

    assert repository.ignored_rules == {code}


@pytest.mark.parametrize(
    ("code", "message"),
    [
        (
            "audit-upgrades:swift:x",
            "invalid dependency ignore 'audit-upgrades:swift:x' for acme/tool; "
            "use audit-upgrades:ECOSYSTEM:NAME with pypi, npm, crates, or go",
        ),
        (
            "audit-banned:transitive:a b",
            "invalid banned transitive ignore 'audit-banned:transitive:a b' for acme/tool; "
            "use audit-banned:transitive:NAME",
        ),
        (
            "audit-banned:direct:",
            "invalid banned direct ignore 'audit-banned:direct:' for acme/tool; "
            "use audit-banned:direct:NAME",
        ),
        (
            "audit-banned:other",
            "invalid banned ignore 'audit-banned:other' for acme/tool; "
            "use audit-banned:transitive:NAME or audit-banned:direct:NAME",
        ),
        (
            "registry-sources:git:a b",
            "invalid git source ignore 'registry-sources:git:a b' for acme/tool; "
            "use registry-sources:git:NAME",
        ),
        (
            "registry-sources:path:",
            "invalid local source ignore 'registry-sources:path:' for acme/tool; "
            "use registry-sources:path:NAME",
        ),
        (
            "rust-project:lockfile:/abs",
            "invalid lockfile ignore 'rust-project:lockfile:/abs' for acme/tool; "
            "use rust-project:lockfile:DIR with DIR relative to the repository root",
        ),
        ("bad rule", "invalid ignored rule code 'bad rule'"),
        ("a:b c", "invalid ignored rule code 'a-b c'"),
        ("a:b:c", "invalid ignored rule code 'a-b:c'"),
    ],
)
def test_each_ignore_family_names_its_own_malformed_form(tmp_path: Path, code: str, message: str) -> None:
    assert override_refusal(tmp_path, f'ignore = ["{code}"]\nignore_reason = "y"') == message


@pytest.mark.parametrize(
    "valid",
    [
        "audit-upgrades:pypi:requests",
        "audit-banned:transitive:tokio",
        "audit-banned:direct:tokio",
        "registry-sources:git:serde",
        "registry-sources:path:local/dep",
        "rust-project:lockfile:crates/app",
    ],
)
def test_a_valid_prefixed_code_does_not_hide_an_invalid_one(
    tmp_path: Path, ordered_rules: None, valid: str
) -> None:
    message = override_refusal(tmp_path, f'ignore = ["{valid}", "bad rule"]\nignore_reason = "y"')

    assert message == "invalid ignored rule code 'bad rule'"


# Checkout collisions


def repositories(*names: tuple[str, str]) -> list[Repository]:
    return [Repository(RepoId(owner, name), ("tool",)) for owner, name in names]


def test_personal_checkouts_flatten_and_distinct_paths_are_accepted(tmp_path: Path) -> None:
    _validate_checkout_collisions(
        tmp_path, "me", repositories(("me", "ab"), ("me", "abc"), ("acme", "ab"), ("acme", "abc"), ("other", "ab")),
    )


def test_same_repository_listed_twice_does_not_collide_with_itself(tmp_path: Path) -> None:
    _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool"), ("acme", "tool")))


def test_case_collision_names_the_earlier_then_the_later_checkout(tmp_path: Path) -> None:
    with pytest.raises(CatalogError) as error:
        _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "Tool"), ("acme", "tool")))

    assert str(error.value) == "checkout path collision ignoring case: acme/Tool and acme/tool"


@pytest.mark.parametrize(
    ("names", "message"),
    [
        ((("me", "acme"), ("acme", "demo")), "checkout path overlaps another repository: acme and acme/demo"),
        ((("acme", "demo"), ("me", "acme")), "checkout path overlaps another repository: acme/demo and acme"),
        ((("me", "Acme"), ("acme", "demo")), "checkout path overlaps another repository: Acme and acme/demo"),
        ((("acme", "demo"), ("me", "ACME")), "checkout path overlaps another repository: acme/demo and ACME"),
    ],
)
def test_a_checkout_inside_another_is_refused_in_either_order_and_case(
    tmp_path: Path, names: tuple[tuple[str, str], ...], message: str
) -> None:
    with pytest.raises(CatalogError) as error:
        _validate_checkout_collisions(tmp_path, "me", repositories(*names))

    assert str(error.value) == message


def test_a_later_overlap_is_found_after_unrelated_checkouts(tmp_path: Path) -> None:
    with pytest.raises(CatalogError) as error:
        _validate_checkout_collisions(
            tmp_path, "me", repositories(("zed", "one"), ("beta", "two"), ("me", "zed"))
        )

    assert str(error.value) == "checkout path overlaps another repository: zed/one and zed"


def test_loading_refuses_overlapping_checkouts(tmp_path: Path) -> None:
    body = '[repos.me]\nacme = ["tool"]\n[repos.acme]\ndemo = ["tool"]\n'

    assert refusal(tmp_path, body) == "checkout path overlaps another repository: acme and acme/demo"


def test_ignored_and_pending_repositories_do_not_collide(tmp_path: Path) -> None:
    body = '[repos.me]\nacme = ["tool", "IGNORE"]\nold = []\n[repos.acme]\ndemo = ["tool"]\n'

    assert [str(repo.id) for repo in load(tmp_path, body).repositories] == ["acme/demo"]


def test_existing_directories_are_not_inspected_off_macos(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (tmp_path / "ACME").mkdir()
    monkeypatch.setattr("repomod.catalog.sys.platform", "linux")

    _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool")))


@pytest.fixture
def darwin(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr("repomod.catalog.sys.platform", "darwin")


def test_macos_collision_with_an_owner_directory_names_that_directory(tmp_path: Path, darwin: None) -> None:
    (tmp_path / "ACME").mkdir()

    with pytest.raises(CatalogError) as error:
        _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool")))

    assert str(error.value) == f"checkout path collides ignoring case with existing {tmp_path / 'ACME'}"


def test_macos_collision_below_a_matching_owner_directory_names_the_nested_entry(
    tmp_path: Path, darwin: None
) -> None:
    (tmp_path / "acme" / "TOOL").mkdir(parents=True)

    with pytest.raises(CatalogError) as error:
        _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool")))

    assert str(error.value) == f"checkout path collides ignoring case with existing {tmp_path / 'acme' / 'TOOL'}"


def test_macos_exact_case_directories_and_unrelated_siblings_are_accepted(tmp_path: Path, darwin: None) -> None:
    (tmp_path / "acme" / "tool").mkdir(parents=True)
    (tmp_path / "other").mkdir()
    (tmp_path / "acme" / "elsewhere").mkdir()

    _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool"), ("acme", "next")))


def test_macos_personal_checkout_is_checked_directly_under_the_root(tmp_path: Path, darwin: None) -> None:
    (tmp_path / "TOOL").mkdir()

    with pytest.raises(CatalogError) as error:
        _validate_checkout_collisions(tmp_path, "me", repositories(("me", "tool")))

    assert str(error.value) == f"checkout path collides ignoring case with existing {tmp_path / 'TOOL'}"


def test_macos_missing_root_and_missing_levels_stop_the_walk(tmp_path: Path, darwin: None) -> None:
    _validate_checkout_collisions(tmp_path / "absent", "me", repositories(("acme", "tool")))
    (tmp_path / "acme").mkdir()
    _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool"), ("beta", "tool")))


def test_macos_a_file_where_a_directory_is_expected_stops_the_walk(tmp_path: Path, darwin: None) -> None:
    (tmp_path / "acme").write_text("not a directory", encoding="utf-8")

    _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool")))


def test_macos_the_walk_stops_at_the_first_missing_level_without_looking_deeper(
    tmp_path: Path, darwin: None, monkeypatch: pytest.MonkeyPatch
) -> None:
    (tmp_path / "other").mkdir()
    seen: list[Path] = []

    def spy(directory: Path) -> dict[str, list[str]]:
        seen.append(directory)
        return {}

    monkeypatch.setattr(catalog_module, "_directory_name_map", spy)

    _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool")))

    assert seen == [tmp_path]


def test_macos_first_of_several_case_variants_is_named(
    tmp_path: Path, darwin: None, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(catalog_module, "_directory_name_map", lambda directory: {"acme": ["ACME", "Acme"]})

    with pytest.raises(CatalogError) as error:
        _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool")))

    assert str(error.value) == f"checkout path collides ignoring case with existing {tmp_path / 'ACME'}"


def test_macos_exact_name_among_case_variants_is_accepted(
    tmp_path: Path, darwin: None, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(
        catalog_module, "_directory_name_map",
        lambda directory: {"acme": ["ACME", "acme"]} if directory == tmp_path else {},
    )

    _validate_checkout_collisions(tmp_path, "me", repositories(("acme", "tool")))


def test_macos_loading_checks_existing_directories(
    tmp_path: Path, darwin: None
) -> None:
    root = tmp_path / "repos" / "ACME"
    root.mkdir(parents=True)

    assert refusal(tmp_path, '[repos.acme]\ntool = ["tool"]\n') == (
        f"checkout path collides ignoring case with existing {root}"
    )


# Lookup


def lookup_catalog(tmp_path: Path) -> Catalog:
    body = (
        '[repos.acme]\ntool = ["tool"]\nTwin = ["tool"]\nold = ["tool", "IGNORE"]\nnew = []\n'
        '[repos.beta]\ntwin = ["tool"]\nsolo = ["tool"]\n'
    )
    return load(tmp_path, body)


def test_lookup_without_a_name_is_refused(tmp_path: Path) -> None:
    with pytest.raises(CatalogError) as error:
        find_repository(lookup_catalog(tmp_path), None)

    assert str(error.value) == "missing repository"


def test_qualified_lookup_matches_owner_and_name_without_regard_to_case(tmp_path: Path) -> None:
    catalog = lookup_catalog(tmp_path)

    assert find_repository(catalog, "ACME/TOOL").id == RepoId("acme", "tool")
    assert find_repository(catalog, "beta/twin").id == RepoId("beta", "twin")
    assert find_repository(catalog, "acme/twin").id == RepoId("acme", "Twin")


def test_qualified_lookup_requires_the_owner_to_match(tmp_path: Path) -> None:
    with pytest.raises(CatalogError) as error:
        find_repository(lookup_catalog(tmp_path), "beta/tool")

    assert str(error.value) == "repository is not catalogued: beta/tool"


def test_qualified_lookup_must_have_exactly_owner_and_name(tmp_path: Path) -> None:
    with pytest.raises(ValueError, match="expected OWNER/REPO, got 'a/b/c'"):
        find_repository(lookup_catalog(tmp_path), "a/b/c")


def test_bare_lookup_matches_a_unique_name_without_regard_to_case(tmp_path: Path) -> None:
    catalog = lookup_catalog(tmp_path)

    assert find_repository(catalog, "SOLO").id == RepoId("beta", "solo")
    assert find_repository(catalog, "tool").id == RepoId("acme", "tool")


def test_bare_lookup_of_a_shared_name_lists_every_owner_in_catalog_order(tmp_path: Path) -> None:
    with pytest.raises(CatalogError) as error:
        find_repository(lookup_catalog(tmp_path), "twin")

    assert str(error.value) == "ambiguous repository 'twin': acme/Twin, beta/twin"


def test_bare_lookup_validates_the_identifier(tmp_path: Path) -> None:
    with pytest.raises(CatalogError) as error:
        find_repository(lookup_catalog(tmp_path), "bad name")

    assert str(error.value) == "invalid repository 'bad name'"


@pytest.mark.parametrize("value", ["absent", "old", "new", "acme/old", "acme/new"])
def test_lookup_only_finds_checkout_repositories(tmp_path: Path, value: str) -> None:
    with pytest.raises(CatalogError) as error:
        find_repository(lookup_catalog(tmp_path), value)

    assert str(error.value) == f"repository is not catalogued: {value}"
