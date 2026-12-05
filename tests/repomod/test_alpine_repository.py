from __future__ import annotations

import hashlib
import io
import subprocess
import tarfile
import urllib.error
import urllib.request
from collections.abc import Callable, Mapping, Sequence
from email.message import Message
from pathlib import Path

import pytest

from repomod import alpine_fill, alpine_repository
from repomod.alpine_fill import Lost, Plan, Request
from repomod.alpine_repository import AlpineRepository, Manifest, Package, Pin, PinSite

BASE = "https://mirror.example/current/alpine/"
CDN = "https://dl-cdn.alpinelinux.org/alpine/v3.24/"
KEY = "keys/stuff-078fd572.rsa.pub"
SHA = "a" * 64


def package(arch: str, name: str, version: str, *, repository: str = "main", url: str | None = None) -> Package:
    return Package(arch, name, version, repository, url or f"{CDN}{repository}/{arch}/{name}-{version}.apk", SHA)


def repository_with(*packages: Package) -> AlpineRepository:
    return AlpineRepository(BASE, Manifest("v3.24", KEY, tuple(sorted(packages))), "b" * 64)


def test_pins_follow_build_arguments_continuations_and_quoted_scripts() -> None:
    dockerfile = (
        "ARG MAKE_VERSION=4.4.1-r4\n"
        "FROM alpine\n"
        "RUN apk add --no-cache --virtual .build \\\n"
        "    make=${MAKE_VERSION} \\\n"
        "    # a comment inside the continuation\n"
        "    bash=5.3.9-r1 git 'curl>=8' && apk del .build\n"
        "RUN apk --no-cache add file=5.47-r2; echo tar=1.0-r0\n"
        "RUN apk add clang=$UNSET_VERSION\n"
    )
    assert alpine_repository.pins_in_text(dockerfile) == [
        (3, "make=${MAKE_VERSION}", Pin("make", "4.4.1-r4")),
        (3, "bash=5.3.9-r1", Pin("bash", "5.3.9-r1")),
        (7, "file=5.47-r2", Pin("file", "5.47-r2")),
        (8, "clang=$UNSET_VERSION", None),
    ]
    workflow = (
        "      run: |\n"
        "        docker run alpine sh -ec '\n"
        "          apk add --no-cache curl=8.23.0-r0 python3=3.14.10-r2\n"
        "        '\n"
        "        printf 'FROM x\\nRUN apk add --no-cache g++=15.2.0-r5\\n' | docker build -\n"
    )
    assert [pin for _, _, pin in alpine_repository.pins_in_text(workflow)] == [
        Pin("curl", "8.23.0-r0"),
        Pin("python3", "3.14.10-r2"),
        Pin("g++", "15.2.0-r5"),
    ]


def test_checkout_pins_come_from_tracked_build_files_outside_fixtures(tmp_path: Path) -> None:
    root = tmp_path / "repo"
    files = {
        "Dockerfile": "FROM alpine\nRUN apk add make=4.4.1-r4\n",
        "scripts/setup.sh": "apk add bash=5.3.9-r1\n",
        "tests/fixtures/Dockerfile": "RUN apk add tar=1.35-r5\n",
        "README.md": "apk add file=5.47-r2\n",
    }
    for relative, text in files.items():
        (root / relative).parent.mkdir(parents=True, exist_ok=True)
        (root / relative).write_text(text, encoding="utf-8")
    subprocess.run(["git", "init", "-q", str(root)], check=True)
    subprocess.run(["git", "-C", str(root), "add", "."], check=True)
    (root / "untracked.sh").write_text("apk add xz=5.8.4-r0\n", encoding="utf-8")

    assert alpine_repository.pins_in_checkout(root) == [
        PinSite("Dockerfile", 2, "make=4.4.1-r4", Pin("make", "4.4.1-r4")),
        PinSite("scripts/setup.sh", 1, "bash=5.3.9-r1", Pin("bash", "5.3.9-r1")),
    ]


