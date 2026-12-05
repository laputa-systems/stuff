from __future__ import annotations

import fnmatch
import re
import shlex
import uuid
from collections import Counter
from collections.abc import Mapping
from dataclasses import dataclass, field
from pathlib import Path, PurePosixPath
from typing import Any

from repomod.catalog import Catalog, repository_path
from repomod.git import GitError, head, repository_lock, run_git, status
from repomod.github import (
    FixBranchClosed,
    FixBranchMerged,
    FixBranchOpen,
    FixBranchUnpublished,
    GitHubError,
    fix_branch_review,
)
from repomod.rules import rules as all_policy_rules
from repomod.types import Finding, Repository, Rule

POLICY_SOURCES = (
    "repomod",
    "fleet/policy",
    "fleet/registries.toml",
    "fleet/upgrades.toml",
    "fleet/dependency-roles.toml",
)


def unpublished_policy(root: Path) -> tuple[str, tuple[str, ...]]:
    default = run_git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], cwd=root, check=False)
    if default.returncode or not default.stdout.strip().startswith("origin/"):
        raise GitError(
            f"cannot resolve origin/HEAD in {root}; run git -C {shlex.quote(str(root))} remote set-head origin --auto"
        )
    branch = default.stdout.strip().removeprefix("origin/")
    remote_ref = f"refs/remotes/origin/{branch}"
    run_git(["fetch", "--quiet", "--no-tags", "origin", f"+refs/heads/{branch}:{remote_ref}"], cwd=root)
    changed = run_git(["diff", "--name-only", "-z", remote_ref, "--", *POLICY_SOURCES], cwd=root).stdout
    untracked = run_git(
        ["ls-files", "--others", "--exclude-standard", "-z", "--", *POLICY_SOURCES], cwd=root
    ).stdout
    paths = {path for path in (*changed.split("\0"), *untracked.split("\0")) if path}
    return f"origin/{branch}", tuple(sorted(paths))


@dataclass(slots=True)
class FixOutcome:
    repository: str
    commits: list[tuple[str, str]] = field(default_factory=list)
    branch: str | None = None
    base_head: str | None = None
    branch_head: str | None = None
    canonical_head: str | None = None
    canonical_branch: str | None = None
    failures: list[tuple[str, str]] = field(default_factory=list)
    skipped: str | None = None
    recovery_ref: str | None = None
    recovery_worktree: str | None = None
    cleanup_error: str | None = None
    replaced_head: str | None = None
    retired_branches: list[tuple[str, str]] = field(default_factory=list)


def _allowed(path: str, patterns: tuple[str, ...]) -> bool:
    return any(
        fnmatch.fnmatchcase(path, pattern)
        or (pattern.startswith("**/") and fnmatch.fnmatchcase(path, pattern.removeprefix("**/")))
        for pattern in patterns
    )


def _validate_path(root: Path, relative: str, patterns: tuple[str, ...]) -> Path:
    candidate = PurePosixPath(relative)
    if candidate.is_absolute() or not candidate.parts or ".." in candidate.parts or "\\" in relative:
        raise GitError(f"fixer returned an unsafe path: {relative!r}")
    normalized = candidate.as_posix()
    if normalized != relative or not _allowed(normalized, patterns):
        raise GitError(f"fixer attempted to change a path outside its allowed scope: {relative}")
    current = root
    for part in candidate.parts:
        current = current / part
        if current.is_symlink():
            raise GitError(f"fixer path contains a symlink: {relative}")
    if not current.resolve(strict=False).is_relative_to(root.resolve()):
        raise GitError(f"fixer path escapes its worktree: {relative}")
    return current


def _changed_paths(root: Path) -> tuple[str, ...]:
    output = run_git(
        ["status", "--porcelain=v1", "--untracked-files=all", "-z"], cwd=root
    ).stdout
    paths: list[str] = []
    records = output.split("\0")
    index = 0
    while index < len(records):
        record = records[index]
        index += 1
        if not record:
            continue
        if len(record) < 4:
            raise GitError("Git returned malformed porcelain status")
        paths.append(record[3:])
        if record[0] in {"R", "C"} or record[1] in {"R", "C"}:
            index += 1
    return tuple(sorted(set(paths), key=str.casefold))


