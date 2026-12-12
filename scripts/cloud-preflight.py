#!/usr/bin/env python3
"""Read pinned usr skill instructions and report local Cloud prerequisites."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SKILL_ROOT = "dotfiles/base/.agents/skills"
NAME = re.compile(r"[a-z0-9]+(?:-[a-z0-9]+)*\Z")
BINARY = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.+-]*\Z")
SHA = re.compile(r"[0-9a-f]{40}\Z")
GIT_ENV = {"PATH": os.defpath, "HOME": "/nonexistent", "LC_ALL": "C", "GIT_CONFIG_NOSYSTEM": "1",
           "GIT_CONFIG_GLOBAL": os.devnull, "GIT_OPTIONAL_LOCKS": "0", "GIT_NO_REPLACE_OBJECTS": "1"}


class PreflightError(Exception):
    pass


class Interrupted(BaseException):
    def __init__(self, signum: int) -> None:
        self.signum = signum


def interrupt(signum: int, _frame: object) -> None:
    signal.signal(signum, signal.SIG_DFL)
    raise Interrupted(signum)


def git(root: Path, *args: str) -> bytes:
    result = subprocess.run(["git", "-C", str(root), *args], env=GIT_ENV, capture_output=True, check=False, timeout=15)
    if result.returncode:
        raise PreflightError("git could not verify the requested checkout or tracked file")
    return result.stdout


def pinned_file(root: Path, revision: str, relative: str) -> tuple[Path, bytes]:
    entry = git(root, "ls-tree", revision, "--", relative).decode("utf-8").strip()
    if not re.fullmatch(r"100(?:644|755) blob [0-9a-f]{40}\t" + re.escape(relative), entry):
        raise PreflightError(f"not a regular tracked file at the requested commit: {relative}")
    path = root
    for component in Path(relative).parts:
        path = path / component
        if path.is_symlink():
            raise PreflightError(f"symlink in requested path: {relative}")
    data = git(root, "show", f"{revision}:{relative}")
    if len(data) > 1_000_000 or path.stat().st_size != len(data) or path.read_bytes() != data:
        raise PreflightError(f"working file differs from the requested commit: {relative}")
    return path, data


def pinned_usr(root: Path, revision: str) -> Path:
    if not SHA.fullmatch(revision):
        raise PreflightError("--usr-rev must be a full lowercase 40-character commit SHA")
    root = root.resolve(strict=True)
    if not root.is_dir() or Path(os.fsdecode(git(root, "rev-parse", "--show-toplevel")).strip()).resolve() != root:
        raise PreflightError("--usr must name the checkout root")
    if git(root, "rev-parse", "--verify", "HEAD").decode().strip() != revision:
        raise PreflightError("usr HEAD does not match --usr-rev")
    return root


def locked_assets(names: list[str], supplied: list[str], target: str | None) -> list[dict[str, object]]:
    assets: dict[str, Path] = {}
    for item in supplied:
        name, separator, filename = item.partition("=")
        if not separator or not filename or name not in names or name in assets:
            raise PreflightError("--asset requires a unique selected --locked TOOL=PATH")
        assets[name] = Path(filename)
    if not names:
        return []
    stuff_sha = git(ROOT, "rev-parse", "--verify", "HEAD").decode().strip()
    _, lock_bytes = pinned_file(ROOT, stuff_sha, ".github/tools.lock.json")
    lock_sha = hashlib.sha256(lock_bytes).hexdigest()
    lock = json.loads(lock_bytes)
    if lock.get("schema") != 1 or not isinstance(lock.get("tools"), dict):
        raise PreflightError("invalid Stuff tools lock")
    rows: list[dict[str, object]] = []
    for name in names:
        entry = lock["tools"].get(name)
        if not isinstance(entry, dict):
            raise PreflightError(f"unknown locked tool: {name}")
        entries = entry.get("assets")
        if not isinstance(entries, dict):
            raise PreflightError(f"invalid asset map: {name}")
        pin = entries.get(target) if target is not None else None
        row: dict[str, object] = {"tool": name, "target": target, "status": "unverified",
                                  "stuff_sha": stuff_sha, "lock_sha256": lock_sha}
        if not isinstance(pin, dict):
            row["reason"] = "no locked asset for this host target"
        else:
            size, digest = pin.get("size"), pin.get("sha256")
            if (type(size) is not int or size < 0 or not isinstance(digest, str)
                    or not re.fullmatch(r"[a-f0-9]{64}", digest)):
                raise PreflightError(f"invalid locked asset: {name}")
            row.update({"name": pin.get("name"), "size": size, "sha256": digest, "tag": entry.get("tag")})
            if name in assets:
                path = assets[name]
                if not path.is_file():
                    row.update(status="missing", reason="supplied archive not found")
                elif path.stat().st_size != size:
                    row.update(status="unverified", reason="archive size differs from lock")
                else:
                    with path.open("rb") as stream:
                        actual = hashlib.file_digest(stream, "sha256").hexdigest()
                    reason = "archive matches lock" if actual == digest else "archive digest differs from lock"
                    row.update(status="verified" if actual == digest else "unverified", reason=reason)
            else:
                row["reason"] = "supply an existing archive with --asset to verify; no download was attempted"
        rows.append(row)
    return rows


def binary_hint(name: str) -> str:
    return {
        "cargo": "provide Cargo for the pinned rust-toolchain.toml; see docs/development.md",
        "uv": "provide the version pinned in deploy/uv-version; see scripts/setup-dev",
        "python3": "provide the Python version in .python-version; CI assets are in .github/tools.lock.json",
    }.get(name, f"provide the required pinned {name} executable before running its gate")


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="""Example:
  python3 -B scripts/cloud-preflight.py --usr /workspace/usr --usr-rev FULL_SHA --skill orchestrate

