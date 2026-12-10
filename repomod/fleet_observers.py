from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any
from urllib.parse import quote, urlencode, urlsplit

from repomod import ghapi, git
from repomod.catalog import CatalogError, repository_path
from repomod.types import Catalog, Repository

_SHA = re.compile(r"[0-9a-f]{7,40}")
_TICKET = re.compile(r"\b[A-Z][A-Z0-9]+-\d+\b")
_GITHUB_REPO = re.compile(r"[A-Za-z0-9_.-]+")


def _revision(client: ghapi.Client, endpoint: str, key: str) -> str:
    value = client.get(endpoint)
    revision = value.get(key) if isinstance(value, dict) else None
    if not isinstance(revision, str) or not _SHA.fullmatch(revision):
        raise ValueError("source did not report a Git revision")
    return revision


def reviewed_source(client: ghapi.Client, ref: str, review: str) -> tuple[str, str]:
    url = urlsplit(ref)
    parts = url.path.strip("/").split("/")
    if (
        url.scheme != "https" or url.netloc != "github.com" or url.query or len(parts) < 4
        or not all(_GITHUB_REPO.fullmatch(part) and part not in {".", ".."} for part in parts[:2])
        or not _SHA.fullmatch(review)
    ):
        raise ValueError("no observer for this reviewed source")
    owner, repo, kind, *target = parts
    base = f"repos/{owner}/{repo}"
    if kind == "blob" and len(target) >= 2 and not any(part in {".", ".."} for part in target):
        branch, *path = target
        endpoint = f"{base}/contents/{quote('/'.join(path), safe='/')}"
        old = _revision(client, endpoint + "?" + urlencode({"ref": review}), "sha")
        new = old if branch == review else _revision(client, endpoint + "?" + urlencode({"ref": branch}), "sha")
        return old, new
    if kind == "pull" and len(target) == 1 and target[0].isdigit():
        return review, _revision(client, f"{base}/pulls/{target[0]}", "merge_commit_sha")
    if kind == "actions" and len(target) == 2 and target[0] == "runs" and target[1].isdigit():
        return review, _revision(client, f"{base}/actions/runs/{target[1]}", "head_sha")
    if kind == "releases" and len(target) == 2 and target[0] == "tag":
        endpoint = f"{base}/commits/{quote('tags/' + target[1], safe='')}"
        return review, _revision(client, endpoint, "sha")
    raise ValueError("no observer for this reviewed source")


def git_availability(
    repos: tuple[Repository, ...], *, jobs: int, deadline: float,
) -> tuple[dict[str, dict[str, str]], dict[str, str]]:
    def observe(repo: Repository) -> tuple[dict[str, str], str | None]:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return {}, "fleet Git observation deadline exhausted"
        try:
            result = git.run_git_bytes(
                ["ls-remote", "--symref", git.clone_url(repo.id), "HEAD"],
                timeout=min(max(1, int(remaining)), 5), env={"GIT_TERMINAL_PROMPT": "0"}, check=False,
            )
        except git.GitError:
            return {}, "Git remote probe failed"
        if result.returncode:
            return {}, "Git remote not readable (absence not established)"
        observation = {}
        for line in result.stdout.decode("utf-8", "replace").splitlines():
            value, _, ref = line.partition("\t")
            if ref != "HEAD":
                continue
            if value.startswith("ref: refs/heads/"):
                observation["default_branch"] = value.removeprefix("ref: refs/heads/")
            elif len(value) == 40 and _SHA.fullmatch(value):
                observation["sha"] = value
        return observation, None

    observed: dict[str, dict[str, str]] = {}
    errors: dict[str, str] = {}
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        for repo, (observation, error) in zip(repos, pool.map(observe, repos), strict=True):
            if error is not None:
                errors[str(repo.id)] = error
            else:
                observed[str(repo.id)] = observation
    return observed, errors


def _command(args: list[str], *, timeout: float = 3) -> str:
    return subprocess.run(
        args, capture_output=True, text=True, encoding="utf-8", timeout=timeout, check=True,
    ).stdout


def environments(required: set[str]) -> tuple[dict[str, bool], dict[str, str]]:
    observed: dict[str, bool] = {}
    errors: dict[str, str] = {}
    for name in sorted(required):
        try:
            match name:
                case "dev-dri":
                    observed[name] = any(
                        os.access(node, os.R_OK | os.W_OK)
                        for node in Path("/dev/dri").glob("renderD*") if node.is_char_device()
                    )
                case "linux-br-netfilter":
                    observed[name] = sys.platform == "linux" and (
                        Path("/proc/sys/net/bridge/bridge-nf-call-iptables").is_file()
                        and Path("/proc/sys/net/bridge/bridge-nf-call-iptables").read_text().strip() == "1"
                    )
                case "native-desktop":
                    if sys.platform == "darwin":
                        observed[name] = Path("/dev/console").stat().st_uid == os.geteuid() != 0
                    elif sys.platform == "linux":
                        observed[name] = os.environ.get("XDG_SESSION_TYPE") in {"wayland", "x11"} and (
                            bool(os.environ.get("WAYLAND_DISPLAY"))
                            or os.environ.get("DISPLAY", "").startswith(":")
                        )
                    else:
                        errors[name] = "no desktop observer for this platform"
                case "android-device":
                    if (adb := shutil.which("adb")) is None:
                        errors[name] = "adb not installed"
                    else:
                        observed[name] = any(
                            len(fields := line.split()) >= 3 and fields[1] == "device"
                            and not fields[0].startswith("emulator-")
                            for line in _command([adb, "devices", "-l"]).splitlines()[1:]
                        )
                case _:
                    errors[name] = "no environment observer"
        except (OSError, subprocess.SubprocessError):
            errors[name] = "environment probe failed"
    return observed, errors


def campaign_tickets(campaign: dict[str, Any]) -> set[str]:
    return set(_TICKET.findall(" ".join(campaign.get(key, "") for key in ("scope", "objective", "next"))))


def agent_work(
    catalog: Catalog, repos: tuple[Repository, ...], campaigns: dict[str, Any], *, jobs: int, deadline: float,
) -> tuple[set[str], dict[str, str]]:
    bridge = shutil.which("pi-subagent-bridge")

    def observe(repo: Repository) -> tuple[set[str], str | None]:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return set(), "fleet agent observation deadline exhausted"
        try:
            path = git.validated_checkout(repository_path(catalog, repo), repo.id)
            if bridge is None:
                return set(), "pi-subagent-bridge not installed"
            rows = json.loads(_command([bridge, "campaign", "list", "--json", str(path)], timeout=min(remaining, 3)))
            if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
                raise ValueError("invalid bridge response")
        except (git.GitError, CatalogError, OSError, subprocess.SubprocessError, ValueError):
            return set(), "local agent observations unavailable"
        tickets: set[str] = set()
        for row in rows:
            if row.get("owner_active") is True and row.get("execution_state") in {
                "running", "queued", "idle_or_queued",
            } and isinstance(row.get("title"), str):
                tickets.update(_TICKET.findall(row["title"]))
        return tickets, None

    matched: set[str] = set()
    errors: dict[str, str] = {}
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        for repo, (tickets, error) in zip(repos, pool.map(observe, repos), strict=True):
            name = str(repo.id)
            if error is not None:
                errors[name] = error
            matched.update(
                campaign for campaign, data in campaigns.items()
                if name in data["repositories"] and tickets & campaign_tickets(data)
            )
    return matched, errors
