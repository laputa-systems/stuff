from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime
from typing import Any, cast

POLICIES = {"continuous", "demand-driven", "campaign-led", "scoped-hold", "unclassified"}
DISPOSITIONS = {"proposed", "active", "paused", "completed", "retired", "cancelled"}
PROGRESS = {"implemented", "integrated", "qualified", "published", "adopted", "accepted"}
ID = re.compile(r"[a-z0-9][a-z0-9._-]*")


def fingerprint(value: object) -> str:
    wire = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return "sha256:" + hashlib.sha256(wire.encode()).hexdigest()


def intent_revision(parsed: dict[str, Any]) -> str:
    data = {key: parsed.get(key, {}) for key in ("repos", "overrides", "archived", "policy", "campaigns")}
    data["repos"] = {
        owner: {name: sorted(tags) for name, tags in repos.items()}
        for owner, repos in data["repos"].items()
    }
    data["overrides"] = {
        repo: {key: sorted(value) if key == "ignore" else value for key, value in override.items()}
        for repo, override in data["overrides"].items()
    }
    return fingerprint(data)


def record(value: Any, where: str, fields: set[str] | None = None) -> dict[str, Any]:
    if not isinstance(value, dict) or not all(isinstance(key, str) for key in value):
        raise ValueError(f"{where} must be an object")
    data = cast(dict[str, Any], value)
    if fields is not None and (unknown := sorted(set(data) - fields)):
        raise ValueError(f"{where}: unknown fields: {', '.join(unknown)}")
    return data


def string(value: Any, where: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{where} must be a non-empty string")
    return value


def strings(value: Any, where: str) -> list[str]:
    if not isinstance(value, list):
        raise ValueError(f"{where} must be an array")
    result = [string(item, where) for item in value]
    if len(set(result)) != len(result):
        raise ValueError(f"{where} contains duplicates")
    return result


def choice(value: Any, choices: set[str], where: str) -> str:
    result = string(value, where)
    if result not in choices:
        raise ValueError(f"{where} must be one of {', '.join(sorted(choices))}")
    return result


def timestamp(value: Any, where: str) -> str:
    result = string(value, where)
    try:
        if "T" in result and datetime.fromisoformat(result).utcoffset() is not None:
            return result
    except ValueError:
        pass
    raise ValueError(f"{where} must be an ISO 8601 timestamp with a timezone")


def _decision(value: Any, where: str, *, pause: bool) -> None:
    keys = {"scope", "reason", "source", "resume"} if pause else {"reason", "source"}
    data = record(value, where, keys)
    for key in sorted(keys):
        string(data.get(key), f"{where}.{key}")


def _validate_reconciliation(value: Any, where: str) -> None:
    review = record(value, where, {"sources", "unresolved", "conflict"})
    sources = review.get("sources", [])
    if not isinstance(sources, list) or (not sources and "unresolved" not in review):
        raise ValueError(f"{where} requires reviewed sources or an unresolved reason")
    for value in sources:
        source = record(value, f"{where}.sources", {"ref", "revision"})
        for key in ("ref", "revision"):
            string(source.get(key), f"{where}.sources.{key}")
    if "unresolved" in review:
        string(review["unresolved"], f"{where}.unresolved")
    if "conflict" in review:
        conflict = record(review["conflict"], f"{where}.conflict", {"code", "detail"})
        if len(sources) < 2:
            raise ValueError(f"{where}.conflict requires two sources")
        for key in ("code", "detail"):
            string(conflict.get(key), f"{where}.conflict.{key}")


def validate_intent(parsed: dict[str, Any], repositories: set[str]) -> None:
    archived = record(parsed.get("archived", {}), "archived")
    policies = record(parsed.get("policy", {}), "policy")
    campaigns = record(parsed.get("campaigns", {}), "campaigns")
    for repo in sorted((archived.keys() | policies.keys()) - repositories):
        raise ValueError(f"unknown repository {repo}")
    for repo, value in archived.items():
        if value is not True:
            raise ValueError(f"archived.{repo} must be true")
    for repo, value in policies.items():
        where = f"policy.{repo}"
        data = record(value, where, {"standing", "pause", "management_exclusion"})
        standing = choice(data.get("standing"), POLICIES, f"{where}.standing")
        if standing == "scoped-hold" or "pause" in data:
            _decision(data.get("pause"), f"{where}.pause", pause=True)
        if "management_exclusion" in data:
            _decision(data["management_exclusion"], f"{where}.management_exclusion", pause=False)
    for campaign, value in campaigns.items():
        where = f"campaigns.{campaign}"
        if not ID.fullmatch(campaign):
            raise ValueError(f"invalid campaign ID {campaign}")
        data = record(value, where, {
            "repositories", "objective", "disposition", "plan", "next", "priority", "environment",
            "assignment", "requires", "pause", "outcome", "decision", "evidence", "scope", "reconciliation",
        })
        refs = strings(data.get("repositories"), f"{where}.repositories")
        if not refs or set(refs) - repositories:
            raise ValueError(f"{where} requires known repository IDs")
        for key in ("objective", "plan", "scope"):
            string(data.get(key), f"{where}.{key}")
        state = choice(data.get("disposition"), DISPOSITIONS, f"{where}.disposition")
        if state == "active" and "pause" in data:
            raise ValueError(f"{where} cannot be active with an unresolved pause")
        if state == "active" or "next" in data:
            string(data.get("next"), f"{where}.next")
        if state == "paused" or "pause" in data:
            _decision(data.get("pause"), f"{where}.pause", pause=True)
        if state in {"completed", "retired", "cancelled"} or "decision" in data:
            _decision(data.get("decision"), f"{where}.decision", pause=False)
        if state == "completed" or "outcome" in data:
            choice(data.get("outcome"), {"accepted", "unmet"}, f"{where}.outcome")
        for key in ("environment", "assignment"):
            if key in data:
                string(data[key], f"{where}.{key}")
        if "reconciliation" in data:
            _validate_reconciliation(data["reconciliation"], f"{where}.reconciliation")
        if "priority" in data and (type(data["priority"]) is not int or not 1 <= data["priority"] <= 100):
            raise ValueError(f"{where}.priority must be an integer from 1 to 100")
        for dependency in strings(data.get("requires", []), f"{where}.requires"):
            if dependency == campaign or dependency not in campaigns:
                raise ValueError(f"{where} has invalid prerequisite {dependency}")
        evidence = data.get("evidence", [])
        if not isinstance(evidence, list):
            raise ValueError(f"{where}.evidence must be an array")
        for item in evidence:
            entry = record(item, f"{where}.evidence", {"stage", "source", "revision", "at", "detail"})
            choice(entry.get("stage"), PROGRESS, f"{where}.evidence.stage")
            for key in ("source", "revision"):
                string(entry.get(key), f"{where}.evidence.{key}")
            if "at" in entry:
                timestamp(entry["at"], f"{where}.evidence.at")
            if "detail" in entry:
                string(entry["detail"], f"{where}.evidence.detail")
        if data.get("outcome") == "accepted" and not any(item["stage"] == "accepted" for item in evidence):
            raise ValueError(f"{where} needs accepted evidence")

    remaining = {campaign: set(data.get("requires", [])) for campaign, data in campaigns.items()}
    while remaining:
        leaves = {campaign for campaign, dependencies in remaining.items() if not dependencies}
        if not leaves:
            raise ValueError("campaign prerequisites contain a cycle")
        remaining = {campaign: deps - leaves for campaign, deps in remaining.items() if campaign not in leaves}
