"""Pinned Alpine APKs list the Stuff artifact mirror ahead of the Alpine CDN.

Alpine's CDN deletes a package revision once a newer one is built, so a lock that pins an APK
by SHA-256 stops resolving. `repomod deps apks` mirrors every pinned APK verbatim at
`<artifact mirror>sha256-<hex>.apk`. The fixer rewrites `"url": CDN` to
`"urls": [MIRROR, CDN]` (or prepends the mirror to an existing `urls` list) in JSON locks
that round-trip byte-identically at two-space indentation; other locks are reported only.
"""

from __future__ import annotations

import json
from pathlib import Path

from repomod import alpine_apks, git
from repomod.rules.registry_sources import load_registry_policy
from repomod.types import Finding, Repository, Rule, TagPredicate, violation

_RULE_ID = "alpine-apk-mirror"
_LOCK_PATHSPECS = ("*.json", "*.lock")


def _canonical(document: object) -> str:
    return json.dumps(document, indent=2, ensure_ascii=False) + "\n"


def _with_mirror(value: object, mirror: str) -> tuple[object, int]:
    """Return `value` with the mirror URL added to every APK pin that lacks it, and the count."""
    if isinstance(value, list):
        items = []
        changed = 0
        for item in value:
            rewritten, count = _with_mirror(item, mirror)
            items.append(rewritten)
            changed += count
        return items, changed
    if not isinstance(value, dict):
        return value, 0
    changed = 0
    entry: dict[object, object] = {}
    for key, item in value.items():
        rewritten, count = _with_mirror(item, mirror)
        entry[key] = rewritten
        changed += count
    pins = list(alpine_apks.pins_in({key: item for key, item in value.items() if key in ("sha256", "url", "urls")}))
    if not pins:
        return entry, changed
    wanted = pins[0].mirror_url(mirror)
    urls = entry.get("urls")
    if isinstance(urls, list):
        if wanted in urls:
            return entry, changed
        entry["urls"] = [wanted, *urls]
        return entry, changed + 1
    if "url" not in entry:
        return entry, changed
    upstream = entry["url"]
    return {
        ("urls" if key == "url" else key): ([wanted, upstream] if key == "url" else item)
        for key, item in entry.items()
    }, changed + 1


def _locks(root: Path) -> list[tuple[str, str, object]]:
    found = []
    for relative in git.tracked_paths(root, _LOCK_PATHSPECS):
        path = root / relative
        if path.is_symlink() or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
            document = json.loads(text)
        except (OSError, UnicodeError, json.JSONDecodeError):
            continue
        found.append((relative, text, document))
    return found


def alpine_apk_mirror_findings(root: Path, repository: Repository) -> list[Finding]:
    mirror = load_registry_policy().artifact_mirror
    findings = []
    for relative, text, document in _locks(root):
        _, missing = _with_mirror(document, mirror)
        if not missing:
            continue
        fixable = _canonical(document) == text
        detail = "" if fixable else "; the lock is not canonical two-space JSON, so list the mirror by hand"
        findings.append(
            violation(
                repository,
                _RULE_ID,
                relative,
                f"{missing} pinned Alpine APK(s) do not list the stuff artifact mirror ahead of the CDN{detail}",
                fixable=fixable,
            )
        )
    return findings


def alpine_apk_mirror_plan(root: Path, repository: Repository) -> dict[str, str]:
    mirror = load_registry_policy().artifact_mirror
    fixable = {finding.file for finding in alpine_apk_mirror_findings(root, repository) if finding.fixable}
    plan = {}
    for relative, _text, document in _locks(root):
        if relative in fixable:
            rewritten, _ = _with_mirror(document, mirror)
            plan[relative] = _canonical(rewritten)
    return plan


def alpine_apk_mirror_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE_ID,
            "Pinned Alpine APKs list the stuff artifact mirror ahead of the Alpine CDN",
            TagPredicate(),
            alpine_apk_mirror_findings,
            alpine_apk_mirror_plan,
            "build(deps): fetch pinned Alpine APKs from the stuff mirror first",
            _LOCK_PATHSPECS,
        ),
    )
