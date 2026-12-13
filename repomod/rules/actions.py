from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tomllib
import uuid
from collections import defaultdict
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from enum import StrEnum
from pathlib import Path

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError
from ruamel.yaml.nodes import MappingNode, ScalarNode, SequenceNode

from repomod import fs_index, paths
from repomod.catalog import atomic_write, write_if_changed
from repomod.git import GitError, run_git
from repomod.github import action_tags_many, resolve_tags_many
from repomod.rules.workflows import workflow_files
from repomod.run_cache import cached
from repomod.types import Finding, Repository, Rule, TagPredicate, operational, violation
from repomod.workflow_policy import FORK_CI_WORKFLOW_NAMES

_WORKFLOWS = Path(".github/workflows")
_LOCAL_ACTIONS = Path(".github/actions")
_LOCK = _WORKFLOWS / "actions.lock"
ACTION_LOCK_PATH = _LOCK.as_posix()
_RULE = "gha-syntax"
_REMOTE_USE = re.compile(r"(?P<name>[\w.-]+/[\w.-]+(?:/[^@\s]+)?)@(?P<ref>[^@\s]+)\Z", re.ASCII)
_VERSION_COMMENT = re.compile(r"[ \t]+#[ \t]*v[0-9][\w.+-]*(?=[ \t\r\n]|$)[ \t]*")
_RUST_CHANNEL_REFS = frozenset({"stable", "beta", "nightly"})
_SHA = re.compile(r"[0-9a-f]{40}\Z", re.IGNORECASE)
_VERSION = re.compile(r"v([0-9]+)(?:\.([0-9]+))?(?:\.([0-9]+))?\Z")
_VERSION_CHANNEL = re.compile(r"v([0-9]+)\Z")
_FULL_RELEASE_TAG = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+\Z")


class LockPolicy(StrEnum):
    RELEASE_TAG = "release-tag"
    INLINE_SHA = "inline-sha"


@dataclass(frozen=True, slots=True)
class Pin:
    channel: str
    version: str
    sha: str

    @property
    def lock_policy(self) -> LockPolicy:
        if self.version != self.channel and _FULL_RELEASE_TAG.fullmatch(self.version):
            return LockPolicy.RELEASE_TAG
        return LockPolicy.INLINE_SHA

    def action_ref(self, name: str, *, lockable: bool) -> str:
        ref = self.version if lockable and self.lock_policy is LockPolicy.RELEASE_TAG else self.sha
        return f"{name}@{ref}"


def actions_file() -> Path:
    return paths.POLICY / "actions.toml"


def load_pins(path: Path | None = None) -> dict[str, Pin]:
    target = actions_file() if path is None else path
    return cached(("actions-pins", target), lambda: _read_pins(target))


def _read_pins(target: Path) -> dict[str, Pin]:
    try:
        parsed = tomllib.loads(target.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError) as error:
        raise ValueError(f"cannot read approved action pins at {target}: {error}") from error
    raw = parsed.get("actions")
    if not isinstance(raw, dict):
        raise ValueError("actions.toml must contain an [actions] table")
    pins: dict[str, Pin] = {}
    for action, details in raw.items():
        if not isinstance(action, str) or not isinstance(details, dict):
            raise ValueError("actions.toml contains an invalid action entry")
        channel = details.get("channel")
        version = details.get("version")
        sha = details.get("sha")
        channel_match = _VERSION_CHANNEL.fullmatch(channel) if isinstance(channel, str) else None
        version_match = _VERSION.fullmatch(version) if isinstance(version, str) else None
        if (
            not isinstance(channel, str)
            or not isinstance(version, str)
            or not isinstance(sha, str)
            or not _SHA.fullmatch(sha)
            or channel_match is None
            or version_match is None
            or channel_match.group(1) != version_match.group(1)
        ):
            raise ValueError(f"invalid approved pin for {action}")
        pins[action.casefold()] = Pin(channel, version, sha.lower())
    return pins


