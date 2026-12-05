#!/usr/bin/env python3
"""Install and prove the owned tools a job runs from .github/tools.lock.json.

  owned-tools.py install [TOOL...]  install the tools (default: every tool locked for this host)
                                    through buildlib, prove that the new PATH selects them, and
                                    print the shell lines that select them
  owned-tools.py prove TOOL...      prove that the current PATH selects the installed tools

A tool is selected when the first PATH match for each of its programs is the copy in its
buildlib cache directory for the locked asset, and each versioned program reports the locked
version. Both commands record the selection in buildlib's receipt schema (--receipt). prove also
requires the receipt that buildlib's setup action wrote (--buildlib-receipt) to exist and record
the same selection. buildlib must be importable: CI sets PYTHONPATH to a buildlib source checkout,
and scripts/dev-tools runs this script with buildlib's source at the revision CI pins.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path

# The environment ci.yml sets so that uv runs repomod on the locked CPython.
CI_ENV = {"UV_PYTHON_DOWNLOADS": "never", "UV_PYTHON_PREFERENCE": "only-system"}


class SelectionError(Exception):
    pass


@dataclass(frozen=True)
class Installed:
    """One locked tool as buildlib installed it."""

    tool: str
    tag: str
    version: str
    program_dir: Path
    programs: tuple[str, ...]


def _version_output(program: Path) -> str:
    result = subprocess.run([str(program), "--version"], capture_output=True, text=True, timeout=60, check=False)
    return result.stdout + result.stderr


def _reports_version(output: str, version: str) -> bool:
    return re.search(rf"(?<![0-9.]){re.escape(version)}(?![0-9])", output) is not None


def prove(
    installed: Iterable[Installed],
    path: str,
    version_output: Callable[[Path], str] = _version_output,
) -> dict[str, object]:
    """Check that PATH selects every installed program; return the selection as a receipt."""
    tools: dict[str, object] = {}
    errors: list[str] = []
    for item in installed:
        programs: dict[str, str] = {}
        for name in item.programs:
            expected = item.program_dir / name
            found = shutil.which(name, path=path)
            if found is None:
                errors.append(f"{item.tool}: {name} is not on PATH; want {expected}")
                continue
            if Path(found).resolve() != expected.resolve():
                errors.append(f"{item.tool}: {name} resolves to {found}, not the locked {expected}")
                continue
            if item.version:
                output = version_output(expected)
                if not _reports_version(output, item.version):
                    first = output.strip().splitlines()[0] if output.strip() else "no output"
                    errors.append(f"{item.tool}: {expected} --version reports {first!r}, want {item.version}")
                    continue
            programs[name] = str(expected)
        tools[item.tool] = {"programs": programs, "tag": item.tag, "version": item.version}
    if errors:
        raise SelectionError("\n".join(errors))
    return {"schema": 1, "tools": tools}


def check_receipt(receipt: Mapping[str, object], selected: Mapping[str, object]) -> None:
    """Fail unless a receipt from buildlib's setup action records the same selection."""
    if receipt.get("schema") != 1 or not isinstance(receipt.get("tools"), dict):
        raise SelectionError("buildlib receipt is not schema 1")
    recorded = receipt["tools"]
    assert isinstance(recorded, dict)
    chosen = selected["tools"]
    assert isinstance(chosen, dict)
    errors = []
    for tool, record in chosen.items():
        entry = recorded.get(tool)
        if not isinstance(entry, dict):
            errors.append(f"{tool}: the buildlib receipt does not record it")
            continue
        errors.extend(
            f"{tool}: the buildlib receipt records {key} {entry.get(key)!r}, the lock {record[key]!r}"
            for key in ("tag", "version")
            if entry.get(key) != record[key]
        )
        programs = entry.get("programs")
        if not isinstance(programs, dict):
            errors.append(f"{tool}: the buildlib receipt records no programs")
            continue
        for name, location in record["programs"].items():
            other = programs.get(name)
            if not isinstance(other, str) or Path(other).resolve() != Path(location).resolve():
                errors.append(f"{tool}: the buildlib receipt records {name} at {other}, PATH selects {location}")
    if errors:
        raise SelectionError("\n".join(errors))


def shell_lines(directories: Iterable[Path]) -> str:
    """POSIX shell lines that put the tool directories first on PATH, with CI's uv settings."""
    joined = ":".join(str(directory) for directory in directories)
    lines = [f'export PATH={shlex.quote(joined)}:"$PATH"']
    lines += [f"export {name}={shlex.quote(value)}" for name, value in sorted(CI_ENV.items())]
    return "\n".join(lines) + "\n"


