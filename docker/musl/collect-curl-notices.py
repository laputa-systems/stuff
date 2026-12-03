#!/usr/bin/env python3
"""Collect notices for the pinned Cargo runtime's native providers."""

import json
from pathlib import Path
import shutil
import sys


def graph(metadata: Path, tree: Path, lock: Path, output: Path, root_source: str) -> list[str]:
    packages = json.loads(metadata.read_text())["packages"]
    required = {
        (parts[0], parts[1].removeprefix("v"))
        for line in tree.read_text().splitlines()
        if (parts := line.split())
    }
    output.mkdir()
    shutil.copyfile(tree, output / "tree.txt")
    shutil.copyfile(lock, output / "Cargo.lock")
    entries = []
    for name, version in sorted(required):
        matches = [p for p in packages if p["name"] == name and p["version"] == version]
        if len(matches) != 1:
            raise ValueError(f"expected one package for {name} {version}, got {len(matches)}")
        package = matches[0]
        expression = package["license"]
        if not expression and name == "libssh2-graviola-bridge" and version == "0.1.0":
            expression = "not declared in Cargo.toml; see libssh2 COPYING"
        if not expression:
            raise ValueError(f"missing license expression for {name} {version}")
        directory = output / f"{name}-{version}"
        directory.mkdir()
        source = Path(package["manifest_path"]).parent
        found = False
        for parent in (source, source.parent):
            for pattern in ("LICENSE*", "COPYING*", "NOTICE*"):
                for item in sorted(parent.glob(pattern)):
                    if item.is_file():
                        prefix = "parent-" if parent != source else ""
                        shutil.copyfile(item, directory / f"{prefix}{item.name}")
                        found = True
        if not found:
            raise ValueError(f"missing license text for {name} {version}")
        origin = package["source"] or root_source
        entries.append(f"{name} {version}: {expression}; source {origin}")
    return entries


def main() -> None:
    if len(sys.argv) != 11:
        raise ValueError("expected Rustls and SSH metadata, trees and locks, three licenses, and output")
    rustls_metadata, rustls_tree, rustls_lock, ssh_metadata, ssh_tree, ssh_lock, curl_license, ssh_license, git_license, output = map(Path, sys.argv[1:])
    output.mkdir()
    licenses = output / "licenses"
    licenses.mkdir()
    for name, source in (("curl-8.23.0", curl_license), ("libssh2", ssh_license), ("libgit2", git_license)):
        directory = licenses / name
        directory.mkdir()
        shutil.copyfile(source, directory / "COPYING")
    entries = [
        "curl 8.23.0: curl license; source https://curl.se/download/curl-8.23.0.tar.xz; "
        "sha256:8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5; "
        "owned patches through 1cbfbad214d3f11dcd0eec46bc612460639e9c2e",
        "libssh2: source https://github.com/laputa-systems/libssh2/commit/891fed4e00b47940f63b9703dc715cab315aa3f4",
        "libgit2: source https://github.com/laputa-systems/libgit2/commit/2d3712b1645f20bf50ea5bb03b4f07679bc5ef05",
        "Rustls provider:",
    ]
    entries.extend(graph(rustls_metadata, rustls_tree, rustls_lock, licenses / "rustls", "rustls-ffi-0.15.7.crate"))
    entries.append("SSH bridge:")
    entries.extend(graph(ssh_metadata, ssh_tree, ssh_lock, licenses / "ssh-bridge", "libssh2 source above"))
    (output / "NOTICE").write_text("\n".join(entries) + "\n")


if __name__ == "__main__":
    main()
