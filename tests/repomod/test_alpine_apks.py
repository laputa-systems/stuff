from __future__ import annotations

import json
import subprocess
import tomllib
from pathlib import Path

import pytest

from repomod import alpine_apks
from repomod.alpine_apks import BEGIN, END, ApkPin

CDN = "https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/"
OTHER_CDN = "https://cdn.alpinelinux.org/alpine/v3.24/main/aarch64/"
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
            {"name": "expat", "sha256": "c" * 64, "url": f"{OTHER_CDN}libexpat-2.10.0-r0.apk"},
        ]
    }
    assert sorted(alpine_apks.pins_in(document)) == [
        ApkPin(SHA_A, f"{CDN}libgcc-15.2.0-r5.apk", "15.2.0-r5"),
        ApkPin(SHA_B, f"{CDN}libstdc++-15.2.0-r5.apk", "15.2.0-r5"),
        ApkPin("c" * 64, f"{OTHER_CDN}libexpat-2.10.0-r0.apk", "2.10.0-r0"),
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
    pin = ApkPin(SHA_A, f"{CDN}musl-1.2.6-r0.apk", "1.2.6-r0")
    pins = [(pin, pin.url)]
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
    pin = ApkPin(SHA_A, f"{CDN}libstdc++-15.2.0-r5.apk", "15.2.0-r5")
    source = f"https://mirror.example/current/sha256-{SHA_A}.apk"
    text = alpine_apks.with_block("schema_version = 1\n", [(pin, source)])
    [artifact] = tomllib.loads(text)["artifact"]
    assert artifact == {
        "id": f"sha256-{SHA_A}.apk",
        "version": "15.2.0-r5",
        "url": source,
        "sha256": SHA_A,
        "verbatim": True,
    }
    assert pin.mirror_url("https://mirror.example/current/") == f"https://mirror.example/current/sha256-{SHA_A}.apk"


def test_a_pin_prefers_the_mirror_then_digest_stores_then_the_cdn() -> None:
    mirror = "https://mirror.example/current/"
    live = ApkPin(SHA_A, f"{CDN}musl-1.2.6-r0.apk", "1.2.6-r0")
    mirrored = ApkPin(SHA_B, f"{CDN}zlib-1.3.1-r2.apk", "1.3.1-r2")
    in_blobs = ApkPin("c" * 64, f"{CDN}zstd-1.5.7-r2.apk", "1.5.7-r2")
    in_inputs = ApkPin("e" * 64, f"{CDN}expat-2.10.0-r0.apk", "2.10.0-r0")
    lost = ApkPin("d" * 64, f"{CDN}glib-2.88.1-r1.apk", "2.88.1-r1")
    blob = "https://oci-blobs.17166969.xyz/sha256/" + "c" * 64
    inputs = "https://github.com/laputa-systems/python-build/releases/download/bootstrap-inputs/" + "e" * 64
    serving = {live.url, mirrored.url, mirrored.mirror_url(mirror), blob, inputs, in_blobs.url}
    resolved, missing = alpine_apks.resolve(
        [live, mirrored, in_blobs, in_inputs, lost], mirror, serving.__contains__
    )
    assert resolved == [
        (live, live.url),
        (mirrored, mirrored.mirror_url(mirror)),
        (in_blobs, blob),
        (in_inputs, inputs),
    ]
    assert missing == [lost]


def test_an_unparseable_lock_that_mentions_alpine_stops_collection(tmp_path: Path) -> None:
    broken = checkout(tmp_path, "broken", {"sources.lock.json": f'<<<<<<< HEAD\n{{"url": "{CDN}musl-1.2.6-r0.apk"}}\n'})
    commented = checkout(tmp_path, "commented", {"tsconfig.json": '{ // compiler options\n "strict": true }\n'})
    (commented / "latin1.json").write_bytes(b'["\xe9"]')
    subprocess.run(["git", "-C", str(commented), "add", "."], check=True)
    assert alpine_apks.collect([commented]) == []
    with pytest.raises(alpine_apks.UnreadableLockError, match=r"sources\.lock\.json"):
        alpine_apks.collect([broken])


def test_a_url_that_could_break_the_generated_toml_is_not_a_pin() -> None:
    document = {"sha256": SHA_A, "url": f'{CDN}musl-1.2.6-r0"\nurl = "x.apk'}
    assert list(alpine_apks.pins_in(document)) == []


def test_a_flaky_source_is_retried_and_a_missing_one_is_not(monkeypatch: pytest.MonkeyPatch) -> None:
    import email.message
    import urllib.error
    import urllib.request

    statuses = [503, 503, 200]
    calls: list[str] = []

    class Response:
        def __init__(self, status: int) -> None:
            self.status = status

        def __enter__(self) -> Response:
            return self

        def __exit__(self, *_: object) -> None:
            return None

    def answer(request: urllib.request.Request, timeout: float) -> Response:
        calls.append(request.full_url)
        status = statuses.pop(0)
        if status != 200:
            raise urllib.error.HTTPError(request.full_url, status, "x", email.message.Message(), None)
        return Response(status)

    monkeypatch.setattr(urllib.request, "urlopen", answer)
    pauses: list[float] = []
    assert alpine_apks.serves("https://x.example/a.apk", pause=pauses.append)
    assert pauses == [1.0, 2.0]
    statuses[:] = [404]
    assert not alpine_apks.serves("https://x.example/b.apk", pause=pauses.append)
    statuses[:] = [503] * 4
    with pytest.raises(urllib.error.HTTPError):
        alpine_apks.serves("https://x.example/c.apk", pause=pauses.append)
    assert len(calls) == 3 + 1 + 4


def test_a_v3_24_pin_is_recovered_from_the_chromium_build_apk_release() -> None:
    pin = ApkPin(SHA_A, f"{CDN}glib-2.88.1-r1.apk", "2.88.1-r1")
    other = ApkPin(SHA_B, "https://dl-cdn.alpinelinux.org/alpine/v3.23/main/x86_64/glib-2.86.0-r0.apk", "2.86.0-r0")
    release = "https://github.com/laputa-systems/chromium-build/releases/download/alpine-apks-v3.24/"
    resolved, lost = alpine_apks.resolve(
        [pin, other], "https://mirror.example/current/", {f"{release}x86_64-glib-2.88.1-r1.apk"}.__contains__
    )
    assert resolved == [(pin, f"{release}x86_64-glib-2.88.1-r1.apk")]
    assert lost == [other]
