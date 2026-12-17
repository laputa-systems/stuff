from __future__ import annotations

import re
from pathlib import Path

from repomod.rules.binary_release import (
    _CHECKSUMS_FILE,
    _DEFAULT_BRANCH_GUARD,
    _DEFAULT_BRANCH_REF,
    _VERIFY_TAG,
    _job_ranges,
    _release_notes_edits,
    _workflow_without_comments,
    build_release_assets,
)
from repomod.rules.native_bridge import native_rule
from repomod.rules.release_notes import RELEASE_NOTES_FLAG, RELEASE_NOTES_STEP_NAME
from repomod.rules.workflow_settings import _flow_events
from repomod.rules.workflows import read_workflow_sources
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation

_ON = re.compile(r"""^(['"]?)on\1\s*:[ \t]*(.*)$""")
_EVENT_KEY = re.compile(r"""^( +)['"]?([A-Za-z0-9_-]+)['"]?\s*:""")
_RELEASE_WORKFLOW = ".github/workflows/release.yml"
_SHA_TAG = re.compile(r"release-\$\{\{\s*github\.sha\s*\}\}")
_CREATE = re.compile(r"\bgh\s+release\s+create\b")
_TARGET_FLAG = re.compile(r"--target\s+[\"']?(?:\$\{?GITHUB_SHA\}?|\$\{\{\s*github\.sha\s*\}\})[\"']?(?=\s|$)")
_CHECK = re.compile(r"\bsha256sum\s+(?:[^\n|;&]*\s)?(?:-c|--check)\b")
_PRERELEASE = re.compile(r"(?<!\S)--prerelease\b")
_BUILD_TAGS = frozenset({"build"})


def _significant(line: str) -> bool:
    return bool(line.strip()) and not line.lstrip().startswith("#")


def _trigger_events(lines: list[str]) -> frozenset[str] | None:
    for index, line in enumerate(lines):
        match = _ON.fullmatch(line.rstrip())
        if match is None:
            continue
        rest = str(match.group(2)).split("#", 1)[0].strip()
        if rest:
            flow = _flow_events(rest)
            if flow is not None:
                return frozenset(str(event) for event in flow)
            if rest[0] in "{&*!|>":
                return None
            event: str = rest.strip("'\"")
            return frozenset({event})
        keys: list[tuple[int, str]] = []
        for child in lines[index + 1 :]:
            if _significant(child) and not child.startswith(" "):
                break
            key = _EVENT_KEY.match(child) if _significant(child) else None
            if key is not None:
                keys.append((len(key.group(1)), str(key.group(2))))
        if not keys:
            return None
        top = min(indent for indent, _ in keys)
        return frozenset(name for indent, name in keys if indent == top)
    return None


def _logical_command(lines: list[str], start: int) -> str:
    parts = []
    for line in lines[start:]:
        stripped = line.rstrip()
        parts.append(stripped.removesuffix("\\"))
        if not stripped.endswith("\\"):
            break
    return " ".join(part.strip() for part in parts)


def _create_commands(clean: str) -> list[str]:
    lines = clean.splitlines()
    commands = []
    for index, line in enumerate(lines):
        if _CREATE.search(line) is None:
            continue
        command = _logical_command(lines, index)
        match = _CREATE.search(command)
        commands.append(command if match is None else command[match.start() :])
    return commands


def _release_findings(repository: Repository, path: str, source: str) -> list[Finding]:
    rule = "build-release-standard"
    clean = _workflow_without_comments(source)

    def problem(message: str) -> Finding:
        return violation(repository, rule, path, message)

    findings = []
    if _trigger_events(clean.splitlines()) != frozenset({"workflow_dispatch"}):
        findings.append(problem("build release must trigger only on workflow_dispatch"))
    lines = clean.splitlines()
    preflight = next(
        ("\n".join(lines[start:end]) for name, start, end in _job_ranges(clean) if name == "preflight"),
        None,
    )
    if preflight is None:
        findings.append(problem("build release needs a preflight job that rejects refs other than the default branch"))
    elif not (
        "github.ref" in preflight
        and _DEFAULT_BRANCH_GUARD.search(preflight) is not None
        and _DEFAULT_BRANCH_REF.search(preflight) is not None
    ):
        findings.append(problem("preflight job must compare github.ref with refs/heads/ plus the default branch"))
    if _SHA_TAG.search(clean) is None:
        findings.append(problem("build release must publish under the release-${{ github.sha }} tag"))
    if _release_notes_edits(source) != []:
        findings.append(
            problem(
                f"build release must run the shared '{RELEASE_NOTES_STEP_NAME}' step before gh release create "
                f"and pass {RELEASE_NOTES_FLAG}"
            )
        )
    commands = _create_commands(clean)
    if not commands:
        findings.append(problem("build release must publish with gh release create"))
    required = (
        (_PRERELEASE, "--prerelease"),
        (_VERIFY_TAG, "--verify-tag"),
        (_TARGET_FLAG, '--target "$GITHUB_SHA"'),
    )
    for command in commands:
        for pattern, flag in required:
            if pattern.search(command) is None:
                findings.append(problem(f"gh release create must pass {flag}"))
        if RELEASE_NOTES_FLAG not in command:
            findings.append(problem(f"gh release create must pass {RELEASE_NOTES_FLAG}"))
    if _CHECKSUMS_FILE.search(clean) is None:
        findings.append(problem("build release must publish a SHA256SUMS file"))
    if _CHECK.search(clean) is None:
        findings.append(problem("build release must check SHA256SUMS with sha256sum -c before publishing"))
    archives, manifests = build_release_assets(clean)
    if not archives:
        findings.append(problem("build release must publish .tar.xz archives"))
    if not manifests:
        findings.append(problem("build release must publish .manifest.json manifests"))
    return findings


def _release_standard_findings(root: Path, repository: Repository) -> list[Finding]:
    rule = "build-release-standard"
    if repository.private:
        return []
    sources, problems = read_workflow_sources(root, repository)
    findings = [operational(repository, rule, path, message) for path, message in problems]
    release = next((source for path, source in sources if path == _RELEASE_WORKFLOW), None)
    if release is None:
        if not any(path == _RELEASE_WORKFLOW for path, _ in problems):
            findings.append(
                violation(repository, rule, _RELEASE_WORKFLOW, f"build repositories require {_RELEASE_WORKFLOW}")
            )
        return findings
    findings.extend(_release_findings(repository, _RELEASE_WORKFLOW, release))
    return findings


def build_repo_rules() -> tuple[Rule, ...]:
    return (
        native_rule(
            "build-make-targets",
            "Require build, verify, lint, and clean targets in build repositories",
            TagPredicate(all_of=_BUILD_TAGS),
        ),
        native_rule(
            "build-locks",
            "Check the pinned-input lock files of build repositories",
            TagPredicate(all_of=_BUILD_TAGS),
        ),
        Rule(
            "build-release-standard",
            "Check the standard release workflow of build repositories",
            TagPredicate(all_of=_BUILD_TAGS),
            _release_standard_findings,
            None,
            None,
            (),
        ),
    )
