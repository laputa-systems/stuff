from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import pytest

from repomod.catalog import CatalogError, add_pending, load_catalog


def catalog(path: Path, text: str) -> Path:
    path.write_text(text, encoding="utf-8")
    return path


def test_catalog_rejects_repository_in_multiple_states(tmp_path: Path) -> None:
    path = catalog(
        tmp_path / "catalog.toml",
        'version = 3\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n'
        '[repos."acme"]\nkeep = []\n[repos."ACME"]\nKEEP = ["IGNORE"]\n',
    )
    with pytest.raises(CatalogError, match="duplicate owner"):
        load_catalog(path)


def test_tags_promote_pending_repository_in_place(tmp_path: Path) -> None:
    path = catalog(
        tmp_path / "catalog.toml",
        'version = 3\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n'
        '[repos."acme"]\nkeep = []\n',
    )
    pending = load_catalog(path)
    assert [str(repo) for repo in pending.pending] == ["acme/keep"]
    assert pending.repositories == ()
    path.write_text(path.read_text().replace('keep = []', 'keep = ["tool"]'))
    promoted = load_catalog(path)
    assert promoted.pending == ()
    assert [(str(repo.id), repo.tags) for repo in promoted.repositories] == [("acme/keep", ("tool",))]


def test_concurrent_discovery_keeps_both_updates(tmp_path: Path) -> None:
    path = catalog(
        tmp_path / "catalog.toml",
        'version = 3\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n'
        '[repos."acme"]\nkeep = ["tool"]\n# Keep this repository description.\n',
    )
    current = load_catalog(path)
    with ThreadPoolExecutor(max_workers=2) as pool:
        futures = [pool.submit(add_pending, current, [name]) for name in ("acme/one", "acme/two")]
        for future in futures:
            future.result()
    current = load_catalog(path)
    assert {str(repo) for repo in current.pending} == {"acme/one", "acme/two"}
    updated = path.read_text(encoding="utf-8")
    assert "# Keep this repository description.\n" in updated
    assert add_pending(current, ["ACME/ONE", "acme/keep"]) == []
    assert path.read_text(encoding="utf-8") == updated