def test_manifest_round_trips_and_rejects_duplicates() -> None:
    manifest = Manifest("v3.24", KEY, (package("aarch64", "make", "4.4.1-r4"), package("x86_64", "make", "4.4.1-r4")))
    rendered = alpine_repository.render_manifest(manifest)

    assert alpine_repository.parse_manifest(rendered) == manifest
    duplicated = rendered + rendered[rendered.index("[[package]]") :]
    with pytest.raises(ValueError, match="twice"):
        alpine_repository.parse_manifest(duplicated)
    with pytest.raises(ValueError, match="main or community"):
        alpine_repository.parse_manifest(rendered.replace('repository = "main"', 'repository = "testing"', 1))


def test_repository_reports_the_architectures_a_pin_is_missing_on() -> None:
    repository = repository_with(package("x86_64", "make", "4.4.1-r4"))

    assert repository.missing_arches(Pin("make", "4.4.1-r4")) == ("aarch64",)
    assert repository.repository_urls == (f"{BASE}v3.24/main", f"{BASE}v3.24/community")
    assert repository.key_url == f"{BASE}keys/stuff-078fd572.rsa.pub"


def test_requests_cover_unserved_pins_and_the_musl_lock_per_architecture() -> None:
    manifest = Manifest("v3.24", KEY, (package("x86_64", "make", "4.4.1-r4"),))

    assert alpine_fill.requests(
        [Pin("make", "4.4.1-r4")], {"x86_64": {"bash": "5.3.9-r1"}, "aarch64": {}}, manifest
    ) == [Request("aarch64", Pin("make", "4.4.1-r4")), Request("x86_64", Pin("bash", "5.3.9-r1"))]


def test_resolution_output_maps_each_request_to_its_plan_or_error() -> None:
    output = (
        "@@request x86_64 make=4.4.1-r4\n"
        "WARNING: opening from cache https://mirror.example/x: No such file or directory\n"
        "(1/2) Installing musl (1.2.6-r3)\n"
        "(2/2) Installing make (4.4.1-r4)\n"
        "OK: 877 KiB in 2 packages\n"
        "@@ok\n"
        "@@request aarch64 make=4.4.1-r4\n"
        "( 1/10) Installing musl (1.2.6-r3)\n"
        "(10/10) Installing make (4.4.1-r4)\n"
        "@@ok\n"
        "@@request x86_64 python3=3.14.10-r1\n"
        "ERROR: unable to select packages:\n"
        "  python3-3.14.10-r2:\n"
        "@@failed\n"
    )

    assert alpine_fill.parse_resolution(output) == {
        Request("x86_64", Pin("make", "4.4.1-r4")): (Pin("make", "4.4.1-r4"), Pin("musl", "1.2.6-r3")),
        Request("x86_64", Pin("python3", "3.14.10-r1")): "ERROR: unable to select packages: python3-3.14.10-r2:",
        Request("aarch64", Pin("make", "4.4.1-r4")): "apk planned [10] packages but 2 were read",
    }
    script = alpine_fill.resolution_script(
        [Request("aarch64", Pin("make", "4.4.1-r4"))], (f"{CDN}main",), "stuff-078fd572.rsa.pub", "PEM\n"
    )
    assert "cp /usr/share/apk/keys/aarch64/* /fill/aarch64/keys/" in script
    assert "add --simulate 'make=4.4.1-r4'" in script
    assert "x86_64" not in script


def test_apkindex_lists_every_name_and_version() -> None:
    text = b"C:Q1x\nP:make\nV:4.4.1-r4\nA:x86_64\n\nP:musl\nV:1.2.6-r3\n\n"
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as archive:
        member = tarfile.TarInfo("APKINDEX")
        member.size = len(text)
        archive.addfile(member, io.BytesIO(text))

    assert alpine_fill.parse_apkindex(buffer.getvalue()) == {Pin("make", "4.4.1-r4"), Pin("musl", "1.2.6-r3")}


def resolver(
    plans: Mapping[Request, Plan],
) -> tuple[list[Sequence[Request]], Callable[[Sequence[Request]], Mapping[Request, Plan]]]:
    calls: list[Sequence[Request]] = []

    def resolve(requests: Sequence[Request]) -> Mapping[Request, Plan]:
        calls.append(list(requests))
        return plans

    return calls, resolve


