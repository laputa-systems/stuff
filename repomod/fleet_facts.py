from __future__ import annotations

import hashlib
import time
from dataclasses import asdict
from datetime import UTC, datetime
from typing import Any

from repomod import ghapi, github, paths
from repomod.cmd.status import collect_status
from repomod.fleet_intent import fingerprint
from repomod.fleet_observers import agent_work, campaign_tickets, environments, git_availability, reviewed_source
from repomod.fleet_views import Snapshot, inventory
from repomod.io import cache_file, read_json_object
from repomod.run_cache import run_cache
from repomod.types import Catalog, OpenPullRequest, RemoteRepository, RepoId, Repository
from repomod.upgrades.manifest import load_manifest

_FACT_CACHE = "fleet-metadata-v1.json"
_STATUS_VIEWS = {"status"}
_CAMPAIGN_VIEWS = {"brief", "campaigns", "ready", "blockers", "conflicts"}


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


def _reconciliation(campaigns: dict[str, Any]) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    conflicts = []
    reviews = {}
    errors = {}
    for name, data in campaigns.items():
        review = data.get("reconciliation")
        if review is None:
            errors[name] = "no reviewed campaign sources recorded"
            continue
        reviews[name] = review
        if "unresolved" in review:
            errors[name] = review["unresolved"]
        if "conflict" in review:
            conflicts.append({
                **review["conflict"],
                "campaign": name,
                "repository": data["repositories"][0],
                "sources": review["sources"],
            })
    return conflicts, _source(reviews, errors, [])


def _source_drift(
    campaigns: dict[str, Any], client: ghapi.Client | None,
) -> tuple[dict[str, list[dict[str, str]]], dict[str, Any]]:
    checked: dict[tuple[str, str], tuple[str, str] | str] = {}
    changed: dict[str, list[dict[str, str]]] = {}
    errors = {}
    for name, data in sorted(campaigns.items()):
        sources = {
            (row["ref"], row["revision"]) for row in data.get("reconciliation", {}).get("sources", [])
        } | {(row["source"], row["revision"]) for row in data.get("evidence", [])}
        for ref, revision in sorted(sources):
            key = ref, revision
            if key not in checked:
                if client is None:
                    checked[key] = "source revision not checked offline"
                else:
                    try:
                        checked[key] = reviewed_source(client, ref, revision)
                    except (ghapi.GitHubError, ValueError):
                        checked[key] = "reviewed source revision unavailable"
            result = checked[key]
            if isinstance(result, str):
                errors[f"{name}: {ref}@{revision}"] = result
            elif not (result[0].startswith(result[1]) or result[1].startswith(result[0])):
                changed.setdefault(name, []).append({"ref": ref, "reviewed": result[0], "observed": result[1]})
    rows = [{"ref": ref, "revision": rev, "result": result} for (ref, rev), result in sorted(checked.items())]
    return changed, _source(rows, errors, [utc(time.time())] if client and checked else [])