def refresh_pins(path: Path | None = None) -> bool:
    target = actions_file() if path is None else path
    pins = load_pins(target)
    versions = action_tags_many(tuple(sorted(pins)), "v")
    selected_versions: dict[str, str] = {}
    channels: dict[str, str] = {}
    for action, pin in sorted(pins.items()):
        channel = pin.channel
        candidates: list[tuple[tuple[int, int, int], str]] = []
        for tag in versions.get(action, ()):
            match = _VERSION.fullmatch(tag)
            if match is None:
                continue
            major, minor, patch = match.groups()
            parts = (int(major), int(minor or 0), int(patch or 0))
            candidates.append((parts, tag))
        if not candidates:
            raise ValueError(f"GitHub did not report a stable version for {action} in {channel}")
        selected_version, version = max(candidates)
        current_match = _VERSION.fullmatch(pin.version)
        if current_match is None:
            raise ValueError(f"invalid current approved version for {action}: {pin.version}")
        current_version = tuple(
            int(part or 0) for part in current_match.groups()
        )
        if selected_version < current_version:
            raise ValueError(
                f"GitHub reported only older versions for {action}; refusing to replace "
                f"{pin.version} with {version}"
            )
        channel = version.split(".", 1)[0]
        selected_versions[action] = version
        channels[action] = channel
    resolved = resolve_tags_many(selected_versions)
    updated = {
        action: Pin(channels[action], version, resolved[action])
        for action, version in selected_versions.items()
    }
    serialized = _render_pins(updated)
    return write_if_changed(target, serialized)


def _render_pins(pins: dict[str, Pin]) -> str:
    lines: list[str] = []
    for action, pin in sorted(pins.items()):
        lines.extend(
            [
                f'[actions."{action}"]',
                f'channel = "{pin.channel}"',
                f'version = "{pin.version}"',
                f'sha = "{pin.sha}"',
                "",
            ]
        )
    return "\n".join(lines)


def _workflow_path(path: Path) -> bool:
    return path.parent == _WORKFLOWS and path.suffix.casefold() in {".yml", ".yaml"}


class LintProfile(StrEnum):
    DEFAULT = "default"
    CORRECTNESS = "correctness"


def _validate_workflows(
    root: Path, repository: Repository, changed: tuple[str, ...]
) -> list[str]:
    files = [
        root / relative
        for relative in changed
        if _workflow_path(Path(relative)) or Path(relative).name.casefold() in {"action.yml", "action.yaml"}
    ]
    if _LOCK.as_posix() in changed:
        candidates, problems = _action_tool_files(root, repository)
        if problems:
            return [f"{path}: {message}" for path, message in problems]
        files = sorted(set(files) | {path for path in candidates if _workflow_path(path.relative_to(root))})
    return [
        f"{finding.file}:{finding.line or 1}: {finding.message}"
        for finding in _workflow_lint_findings(root, repository, files, profile=LintProfile.CORRECTNESS)
        if finding.severity == "error"
    ]


def _action_tool_files(
    root: Path, repository: Repository
) -> tuple[list[Path], list[tuple[str, str]]]:
    workflows, problems = workflow_files(root, repository)
    files = set(workflows)
    if "fork" in repository.tags:
        ci_files = [path for path in files if path.stem.casefold() in FORK_CI_WORKFLOW_NAMES]
        files = set(ci_files)
    else:
        files.update(_composite_action_files(root))
    lock = root / _LOCK
    if lock.is_symlink():
        problems.append((_LOCK.as_posix(), "GitHub Actions lockfile symlinks are not followed"))
    return sorted(files, key=lambda path: path.relative_to(root).as_posix().casefold()), problems


def _composite_action_files(root: Path) -> Iterator[Path]:
    skipped_directories = {
        ".cache",
        ".git",
        ".repomod",
        ".tox",
        ".venv",
        ".work",
        "__pycache__",
        "build",
        "dist",
        "node_modules",
        "target",
        "testdata",
        "vendor",
    }
    for directory, names, filenames in fs_index.walk(root):
        current = Path(directory)
        names[:] = [
            name
            for name in names
            if name not in skipped_directories and not (current / name).is_symlink()
        ]
        for filename in filenames:
            if filename.casefold() in {"action.yml", "action.yaml"}:
                path = current / filename
                if not path.is_symlink() and path.is_file():
                    yield path