def _staged_paths(root: Path) -> tuple[str, ...]:
    output = run_git(["diff", "--cached", "--name-only", "-z"], cwd=root).stdout
    return tuple(sorted({path for path in output.split("\0") if path}, key=str.casefold))


def _reset_failed_fixer(root: Path, start: str) -> None:
    run_git(["reset", "--hard", start], cwd=root)
    run_git(["clean", "-fdx"], cwd=root)


def _write_plan(
    root: Path,
    plan: Mapping[Any, Any],
    patterns: tuple[str, ...],
) -> tuple[str, ...]:
    changed: list[str] = []
    entries = []
    for path, content in plan.items():
        if not isinstance(path, str) or not isinstance(content, str):
            raise GitError("fixer returned a plan with a non-text path or file value")
        entries.append((path, content))
    for relative, content in sorted(entries, key=lambda entry: entry[0].casefold()):
        path = _validate_path(root, relative, patterns)
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("w", encoding="utf-8", newline="") as output:
            output.write(content)
        changed.append(relative)
    return tuple(changed)


def _commit_paths(root: Path, before: str, rule: Rule, paths: tuple[str, ...]) -> str:
    if not paths or rule.commit_message is None:
        raise GitError(f"fixer {rule.id} has no commit message or changed files")
    run_git(["add", "--", *paths], cwd=root)
    staged = _staged_paths(root)
    if not staged or any(path not in paths for path in staged):
        raise GitError(f"fixer {rule.id} staged files outside its planned changes")
    expected_tree = run_git(["write-tree"], cwd=root).stdout.strip()
    result = run_git(["commit", "-m", rule.commit_message], cwd=root, check=False)
    after = head(root)
    if result.returncode != 0:
        _reset_failed_fixer(root, before)
        detail = result.stderr.strip() or result.stdout.strip() or "git commit failed"
        raise GitError(detail)
    parent = run_git(["rev-parse", "HEAD^"], cwd=root, check=False)
    actual_tree = run_git(["rev-parse", "HEAD^{tree}"], cwd=root).stdout.strip()
    if parent.returncode or parent.stdout.strip() != before or actual_tree != expected_tree:
        _reset_failed_fixer(root, before)
        raise GitError(f"commit hook changed the staged commit for fixer {rule.id}")
    changed = run_git(
        ["diff-tree", "--no-commit-id", "--name-only", "-r", "-z", "HEAD"],
        cwd=root,
    ).stdout
    committed_paths = tuple(path for path in changed.split("\0") if path)
    if not committed_paths or any(path not in paths for path in committed_paths):
        _reset_failed_fixer(root, before)
        raise GitError(f"commit hook changed files outside fixer {rule.id}'s planned changes")
    return after


def _policy_findings(
    root: Path,
    repository: Repository,
    extra_rule: Rule,
) -> tuple[Finding, ...]:
    registered = {rule.id: rule for rule in all_policy_rules()}
    registered[extra_rule.id] = extra_rule
    findings = []
    for rule in registered.values():
        if rule.applies_to.matches(repository.tags):
            findings.extend(rule.check(root, repository))
    return tuple(findings)


def _finding_signature(finding: Finding) -> tuple[str, str | None, str, str, str]:
    identity = re.sub(r"^line [0-9]+: ", "", finding.message, count=1)
    return (
        finding.rule,
        finding.file,
        identity,
        finding.severity,
        finding.kind,
    )


_MANUAL_REVIEW = "policy violations need manual review: "


