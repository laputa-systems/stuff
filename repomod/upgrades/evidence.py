from __future__ import annotations

import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field

from repomod.upgrades.baseline import Baseline
from repomod.upgrades.values import items as _list
from repomod.upgrades.values import table as _table
from repomod.upgrades.values import text

SCHEMA_VERSION = 1
DISPOSITIONS = frozenset({"migrated", "adopted", "already-covered", "not-applicable", "deferred"})
SELECTION_METHODS = frozenset({"install-receipt", "provenance", "resolved-path"})
_SHA256 = re.compile(r"^[0-9a-f]{64}$")
_SYSTEM_PREFIXES = ("/usr/bin/", "/usr/local/bin/", "/bin/", "/opt/homebrew/", "/usr/lib/")
_FINGERPRINTS = ("inventory", "policy")


@dataclass(slots=True)
class ActionState:
    id: str
    milestones: tuple[str, ...]
    reached: list[str] = field(default_factory=list)
    problems: list[str] = field(default_factory=list)

    @property
    def next(self) -> str | None:
        return next((item for item in self.milestones if item not in self.reached), None)

    @property
    def complete(self) -> bool:
        return self.next is None


@dataclass(frozen=True, slots=True)
class CheckResult:
    stale_inputs: tuple[str, ...]
    actions: tuple[ActionState, ...]
    eligible: tuple[str, ...]
    blocked: tuple[str, ...]
    record_problems: tuple[str, ...]

    @property
    def ok(self) -> bool:
        return not self.stale_inputs and not self.record_problems and not any(state.problems for state in self.actions)

    def to_json(self) -> dict[str, object]:
        return {
            "ok": self.ok,
            "stale_inputs": list(self.stale_inputs),
            "record_problems": list(self.record_problems),
            "eligible": list(self.eligible),
            "blocked": list(self.blocked),
            "actions": [
                {
                    "id": state.id,
                    "reached": state.reached,
                    "next": state.next,
                    "problems": state.problems,
                }
                for state in self.actions
            ],
        }


def check(
    plan: Mapping[str, object],
    evidence: Mapping[str, object],
    *,
    current_fingerprints: Mapping[str, str],
    baseline: Baseline | None,
) -> CheckResult:
    stale = tuple(
        f"{name} inputs changed since the plan; replan and requalify the affected actions"
        for name in _FINGERPRINTS
        if _fingerprints(plan).get(name) != current_fingerprints.get(name)
    )
    problems: list[str] = []
    if evidence.get("schema") != SCHEMA_VERSION:
        problems.append(f"evidence schema must be {SCHEMA_VERSION}")
    if evidence.get("plan") != plan.get("id"):
        problems.append(f"evidence belongs to plan {evidence.get('plan')!r}, not {plan.get('id')!r}")
    actions = _actions(plan)
    by_action: dict[str, list[Mapping[str, object]]] = {}
    for index, raw in enumerate(_list(evidence.get("records"))):
        record = _table(raw)
        action_id = text(record.get("action"))
        if action_id is None:
            problems.append(f"records[{index}]: needs an action id")
            continue
        if action_id not in actions:
            problems.append(f"records[{index}]: unknown action {action_id}")
            continue
        by_action.setdefault(action_id, []).append(record)
    states: dict[str, ActionState] = {}
    for action_id, action in actions.items():
        state = ActionState(action_id, tuple(str(item) for item in _list(action.get("milestones"))))
        _evaluate(action, by_action.get(action_id, []), state, actions, baseline)
        states[action_id] = state
    eligible: list[str] = []
    blocked: list[str] = []
    if not stale and not problems:
        for action_id, action in actions.items():
            state = states[action_id]
            if state.complete:
                continue
            waiting = [
                item
                for raw in _list(action.get("prerequisites"))
                if (item := text(raw)) is not None and not _published(states.get(item))
            ]
            own = [item for item in _list(action.get("blockers")) if not str(item).startswith("blocked by ")]
            failed_prerequisite = any(states[item].problems for item in waiting if item in states)
            if own or action.get("status") == "held" or state.problems or failed_prerequisite:
                blocked.append(action_id)
            elif not waiting:
                eligible.append(action_id)
    return CheckResult(
        stale_inputs=stale,
        actions=tuple(states[key] for key in actions),
        eligible=tuple(eligible),
        blocked=tuple(blocked),
        record_problems=tuple(problems),
    )


def _published(state: ActionState | None) -> bool:
    if state is None:
        return False
    if "published-verified" in state.milestones:
        return "published-verified" in state.reached and not state.problems
    return state.complete and not state.problems