def _workflow_lint_findings(
    root: Path, repository: Repository, files: list[Path], *, profile: LintProfile = LintProfile.DEFAULT
) -> list[Finding]:
    if not files:
        return []
    executable = shutil.which("workflow-lint")
    if executable is None:
        return [operational(repository, _RULE, str(_WORKFLOWS), "workflow-lint is required on PATH")]
    try:
        result = subprocess.run(
            [
                executable, f"--profile={profile}", "--format=json", "--",
                *(path.relative_to(root).as_posix() for path in files),
            ],
            cwd=root,
            capture_output=True,
            text=True,
            timeout=120,
            check=False,
        )
        if result.returncode not in {0, 1}:
            raise ValueError(result.stderr.strip() or f"workflow-lint exited {result.returncode}")
        return _decode_lint_findings(repository, files, root, result.stdout, result.returncode)
    except subprocess.TimeoutExpired:
        message = "workflow-lint timed out while checking GitHub Actions files"
    except (OSError, ValueError) as error:
        message = f"workflow-lint could not check GitHub Actions files: {error}"
    return [operational(repository, _RULE, str(_WORKFLOWS), message)]


def _decode_lint_findings(
    repository: Repository, files: list[Path], root: Path, output: str, status: int
) -> list[Finding]:
    parsed = json.loads(output)
    if not isinstance(parsed, list) or bool(parsed) != (status == 1):
        raise ValueError("invalid workflow-lint finding list")
    targets = {path.relative_to(root).as_posix() for path in files}
    findings = []
    for item in parsed:
        match item:
            case {
                "filepath": str(relative), "id": str(code), "message": str(message),
                "line": int(line), "column": int(column), "severity": str(severity),
                "fixable": bool(),
            } if relative in targets and severity in ("error", "warning", "info"):
                findings.append(
                    violation(
                        repository, _RULE, relative, f"workflow-lint {code}: {message}",
                        line=line, column=column, code=code, severity=severity,
                    )
                )
            case _:
                raise ValueError("invalid workflow-lint finding record")
    return findings


class ApprovalFinding(StrEnum):
    UNKNOWN_ACTION = "unknown-action"
    MISSING_LOCK_PIN = "missing-lock-pin"
    MISMATCHED_PIN = "mismatched-pin"
    UNMIGRATED_LOCAL_ACTION = "unmigrated-local-action"


@dataclass(frozen=True, slots=True)
class ActionRef:
    name: str
    ref: str
    lockable: bool

    @property
    def action(self) -> str:
        return "/".join(self.name.split("/")[:2]).lower()

    @property
    def spec(self) -> str:
        return f"{self.name}@{self.ref}"

    @property
    def lock_key(self) -> str:
        return f"{self.action}@{self.ref}"

    def pinned(self, pin: Pin) -> str:
        return pin.action_ref(self.name, lockable=self.lockable)


def workflow_action(name: str, pin: Pin) -> str:
    return pin.action_ref(name, lockable=True)


def parse_action_ref(value: object, *, lockable: bool) -> ActionRef | None:
    if isinstance(value, str) and "${{" not in value and not value.startswith(("./", "$/", "docker://")):
        match = _REMOTE_USE.fullmatch(value)
        if match is not None:
            return ActionRef(match[1], match[2], lockable)
    return None


@dataclass(frozen=True, slots=True)
class UsesScalar:
    mapping: MappingNode
    key: ScalarNode
    node: ScalarNode

    @property
    def rewritable(self) -> bool:
        return bool(
            self.node.anchor is None
            and not self.mapping.flow_style
            and self.node.style in (None, "'", '"')
            and self.key.end_mark.index < self.node.start_mark.index
            and self.node.start_mark.line == self.node.end_mark.line
        )

    @property
    def local_directory(self) -> Path | None:
        value = self.node.value
        if value.startswith(("./", "$/")) and "${{" not in value:
            path = value[2:]
            if not any(part in {"", ".", ".."} for part in path.split("/")):
                return Path(path)
        return None


@dataclass(frozen=True, slots=True)
class ActionUse(UsesScalar):
    reference: ActionRef

    @property
    def needs_toolchain_input(self) -> bool:
        return (
            self.reference.name.lower() == "dtolnay/rust-toolchain"
            and self.reference.ref in _RUST_CHANNEL_REFS
        )


def _fields(node: object, name: str) -> Iterator[object]:
    if isinstance(node, MappingNode):
        for key, value in node.value:
            if isinstance(key, ScalarNode) and key.value == name:
                yield value


def _step_maps(node: object) -> Iterator[object]:
    for steps in _fields(node, "steps"):
        if isinstance(steps, SequenceNode):
            yield from steps.value


