from __future__ import annotations

import hashlib
import time
from dataclasses import asdict
from datetime import UTC, datetime
from typing import Any

from repomod import ghapi, github, paths
from repomod.cmd.status import collect_status
from repomod.fleet_intent import fingerprint
from repomod.fleet_views import Snapshot
from repomod.io import cache_file, read_json_object
from repomod.run_cache import run_cache
from repomod.types import Catalog, RemoteRepository, RepoId, Repository
from repomod.upgrades.manifest import load_manifest

_FACT_CACHE = "fleet-metadata-v1.json"
_STATUS_VIEWS = {"status"}


def utc(epoch: float) -> str:
    return datetime.fromtimestamp(epoch, UTC).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def _source(data: object, errors: dict[str, str], observations: list[str]) -> dict[str, Any]:
    return {
        "fingerprint": fingerprint(data),
        "complete": not errors,
        "errors": errors,
        "observations": sorted(set(observations)),
    }


def _metadata(
    repos: tuple[Repository, ...], freshness: str, now: float,
) -> tuple[dict[str, dict[str, Any]], dict[str, RemoteRepository], dict[str, Any]]:
    path = cache_file(_FACT_CACHE)
    cache, cache_error = github._read_cache(path)
    metadata = {}
    remotes = {}
    errors = {}
    needed = []
    observed = []
    for repo in repos:
        name = str(repo.id)
        entry = cache.get(name)
        if freshness != "refresh" and entry is not None:
            fetched = entry.get("fetched_at")
            if isinstance(fetched, (int, float)) and not isinstance(fetched, bool) and 0 <= fetched <= now and (
                freshness == "offline" or now - fetched < github.CACHE_TTL_SECONDS
            ):
                try:
                    remote = RemoteRepository(**entry["remote"])
                except (KeyError, TypeError):
                    pass
                else:
                    remotes[name] = remote
                    observed.append(utc(fetched))
                    metadata[name] = {**asdict(remote), "observed_at": utc(fetched), "age_seconds": int(now - fetched)}
                    if remote.error is not None:
                        errors[name] = remote.error
                    continue
        if freshness == "offline":
            errors[name] = cache_error or "no cached repository metadata"
        else:
            needed.append(repo)
    if needed:
        fetched = github.remote_metadata(tuple(needed))
        when = time.time()
        observed.append(utc(when))
        for name, remote in fetched.items():
            data = asdict(remote)
            metadata[name] = {**data, "observed_at": utc(when), "age_seconds": 0}
            remotes[name] = remote
            if remote.error is not None or remote.archived is None or remote.private is None:
                errors[name] = remote.error or "missing archive or visibility observation"
            else:
                cache[name] = {"remote": data, "fetched_at": when}
        try:
            github._write_cache(path, cache)
        except OSError as error:
            errors["cache"] = str(error)
    stable = {
        name: {key: value for key, value in row.items() if key != "age_seconds"}
        for name, row in metadata.items()
    }
    return metadata, remotes, _source(stable, errors, observed)


def _reconciliation(
    selected: set[str], campaigns: set[str],
) -> list[dict[str, Any]]:
    result = []
    if "joshuarli/usr" in selected and "usr-xsh" in campaigns:
        result.append({
            "code": "release_availability_conflict",
            "campaign": "usr-xsh",
            "repository": "joshuarli/usr",
            "detail": (
                "Roadmap Status still says runtime lock is empty; executor State and the published release disagree."
            ),
            "sources": [
                {
                    "ref": "https://github.com/joshuarli/usr/blob/main/docs/roadmap.md#status",
                    "revision": "7163f88be94d9b0df38343b101c343788d087575",
                },
                {
                    "ref": "https://github.com/laputa-systems/xsh/releases/tag/release-5cafd2c0ba162a51e526c248c71a4af969303784",
                    "revision": "5cafd2c0ba162a51e526c248c71a4af969303784",
                },
            ],
        })
    if "joshuarli/big-pile-of-zig" in selected and "bpoz-zxsh" in campaigns:
        result.append({
            "code": "milestone_reconciliation_needed",
            "campaign": "bpoz-zxsh",
            "repository": "joshuarli/big-pile-of-zig",
            "detail": (
                "Roadmap's proposed Z5 and outstanding tickets need reconciliation with integrated PR 22; "
                "integration did not pass all gates."
            ),
            "sources": [
                {
                    "ref": "https://github.com/joshuarli/big-pile-of-zig/blob/main/docs/roadmap.md",
                    "revision": "329605638837c82574ec71d7827bc533e2096756",
                },
                {
                    "ref": "https://github.com/joshuarli/big-pile-of-zig/pull/22",
                    "revision": "b2416ffa6743ac73c551bb219ad47166234d9484",
                },
            ],
        })
    return result