def _evaluate(
    action: Mapping[str, object],
    records: Sequence[Mapping[str, object]],
    state: ActionState,
    actions: Mapping[str, Mapping[str, object]],
    baseline: Baseline | None,
) -> None:
    by_milestone: dict[str, list[Mapping[str, object]]] = {}
    for record in records:
        milestone = text(record.get("milestone"))
        if milestone is None or milestone not in state.milestones:
            state.problems.append(f"milestone {milestone!r} does not belong to {state.id}")
            continue
        if record.get("result") != "passed":
            state.problems.append(f"{milestone}: recorded result {record.get('result')!r}; repair before continuing")
            continue
        by_milestone.setdefault(milestone, []).append(record)
    revision = action.get("revision")
    candidate_digests: dict[str, str] = {}
    qualified_digests: set[str] = set()
    old_digests = {
        digest
        for edge in _list(action.get("because"))
        if isinstance(edge, dict)
        for digest in _list(edge.get("digests"))
        if isinstance(digest, str)
    } | _provider_digests(actions, state.id)
    for milestone in state.milestones:
        items = by_milestone.get(milestone, [])
        if not items:
            break
        problems = _milestone_problems(
            milestone,
            items,
            action,
            revision if isinstance(revision, str) else None,
            candidate_digests,
            qualified_digests,
            old_digests,
            baseline,
        )
        if problems:
            state.problems.extend(f"{milestone}: {problem}" for problem in problems)
            break
        state.reached.append(milestone)
    unreachable = [
        milestone
        for milestone in by_milestone
        if milestone not in state.reached and not any(problem.startswith(f"{milestone}:") for problem in state.problems)
    ]
    if unreachable and not state.problems:
        state.problems.append(f"records for {', '.join(unreachable)} skip the earlier milestone {state.next}")


def _milestone_problems(
    milestone: str,
    records: Sequence[Mapping[str, object]],
    action: Mapping[str, object],
    revision: str | None,
    candidate_digests: dict[str, str],
    qualified_digests: set[str],
    old_digests: set[str],
    baseline: Baseline | None,
) -> list[str]:
    problems: list[str] = []
    for record in records:
        if not isinstance(record.get("command"), str) and milestone != "researched":
            problems.append("record has no verification command")
        if not isinstance(record.get("url"), str) and milestone in {"landed", "published-verified"}:
            problems.append("record needs the run, commit or release URL")
    if milestone == "researched":
        if action.get("assessment_required") or records:
            problems.extend(_assessment_problems(records, revision))
    elif milestone == "candidate-built":
        for record in records:
            producer = _table(record.get("producer"))
            if revision is not None and producer.get("revision") != revision and producer.get("upstream") != revision:
                problems.append(
                    f"candidate built from {producer.get('revision')!r}; the plan targets {revision!r}"
                )
            for artifact in _list(record.get("artifacts")):
                artifact = _table(artifact)
                digest, target = artifact.get("sha256"), artifact.get("target")
                if not isinstance(digest, str) or _SHA256.match(digest) is None or not isinstance(target, str):
                    problems.append("candidate artifact needs target and sha256")
                    continue
                candidate_digests[target] = digest
        if not candidate_digests:
            problems.append("no candidate artifacts recorded")
    elif milestone == "producer-validated":
        for record in records:
            producer = _table(record.get("producer"))
            ran = producer.get("revision")
            if revision is not None and ran not in {revision, None} and producer.get("upstream") != revision:
                problems.append("producer validation ran on a different revision than the candidate")
    elif milestone == "canaries-passed":
        required = {item for item in _list(action.get("canaries")) if isinstance(item, str)}
        covered: set[str] = set()
        for record in records:
            consumer = _table(record.get("consumer"))
            name = consumer.get("repository")
            accepted = set(candidate_digests.values()) | qualified_digests
            problems.extend(_selection_problems(record, accepted, old_digests))
            problems.extend(_consumer_head_problems(consumer, baseline))
            if isinstance(name, str):
                covered.add(name)
            selection = _table(record.get("selection"))
            if isinstance(selection.get("artifact_sha256"), str):
                qualified_digests.add(str(selection["artifact_sha256"]))
        missing = sorted(
            item for item in required if not any(item == done or item.partition("#")[0] == done for done in covered)
        )
        if missing:
            problems.append("no passing canary record for " + ", ".join(missing))
    elif milestone == "published-verified":
        required = {item for item in _list(action.get("canaries")) if isinstance(item, str)}
        requalified: dict[str, set[str]] = {}
        publications = [record for record in records if record.get("selection") is None]
        for record in records:
            if record.get("selection") is None:
                continue
            consumer = _table(record.get("consumer"))
            digest = str(_table(record.get("selection")).get("artifact_sha256"))
            published = {
                str(_table(item).get("sha256"))
                for publication in publications
                for item in _list(publication.get("artifacts"))
            }
            problems.extend(_selection_problems(record, published, old_digests))
            problems.extend(_consumer_head_problems(consumer, baseline))
            requalified.setdefault(digest, set()).add(str(consumer.get("repository")))
        for digest, consumers in requalified.items():
            if {item.partition("#")[0] for item in required} <= consumers:
                qualified_digests.add(digest)
        if not publications:
            problems.append("no publication record with artifacts")
        for record in publications:
            for artifact in _list(record.get("artifacts")):
                artifact = _table(artifact)
                target, digest = artifact.get("target"), artifact.get("sha256")
                if not isinstance(target, str) or not isinstance(digest, str):
                    problems.append("published artifact needs target and sha256")
                    continue
                if candidate_digests and digest != candidate_digests.get(target) and digest not in qualified_digests:
                    problems.append(
                        f"published {target} bytes {digest[:12]} differ from the qualified candidate "
                        f"{str(candidate_digests.get(target))[:12]}; rerun every required canary against the published "
                        "digest and record it under published-verified"
                    )
            published_targets = {_table(item).get("target") for item in _list(record.get("artifacts"))}
            if candidate_digests and not published_targets >= set(candidate_digests):
                problems.append("publication does not cover every qualified target")
    elif milestone in {"validated", "consumers-verified"}:
        for record in records:
            consumer = _table(record.get("consumer"))
            if consumer:
                problems.extend(_consumer_head_problems(consumer, baseline) if milestone == "validated" else [])
            if record.get("selection") is not None:
                problems.extend(_selection_problems(record, set(), old_digests, require_new=False))
    return problems