def _invocations(document: object, workflow: bool) -> Iterator[tuple[object, bool]]:
    if workflow:
        for jobs in _fields(document, "jobs"):
            if isinstance(jobs, MappingNode):
                for _, job in jobs.value:
                    yield job, False
                    for step in _step_maps(job):
                        yield step, True
    else:
        for runs in _fields(document, "runs"):
            for step in _step_maps(runs):
                yield step, False


def _uses_scalars(source: str, workflow: bool) -> Iterator[tuple[UsesScalar, bool]]:
    for document in YAML().compose_all(source):
        for mapping, lockable in _invocations(document, workflow):
            if not isinstance(mapping, MappingNode):
                continue
            for key, node in mapping.value:
                if not (isinstance(key, ScalarNode) and key.value == "uses" and isinstance(node, ScalarNode)):
                    continue
                yield UsesScalar(mapping, key, node), lockable


def action_uses(source: str, workflow: bool) -> Iterator[ActionUse]:
    for use, lockable in _uses_scalars(source, workflow):
        reference = parse_action_ref(use.node.value, lockable=lockable)
        if reference is not None:
            yield ActionUse(use.mapping, use.key, use.node, reference)


@dataclass(frozen=True, slots=True)
class LocalActions:
    uses: dict[Path, list[UsesScalar]]
    metadata: dict[Path, Path]
    callers: dict[Path, set[Path]]
    remote_dependencies: set[Path]

    @classmethod
    def read(cls, sources: dict[Path, str]) -> LocalActions:
        metadata: dict[Path, Path] = {}
        for path in sources:
            if not _workflow_path(path) and (path.parent not in metadata or path.name == "action.yml"):
                metadata[path.parent] = path
        action_files = set(metadata.values())
        uses: dict[Path, list[UsesScalar]] = defaultdict(list)
        callers: dict[Path, set[Path]] = defaultdict(set)
        remote_dependencies: set[Path] = set()
        for path, source in sources.items():
            for use, lockable in _uses_scalars(source, _workflow_path(path)):
                directory = use.local_directory
                if directory is not None:
                    uses[path].append(use)
                    if (target := metadata.get(directory)) is not None:
                        callers[target].add(path)
                elif path in action_files and parse_action_ref(use.node.value, lockable=lockable) is not None:
                    remote_dependencies.add(path)
        return cls(uses, metadata, callers, remote_dependencies)

    def affected_files(self, changed: set[Path]) -> set[Path]:
        affected = set(changed)
        pending = list(changed)
        while pending:
            for caller in self.callers.get(pending.pop(), ()):
                if caller not in affected:
                    affected.add(caller)
                    pending.append(caller)
        return affected

    def migrations(self) -> Iterator[tuple[Path, UsesScalar]]:
        lockable_actions = self.affected_files(self.remote_dependencies)
        for path, uses in self.uses.items():
            for use in uses:
                directory = use.local_directory
                if (
                    directory is not None
                    and self.metadata.get(directory) in lockable_actions
                    and use.node.value.startswith("./")
                ):
                    yield path, use


def _can_migrate_local_use(path: Path, use: UsesScalar) -> bool:
    return use.rewritable and (_workflow_path(path) or path.is_relative_to(_LOCAL_ACTIONS))


def _rewrite_local_uses(source: str, uses: list[UsesScalar]) -> str:
    edits = {}
    for use in uses:
        start, end = use.node.start_mark.index, use.node.end_mark.index
        quote = use.node.style or ""
        raw = source[start:end]
        if raw.startswith(f"{quote}./"):
            replacement = f"{quote}$/{raw[len(quote) + 2:]}"
        else:
            replacement = json.dumps(f"$/{use.node.value[2:]}", ensure_ascii=False)
        edits[start] = end, replacement
    for start, (end, replacement) in sorted(edits.items(), reverse=True):
        source = source[:start] + replacement + source[end:]
    return source


@dataclass(frozen=True, slots=True)
class ActionLock:
    commits: dict[str, str]
    workflows: dict[str, frozenset[str]]

    @property
    def direct_keys(self) -> frozenset[str]:
        return frozenset(key for keys in self.workflows.values() for key in keys)