def _campaign_prs(
    campaigns: dict[str, Any], prs: dict[str, tuple[list[OpenPullRequest], str | None]],
) -> dict[str, list[str]]:
    result = {}
    for name, campaign in sorted(campaigns.items()):
        tickets = campaign_tickets(campaign)
        linked = {
            row["source"] for row in campaign.get("evidence", [])
        } | {row["ref"] for row in campaign.get("reconciliation", {}).get("sources", [])} | {campaign["plan"]}
        matches = sorted({
            pr.url for repo in campaign["repositories"] for pr in prs.get(repo, ([], None))[0]
            if pr.url in linked or tickets & campaign_tickets({"scope": pr.title})
        })
        if matches:
            result[name] = matches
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
    excluded = {name for name, row in inventory(intent).items() if "management_exclusion" in row}
    known = {str(repo.id): repo for repo in (*catalog.repositories, *catalog.ignored, *catalog.retired_checkouts)}
    repos = tuple(
        known.get(name) or Repository(RepoId.parse(name), ()) for name in sorted(names - excluded, key=str.casefold)
    )
    facts: dict[str, Any] = {"sources": {}, "environments": {}}
    offline = request.freshness == "offline"
    now = time.time()
    deadline = time.monotonic() + seconds
    campaign_views = bool(set(request.views) & _CAMPAIGN_VIEWS)
    work_names = {repo for data in relevant.values() if data["disposition"] in {"active", "proposed"}
                  for repo in data["repositories"]}
    work_repos = tuple(repo for repo in repos if str(repo.id) in work_names) if campaign_views else ()
    client = None
    with run_cache():
        if offline or not repos:
            _collect_remote(facts, catalog, request, repos, work_repos, relevant, now)
        else:
            budget = ghapi.BudgetTransport(transport or ghapi.default_transport(), jobs=jobs, seconds=seconds)
            client = ghapi.Client(budget, attempts=1)
            with github.request_client(client):
                _collect_remote(facts, catalog, request, repos, work_repos, relevant, now)
        _planning(facts, request, selected - excluded)
    facts["conflicts"], reconciliation = _reconciliation(relevant)
    sources = facts["sources"]
    if not offline and "github.metadata" in sources:
        missing = tuple(repo for repo in repos if facts["metadata"].get(str(repo.id), {}).get("archived") is None)
        if missing:
            availability, errors = git_availability(missing, jobs=jobs, deadline=deadline)
            facts["git_availability"] = availability
            sources["git.availability"] = _source(availability, errors, [utc(time.time())] if availability else [])
    if campaign_views:
        sources["campaign_reconciliation"] = reconciliation
        required = {data["environment"] for data in relevant.values() if data.get("environment")}
        observed, errors = environments(required)
        facts["environments"] = observed
        sources["environment"] = _source(observed, errors, [utc(time.time())] if observed else [])
        if work_repos:
            active, errors = agent_work(catalog, work_repos, relevant, jobs=jobs, deadline=deadline)
            facts["active_agents"] = sorted(active)
            sources["agent_work"] = _source(sorted(active), errors, [utc(time.time())] if active else [])
        facts["source_drift"], sources["campaign_source_freshness"] = _source_drift(relevant, client)
    return facts, utc(time.time())


def _collect_remote(
    facts: dict[str, Any], catalog: Catalog, request: Snapshot,
    repos: tuple[Repository, ...], work_repos: tuple[Repository, ...], campaigns: dict[str, Any], now: float,
) -> None:
    views = set(request.views)
    if not views - {"dependencies", "upgrades"}:
        return
    metadata, remotes, source = _metadata(repos, request.freshness, now)
    facts["metadata"] = metadata
    facts["sources"]["github.metadata"] = source
    selected = set(request.repositories)
    managed = {str(repo.id) for repo in catalog.repositories}
    targets = tuple(
        repo for repo in repos if (name := str(repo.id)) in selected & managed
        and (name not in remotes or remotes[name].archived is not True)
    ) if views & _STATUS_VIEWS else ()
    offline = request.freshness == "offline"
    pr_targets = tuple(sorted(set(targets) | set(work_repos), key=lambda repo: str(repo.id)))
    prs = {} if offline else github.open_pull_requests(pr_targets)
    if pr_targets or views & _STATUS_VIEWS:
        errors = {}
        rows = {}
        for repo in pr_targets:
            name = str(repo.id)
            requests, error = prs.get(name, ([], "open PR observations unavailable"))
            if error is not None:
                errors[name] = error
            rows[name] = [asdict(pr) for pr in requests]
        observations = [utc(time.time())] if any(error is None or found for found, error in prs.values()) else []
        facts["sources"]["open_prs"] = _source(rows, errors, observations)
        facts["campaign_prs"] = _campaign_prs(campaigns, prs)
    if not views & _STATUS_VIEWS:
        return
    report = collect_status(
        catalog, targets, {}, offline=offline, refresh=request.freshness == "refresh",
        remotes=remotes, pull_requests=prs, observed_at=now,
    )
    facts["status"] = report.rows
    for facet, field, error_field in (
        ("ci", "ci_state", "ci_error"),
        ("releases", "release", "error"),
        ("upstream", "upstream", "error"),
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
                if facet == "checkout":
                    observations.append(utc(time.time()))
                elif cached and isinstance(age, (int, float)):
                    observations.append(utc(now - age))
                elif not offline and error is None:
                    observations.append(utc(now))
            rows[name] = value
        facts["sources"][facet] = _source(rows, errors, observations)