def _assessment_problems(records: Sequence[Mapping[str, object]], revision: str | None) -> list[str]:
    problems: list[str] = []
    assessments = [_table(record.get("assessment")) for record in records if record.get("assessment") is not None]
    if not assessments:
        return ["an upgrade assessment is required before propagation"]
    for assessment in assessments:
        problems.extend(
            f"assessment needs {key}" for key in ("current", "proposed") if text(assessment.get(key)) is None
        )
        proposed = text(assessment.get("proposed"))
        if revision is not None and proposed is not None and revision not in proposed:
            problems.append(f"assessment proposes {proposed!r}; the plan targets {revision!r}")
        sources = [item for item in _list(assessment.get("sources")) if isinstance(item, str) and item]
        if not sources:
            problems.append(
                "assessment needs its sources: release notes, migration guides, advisories, upstream changes"
            )
        changes = _list(assessment.get("changes"))
        if not changes:
            problems.append("assessment needs at least one change with a disposition")
        for index, change in enumerate(changes):
            change = _table(change)
            disposition = change.get("disposition")
            if not isinstance(change.get("summary"), str):
                problems.append(f"changes[{index}] needs a summary")
            if disposition not in DISPOSITIONS:
                problems.append(f"changes[{index}] disposition must be one of {', '.join(sorted(DISPOSITIONS))}")
            if disposition == "not-applicable" and not isinstance(change.get("reason"), str):
                problems.append(f"changes[{index}] not-applicable needs a reason")
            if disposition == "deferred" and not isinstance(change.get("blocker"), str):
                problems.append(f"changes[{index}] deferred needs a blocker or reassessment condition")
    return problems


def _selection_problems(
    record: Mapping[str, object], accepted: set[str], old: set[str], *, require_new: bool = True
) -> list[str]:
    selection = _table(record.get("selection"))
    method = selection.get("method")
    if method not in SELECTION_METHODS:
        return [
            f"selection method {method!r} does not prove which bytes ran; "
            f"use one of {', '.join(sorted(SELECTION_METHODS))}"
        ]
    problems: list[str] = []
    path = selection.get("path")
    if isinstance(path, str) and path.startswith(_SYSTEM_PREFIXES):
        problems.append(f"the consumer resolved the system tool {path}")
    digest = selection.get("artifact_sha256")
    if not isinstance(digest, str) or _SHA256.match(digest) is None:
        problems.append("selection needs artifact_sha256 of the installed archive")
    elif digest in old and digest not in accepted:
        problems.append(f"the consumer used the previous artifact {digest[:12]}")
    elif require_new and accepted and digest not in accepted:
        problems.append(f"the consumer used artifact {digest[:12]}, which is not the qualified candidate")
    if method == "resolved-path" and not isinstance(selection.get("executable_sha256"), str):
        problems.append("resolved-path selection needs executable_sha256")
    return problems


def _consumer_head_problems(consumer: Mapping[str, object], baseline: Baseline | None) -> list[str]:
    repository, revision = consumer.get("repository"), consumer.get("revision")
    if not isinstance(repository, str) or not isinstance(revision, str):
        return ["consumer record needs repository and revision"]
    if baseline is None:
        return []
    observed = baseline.get(repository.partition("#")[0])
    if observed is not None and observed.default_sha is not None and observed.default_sha != revision:
        return [
            f"{repository} moved from {revision[:12]} to {observed.default_sha[:12]}; requalify on the current head"
        ]
    return []


def _provider_digests(actions: Mapping[str, Mapping[str, object]], action_id: str) -> set[str]:
    node = action_id.partition(":")[2]
    return {
        digest
        for action in actions.values()
        for edge in _list(action.get("because"))
        if isinstance(edge, dict) and edge.get("provider") == node
        for digest in _list(edge.get("digests"))
        if isinstance(digest, str)
    }


def _fingerprints(plan: Mapping[str, object]) -> Mapping[str, object]:
    return _table(plan.get("fingerprints"))


def _actions(plan: Mapping[str, object]) -> dict[str, Mapping[str, object]]:
    result: dict[str, Mapping[str, object]] = {}
    for raw in _list(plan.get("actions")):
        action = _table(raw)
        action_id = text(action.get("id"))
        if action_id is not None:
            result[action_id] = action
    return result
