from __future__ import annotations

import fcntl
import os
import re
import subprocess
from collections.abc import Generator, Mapping
from contextlib import contextmanager
from pathlib import Path
from urllib.parse import urlsplit

from repomod.types import GitStatus, RepoId

GIT_TIMEOUT = 120
_SHA = re.compile(r"[0-9a-f]{40}\Z", re.IGNORECASE)


class GitError(RuntimeError):
    pass


@contextmanager
def repository_lock(root: Path, repo: RepoId) -> Generator[None]:
    lock_root = root / ".repomod" / "locks"
    current = root
    for part in (".repomod", "locks", repo.owner):
        current = current / part
        if current.is_symlink():
            raise GitError(f"repomod lock path contains a symlink: {current}")
    lock_root.joinpath(repo.owner).mkdir(parents=True, exist_ok=True)
    lock_path = lock_root / repo.owner / f"{repo.name}.lock"
    if lock_path.is_symlink():
        raise GitError(f"repomod lock path contains a symlink: {lock_path}")
    descriptor = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        fcntl.flock(descriptor, fcntl.LOCK_UN)
        os.close(descriptor)


def run_git(
    arguments: list[str],
    cwd: Path | None = None,
    *,
    input_text: str | None = None,
    check: bool = True,
    timeout: int = GIT_TIMEOUT,
) -> subprocess.CompletedProcess[str]:
    command = ["git", *arguments]
    try:
        result = subprocess.run(
            command,
            cwd=cwd,
            input=input_text,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise GitError(f"git {arguments[0]} failed: {error}") from error
    if check and result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip() or f"exit {result.returncode}"
        raise GitError(f"git {' '.join(arguments[:2])} failed: {detail}")
    return result


def run_git_bytes(
    arguments: list[str],
    cwd: Path | None = None,
    *,
    input_bytes: bytes | None = None,
    check: bool = True,
    timeout: int = GIT_TIMEOUT,
    env: Mapping[str, str] | None = None,
) -> subprocess.CompletedProcess[bytes]:
    command = ["git", *arguments]
    environment = None if env is None else {**os.environ, **env}
    try:
        result = subprocess.run(
            command,
            cwd=cwd,
            input=input_bytes,
            capture_output=True,
            timeout=timeout,
            check=False,
            env=environment,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise GitError(f"git {arguments[0]} failed: {error}") from error
    if check and result.returncode != 0:
        detail = result.stderr.decode("utf-8", "replace").strip() or f"exit {result.returncode}"
        raise GitError(f"git {' '.join(arguments[:2])} failed: {detail}")
    return result


def expected_origin(repo: RepoId, remote_url: str) -> bool:
    value = remote_url.strip()
    if not value or any(character.isspace() for character in value):
        return False
    try:
        if value.startswith("git@github.com:"):
            path = value.removeprefix("git@github.com:")
        elif value.startswith(("ssh://", "https://")):
            parsed = urlsplit(value)
            if parsed.hostname is None or parsed.hostname.casefold() != "github.com":
                return False
            if parsed.query or parsed.fragment or parsed.port is not None:
                return False
            if parsed.scheme == "ssh" and parsed.username not in {"git", None}:
                return False
            if parsed.scheme == "https" and parsed.username is not None:
                return False
            path = parsed.path.lstrip("/")
        else:
            return False
    except ValueError:
        return False
    path = path.removesuffix(".git").removesuffix("/")
    parts = path.split("/")
    return (
        len(parts) == 2
        and all(parts)
        and "/".join(parts).casefold() == str(repo).casefold()
    )


def origin_url(path: Path) -> str | None:
    result = run_git(["config", "--get-all", "remote.origin.url"], cwd=path, check=False)
    if result.returncode != 0:
        return None
    urls = [line.strip() for line in result.stdout.splitlines() if line.strip()]
    return urls[0] if len(urls) == 1 else None


def tracked_paths(path: Path, pathspecs: tuple[str, ...]) -> tuple[str, ...]:
    result = run_git(["ls-files", "-z", "--", *pathspecs], cwd=path, check=False)
    if result.returncode != 0:
        raise GitError(result.stderr.strip() or "git ls-files failed")
    return tuple(sorted((value for value in result.stdout.split("\0") if value), key=str.casefold))


def working_paths(path: Path, pathspecs: tuple[str, ...]) -> tuple[str, ...]:
    result = run_git(
        ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *pathspecs],
        cwd=path,
        check=False,
    )
    if result.returncode != 0:
        raise GitError(result.stderr.strip() or "git ls-files failed")
    return tuple(sorted((value for value in result.stdout.split("\0") if value), key=str.casefold))


def root_ignore_matches(path: Path, candidates: tuple[str, ...]) -> frozenset[str]:
    root_ignore = path / ".gitignore"
    if root_ignore.is_symlink() or not root_ignore.is_file() or not candidates:
        return frozenset[str]()
    result = run_git(
        ["check-ignore", "--no-index", "--verbose", "-z", "--stdin"],
        cwd=path,
        input_text="".join(candidate + "\0" for candidate in candidates),
        check=False,
    )
    if result.returncode == 1:
        return frozenset[str]()
    if result.returncode != 0:
        raise GitError(result.stderr.strip() or "git check-ignore failed")
    fields = result.stdout.split("\0")
    if len(fields) % 4 != 1 or fields[-1]:
        raise GitError("git check-ignore returned invalid verbose output")
    try:
        root_ignore_resolved = root_ignore.resolve(strict=True)
    except OSError:
        return frozenset[str]()
    matched: set[str] = set()
    for index in range(0, len(fields) - 1, 4):
        source = Path(fields[index])
        if not source.is_absolute():
            source = path / source
        try:
            if source.resolve(strict=True) == root_ignore_resolved:
                matched.add(fields[index + 3])
        except OSError:
            continue
    return frozenset(matched)


def is_git_checkout(path: Path) -> bool:
    git_path = path / ".git"
    if not path.exists() or path.is_symlink() or git_path.is_symlink() or not git_path.exists():
        return False
    result = run_git(["rev-parse", "--is-inside-work-tree"], cwd=path, check=False)
    return result.returncode == 0 and result.stdout.strip() == "true"


def work_tree_root(path: Path) -> Path | None:
    result = run_git(["rev-parse", "--show-toplevel"], cwd=path, check=False)
    if result.returncode != 0 or not result.stdout.strip():
        return None
    return Path(result.stdout.strip())


def matches_head(path: Path, relative: str) -> bool:
    result = run_git(["diff", "--quiet", "HEAD", "--", relative], cwd=path, check=False)
    return result.returncode == 0


def validated_checkout(path: Path, repo: RepoId) -> Path:
    absolute = Path(os.path.abspath(path))
    for component in (*reversed(absolute.parents), absolute):
        if component.is_symlink():
            raise GitError(f"checkout path contains a symlink: {component}")
    if not absolute.is_dir():
        raise GitError(f"checkout is not a directory: {absolute}")
    if not is_git_checkout(absolute):
        raise GitError(f"checkout is not a Git work tree: {absolute}")
    remote = origin_url(absolute)
    if remote is None or not expected_origin(repo, remote):
        raise GitError(f"checkout origin does not match {repo}: {absolute}")
    return absolute


def _porcelain_counts(output: str) -> tuple[int, int, int]:
    staged = 0
    unstaged = 0
    untracked = 0
    records = output.split("\0")
    index = 0
    while index < len(records):
        record = records[index]
        index += 1
        if not record or record.startswith("# "):
            continue
        kind = record[0]
        if kind == "?":
            untracked += 1
            continue
        if kind == "2":
            fields = record.split(" ", 9)
            status = fields[1] if len(fields) > 1 else ".."
            if status[0] != ".":
                staged += 1
            if status[1] != ".":
                unstaged += 1
            index += 1
            continue
        if kind in {"1", "u"}:
            fields = record.split(" ", 9)
            status = fields[1] if len(fields) > 1 else ".."
            if status[0] != ".":
                staged += 1
            if status[1] != ".":
                unstaged += 1
    return staged, unstaged, untracked


def status(path: Path, repo: RepoId) -> GitStatus:
    if not path.exists():
        return GitStatus(str(repo), path, False, False, None, False, 0, 0, 0, None, None, None, False)
    git_path = path / ".git"
    if path.is_symlink() or git_path.is_symlink() or not git_path.exists():
        return GitStatus(
            str(repo), path, True, False, None, False, 0, 0, 0, None, None, None, False,
            "directory is not a valid Git checkout",
        )
    result = run_git(
        ["status", "--porcelain=v2", "--untracked-files=all", "--branch", "-z"],
        cwd=path, check=False,
    )
    if result.returncode != 0:
        if not is_git_checkout(path):
            return GitStatus(
                str(repo), path, True, False, None, False, 0, 0, 0, None, None, None, False,
                "directory is not a valid Git checkout",
            )
        detail = result.stderr.strip() or result.stdout.strip() or f"exit {result.returncode}"
        raise GitError(f"git status --porcelain=v2 failed: {detail}")
    porcelain = result.stdout
    staged, unstaged, untracked = _porcelain_counts(porcelain)
    upstream: str | None = None
    ahead: int | None = None
    behind: int | None = None
    headers = []
    for record in porcelain.split("\0"):
        if not record.startswith("# "):
            break
        headers.append(record)
    branch_head = None
    for header in headers:
        if header.startswith("# branch.head "):
            branch_head = header.removeprefix("# branch.head ")
        elif header.startswith("# branch.upstream "):
            upstream = header.removeprefix("# branch.upstream ")
        elif header.startswith("# branch.ab "):
            counts = header.removeprefix("# branch.ab ").split()
            if len(counts) == 2:
                ahead, behind = int(counts[0].removeprefix("+")), int(counts[1].removeprefix("-"))
    detached = branch_head in {None, "(detached)"}
    if detached:
        head = run_git(["symbolic-ref", "--quiet", "--short", "HEAD"], cwd=path, check=False)
        detached = head.returncode != 0
        branch = None if detached else head.stdout.strip()
    else:
        branch = branch_head
    remote = origin_url(path)
    origin_valid = remote is not None and expected_origin(repo, remote)
    origin_error = None
    if remote is None:
        origin_error = "origin is missing or has multiple URLs"
    elif not origin_valid:
        origin_error = "origin does not match the catalogued GitHub repository"
    return GitStatus(
        str(repo), path, True, True, branch, detached, staged, unstaged, untracked,
        ahead, behind, upstream, origin_valid, origin_error,
    )


def oldest_unpushed_commit_time(path: Path) -> int | None:
    result = run_git(["log", "--format=%ct", "@{upstream}..HEAD"], cwd=path)
    times = [int(line) for line in result.stdout.split()]
    return min(times) if times else None


def branch_checked_out_time(path: Path, branch: str) -> int | None:
    result = run_git(["reflog", "show", "--date=unix", "--format=%gd%x09%gs", "HEAD"], cwd=path, check=False)
    if result.returncode != 0:
        return None
    suffix = f" to {branch}"
    for line in result.stdout.splitlines():
        selector, _, subject = line.partition("\t")
        if subject.startswith("checkout: moving from ") and subject.endswith(suffix):
            return int(selector.removeprefix("HEAD@{").removesuffix("}"))
    return None


def clone_url(repo: RepoId) -> str:
    return f"https://github.com/{repo.owner}/{repo.name}.git"


def head(path: Path) -> str:
    value = run_git(["rev-parse", "HEAD"], cwd=path).stdout.strip()
    if not _SHA.fullmatch(value):
        raise GitError("git returned an invalid HEAD object id")
    return value
