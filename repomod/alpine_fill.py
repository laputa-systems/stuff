"""Fill `mirror/alpine.toml` with every pinned Alpine package and its dependency closure.

The demand is every `apk add name=version` pin across the catalog's checkouts plus the musl
toolchain lock's package table. A pin already served on an architecture needs nothing; every
other pin is resolved by apk itself in the approved Alpine image (`add --simulate` into an empty
root for each architecture), against upstream Alpine and the published stuff repository, so the
closure is exactly what apk would install. New closure members come from upstream Alpine, located
through its signed indexes and hashed on download. Entries are append-only, and an entry Alpine
has retired moves its source to the stuff repository's own copy so later publications still
fetch it.
"""

from __future__ import annotations

import hashlib
import io
import platform
import re
import subprocess
import tarfile
import time
import urllib.error
import urllib.request
from collections.abc import Callable, Iterable, Mapping, Sequence
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, replace
from typing import cast

from repomod.alpine_repository import ARCHES, REPOSITORIES, AlpineRepository, Manifest, Package, Pin

ALPINE_CDN = "https://dl-cdn.alpinelinux.org/alpine/"

_INSTALLING = re.compile(r"^\( *\d+/(\d+)\) Installing (\S+) \((\S+)\)$")
_REQUEST = re.compile(r"^@@request (\S+) (\S+)=(\S+)$")
_DOWNLOAD_ATTEMPTS = 4


@dataclass(frozen=True, order=True, slots=True)
class Request:
    arch: str
    pin: Pin


@dataclass(frozen=True, order=True, slots=True)
class Lost:
    arch: str
    pin: Pin
    reason: str


@dataclass(frozen=True, slots=True)
class Fill:
    manifest: Manifest
    added: tuple[Package, ...]
    moved: tuple[Package, ...]
    lost: tuple[Lost, ...]


type Plan = tuple[Pin, ...] | str
type UpstreamIndex = Mapping[tuple[str, str], frozenset[Pin]]


def requests(
    pins: Iterable[Pin], lock: Mapping[str, Mapping[str, str]], manifest: Manifest
) -> list[Request]:
    """Every (architecture, pin) the repository must serve and does not yet."""
    served = manifest.served()
    wanted = {Request(arch, pin) for pin in pins for arch in ARCHES}
    wanted.update(
        Request(arch, Pin(name, version)) for arch, packages in lock.items() for name, version in packages.items()
    )
    return sorted(request for request in wanted if request.arch not in served.get(request.pin, frozenset()))


def resolution_script(
    requests: Sequence[Request], repositories: Sequence[str], key_name: str, key_pem: str
) -> str:
    """A POSIX shell script that prints each request's `apk add --simulate` plan between markers."""
    lines = [
        "set -eu",
        "mkdir -p /fill",
        "cat > /fill/repositories <<'REPOSITORIES'",
        *repositories,
        "REPOSITORIES",
        "cat > /fill/key <<'KEY'",
        key_pem.rstrip("\n"),
        "KEY",
        "options() {",
        '  printf "%s\\n" --arch "$1" --root "/fill/$1/root" --keys-dir "/fill/$1/keys" \\',
        '    --repositories-file /fill/repositories --cache-dir "/fill/$1/cache" --no-interactive',
        "}",
    ]
    for arch in sorted({request.arch for request in requests}):
        lines.extend(
            [
                f"mkdir -p /fill/{arch}/root /fill/{arch}/keys /fill/{arch}/cache",
                f"cp /usr/share/apk/keys/{arch}/* /fill/{arch}/keys/",
                f"cp /fill/key /fill/{arch}/keys/{key_name}",
                f"apk $(options {arch}) --initdb add >/dev/null",
                f"apk $(options {arch}) update >/dev/null 2>&1 || true",
            ]
        )
    for request in requests:
        lines.extend(
            [
                f"echo '@@request {request.arch} {request.pin}'",
                f"if apk $(options {request.arch}) --no-scripts add --simulate '{request.pin}' 2>&1;"
                " then echo '@@ok'; else echo '@@failed'; fi",
            ]
        )
    return "\n".join(lines) + "\n"


def parse_resolution(output: str) -> dict[Request, Plan]:
    """Map each request to its install plan, or to apk's error text when it cannot be resolved."""
    results: dict[Request, Plan] = {}
    current: Request | None = None
    plan: list[Pin] = []
    planned: set[int] = set()
    errors: list[str] = []
    for line in output.splitlines():
        marker = _REQUEST.match(line)
        if marker is not None:
            current = Request(marker.group(1), Pin(marker.group(2), marker.group(3)))
            plan = []
            planned = set()
            errors = []
            continue
        if current is None:
            continue
        if line == "@@ok":
            if planned != {len(plan)}:
                results[current] = f"apk planned {sorted(planned)} packages but {len(plan)} were read"
            else:
                results[current] = tuple(sorted(plan))
            current = None
        elif line == "@@failed":
            results[current] = " ".join(errors) or "apk cannot resolve it"
            current = None
        elif (installing := _INSTALLING.match(line)) is not None:
            planned.add(int(installing.group(1)))
            plan.append(Pin(installing.group(2), installing.group(3)))
        elif not line.startswith("WARNING:"):
            errors.append(line.strip())
    return results


