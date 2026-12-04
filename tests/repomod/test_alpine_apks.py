from __future__ import annotations

import json
import subprocess
import tomllib
from pathlib import Path

import pytest

from repomod import alpine_apks
from repomod.alpine_apks import BEGIN, END, ApkPin

CDN = "https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/"
SHA_A = "a" * 64
SHA_B = "b" * 64


def checkout(tmp_path: Path, name: str, files: dict[str, object]) -> Path:
    root = tmp_path / name
    root.mkdir()
    subprocess.run(["git", "init", "-q", str(root)], check=True)
    for relative, document in files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(document if isinstance(document, str) else json.dumps(document), encoding="utf-8")
    subprocess.run(["git", "-C", str(root), "add", "."], check=True)
    return root


def test_pins_come_from_url_and_url_list_entries_anywhere_in_a_lock() -> None:
    document = {
        "inputs": [
            {"name": "libgcc", "sha256": SHA_A, "url": f"{CDN}libgcc-15.2.0-r5.apk"},
            {"name": "other", "sha256": SHA_B, "urls": ["https://mirror.example/x", f"{CDN}libstdc++-15.2.0-r5.apk"]},
            {"name": "crate", "sha256": SHA_B, "url": "https://static.crates.io/crates/a/a-1.0.0.crate"},
            {"name": "unhashed", "url": f"{CDN}zlib-1.3.1-r2.apk"},
        ]
    }
    assert sorted(alpine_apks.pins_in(document)) == [
        ApkPin(SHA_A, f"{CDN}libgcc-15.2.0-r5.apk", "15.2.0-r5"),
        ApkPin(SHA_B, f"{CDN}libstdc++-15.2.0-r5.apk", "15.2.0-r5"),
    ]


def test_collect_reads_tracked_locks_only_and_deduplicates_by_digest(tmp_path: Path) -> None:
    pin = {"sha256": SHA_A, "url": f"{CDN}musl-1.2.6-r0.apk"}
    first = checkout(tmp_path, "one", {"sources.lock.json": {"inputs": [pin]}, "config/packages.lock": [pin]})
    second = checkout(tmp_path, "two", {"bootstrap.lock.json": {"x": pin}, "notes.lock": "not json"})
    (second / "untracked.lock.json").write_text(
        json.dumps({"sha256": SHA_B, "url": f"{CDN}zlib-1.3.1-r2.apk"}), encoding="utf-8"
    )
    assert alpine_apks.collect([first, second]) == [ApkPin(SHA_A, f"{CDN}musl-1.2.6-r0.apk", "1.2.6-r0")]


def test_the_generated_block_is_appended_then_replaced_in_place() -> None:
    manifest = 'schema_version = 1\n\n[[artifact]]\nid = "node"\n'
    pins = [ApkPin(SHA_A, f"{CDN}musl-1.2.6-r0.apk", "1.2.6-r0")]
    appended = alpine_apks.with_block(manifest, pins)
    assert appended.startswith(manifest)
    assert f'id = "sha256-{SHA_A}.apk"\n' in appended
    assert "verbatim = true\n" in appended
    assert alpine_apks.with_block(appended, pins) == appended
    replaced = alpine_apks.with_block(appended + '\n[[artifact]]\nid = "after"\n', [])
    assert SHA_A not in replaced
    assert replaced.count(BEGIN) == 1
    assert replaced.count(END) == 1
    assert replaced.endswith('[[artifact]]\nid = "after"\n')


def test_a_block_without_its_end_marker_is_refused() -> None:
    with pytest.raises(ValueError, match="end marker"):
        alpine_apks.with_block(f"schema_version = 1\n{BEGIN}\n", [])


def test_the_generated_manifest_parses_as_verbatim_mirror_entries(tmp_path: Path) -> None:
    pins = [ApkPin(SHA_A, f"{CDN}libstdc++-15.2.0-r5.apk", "15.2.0-r5")]
    text = alpine_apks.with_block("schema_version = 1\n", pins)
    [artifact] = tomllib.loads(text)["artifact"]
    assert artifact == {
        "id": f"sha256-{SHA_A}.apk",
        "version": "15.2.0-r5",
        "url": f"{CDN}libstdc++-15.2.0-r5.apk",
        "sha256": SHA_A,
        "verbatim": True,
    }
    assert pins[0].mirror_url("https://mirror.example/current/") == f"https://mirror.example/current/sha256-{SHA_A}.apk"
