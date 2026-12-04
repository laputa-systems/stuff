from __future__ import annotations

import json
import subprocess
from pathlib import Path

import pytest

from repomod.rules import alpine_apk_mirror
from repomod.rules.registry_sources import RegistryPolicy
from repomod.types import RepoId, Repository

MIRROR = "https://mirror.example/current/"
CDN = "https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/"
SHA = "c" * 64
MIRRORED = f"{MIRROR}sha256-{SHA}.apk"


@pytest.fixture(autouse=True)
def policy(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        alpine_apk_mirror,
        "load_registry_policy",
        lambda: RegistryPolicy(
            True, "sparse+https://c/", "sparse+https://n/", "https://npm/", "https://pypi/", (), MIRROR
        ),
    )


def repository() -> Repository:
    return Repository(RepoId("acme", "image"), ())


def checkout(tmp_path: Path, files: dict[str, str]) -> Path:
    root = tmp_path / "image"
    root.mkdir()
    subprocess.run(["git", "init", "-q", str(root)], check=True)
    for relative, text in files.items():
        (root / relative).parent.mkdir(parents=True, exist_ok=True)
        (root / relative).write_text(text, encoding="utf-8")
    subprocess.run(["git", "-C", str(root), "add", "."], check=True)
    return root


def canonical(document: object) -> str:
    return json.dumps(document, indent=2) + "\n"


def test_a_cdn_url_becomes_a_mirror_first_url_list_in_place(tmp_path: Path) -> None:
    lock = {
        "schema_version": 1,
        "inputs": [
            {"name": "musl", "sha256": SHA, "url": f"{CDN}musl-1.2.6-r0.apk", "size": 1},
            {"name": "crate", "sha256": SHA, "url": "https://static.crates.io/a.crate"},
        ],
    }
    root = checkout(tmp_path, {"sources.lock.json": canonical(lock)})
    [finding] = alpine_apk_mirror.alpine_apk_mirror_findings(root, repository())
    assert finding.file == "sources.lock.json"
    assert finding.fixable
    plan = alpine_apk_mirror.alpine_apk_mirror_plan(root, repository())
    rewritten = json.loads(plan["sources.lock.json"])
    assert list(rewritten["inputs"][0]) == ["name", "sha256", "urls", "size"]
    assert rewritten["inputs"][0]["urls"] == [MIRRORED, f"{CDN}musl-1.2.6-r0.apk"]
    assert rewritten["inputs"][1] == lock["inputs"][1]
    (root / "sources.lock.json").write_text(plan["sources.lock.json"], encoding="utf-8")
    assert alpine_apk_mirror.alpine_apk_mirror_findings(root, repository()) == []


def test_an_existing_url_list_gets_the_mirror_prepended_once(tmp_path: Path) -> None:
    lock = {"inputs": [{"sha256": SHA, "urls": ["https://other.example/x", f"{CDN}musl-1.2.6-r0.apk"]}]}
    root = checkout(tmp_path, {"image/sources.lock.json": canonical(lock)})
    plan = alpine_apk_mirror.alpine_apk_mirror_plan(root, repository())
    urls = json.loads(plan["image/sources.lock.json"])["inputs"][0]["urls"]
    assert urls == [MIRRORED, "https://other.example/x", f"{CDN}musl-1.2.6-r0.apk"]


def test_a_noncanonical_lock_is_reported_but_not_rewritten(tmp_path: Path) -> None:
    text = json.dumps({"sha256": SHA, "url": f"{CDN}musl-1.2.6-r0.apk"}) + "\n"
    root = checkout(tmp_path, {"toolchain.lock.json": text})
    [finding] = alpine_apk_mirror.alpine_apk_mirror_findings(root, repository())
    assert not finding.fixable
    assert "by hand" in finding.message
    assert alpine_apk_mirror.alpine_apk_mirror_plan(root, repository()) == {}