def _manual_violations(findings: tuple[Finding, ...]) -> str | None:
    remaining = [
        finding
        for finding in findings
        if finding.severity == "error" and finding.kind == "violation" and not finding.fixable
    ]
    if not remaining:
        return None
    details = "; ".join(
        f"{finding.file or 'repository'}: {finding.message}"
        for finding in sorted(remaining, key=lambda item: (item.file or "", item.message))
    )
    return _MANUAL_REVIEW + details


def _fix_one_rule(root: Path, repository: Repository, rule: Rule) -> tuple[str | None, str | None]:
    before = head(root)
    try:
        findings = rule.check(root, repository)
        actionable = tuple(finding for finding in findings if finding.fixable)
        if not actionable:
            return None, _manual_violations(tuple(findings))
        if rule.fix is None:
            return None, "rule has fixable findings but no fixer"
        if _changed_paths(root):
            return None, "disposable worktree was not clean before the fixer"
        baseline = Counter(
            _finding_signature(finding)
            for finding in _policy_findings(root, repository, rule)
            if finding.severity == "error" and finding.kind == "violation"
        )
        plan = rule.fix(root, repository)
        if _changed_paths(root):
            raise GitError("fixer modified files directly instead of returning an explicit file plan")
        if not plan:
            return None, "fixer returned no changes for a fixable finding"
        planned = _write_plan(root, plan, rule.allowed_paths)
        changed = _changed_paths(root)
        if not changed:
            after_findings = rule.check(root, repository)
            if not any(finding.fixable for finding in after_findings):
                return None, None
            return None, "fixer produced no repository changes and the finding remains"
        if any(path not in planned for path in changed):
            raise GitError("fixer changed paths outside its explicit file plan")
        if any(not _allowed(path, rule.allowed_paths) for path in changed):
            raise GitError("fixer changed a path outside its declared scope")
        if rule.validate is not None:
            errors = rule.validate(root, repository, changed)
            if errors:
                raise GitError("; ".join(errors))
        remaining = baseline.copy()
        introduced = []
        for finding in _policy_findings(root, repository, rule):
            if finding.severity != "error" or finding.kind != "violation":
                continue
            signature = _finding_signature(finding)
            if remaining[signature]:
                remaining[signature] -= 1
            else:
                introduced.append(finding)
        if introduced:
            details = "; ".join(
                f"{finding.rule}: {finding.file or 'repository'}: {finding.message}"
                for finding in introduced
            )
            raise GitError("fixer introduced policy violations: " + details)
        after_findings = rule.check(root, repository)
        if any(finding.fixable for finding in after_findings):
            raise GitError("fixer postcondition failed; fixable findings remain")
        new_head = _commit_paths(root, before, rule, changed)
        if _changed_paths(root):
            _reset_failed_fixer(root, before)
            raise GitError("commit hook left uncommitted changes in the disposable worktree")
        after_findings = tuple(rule.check(root, repository))
        if any(finding.fixable for finding in after_findings):
            _reset_failed_fixer(root, before)
            raise GitError("commit hook invalidated the fixer postcondition")
        return new_head, _manual_violations(after_findings)
    except (GitError, OSError, UnicodeError, ValueError, RuntimeError, TypeError) as error:
        _reset_failed_fixer(root, before)
        return None, str(error)


def _managed_worktree_root(catalog: Catalog) -> Path:
    path = catalog.root / ".repomod" / "worktrees"
    current = catalog.root
    for part in (".repomod", "worktrees"):
        current = current / part
        if current.is_symlink():
            raise GitError(f"repomod worktree path contains a symlink: {current}")
    path.mkdir(parents=True, exist_ok=True)
    return path


def _prior_worktrees(root: Path, repository: Repository) -> tuple[str, ...]:
    candidate_root = root / ".repomod" / "worktrees" / repository.id.owner / repository.id.name
    current = root
    for part in (".repomod", "worktrees", repository.id.owner, repository.id.name):
        current = current / part
        if current.is_symlink():
            raise GitError(f"repomod worktree path contains a symlink: {current}")
    if not candidate_root.is_dir():
        return ()
    return tuple(
        str(child)
        for child in sorted(candidate_root.iterdir(), key=lambda path: path.name)
        if re.fullmatch(r"[0-9a-f]{32}", child.name)
        and (child.exists() or child.is_symlink())
    )