Ctrl-C stops the current operation; a second Ctrl-C forces termination. The shell reports 130.
Maintained by Joshua Li: https://github.com/laputa-systems/stuff
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md""",
    )
    parser.add_argument("--version", action="version",
                        version="cloud-preflight source checkout (revision not embedded)")
    parser.add_argument("--usr", required=True, type=Path, help="root of a local usr checkout")
    parser.add_argument("--usr-rev", required=True, help="exact 40-character usr commit SHA")
    parser.add_argument("--skill", action="append", required=True, help="actual usr skill name; repeat")
    parser.add_argument("--print-skills", action="store_true", help="include verified entry text in the JSON receipt")
    parser.add_argument("--require-bin", action="append", default=[], metavar="NAME", help="probe a PATH executable")
    parser.add_argument("--locked", action="append", default=[], metavar="TOOL", help="report a CI-locked asset")
    parser.add_argument("--asset", action="append", default=[], metavar="TOOL=PATH",
                        help="verify a local locked archive")
    if len(sys.argv) == 1:
        parser.print_help()
        return 0
    args = parser.parse_args()
    try:
        root = pinned_usr(args.usr, args.usr_rev)
        if len(args.skill) > 12 or len(set(args.skill)) != len(args.skill):
            raise PreflightError("select one to twelve distinct skills")
        skills = []
        for name in args.skill:
            if not NAME.fullmatch(name):
                raise PreflightError(f"invalid skill name: {name!r}")
            path, data = pinned_file(root, args.usr_rev, f"{SKILL_ROOT}/{name}/SKILL.md")
            item = {"name": name, "path": str(path), "sha256": hashlib.sha256(data).hexdigest(),
                    "selected": True, "printed": args.print_skills, "applied_by_preflight": False}
            if args.print_skills:
                item["instructions"] = data.decode("utf-8")
            skills.append(item)
        binaries = []
        for name in args.require_bin:
            if not BINARY.fullmatch(name):
                raise PreflightError(f"invalid executable name: {name!r}")
            present = shutil.which(name) is not None
            binaries.append({"name": name, "status": "unverified" if present else "missing",
                             "reason": "present on PATH; version and provenance not checked" if present
                             else f"{name} not on PATH; {binary_hint(name)}"})
        machine = platform.machine().lower()
        target = {"x86_64": "x86_64-unknown-linux-musl", "amd64": "x86_64-unknown-linux-musl",
                  "aarch64": "aarch64-unknown-linux-musl", "arm64": "aarch64-unknown-linux-musl"}.get(machine)
        linux = platform.system() == "Linux"
        expected_python = (ROOT / ".python-version").read_text().strip()
        current_minor = f"{sys.version_info.major}.{sys.version_info.minor}"
        compatibility = "verified" if current_minor == expected_python else "unverified"
        receipt = {"schema": 1, "usr": {"path": str(root), "sha": args.usr_rev, "status": "verified",
                                      "scope": "HEAD and selected files"},
                   "skills": skills, "host": {"system": platform.system(), "machine": machine,
                   "status": "verified" if linux else "unverified", "musl_loader": "unverified"},
                   "runtime": {"python": platform.python_version(), "status": "verified",
                               "repomod_python": expected_python,
                               "python_version_match": compatibility},
                   "binaries": binaries,
                   "locked_assets": locked_assets(args.locked, args.asset, target if linux else None),
                   "executed_commands": []}
        print(json.dumps(receipt, ensure_ascii=True, separators=(",", ":")))
        return 0
    except (PreflightError, ValueError, UnicodeError) as error:
        print(f"cloud-preflight: {error}", file=sys.stderr)
        return 2
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"cloud-preflight: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(signum, interrupt)
    try:
        raise SystemExit(main())
    except Interrupted as stopped:
        print("cloud-preflight: interrupted; no state was changed", file=sys.stderr, flush=True)
        os.kill(os.getpid(), stopped.signum)