def _read_action_lock(root: Path) -> ActionLock:
    path = root / _LOCK
    try:
        if any((root / part).is_symlink() for part in (Path(".github"), _WORKFLOWS, _LOCK)):
            raise ValueError("lockfile path contains a symlink")
        if path.exists() and not path.is_file():
            raise ValueError("expected a regular lockfile")
        try:
            source = path.read_text(encoding="utf-8")
        except FileNotFoundError:
            return ActionLock({}, {})
        document = YAML(typ="safe").load(source)
        if not isinstance(document, dict) or document.get("version") != "v0.0.3":
            raise ValueError("expected a v0.0.3 lockfile")
        dependencies = document.get("dependencies", {})
        workflows = document.get("workflows", {})
        if not isinstance(dependencies, dict) or not isinstance(workflows, dict):
            raise ValueError("expected dependencies and workflows mappings")
        commits = {}
        for key, entry in dependencies.items():
            commit = entry.get("commit") if isinstance(entry, dict) else None
            if (
                not isinstance(key, str)
                or not isinstance(commit, str)
                or not commit.startswith("sha1-")
                or not _SHA.fullmatch(commit[5:])
            ):
                raise ValueError(f"invalid dependency commit for {key!r}")
            commits[key] = commit[5:].lower()
        coverage: dict[str, frozenset[str]] = {}
        for workflow, keys in workflows.items():
            if not isinstance(workflow, str) or not isinstance(keys, list):
                raise ValueError(f"invalid dependency list for {workflow!r}")
            valid_keys: set[str] = set()
            for key in keys:
                if not isinstance(key, str) or key not in commits:
                    raise ValueError(f"invalid dependency in {workflow!r}: {key!r}")
                valid_keys.add(key)
            coverage[workflow] = frozenset(valid_keys)
        return ActionLock(commits, coverage)
    except (OSError, ValueError, YAMLError) as error:
        raise ValueError(f"cannot read {_LOCK}: {error}") from error


def _approval_issue(
    use: ActionRef, pin: Pin | None, lock: ActionLock, relative: str
) -> tuple[ApprovalFinding, str] | None:
    if pin is None:
        return ApprovalFinding.UNKNOWN_ACTION, f"no approved pin for {use.action}"
    if _SHA.fullmatch(use.ref):
        commit = use.ref.lower()
    elif not use.lockable or pin.lock_policy is LockPolicy.INLINE_SHA:
        return ApprovalFinding.MISSING_LOCK_PIN, f"{use.spec} requires an inline SHA"
    elif use.lock_key not in lock.workflows.get(relative, ()):
        return ApprovalFinding.MISSING_LOCK_PIN, f"{use.spec} has no lock pin for this workflow"
    else:
        commit = lock.commits[use.lock_key]
    if commit != pin.sha:
        return (
            ApprovalFinding.MISMATCHED_PIN,
            f"{use.spec} resolves to {commit}, expected approved SHA {pin.sha}",
        )
    return None


@dataclass(frozen=True, slots=True)
class ActionPins:
    pins: dict[str, Pin]
    lock: ActionLock

    @classmethod
    def read(cls, root: Path) -> ActionPins:
        return cls(load_pins(), _read_action_lock(root))

    def issue(self, use: ActionRef, path: str) -> tuple[ApprovalFinding, str] | None:
        return _approval_issue(use, self.pins.get(use.action), self.lock, path)

    def approves_step(self, value: object, name: str, path: str) -> bool:
        use = parse_action_ref(value, lockable=True)
        return use is not None and use.name.lower() == name and self.issue(use, path) is None


def _approval_findings(
    root: Path, repository: Repository, files: list[Path]
) -> list[Finding]:
    try:
        pins = ActionPins.read(root)
    except ValueError as error:
        return [operational(repository, _RULE, None, str(error))]
    findings = []
    sources = {}
    for path in files:
        relative = path.relative_to(root)
        try:
            source = path.read_text(encoding="utf-8")
            uses = list(action_uses(source, _workflow_path(relative)))
        except YAMLError:
            continue
        except (OSError, UnicodeError) as error:
            findings.append(operational(repository, _RULE, str(relative), str(error)))
            continue
        sources[relative] = source
        for use in uses:
            issue = pins.issue(use.reference, relative.as_posix())
            if issue is not None:
                kind, message = issue
                findings.append(
                    violation(
                        repository, _RULE, relative.as_posix(), message,
                        code=kind.value, line=use.node.start_mark.line + 1,
                        column=use.node.start_mark.column + 1,
                        fixable=kind != ApprovalFinding.UNKNOWN_ACTION and use.rewritable,
                    )
                )
    if (root / _LOCK).is_file():
        for path, use in LocalActions.read(sources).migrations():
            value = use.node.value
            findings.append(
                violation(
                    repository, _RULE, path.as_posix(),
                    f"{value} uses remote actions. Migrate to $/{value[2:]} for lockfile coverage.",
                    code=ApprovalFinding.UNMIGRATED_LOCAL_ACTION.value,
                    line=use.node.start_mark.line + 1, column=use.node.start_mark.column + 1,
                    fixable=_can_migrate_local_use(path, use),
                )
            )
    return findings


