from __future__ import annotations

import json
from pathlib import Path

from repomod.dependencies import loc_view


def test_view_loads_renders_and_hides_non_reportable_repositories(tmp_path: Path) -> None:
    root = tmp_path / "v1"
    for name, code in (("acme/own", 100), ("acme/fork", 900), ("acme/private", 700)):
        target = Path(f"{root / 'repos' / name}.json")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(
            json.dumps(
                {
                    "repository": name,
                    "commit": "abc123",
                    "state": "complete",
                    "loc": {
                        "schema_version": 2,
                        "paths": [name],
                        "totals": {
                            "file_count": 1,
                            "lines": {"total": code, "code": code, "comment": 0, "blank": 0, "shebang": 0},
                            "bytes": code * 10,
                        },
                        "languages": [
                            {
                                "name": "XSH",
                                "file_count": 1,
                                "lines": {"total": code, "code": code, "comment": 0, "blank": 0, "shebang": 0},
                                "bytes": code * 10,
                            }
                        ],
                        "hidden_languages": 0,
                    },
                    "error": None,
                }
            ),
            encoding="utf-8",
        )
    (root / "index.json").write_text(
        json.dumps({"schema": 1, "loc_version": "loc 2.0.0 (git abcdef1)", "repositories": {}}),
        encoding="utf-8",
    )

    data = loc_view.load(root)
    assert {repository.name for repository in data.repositories} == {"acme/own", "acme/fork", "acme/private"}
    assert data.version == "loc 2.0.0 (git abcdef1)"

    body = loc_view.page(data, forks=["acme/fork"], hidden=["acme/private"])
    assert "acme/own" in body
    assert "acme/fork" not in body
    assert "acme/private" not in body
    assert "100" in body
    assert "900" not in body
    assert "700" not in body


def test_view_renders_an_empty_state_without_data(tmp_path: Path) -> None:
    data = loc_view.load(tmp_path / "missing")
    assert data.missing
    body = loc_view.page(data, forks=(), hidden=())
    assert "No line counts" in body