def _recovery_references(root: Path, repository: Repository) -> tuple[str, ...]:
    owner = repository.id.owner.replace(".", "-")
    name = repository.id.name.replace(".", "-")
    prefix = f"refs/repomod/recovery/{owner}/{name}/"
    result = run_git(["for-each-ref", "--format=%(refname)", prefix], cwd=root)
    return tuple(line for line in result.stdout.splitlines() if line)


def _patches_upstream(root: Path, baseline: str, tip: str) -> bool:
    commits = run_git(["cherry", baseline, tip], cwd=root).stdout.splitlines()
    return bool(commits) and all(line.startswith("- ") for line in commits)


def _pending_fix_branches(root: Path, baseline: str) -> tuple[tuple[str, ...], tuple[str, ...]]:
    result = run_git(
        ["for-each-ref", "--format=%(refname:short)", "refs/heads/repomod/fix/"],
        cwd=root,
    )
    pending = []
    diverged = []
    for branch in result.stdout.splitlines():
        tip = run_git(["rev-parse", "--verify", f"refs/heads/{branch}"], cwd=root).stdout.strip()
        if tip == baseline:
            continue
        ancestor = run_git(
            ["merge-base", "--is-ancestor", baseline, tip], cwd=root, check=False
        )
        if ancestor.returncode == 0:
            pending.append(branch)
        elif ancestor.returncode != 1:
            raise GitError(ancestor.stderr.strip() or f"cannot inspect branch {branch}")
        else:
            integrated = run_git(
                ["merge-base", "--is-ancestor", tip, baseline], cwd=root, check=False
            )
            if integrated.returncode not in {0, 1}:
                raise GitError(integrated.stderr.strip() or f"cannot inspect branch {branch}")
            if integrated.returncode == 1 and not _patches_upstream(root, baseline, tip):
                diverged.append(branch)
    return tuple(pending), tuple(diverged)


def _stale_branch_blocker(
    canonical: Path,
    baseline: str,
    branch: str,
    repository: Repository,
    selected: tuple[Rule, ...],
    checked_out: str | None,
) -> str | None:
    if branch == checked_out:
        return "it is checked out in the canonical checkout"
    tip = run_git(["rev-parse", "--verify", f"refs/heads/{branch}"], cwd=canonical).stdout.strip()
    if _rebuild(canonical, baseline, tip, repository, selected) is None:
        return "it carries a commit that is not a repomod fixer's"
    published = _remote_ref(canonical, branch, "remote fix branch")
    if published is not None and published != tip:
        return f"origin's {branch} points at {published[:12]}, not the local tip {tip[:12]}"
    return None


def _diverged_branch_failure(canonical: Path, branch: str, state: str, action: str) -> str:
    quoted = shlex.quote(str(canonical))
    return (
        f"fix branch {branch} diverged from the current default branch and {state}; {action}, "
        f"then delete it with git -C {quoted} branch -D {branch} and rerun fix"
    )


@dataclass(frozen=True, slots=True)
class _Rebuild:
    rules: tuple[Rule, ...]
    previous_rules: frozenset[str]


def _rebuild(
    root: Path, baseline: str, tip: str, repository: Repository, selected: tuple[Rule, ...]
) -> _Rebuild | None:
    """The rules that recreate a fix branch from `baseline`, or None when a commit on it is not a fixer's."""
    chosen = {rule.id: rule for rule in selected}
    by_message = {
        rule.commit_message.strip(): chosen.get(rule.id, rule)
        for rule in (*all_policy_rules(), *selected)
        if rule.fix is not None and rule.commit_message is not None
    }
    commits = run_git(
        ["log", "--reverse", "--no-merges", "--format=%H", f"{baseline}..{tip}"], cwd=root
    ).stdout.split()
    ordered: dict[str, Rule] = {}
    for commit in commits:
        message = run_git(["log", "-1", "--format=%B", commit], cwd=root).stdout.strip()
        rule = by_message.get(message)
        if rule is None:
            return None
        if rule.id not in repository.ignored_rules:
            ordered.setdefault(rule.id, rule)
    previous = frozenset(ordered)
    for rule in selected:
        ordered.setdefault(rule.id, rule)
    return _Rebuild(tuple(ordered.values()), previous)