def _planning(facts: dict[str, Any], request: Snapshot, selected: set[str]) -> None:
    sources = facts["sources"]
    if "dependencies" in request.views:
        index, error = read_json_object(paths.INVENTORY / "index.json")
        if index is None:
            sources["dependency_inventory"] = _source(None, {"index": error or "unavailable"}, [])
        elif not isinstance(index.get("repositories"), dict):
            sources["dependency_inventory"] = _source(None, {"index": "invalid repository index"}, [])
        else:
            rows = [
                {"repository": name, **entry}
                for name, entry in sorted(index["repositories"].items())
                if name in selected and isinstance(entry, dict) and isinstance(entry.get("state"), str)
            ]
            facts["dependencies"] = rows
            errors = {
                row["repository"]: f"inventory state: {row['state']}" for row in rows if row["state"] != "complete"
            }
            errors.update(dict.fromkeys(selected - {row["repository"] for row in rows}, "no inventory entry"))
            sources["dependency_inventory"] = _source(rows, errors, [])
    if "upgrades" in request.views:
        try:
            manifest = load_manifest()
            digest = hashlib.sha256(manifest.path.read_bytes()).hexdigest()
        except (OSError, ValueError) as error:
            sources["upgrade_manifest"] = _source(None, {"manifest": str(error)}, [])
        else:
            rows = [
                {"component": component.node, "repository": component.repository}
                for component in sorted(manifest.components, key=lambda component: component.node)
                if component.repository in selected
            ]
            facts["upgrades"] = rows
            sources["upgrade_manifest"] = {**_source(rows, {}, []), "fingerprint": "sha256:" + digest}


def collect(
    catalog: Catalog, intent: dict[str, Any], request: Snapshot, *,
    transport: ghapi.Transport | None = None, jobs: int = 8, seconds: float = 45,
) -> tuple[dict[str, Any], str]:
    selected = set(request.repositories)
    campaigns = intent.get("campaigns", {})
    relevant = {
        name: data for name, data in campaigns.items() if selected.intersection(data["repositories"])
    }
    names = selected | {repo for data in relevant.values() for repo in data["repositories"]}
    known = {str(repo.id): repo for repo in (*catalog.repositories, *catalog.ignored, *catalog.retired_checkouts)}
    repos = tuple(
        known.get(name) or Repository(RepoId.parse(name), ()) for name in sorted(names, key=str.casefold)
    )
    facts: dict[str, Any] = {"sources": {}, "environments": {}}
    offline = request.freshness == "offline"
    now = time.time()
    with run_cache():
        if offline or not repos:
            _collect_remote(facts, catalog, request, repos, now)
        else:
            budget = ghapi.BudgetTransport(transport or ghapi.default_transport(), jobs=jobs, seconds=seconds)
            with github.request_client(ghapi.Client(budget, attempts=1)):
                _collect_remote(facts, catalog, request, repos, now)
        _planning(facts, request, selected)
    facts["conflicts"] = conflicts = _reconciliation(selected, set(relevant))
    if set(request.views) & {"brief", "campaigns", "ready", "blockers", "conflicts"}:
        facts["sources"]["campaign_reconciliation"] = _source(
            conflicts, {"coverage": "selected reviewed sources only; not a live roadmap scan"}, [],
        )
        required = {data["environment"] for data in relevant.values() if data.get("environment")}
        facts["sources"]["environment"] = _source({}, dict.fromkeys(required, "no environment observer"), [])
    return facts, utc(time.time())


def _collect_remote(
    facts: dict[str, Any], catalog: Catalog, request: Snapshot,
    repos: tuple[Repository, ...], now: float,
) -> None:
    views = set(request.views)
    if not views - {"dependencies", "upgrades"}:
        return
    metadata, remotes, source = _metadata(repos, request.freshness, now)
    facts["metadata"] = metadata
    facts["sources"]["github.metadata"] = source
    if not views & _STATUS_VIEWS:
        return
    selected = set(request.repositories)
    managed = {str(repo.id) for repo in catalog.repositories}
    targets = tuple(
        repo for repo in repos if (name := str(repo.id)) in selected & managed
        and (name not in remotes or remotes[name].archived is not True)
    )
    offline = request.freshness == "offline"
    prs = {} if offline else github.open_pull_requests(targets)
    report = collect_status(
        catalog, targets, {}, offline=offline, refresh=request.freshness == "refresh",
        remotes=remotes, pull_requests=prs, observed_at=now,
    )
    facts["status"] = report.rows
    for facet, field, error_field in (
        ("ci", "ci_state", "ci_error"),
        ("releases", "release", "error"),
        ("upstream", "upstream", "error"),
        ("open_prs", "open_prs", "prs_error"),
        ("checkout", "local", "local_error"),
    ):
        rows = {}
        errors = {}
        observations = []
        for row in report.rows:
            name = str(row["repository"])
            value = row[field]
            remote = remotes.get(name)
            if isinstance(value, dict):
                error, cached, age = value.get(error_field), value.get("cached"), value.get("age_seconds")
            else:
                error, cached, age = row.get(error_field), row.get("ci_cached"), row.get("ci_age_seconds")
            if value is None and not error and (
                facet != "upstream" or offline or remote is None
                or remote.error is not None or remote.parent is not None
            ):
                error = f"{facet} coverage unavailable"
            if error:
                errors[name] = str(error)
            if value is not None:
                if facet in {"open_prs", "checkout"}:
                    observations.append(utc(time.time()))
                elif cached and isinstance(age, (int, float)):
                    observations.append(utc(now - age))
                elif not offline and error is None:
                    observations.append(utc(now))
            rows[name] = value
        facts["sources"][facet] = _source(rows, errors, observations)