def rewrite_action_uses(
    source: str, workflow: bool, pins: dict[str, Pin], *, names: frozenset[str] | None = None
) -> tuple[str, bool]:
    edits: dict[int, tuple[int, str]] = {}
    lock_needed = False
    for use in action_uses(source, workflow):
        reference = use.reference
        if names is not None and reference.name.lower() not in names:
            continue
        pin = pins.get(reference.action)
        if pin is None or not use.rewritable:
            continue
        use_lock = reference.lockable and pin.lock_policy is LockPolicy.RELEASE_TAG
        lock_needed |= use_lock
        pinned = reference.pinned(pin)
        if pinned == reference.spec:
            continue
        if use.needs_toolchain_input:
            insertion = _toolchain_input_insertion(source, use)
            if insertion is not None:
                index, text = insertion
                edits[index] = index, text
        start = use.node.start_mark.index
        end = use.node.end_mark.index
        quote = use.node.style or ""
        replacement = f"{quote}{pinned}{quote}"
        if use_lock and _SHA.fullmatch(reference.ref):
            version_comment = _VERSION_COMMENT.match(source, end)
            if version_comment is not None:
                end = version_comment.end()
                remainder = source[end:end + 1]
                if remainder == "#":
                    replacement += "  "
                elif remainder not in ("", "\r", "\n"):
                    replacement += "  # "
        edits[start] = end, replacement
    for start, (end, replacement) in sorted(edits.items(), reverse=True):
        source = source[:start] + replacement + source[end:]
    return source, lock_needed


def _toolchain_input_insertion(source: str, use: ActionUse) -> tuple[int, str] | None:
    newline = "\r\n" if "\r\n" in source else "\n"
    ref = use.reference.ref
    for inputs in _fields(use.mapping, "with"):
        if any(_fields(inputs, "toolchain")):
            return None
        if isinstance(inputs, MappingNode) and inputs.flow_style and inputs.anchor is None:
            opening = source.index("{", inputs.start_mark.index, inputs.end_mark.index)
            separator = ", " if inputs.value else ""
            return opening + 1, f"toolchain: {ref}{separator}"
        if isinstance(inputs, MappingNode) and inputs.value and inputs.anchor is None:
            key, _ = inputs.value[0]
            column = key.start_mark.column
            return int(key.start_mark.index), f"toolchain: {ref}{newline}{' ' * column}"
        raise GitError("set an explicit dtolnay/rust-toolchain toolchain input before updating its pin")

    column = use.key.start_mark.column
    end = source.find("\n", use.node.end_mark.index)
    index = len(source) if end == -1 else end + 1
    prefix = newline if end == -1 else ""
    return index, f"{prefix}{' ' * column}with:{newline}{' ' * (column + 2)}toolchain: {ref}{newline}"