def _remote_ref(root: Path, branch: str, label: str) -> str | None:
    reference = f"refs/heads/{branch}"
    if run_git(["check-ref-format", reference], cwd=root, check=False).returncode:
        raise GitError(f"invalid {label} name: {branch}")
    result = run_git(
        ["ls-remote", "--exit-code", "origin", reference], cwd=root, check=False
    )
    if result.returncode == 2 and not result.stdout.strip():
        return None
    if result.returncode:
        detail = result.stderr.strip() or result.stdout.strip() or "remote branch was not found"
        raise GitError(f"cannot verify {label} {branch}: {detail}")
    records = result.stdout.splitlines()
    if len(records) != 1:
        raise GitError(f"{label} {branch} returned an invalid reference")
    fields = records[0].split()
    if len(fields) != 2 or fields[1] != reference or re.fullmatch(r"[0-9a-f]{40}", fields[0]) is None:
        raise GitError(f"{label} {branch} returned an invalid reference")
    return fields[0]


def _remote_branch_head(root: Path, branch: str) -> str:
    remote = _remote_ref(root, branch, "remote default branch")
    if remote is None:
        raise GitError(f"cannot verify remote default branch {branch}: remote branch was not found")
    return remote


def _remove_worktree(
    canonical: Path,
    worktree: Path,
    outcome: FixOutcome,
) -> None:
    try:
        result = run_git(
            ["worktree", "remove", "--force", str(worktree)],
            cwd=canonical,
            check=False,
        )
        if result.returncode:
            detail = result.stderr.strip() or "could not remove repomod worktree"
            outcome.cleanup_error = "; ".join(filter(None, (outcome.cleanup_error, detail)))
            if worktree.exists():
                outcome.recovery_worktree = str(worktree)
            return
    except Exception as error:
        outcome.cleanup_error = "; ".join(filter(None, (outcome.cleanup_error, str(error))))
        if worktree.exists():
            outcome.recovery_worktree = str(worktree)


def _tree(root: Path, commit: str) -> str:
    return run_git(["rev-parse", "--verify", f"{commit}^{{tree}}"], cwd=root).stdout.strip()


def _settle_rebuild(
    canonical: Path,
    worktree: Path,
    branch: str,
    previous_head: str,
    rebuild: _Rebuild,
    outcome: FixOutcome,
) -> None:
    """Point `branch` at the rebuilt commits unless they change nothing or a broken fixer dropped a fix."""
    rebuilt = head(worktree)
    committed = {rule for rule, _ in outcome.commits}
    failed = {rule for rule, message in outcome.failures if not message.startswith(_MANUAL_REVIEW)}
    if (rebuild.previous_rules - committed) & failed or _tree(canonical, rebuilt) == _tree(canonical, previous_head):
        outcome.commits.clear()
        return
    run_git(["branch", "-f", branch, rebuilt], cwd=canonical)
    outcome.replaced_head = previous_head
    if rebuilt == outcome.base_head:
        outcome.failures.append(
            ("branch", f"every fix on {branch} was withdrawn; close its pull request and delete the branch")
        )


