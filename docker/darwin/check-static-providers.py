#!/usr/bin/env python3
"""Check a staged Darwin provider graph before linking; runtime checks remain required."""

from __future__ import annotations

import os
import re
import shlex
import subprocess
import sys
from pathlib import Path


class ProviderError(Exception):
    pass


def command(args: list[str], env: dict[str, str] | None = None) -> str:
    result = subprocess.run(args, env=env, text=True, capture_output=True, check=False, timeout=30)
    if result.returncode:
        raise ProviderError(f"{' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def symbols(archive: Path, undefined: bool) -> set[str]:
    output = command([os.environ.get("NM", "nm"), "-arch", "arm64", "-g", str(archive)])
    kind = "U" if undefined else "[TDBS]"
    pattern = re.compile(rf"(?:^|\s){kind}\s+_?([A-Za-z][A-Za-z0-9_]*)$")
    return {match.group(1) for line in output.splitlines() if (match := pattern.search(line))}


def check(prefix: Path) -> None:
    prefix = prefix.resolve(strict=True)
    lib = (prefix / "lib").resolve(strict=True)
    pcdir = (lib / "pkgconfig").resolve(strict=True)
    if lib.parent != prefix or pcdir.parent != lib:
        raise ProviderError("library or pkg-config directory escapes the provider prefix")
    env = os.environ.copy()
    env.update(
        PKG_CONFIG_LIBDIR=str(pcdir), PKG_CONFIG_PATH="", PKG_CONFIG_SYSROOT_DIR="", PKG_CONFIG_ALLOW_SYSTEM_LIBS="1"
    )
    for package, library in (("libcurl", "curl"), ("libgit2", "git2"), ("libssh2", "ssh2"), ("rustls", "rustls")):
        selected = Path(command(["pkg-config", "--variable=pcfiledir", package], env).strip()).resolve()
        libdir = Path(command(["pkg-config", "--variable=libdir", package], env).strip()).resolve()
        if selected != pcdir or libdir != lib:
            raise ProviderError(f"{package} selects outside the provider prefix: {selected}, {libdir}")
        flags = shlex.split(command(["pkg-config", "--static", "--libs", package], env))
        if f"-l{library}" not in flags:
            raise ProviderError(f"{package} does not link its expected library")
        library_path = f"-L{lib}"
        if library_path not in flags and not any(
            flag == "-L" and index + 1 < len(flags) and flags[index + 1] == str(lib)
            for index, flag in enumerate(flags)
        ):
            raise ProviderError(f"{package} does not select the provider library directory")
        for index, flag in enumerate(flags):
            if (flag in ("-lssl", "-lcrypto") or
                (index and flags[index - 1] == "-l" and flag in ("ssl", "crypto")) or
                re.search(r"(?:^|[-/,:])(?:lib)?(?:ssl|crypto)(?:[.,/:]|$)", flag)):
                raise ProviderError(f"{package} selects forbidden crypto library: {flag}")
            if flag.startswith("-Wl,") or flag == "-Xlinker":
                raise ProviderError(f"{package} injects unchecked linker arguments: {flag}")
            if flag.startswith("/") and (Path(flag).suffix != ".a" or Path(flag).resolve().parent != lib):
                raise ProviderError(f"{package} selects an external or non-static library: {flag}")
            if flag == "-L":
                if index + 1 == len(flags) or Path(flags[index + 1]).resolve() != lib:
                    raise ProviderError(f"{package} selects an external library directory")
            elif flag.startswith("-L") and Path(flag[2:]).resolve() != lib:
                raise ProviderError(f"{package} selects an external library directory: {flag}")

    requirements = {
        "libcurl.a": (True, {"rustls_client_config_builder_new_custom", "rustls_graviola_sha256"}),
        "libgit2.a": (True, {"rustls_client_config_builder_new", "rustls_graviola_sha256_new"}),
        "libssh2.a": (False, {"libssh2_graviola_backend"}),
        "librustls.a": (False, {"rustls_graviola_sha256", "rustls_graviola_sha256_new"}),
        "libgraviola_ssh2_bridge.a": (False, {"libssh2_graviola_ed25519_sign"}),
    }
    for name, (undefined, required) in requirements.items():
        archive = (lib / name).resolve(strict=True)
        if archive.parent != lib:
            raise ProviderError(f"{name} escapes the provider prefix")
        if "arm64" not in command(["xcrun", "lipo", "-archs", str(archive)]).split():
            raise ProviderError(f"{name} does not contain Darwin arm64 code")
        missing = required - symbols(archive, undefined)
        if missing:
            kind = "references" if undefined else "definitions"
            raise ProviderError(f"{name} lacks required {kind}: {', '.join(sorted(missing))}")
    for name in ("libcurl", "libgit2", "libssh2", "librustls", "libgraviola_ssh2_bridge"):
        if (lib / f"{name}.dylib").exists():
            raise ProviderError(f"{name}.dylib can override the static archive")


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} PROVIDER_PREFIX", file=sys.stderr)
        return 2
    try:
        check(Path(sys.argv[1]))
    except (OSError, ProviderError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"provider preflight: {error}", file=sys.stderr)
        return 1
    print("static provider preflight passed; native linkage and runtime verification remain required")
    return 0


if __name__ == "__main__":
    sys.exit(main())