def _generate_action_lock(
    root: Path, workflows: list[str], pins: dict[str, Pin], *, migrate_local_actions: bool = False
) -> ActionLock:
    gh = shutil.which("gh")
    if gh is None:
        raise GitError("gh with actions-lock support is required to fix GitHub Actions workflows")
    previous = _read_action_lock(root)
    local_actions = "--migrate-local-actions" if migrate_local_actions else "--ignore-local-actions"
    options = ["--no-narrow", "--no-interactive", local_actions]
    if any(
        (pin := pins.get(key.partition("@")[0].lower())) is not None and previous.commits[key] != pin.sha
        for key in previous.direct_keys
    ):
        options.append("--accept-moved")
    try:
        auth = subprocess.run(
            [gh, "auth", "token"], cwd=root, capture_output=True, text=True,
            timeout=30, check=False,
        )
        token = auth.stdout.strip()
        if auth.returncode or not token:
            raise GitError("gh auth token failed while preparing to lock GitHub Actions workflows")
        result = subprocess.run(
            [gh, "actions-lock", *options, *workflows],
            cwd=root, env={**os.environ, "GH_TOKEN": token, "GH_ACTIONS_LOCK_REPO_ROOT": str(root)},
            capture_output=True, timeout=120, check=False,
        )
    except subprocess.TimeoutExpired:
        raise GitError("gh timed out while locking GitHub Actions workflows") from None
    if result.returncode:
        raise GitError(f"gh actions-lock failed with exit status {result.returncode}")
    lock = _read_action_lock(root)
    for key in sorted(lock.direct_keys):
        commit = lock.commits[key]
        pin = pins.get(key.partition("@")[0].lower())
        if pin is not None and commit != pin.sha:
            raise GitError(f"{_LOCK}: {key} resolved to {commit}, expected approved SHA {pin.sha}")
        if pin is None and key in previous.commits and commit != previous.commits[key]:
            raise GitError(f"{_LOCK}: {key} changed without a catalog approval")
    if not (root / _LOCK).is_file():
        raise GitError(f"gh actions-lock did not produce {_LOCK}")
    for relative, keys in previous.workflows.items():
        if relative not in workflows and lock.workflows.get(relative) != keys:
            raise GitError(f"gh actions-lock changed lock coverage for {relative}")
    return lock


def _changed_tool_paths(root: Path, allowed: set[str]) -> dict[str, str]:
    output = run_git(
        ["status", "--porcelain=v1", "--untracked-files=all", "-z"], cwd=root
    ).stdout
    changed: set[str] = set()
    records = output.split("\0")
    index = 0
    while index < len(records):
        record = records[index]
        index += 1
        if not record:
            continue
        if len(record) < 4:
            raise GitError("Git returned malformed status for the GitHub Actions fixer")
        state = record[:2]
        relative = record[3:]
        if "D" in state or "R" in state or "C" in state:
            raise GitError(f"GitHub Actions fixer removed or renamed {relative}")
        if relative not in allowed:
            raise GitError(f"GitHub Actions fixer changed an undeclared file: {relative}")
        changed.add(relative)
    plan = {}
    for relative in sorted(changed, key=str.casefold):
        path = root / relative
        if path.is_symlink() or not path.is_file():
            raise GitError(f"GitHub Actions fixer changed a non-regular file: {relative}")
        try:
            plan[relative] = path.read_bytes().decode("utf-8")
        except (OSError, UnicodeError) as error:
            raise GitError(f"cannot read GitHub Actions fixer output {relative}: {error}") from error
    return plan


def _scratch_action_plan(
    root: Path, allowed: set[str], prepare: Callable[[Path], None]
) -> dict[str, str]:
    scratch_parent = Path(os.environ.get(
        "TMPDIR", str(paths.SCRATCH)
    ))
    scratch_parent.mkdir(parents=True, exist_ok=True)
    scratch = scratch_parent / f"gha-{uuid.uuid4().hex}"
    if scratch.exists() or scratch.is_symlink():
        raise GitError(f"GitHub Actions scratch worktree already exists: {scratch}")
    added = False
    failure: BaseException | None = None
    plan: dict[str, str] = {}
    try:
        run_git(["worktree", "add", "--detach", str(scratch), "HEAD"], cwd=root)
        added = True
        prepare(scratch)
        plan = _changed_tool_paths(scratch, allowed)
    except BaseException as error:
        failure = error
    cleanup_error = None
    if added or scratch.exists():
        try:
            result = run_git(
                ["worktree", "remove", "--force", str(scratch)], cwd=root, check=False
            )
            if result.returncode:
                cleanup_error = GitError(
                    result.stderr.strip() or "could not remove GitHub Actions scratch worktree"
                )
        except BaseException as error:
            cleanup_error = error
    if failure is not None:
        if cleanup_error is not None:
            raise GitError(f"{failure}; scratch cleanup failed: {cleanup_error}") from failure
        raise failure
    if cleanup_error is not None:
        raise GitError(f"scratch cleanup failed: {cleanup_error}")
    return plan