def test_fill_adds_closures_from_upstream_and_reports_unresolvable_pins() -> None:
    existing = package("x86_64", "musl", "1.2.6-r3")
    repository = repository_with(existing)
    make = Request("x86_64", Pin("make", "4.4.1-r4"))
    conflicting = Request("x86_64", Pin("python3", "3.14.10-r2"))
    retired = Request("x86_64", Pin("python3", "3.14.10-r1"))
    calls, resolve = resolver(
        {make: (Pin("make", "4.4.1-r4"), Pin("musl", "1.2.6-r3"), Pin("zlib", "1.4-r0")), conflicting: "ERROR: no"}
    )
    index = {
        ("main", "x86_64"): frozenset({Pin("make", "4.4.1-r4"), Pin("musl", "1.2.6-r3"), Pin("python3", "3.14.10-r2")}),
        ("community", "x86_64"): frozenset({Pin("zlib", "1.4-r0")}),
    }
    downloaded: list[str] = []

    def digest(url: str) -> str:
        downloaded.append(url)
        return "c" * 64

    result = alpine_fill.fill(repository, [make, conflicting, retired], resolve, index, digest, lambda url: False)

    assert calls == [[make, conflicting]]
    assert sorted(downloaded) == [f"{CDN}community/x86_64/zlib-1.4-r0.apk", f"{CDN}main/x86_64/make-4.4.1-r4.apk"]
    assert result.manifest.packages == (
        Package("x86_64", "make", "4.4.1-r4", "main", f"{CDN}main/x86_64/make-4.4.1-r4.apk", "c" * 64),
        existing,
        Package("x86_64", "zlib", "1.4-r0", "community", f"{CDN}community/x86_64/zlib-1.4-r0.apk", "c" * 64),
    )
    assert result.lost == (
        Lost("x86_64", Pin("python3", "3.14.10-r1"), "upstream Alpine no longer serves it; repin it"),
        Lost("x86_64", Pin("python3", "3.14.10-r2"), "ERROR: no"),
    )


def test_fill_moves_retired_entries_to_the_mirror_copy_and_keeps_unserved_ones() -> None:
    moved = package("aarch64", "openssl", "3.5.9-r0")
    stuck = package("aarch64", "libssl3", "3.5.9-r0")
    live = package("aarch64", "make", "4.4.1-r4")
    repository = repository_with(moved, stuck, live)
    index = {("main", "aarch64"): frozenset({Pin("make", "4.4.1-r4")})}
    mirrored = f"{BASE}v3.24/main/aarch64/openssl-3.5.9-r0.apk"

    def unused(requests: Sequence[Request]) -> Mapping[Request, Plan]:
        raise AssertionError("nothing to resolve")

    result = alpine_fill.fill(repository, [], unused, index, lambda url: SHA, lambda url: url == mirrored)

    assert result.moved == (Package("aarch64", "openssl", "3.5.9-r0", "main", mirrored, SHA),)
    assert result.added == ()
    assert set(result.manifest.packages) == {stuck, live, result.moved[0]}
    assert result.lost == (
        Lost("aarch64", Pin("libssl3", "3.5.9-r0"), "Alpine retired it and the stuff repository does not serve it"),
    )


def test_downloads_retry_server_errors_with_backoff_and_hash_the_body(monkeypatch: pytest.MonkeyPatch) -> None:
    responses: list[object] = [
        urllib.error.HTTPError("https://cdn.example/a.apk", 503, "busy", Message(), None),
        io.BytesIO(b"package bytes"),
    ]

    def urlopen(url: str, timeout: float) -> object:
        response = responses.pop(0)
        if isinstance(response, Exception):
            raise response
        return response

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    pauses: list[float] = []

    expected = hashlib.sha256(b"package bytes").hexdigest()
    assert alpine_fill.sha256_of("https://cdn.example/a.apk", pauses.append) == expected
    assert pauses == [2.0]
    monkeypatch.setattr(
        urllib.request,
        "urlopen",
        lambda url, timeout: (_ for _ in ()).throw(urllib.error.HTTPError(url, 404, "gone", Message(), None)),
    )
    with pytest.raises(urllib.error.HTTPError):
        alpine_fill.sha256_of("https://cdn.example/b.apk", pauses.append)
    assert pauses == [2.0]