def default_tools(names: Iterable[str], has_asset: Callable[[str], bool]) -> list[str]:
    """Every locked tool with an asset for the target; kache installs kache-engine with it."""
    chosen = [name for name in names if has_asset(name)]
    if "kache" in chosen and "kache-engine" in chosen:
        chosen.remove("kache-engine")
    return chosen


def _installed(tools, lock, names: list[str], cache: Path, install: bool) -> list[Installed]:
    result = []
    for name in names:
        program_dir = tools.install(lock, name, cache) if install else tools.cached(lock, name, cache)
        entry = lock.entry(name)
        result.append(Installed(name, entry.tag, entry.version, Path(program_dir), tools.spec_for(name).programs))
    return result


def _write_receipt(path: Path, selected: Mapping[str, object]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(selected, indent=2, sort_keys=True) + "\n")


def _default_cache() -> Path:
    base = os.environ.get("XDG_CACHE_HOME")
    return Path(base) / "laputa-tools" if base else Path.home() / ".cache" / "laputa-tools"


EXAMPLES = {
    "install": "eval \"$(python3 scripts/owned-tools.py install --receipt .work/owned-tools.json)\"",
    "prove": 'python3 scripts/owned-tools.py prove cpython git --cache "$RUNNER_TEMP/laputa-tools"',
}


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="owned-tools.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    actions = parser.add_subparsers(dest="action", metavar="ACTION")
    summaries = {
        "install": "install locked tools and print the shell lines that select them",
        "prove": "prove that PATH selects the installed locked tools",
    }
    for action, summary in summaries.items():
        command = actions.add_parser(action, help=summary, description=summary, epilog=f"Example: {EXAMPLES[action]}")
        if action == "install":
            command.add_argument(
                "tools", nargs="*", metavar="TOOL", help="tools from the lock (default: every tool locked for the host)"
            )
        else:
            command.add_argument("tools", nargs="+", metavar="TOOL", help="tools from the lock")
        command.add_argument(
            "--lock", default=".github/tools.lock.json", help="tools.lock.json path (default: .github/tools.lock.json)"
        )
        command.add_argument(
            "--cache", type=Path, help="buildlib tool cache (default: ${XDG_CACHE_HOME:-~/.cache}/laputa-tools)"
        )
        command.add_argument(
            "--receipt", type=Path, help="write the selection to this file in buildlib's receipt schema"
        )
        if action == "prove":
            command.add_argument(
                "--buildlib-receipt",
                type=Path,
                help="fail unless the receipt buildlib setup wrote exists here and records the same selection",
            )
    return parser


def _run(args: argparse.Namespace) -> None:
    from buildlib import targets, tools

    cache = args.cache or _default_cache()
    lock = tools.load_lock(args.lock)
    if args.action == "install":
        triple = targets.native_target().triple
        names = args.tools or default_tools(lock.entries, lambda name: triple in lock.entry(name).assets)
        installed = _installed(tools, lock, names, cache, install=True)
        directories = list(dict.fromkeys(item.program_dir for item in installed))
        selected = prove(installed, os.pathsep.join([*map(str, directories), os.environ.get("PATH", "")]))
        sys.stdout.write(shell_lines(directories))
    else:
        installed = _installed(tools, lock, args.tools, cache, install=False)
        selected = prove(installed, os.environ.get("PATH", ""))
        if args.buildlib_receipt is not None:
            if not args.buildlib_receipt.is_file():
                raise SelectionError(f"{args.buildlib_receipt}: buildlib setup wrote no receipt")
            check_receipt(json.loads(args.buildlib_receipt.read_text()), selected)
            print(f"owned-tools: {args.buildlib_receipt} records the same selection", file=sys.stderr)
        print(json.dumps(selected, indent=2, sort_keys=True))
    if args.receipt is not None:
        _write_receipt(args.receipt, selected)


def main(argv: list[str] | None = None) -> int:
    parser = _parser()
    args = parser.parse_args(argv)
    if args.action is None:
        parser.print_help()
        return 0
    try:
        from buildlib import locks, targets, tools  # ty: ignore[unresolved-import]
    except ImportError:
        print("owned-tools: buildlib is not importable; set PYTHONPATH to a buildlib checkout's src", file=sys.stderr)
        return 1
    failures = (
        SelectionError, OSError, ValueError,
        tools.ToolError, targets.UnsupportedTargetError, locks.LockError, locks.FetchError,
    )
    try:
        _run(args)
    except failures as error:
        print(f"owned-tools: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