def fix_repository(
    catalog: Catalog,
    repository: Repository,
    selected: tuple[Rule, ...],
    default_branch: str,
    remote_head: str | None = None,
) -> FixOutcome:
    outcome = FixOutcome(str(repository.id))
    worktree: Path | None = None
    canonical: Path | None = None
    start_head: str | None = None
    branch: str | None = None
    branch_created = False
    if not repository.autofix:
        outcome.skipped = repository.autofix_reason or "automatic fixes are disabled"
        return outcome
    if not selected:
        outcome.skipped = "all selected fixer rules are ignored"
        return outcome
    try:
        canonical = repository_path(catalog, repository)
        initial = status(canonical, repository.id)
        if not initial.present or not initial.valid:
            outcome.skipped = initial.error or "checkout is unavailable"
            return outcome
        with repository_lock(catalog.root, repository.id):
            current = status(canonical, repository.id)
            if not current.present or not current.valid:
                outcome.skipped = current.error or "checkout is unavailable"
                return outcome
            if not current.origin_valid:
                outcome.skipped = current.error or "checkout origin is invalid"
                return outcome
            if current.dirty:
                outcome.skipped = "checkout is dirty"
                return outcome
            if current.detached:
                outcome.skipped = "checkout HEAD is detached"
                return outcome
            try:
                base_head = run_git(
                    ["rev-parse", "--verify", f"refs/heads/{default_branch}"],
                    cwd=canonical,
                ).stdout.strip()
            except GitError:
                outcome.skipped = f"local default branch {default_branch} is unavailable; sync before fixing"
                return outcome
            if not base_head:
                outcome.skipped = f"local default branch {default_branch} is unavailable; sync before fixing"
                return outcome
            start_head = head(canonical)
            outcome.canonical_head = start_head
            outcome.canonical_branch = current.branch
            if remote_head is not None and base_head != remote_head:
                outcome.skipped = "local default branch differs from GitHub default branch; sync before fixing"
                return outcome
            prior_refs = _recovery_references(canonical, repository)
            prior_worktrees = _prior_worktrees(catalog.root, repository)
            if prior_refs or prior_worktrees:
                if prior_refs:
                    outcome.recovery_ref = prior_refs[0]
                if prior_worktrees:
                    outcome.recovery_worktree = prior_worktrees[0]
                evidence = ", ".join((*prior_refs, *prior_worktrees))
                outcome.failures.append(
                    ("recovery", f"unresolved repomod recovery state: {evidence}")
                )
                return outcome
            try:
                prior_fix_branches, diverged_fix_branches = _pending_fix_branches(
                    canonical, base_head
                )
            except GitError as error:
                outcome.failures.append(("branch", str(error)))
                return outcome
            for branch_name in diverged_fix_branches:
                try:
                    review = fix_branch_review(repository.id, branch_name)
                    match review:
                        case FixBranchMerged():
                            continue
                        case FixBranchOpen(url):
                            outcome.failures.append(
                                (
                                    "branch",
                                    _diverged_branch_failure(
                                        canonical,
                                        branch_name,
                                        f"its pull request {url} is open",
                                        "merge or close the pull request",
                                    ),
                                )
                            )
                            return outcome
                        case FixBranchClosed(url):
                            reason = f"its pull request {url} was closed without merging"
                        case FixBranchUnpublished():
                            reason = "it has no pull request"
                    blocker = _stale_branch_blocker(
                        canonical, base_head, branch_name, repository, selected, current.branch
                    )
                except (GitHubError, GitError) as error:
                    outcome.failures.append(("branch", f"cannot verify fix branch {branch_name}: {error}"))
                    return outcome
                if blocker is not None:
                    outcome.failures.append(
                        (
                            "branch",
                            _diverged_branch_failure(
                                canonical,
                                branch_name,
                                f"{reason}, but {blocker}",
                                "inspect it and keep any work you need",
                            ),
                        )
                    )
                    return outcome
                run_git(["branch", "-D", branch_name], cwd=canonical)
                outcome.retired_branches.append((branch_name, reason))
            if len(prior_fix_branches) > 1:
                outcome.branch = prior_fix_branches[0]
                outcome.failures.append(
                    (
                        "branch",
                        f"fix branches {', '.join(prior_fix_branches)} all descend from the current "
                        "default branch; publish or delete all but one with "
                        f"git -C {shlex.quote(str(canonical))} branch -D BRANCH before fixing",
                    )
                )
                return outcome
            previous_head: str | None = None
            rebuild: _Rebuild | None = None
            if prior_fix_branches:
                previous_head = run_git(
                    ["rev-parse", "--verify", f"refs/heads/{prior_fix_branches[0]}"], cwd=canonical
                ).stdout.strip()
                rebuild = _rebuild(canonical, base_head, previous_head, repository, selected)
            worktree_root = _managed_worktree_root(catalog)
            run_id = uuid.uuid4().hex
            worktree_parent = worktree_root / repository.id.owner / repository.id.name
            current = catalog.root
            for part in (".repomod", "worktrees", repository.id.owner, repository.id.name):
                current = current / part
                if current.is_symlink():
                    raise GitError(f"repomod worktree path contains a symlink: {current}")
            worktree_parent.mkdir(parents=True, exist_ok=True)
            worktree = worktree_parent / run_id
            branch_created = not prior_fix_branches
            branch = (
                f"repomod/fix/{run_id}"
                if branch_created
                else prior_fix_branches[0]
            )
            if branch_created:
                run_git(["worktree", "add", "-b", branch, str(worktree), base_head], cwd=canonical)
            elif rebuild is not None:
                run_git(["worktree", "add", "--detach", str(worktree), base_head], cwd=canonical)
            else:
                run_git(["worktree", "add", str(worktree), branch], cwd=canonical)
            outcome.branch = branch
            outcome.base_head = base_head
            try:
                for rule in selected if rebuild is None else rebuild.rules:
                    if not rule.applies_to.matches(repository.tags):
                        continue
                    new_head, error = _fix_one_rule(worktree, repository, rule)
                    if new_head is not None:
                        outcome.commits.append((rule.id, new_head))
                    if error is not None:
                        outcome.failures.append((rule.id, error))
                if rebuild is not None and previous_head is not None:
                    _settle_rebuild(canonical, worktree, branch, previous_head, rebuild, outcome)
            finally:
                if worktree.exists():
                    branch_tip = (
                        head(worktree)
                        if rebuild is None
                        else run_git(["rev-parse", "--verify", f"refs/heads/{branch}"], cwd=canonical).stdout.strip()
                    )
                    if branch_tip != base_head:
                        outcome.branch_head = branch_tip
                if worktree.exists():
                    _remove_worktree(canonical, worktree, outcome)
                if branch_created and not outcome.commits and outcome.recovery_worktree is None:
                    tip = run_git(
                        ["rev-parse", "--verify", f"refs/heads/{branch}"],
                        cwd=canonical,
                        check=False,
                    )
                    actual_tip = tip.stdout.strip() if tip.returncode == 0 else ""
                    if actual_tip and actual_tip != base_head:
                        outcome.branch_head = actual_tip
                    elif tip.returncode == 0:
                        try:
                            run_git(["branch", "-D", branch], cwd=canonical)
                        except Exception as branch_error:
                            outcome.cleanup_error = "; ".join(
                                filter(None, (outcome.cleanup_error, str(branch_error)))
                            )
                        else:
                            outcome.branch = None
                            outcome.base_head = None
                            outcome.branch_head = None
                if outcome.branch_head is not None:
                    current = status(canonical, repository.id)
                    if (
                        current.dirty
                        or not current.origin_valid
                        or current.branch != outcome.canonical_branch
                        or head(canonical) != start_head
                    ):
                        outcome.failures.append(
                            (
                                "publish",
                                "canonical checkout changed during fixing; "
                                "commits remain on the fix branch",
                            )
                        )
            return outcome
    except Exception as error:
        if worktree is not None and worktree.exists():
            outcome.recovery_worktree = str(worktree)
        if branch_created and outcome.commits:
            outcome.branch = branch
            outcome.branch_head = outcome.commits[-1][1]
        outcome.failures.append(("repository", str(error)))
        return outcome