def run_resolution(image: str, script: str) -> str:
    """Run the resolution script in the approved Alpine image on the host's native platform."""
    native = "linux/arm64" if platform.machine().lower() in {"arm64", "aarch64"} else "linux/amd64"
    result = subprocess.run(
        ["docker", "run", "--rm", "-i", "--platform", native, image, "sh", "-s"],
        input=script,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(f"apk resolution in {image} failed: {result.stderr.strip() or result.stdout.strip()}")
    return result.stdout


def parse_apkindex(data: bytes) -> frozenset[Pin]:
    try:
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
            member = archive.extractfile("APKINDEX")
            if member is None:
                raise ValueError("APKINDEX.tar.gz has no APKINDEX member")
            source = member.read().decode("utf-8")
    except (tarfile.TarError, OSError, UnicodeError, KeyError) as error:
        raise ValueError(f"unreadable APKINDEX.tar.gz: {error}") from error
    pins: set[Pin] = set()
    for record in source.split("\n\n"):
        fields = dict(line.split(":", 1) for line in record.splitlines() if ":" in line)
        if "P" in fields and "V" in fields:
            pins.add(Pin(fields["P"], fields["V"]))
    if not pins:
        raise ValueError("APKINDEX lists no packages")
    return frozenset(pins)


def _read(url: str) -> bytes:
    with urllib.request.urlopen(url, timeout=60) as response:
        return cast(bytes, response.read())


def upstream_index(branch: str, read: Callable[[str], bytes] = _read) -> dict[tuple[str, str], frozenset[Pin]]:
    keys = [(repository, arch) for repository in REPOSITORIES for arch in ARCHES]
    with ThreadPoolExecutor(max_workers=len(keys)) as pool:
        indexes = pool.map(lambda key: read(f"{ALPINE_CDN}{branch}/{key[0]}/{key[1]}/APKINDEX.tar.gz"), keys)
        return {key: parse_apkindex(data) for key, data in zip(keys, indexes, strict=True)}


def available(request: Request, index: UpstreamIndex) -> bool:
    """Whether upstream Alpine still serves the requested pin, so the fill can fetch it."""
    return any(request.pin in index.get((name, request.arch), frozenset()) for name in REPOSITORIES)


def upstream_url(branch: str, repository: str, arch: str, pin: Pin) -> str:
    return f"{ALPINE_CDN}{branch}/{repository}/{arch}/{pin.name}-{pin.version}.apk"


def sha256_of(url: str, pause: Callable[[float], None] = time.sleep) -> str:
    """Download `url` and return its SHA-256, retrying throttling, server errors and resets."""
    for attempt in range(_DOWNLOAD_ATTEMPTS):
        if attempt:
            pause(2.0**attempt)
        digest = hashlib.sha256()
        try:
            with urllib.request.urlopen(url, timeout=120) as response:
                while chunk := response.read(1 << 20):
                    digest.update(chunk)
            return digest.hexdigest()
        except urllib.error.HTTPError as error:
            if (error.code not in (408, 429) and error.code < 500) or attempt == _DOWNLOAD_ATTEMPTS - 1:
                raise
        except (urllib.error.URLError, OSError):
            if attempt == _DOWNLOAD_ATTEMPTS - 1:
                raise
    raise AssertionError("attempts must be positive")


def fill(
    repository: AlpineRepository,
    wanted: Sequence[Request],
    resolve: Callable[[Sequence[Request]], Mapping[Request, Plan]],
    index: UpstreamIndex,
    digest: Callable[[str], str],
    serves: Callable[[str], bool],
) -> Fill:
    """Add every wanted pin's closure; move retired entries to the repository's own copy."""
    manifest = repository.manifest
    present = {(package.arch, Pin(package.name, package.version)) for package in manifest.packages}
    fillable = [request for request in wanted if available(request, index)]
    lost = [
        Lost(request.arch, request.pin, "upstream Alpine no longer serves it; repin it")
        for request in wanted
        if not available(request, index)
    ]
    resolved = resolve(fillable) if fillable else {}
    needed: dict[tuple[str, Pin], str] = {}
    for request in fillable:
        result = resolved.get(request, "apk printed no plan for it")
        if isinstance(result, str):
            lost.append(Lost(request.arch, request.pin, result))
            continue
        if request.pin not in result:
            lost.append(Lost(request.arch, request.pin, "apk installs another package for it"))
            continue
        for member in result:
            key = (request.arch, member)
            if key in present or key in needed:
                continue
            source = next(
                (name for name in REPOSITORIES if member in index.get((name, request.arch), frozenset())), None
            )
            if source is None:
                lost.append(Lost(request.arch, member, f"{request.pin} needs it and upstream Alpine does not serve it"))
            else:
                needed[key] = source
    drafts = [
        Package(arch, pin.name, pin.version, source, upstream_url(manifest.branch, source, arch, pin), "")
        for (arch, pin), source in sorted(needed.items())
    ]
    with ThreadPoolExecutor(max_workers=16) as pool:
        digests = list(pool.map(lambda draft: digest(draft.url), drafts))
    added = tuple(replace(draft, sha256=value) for draft, value in zip(drafts, digests, strict=True))
    kept: list[Package] = []
    moved: list[Package] = []
    for package in manifest.packages:
        pin = Pin(package.name, package.version)
        if not package.url.startswith(ALPINE_CDN) or pin in index.get((package.repository, package.arch), frozenset()):
            kept.append(package)
            continue
        mirrored = repository.package_url(package)
        if serves(mirrored):
            moved.append(replace(package, url=mirrored))
        else:
            kept.append(package)
            lost.append(Lost(package.arch, pin, "Alpine retired it and the stuff repository does not serve it"))
    packages = tuple(sorted((*kept, *moved, *added)))
    return Fill(replace(manifest, packages=packages), added, tuple(moved), tuple(sorted(set(lost))))
