from __future__ import annotations

from pathlib import Path

import pytest

from repomod.catalog import CatalogError, repository_path
from repomod.types import Catalog, RepoId, Repository


def fixture_catalog(root: Path, *repositories: tuple[str, str], personal_owner: str = "me") -> Catalog:
    entries = tuple(Repository(RepoId(owner, name), ("tool",)) for owner, name in repositories)
    return Catalog(root / "catalog.toml", root, personal_owner, entries)


def test_personal_repository_resolves_directly_under_the_root(tmp_path: Path) -> None:
    catalog = fixture_catalog(tmp_path, ("me", "tool"))

    assert repository_path(catalog, catalog.repositories[0]) == tmp_path / "tool"


def test_personal_owner_matches_without_regard_to_case(tmp_path: Path) -> None:
    catalog = fixture_catalog(tmp_path, ("ME", "tool"))

    assert repository_path(catalog, catalog.repositories[0]) == tmp_path / "tool"


def test_organization_repository_resolves_under_its_owner_directory(tmp_path: Path) -> None:
    catalog = fixture_catalog(tmp_path, ("acme", "tool"))

    assert repository_path(catalog, catalog.repositories[0]) == tmp_path / "acme" / "tool"


def test_existing_real_directories_are_accepted(tmp_path: Path) -> None:
    (tmp_path / "acme" / "tool").mkdir(parents=True)
    catalog = fixture_catalog(tmp_path, ("acme", "tool"))

    assert repository_path(catalog, catalog.repositories[0]) == tmp_path / "acme" / "tool"


def test_symlinked_checkout_is_refused_and_named(tmp_path: Path) -> None:
    elsewhere = tmp_path / "elsewhere"
    elsewhere.mkdir()
    root = tmp_path / "root"
    root.mkdir()
    (root / "tool").symlink_to(elsewhere, target_is_directory=True)
    catalog = fixture_catalog(root, ("me", "tool"))

    with pytest.raises(CatalogError) as error:
        repository_path(catalog, catalog.repositories[0])

    assert str(error.value) == f"checkout path contains a symlink: {root / 'tool'}"


def test_dangling_symlink_is_refused(tmp_path: Path) -> None:
    (tmp_path / "tool").symlink_to(tmp_path / "missing")
    catalog = fixture_catalog(tmp_path, ("me", "tool"))

    with pytest.raises(CatalogError, match="contains a symlink"):
        repository_path(catalog, catalog.repositories[0])


def test_symlinked_owner_directory_is_refused_before_the_checkout(tmp_path: Path) -> None:
    elsewhere = tmp_path / "elsewhere"
    (elsewhere / "tool").mkdir(parents=True)
    root = tmp_path / "root"
    root.mkdir()
    (root / "acme").symlink_to(elsewhere, target_is_directory=True)
    catalog = fixture_catalog(root, ("acme", "tool"))

    with pytest.raises(CatalogError) as error:
        repository_path(catalog, catalog.repositories[0])

    assert str(error.value) == f"checkout path contains a symlink: {root / 'acme'}"


def test_symlink_beside_the_checkout_is_ignored(tmp_path: Path) -> None:
    (tmp_path / "other").symlink_to(tmp_path, target_is_directory=True)
    catalog = fixture_catalog(tmp_path, ("me", "tool"))

    assert repository_path(catalog, catalog.repositories[0]) == tmp_path / "tool"


def test_component_climbing_out_of_the_root_is_refused(tmp_path: Path) -> None:
    root = tmp_path / "root"
    root.mkdir()
    catalog = fixture_catalog(root, ("..", "tool"))

    with pytest.raises(CatalogError) as error:
        repository_path(catalog, catalog.repositories[0])

    assert str(error.value) == "checkout path escapes configured root: ../tool"


def test_unresolved_root_is_refused_even_without_a_checkout_symlink(tmp_path: Path) -> None:
    real = tmp_path / "real"
    real.mkdir()
    link = tmp_path / "link"
    link.symlink_to(real, target_is_directory=True)
    catalog = fixture_catalog(link, ("me", "tool"))

    with pytest.raises(CatalogError, match="escapes configured root: me/tool"):
        repository_path(catalog, catalog.repositories[0])


def test_case_collision_with_an_existing_checkout_is_refused_on_macos(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    existing = tmp_path / "acme" / "TOOL"
    existing.mkdir(parents=True)
    catalog = fixture_catalog(tmp_path, ("acme", "tool"))
    monkeypatch.setattr("repomod.catalog.sys.platform", "darwin")

    with pytest.raises(CatalogError) as error:
        repository_path(catalog, catalog.repositories[0])

    assert str(error.value) == f"checkout path collides ignoring case with existing {existing}"


def test_case_collision_is_not_checked_off_macos(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    (tmp_path / "acme" / "TOOL").mkdir(parents=True)
    catalog = fixture_catalog(tmp_path, ("acme", "tool"))
    monkeypatch.setattr("repomod.catalog.sys.platform", "linux")

    assert repository_path(catalog, catalog.repositories[0]) == tmp_path / "acme" / "tool"


def test_exact_case_checkout_is_accepted_on_macos(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    (tmp_path / "acme" / "tool").mkdir(parents=True)
    catalog = fixture_catalog(tmp_path, ("acme", "tool"))
    monkeypatch.setattr("repomod.catalog.sys.platform", "darwin")

    assert repository_path(catalog, catalog.repositories[0]) == tmp_path / "acme" / "tool"