def push_fix_branch(
    repository: Repository,
    path: Path,
    branch: str,
    default_branch: str,
    base_head: str,
    branch_head: str,
    *,
    canonical_head: str,
    canonical_branch: str,
    replaces: str | None = None,
) -> tuple[str, str | None]:
    if re.fullmatch(r"repomod/fix/[0-9a-f]{32}", branch) is None:
        return "failed", "fix branch name is invalid"
    current = status(path, repository.id)
    if not current.present or not current.valid:
        return "skipped", current.error or "checkout is unavailable"
    if not current.origin_valid:
        return "failed", current.error or "origin is invalid"
    if current.dirty:
        return "skipped", "checkout is dirty"
    if current.branch != canonical_branch or head(path) != canonical_head:
        return "skipped", "canonical checkout changed since fixing"
    local_default = run_git(
        ["rev-parse", "--verify", f"refs/heads/{default_branch}"], cwd=path, check=False
    )
    if local_default.returncode or not local_default.stdout.strip():
        return "skipped", f"local default branch {default_branch} is unavailable; sync before publishing fixes"
    if local_default.stdout.strip() != base_head:
        return "skipped", "local default branch changed since fixing; sync before publishing fixes"
    local_branch = run_git(["rev-parse", "--verify", f"refs/heads/{branch}"], cwd=path, check=False)
    if local_branch.returncode or local_branch.stdout.strip() != branch_head:
        return "failed", "fix branch tip changed before push"
    try:
        remote_head = _remote_branch_head(path, default_branch)
    except GitError as error:
        return "failed", str(error)
    if remote_head != base_head:
        return "skipped", "remote default branch changed; sync before publishing fixes"
    lease: list[str] = []
    if replaces is not None:
        try:
            published = _remote_ref(path, branch, "remote fix branch")
        except GitError as error:
            return "failed", str(error)
        if published is not None and published != replaces:
            return "failed", "remote fix branch moved since repomod last fixed it; integrate or delete it"
        if published is not None:
            lease = [f"--force-with-lease=refs/heads/{branch}:{replaces}"]
    confirmed = status(path, repository.id)
    if confirmed != current or head(path) != canonical_head:
        return "skipped", "checkout changed before push"
    result = run_git(
        ["push", *lease, "origin", f"{branch_head}:refs/heads/{branch}"],
        cwd=path,
        check=False,
    )
    if result.returncode:
        return "failed", result.stderr.strip() or result.stdout.strip() or "git push failed"
    return "pushed", None


