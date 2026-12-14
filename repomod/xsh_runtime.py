"""Acquire the XSH release Stuff pins and return its verified path. PATH is never searched."""

from __future__ import annotations

import hashlib
import http.client
import os
import platform
import sys
import tempfile
import tomllib
import urllib.request
from dataclasses import dataclass
from pathlib import Path

from repomod import paths

_ARCHITECTURES = {"x86_64": "x86_64", "aarch64": "aarch64", "arm64": "aarch64"}
_TIMEOUT_SECONDS = 60


class XshRuntimeError(Exception):
    """The pinned runtime cannot be provided."""


@dataclass(frozen=True, slots=True)
class Asset:
    revision: str
    url: str
    size: int
    sha256: str


def host_target() -> str:
    machine = platform.machine()
    architecture = _ARCHITECTURES.get(machine)
    if sys.platform == "linux" and architecture is not None:
        return f"{architecture}-linux-musl"
    if sys.platform == "darwin" and architecture == "aarch64":
        return "aarch64-apple-darwin"
    raise XshRuntimeError(
        f"no pinned XSH release for {sys.platform} {machine} (supported: Linux x86-64 and arm64, macOS arm64)"
    )


def pinned_asset() -> Asset:
    pin = tomllib.loads(paths.XSH_RUNTIME.read_text(encoding="utf-8"))
    entry = pin["targets"][host_target()]
    return Asset(pin["revision"], entry["url"], entry["size"], entry["sha256"])


def cache_directory() -> Path:
    configured = os.environ.get("REPOMOD_XSH_CACHE", "")
    if configured != "":
        return Path(configured).absolute()
    base = os.environ.get("XDG_CACHE_HOME", "")
    return (Path(base) if base != "" else Path.home() / ".cache").absolute() / "repomod" / "xsh"


def matches(path: Path, asset: Asset) -> bool:
    try:
        with path.open("rb") as stream:
            if os.fstat(stream.fileno()).st_size != asset.size:
                return False
            return hashlib.file_digest(stream, "sha256").hexdigest() == asset.sha256
    except FileNotFoundError:
        return False


def executable() -> Path:
    """Return the cached runtime after checking its digest, downloading it first when needed."""
    asset = pinned_asset()
    cached = cache_directory() / asset.sha256 / "xsh"
    try:
        if not matches(cached, asset):
            _download(asset, cached)
        elif not os.access(cached, os.X_OK):
            cached.chmod(0o755)
    except (OSError, http.client.HTTPException) as error:
        raise XshRuntimeError(f"cannot get XSH release-{asset.revision} from {asset.url}: {error}") from error
    return cached


def _download(asset: Asset, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    print(f"downloading XSH release-{asset.revision} to {destination}", file=sys.stderr, flush=True)
    descriptor, name = tempfile.mkstemp(prefix=".download-", dir=destination.parent)
    staged = Path(name)
    try:
        digest = hashlib.sha256()
        received = 0
        with os.fdopen(descriptor, "wb") as output, urllib.request.urlopen(
            asset.url, timeout=_TIMEOUT_SECONDS,
        ) as response:
            while chunk := response.read(1 << 20):
                received += len(chunk)
                if received > asset.size:
                    break
                digest.update(chunk)
                output.write(chunk)
        if received != asset.size or digest.hexdigest() != asset.sha256:
            raise XshRuntimeError(f"the download from {asset.url} does not match its pinned size and SHA-256")
        staged.chmod(0o755)
        staged.replace(destination)
    finally:
        staged.unlink(missing_ok=True)