def lock_workflow_plan(root: Path, plan: dict[str, str]) -> dict[str, str]:
    workflows = sorted(relative for relative in plan if _workflow_path(Path(relative)))
    if not workflows:
        return plan
    pins = load_pins()

    def prepare(scratch: Path) -> None:
        _read_action_lock(scratch)
        for relative in workflows:
            atomic_write(scratch / relative, plan[relative])
        approved = ActionPins(pins, _generate_action_lock(scratch, workflows, pins))
        for relative in workflows:
            if (scratch / relative).read_bytes().decode("utf-8") != plan[relative]:
                raise GitError(f"gh actions-lock unexpectedly rewrote {relative}")
            for use in action_uses(plan[relative], workflow=True):
                reference = use.reference
                pin = pins.get(reference.action)
                if (
                    reference.lockable and pin is not None and reference.ref == pin.version
                    and (issue := approved.issue(reference, relative)) is not None
                ):
                    raise GitError(f"{relative}: {issue[1]}")

    locked = _scratch_action_plan(root, {*workflows, ACTION_LOCK_PATH}, prepare)
    return {**plan, **locked}


def _general_actions_fix(root: Path, repository: Repository) -> dict[str, str]:
    files, problems = _action_tool_files(root, repository)
    if problems:
        raise GitError("; ".join(f"{path}: {message}" for path, message in problems))
    if not files:
        return {}
    pins = load_pins()
    targets = {path.relative_to(root).as_posix() for path in files}

    def prepare(scratch: Path) -> None:
        previous = _read_action_lock(scratch)
        workflows: set[Path] = set()
        changed_actions: set[Path] = set()
        sources: dict[Path, str] = {}
        for relative in sorted(targets):
            relative_path = Path(relative)
            workflow = _workflow_path(relative_path)
            path = scratch / relative
            source = path.read_bytes().decode("utf-8")
            try:
                rewritten, lock_needed = rewrite_action_uses(source, workflow, pins)
            except YAMLError as error:
                raise GitError(f"cannot rewrite {relative}: {error}") from error
            if rewritten != source:
                atomic_write(path, rewritten)
                if not workflow:
                    changed_actions.add(relative_path)
            if lock_needed or (rewritten != source and relative in previous.workflows):
                workflows.add(relative_path)
            sources[relative_path] = rewritten
        if workflows or (scratch / _LOCK).is_file():
            local = LocalActions.read(sources)
            workflows.update(
                path for path, use in local.migrations() if _workflow_path(path) and use.rewritable
            )
            for path, uses in local.uses.items():
                if not path.is_relative_to(_LOCAL_ACTIONS):
                    continue
                nested = [
                    use for use in uses if use.node.value.startswith("./") and use.rewritable
                ]
                if nested:
                    atomic_write(scratch / path, _rewrite_local_uses(sources[path], nested))
                    changed_actions.add(path)
            affected = local.affected_files(changed_actions)
            if not (scratch / _LOCK).is_file():
                affected.update(local.affected_files(local.remote_dependencies))
            workflows.update(path for path in affected if _workflow_path(path))
        if workflows:
            _generate_action_lock(
                scratch, sorted(path.as_posix() for path in workflows), pins, migrate_local_actions=True,
            )
        remaining = [
            finding for finding in _approval_findings(scratch, repository, [scratch / path for path in targets])
            if finding.fixable or finding.kind == "operational"
        ]
        if remaining:
            raise GitError("; ".join(f"{finding.file}: {finding.message}" for finding in remaining))

    return _scratch_action_plan(root, {*targets, ACTION_LOCK_PATH}, prepare)


def _syntax_findings(root: Path, repository: Repository) -> list[Finding]:
    files, problems = _action_tool_files(root, repository)
    findings = [
        operational(repository, "gha-syntax", path, message) for path, message in problems
    ]
    if not files or any(path == _LOCK.as_posix() for path, _ in problems):
        return findings
    findings.extend(_workflow_lint_findings(root, repository, files))
    findings.extend(_approval_findings(root, repository, files))
    return findings


def action_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            "gha-syntax",
            "Check GitHub Actions syntax and repair unapproved action pins",
            TagPredicate(),
            _syntax_findings,
            _general_actions_fix,
            "chore(repomod): fix github actions",
            (
                ".github/workflows/*.yml",
                ".github/workflows/*.yaml",
                ".github/workflows/actions.lock",
                "**/action.yml",
                "**/action.yaml",
                "action.yml",
                "action.yaml",
            ),
            _validate_workflows,
        ),
    )