def push_repository(repository: Repository, path: Path) -> tuple[str, str | None]:
    current = status(path, repository.id)
    if not current.present or not current.valid:
        return "skipped", current.error or "checkout is unavailable"
    if not current.origin_valid:
        return "failed", current.error or "origin is invalid"
    if current.dirty:
        return "skipped", "checkout is dirty"
    if current.detached or current.branch is None:
        return "skipped", "HEAD is detached"
    if current.upstream is None or not current.upstream.startswith("origin/"):
        return "skipped", "branch has no origin upstream"
    if current.upstream.removeprefix("origin/") != current.branch:
        return "skipped", "upstream branch does not match the current branch"
    if current.behind is not None and current.behind > 0:
        return "failed", "branch is behind its last-fetched upstream; sync before pushing"
    if current.ahead is None or current.ahead == 0:
        return "skipped", "no local commits ahead of the last-fetched upstream"
    checked_head = head(path)
    confirmed = status(path, repository.id)
    if confirmed != current or head(path) != checked_head:
        return "skipped", "checkout changed before push"
    result = run_git(
        ["push", "origin", f"{checked_head}:refs/heads/{current.branch}"],
        cwd=path,
        check=False,
    )
    if result.returncode:
        return "failed", result.stderr.strip() or result.stdout.strip() or "git push failed"
    return "pushed", None
