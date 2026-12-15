from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import tomllib
from collections.abc import Sequence
from pathlib import Path
from typing import Any

import tomlkit

from repomod import paths, xsh_runtime
from repomod.catalog import (
    PRIMARY_TAGS,
    REPOSITORY_IGNORE,
    TAGS,
    CatalogError,
    atomic_write,
    catalog_write,
    fork_tag_error,
    parse_catalog,
    read_catalog,
)
from repomod.cli import OWNED_TOOL_FOOTER
from repomod.fleet_facts import collect
from repomod.fleet_intent import intent_revision, record, string, strings, validate_intent
from repomod.fleet_views import EXTRA_VIEWS, RESPONSE, SCHEMA, VIEWS, inventory, normalize_snapshot, project
from repomod.types import Catalog


class RevisionConflictError(ValueError):
    def __init__(self, current: str) -> None:
        super().__init__("expected intent revision does not match the current catalog")
        self.current = current


_TABLES = {"policy": "policy", "campaign": "campaigns", "repository": "repos"}
_KINDS = {table: kind for kind, table in _TABLES.items()}
_COMMANDS = frozenset({"api", "validate", "brief", "ready", "show", "prs", "changes", "claim", "todo"})
_XSH_ONLY = frozenset({"claim", "prs", "changes", "todo"})


def _existing(intent: dict[str, Any], table: str, target: str) -> Any:
    if table == "repos":
        owner, _, name = target.partition("/")
        return {"tags": intent["repos"][owner][name]}
    return intent.get(table, {}).get(target)


def desired_state(intent: dict[str, Any], request: dict[str, Any]) -> dict[tuple[str, str], dict[str, Any]]:
    record(request, "apply", {"schema", "op", "expected_intent_revision", "changes"})
    revision = string(request.get("expected_intent_revision"), "expected_intent_revision")
    current = intent_revision(intent)
    if revision != current:
        raise RevisionConflictError(current)
    if intent["version"] != 4:
        raise ValueError("apply requires catalog version 4")
    raw = request.get("changes")
    if not isinstance(raw, list):
        raise ValueError("changes must be an array")
    repos = set(inventory(intent))
    changes: dict[tuple[str, str], dict[str, Any]] = {}
    for item in raw:
        data = record(item, "change", {"kind", "id", "desired"})
        kind = string(data.get("kind"), "change.kind")
        target = string(data.get("id"), "change.id")
        value = record(data.get("desired"), "change.desired")
        if kind not in _TABLES:
            raise ValueError("change.kind must be policy, campaign, or repository")
        if kind in {"policy", "repository"} and target not in repos:
            raise ValueError(f"unknown repository {target}")
        table = _TABLES[kind]
        if kind == "repository":
            record(value, "repository desired state", {"tags"})
            tags = set(strings(value.get("tags"), "repository.tags"))
            if tags - TAGS - {REPOSITORY_IGNORE}:
                raise ValueError(f"{target} has unknown tags")
            if (error := fork_tag_error(value["tags"])) is not None:
                raise ValueError(f"{target}: {error}")
            if tags and REPOSITORY_IGNORE not in tags and not tags & PRIMARY_TAGS:
                raise ValueError(f"{target} requires a primary tag")
            if not tags and target.casefold() in {repo.casefold() for repo in intent.get("overrides", {})}:
                raise ValueError(f"{target} cannot be pending with existing overrides")
            if tags == set(_existing(intent, table, target)["tags"]):
                value = _existing(intent, table, target)
            else:
                value = {"tags": sorted(tags)}
        key = (table, target)
        if key in changes and changes[key] != value:
            raise ValueError(f"conflicting desired states for {kind} {target}")
        changes[key] = value
    candidate = {
        **intent,
        "policy": dict(intent.get("policy", {})),
        "campaigns": dict(intent.get("campaigns", {})),
    }
    for (table, target), value in changes.items():
        if table != "repos":
            candidate[table][target] = value
    validate_intent(candidate, repos)
    for (table, target), value in changes.items():
        if table != "campaigns":
            continue
        old = _existing(intent, table, target)
        if (
            old and "pause" in old and "pause" not in value
            and (not value.get("decision") or value["decision"] == old.get("decision"))
        ):
            raise ValueError(f"campaigns.{target} requires an explicit resumption decision to clear its pause")
    return {
        key: value for key, value in sorted(changes.items()) if _existing(intent, *key) != value
    }


@catalog_write
def _apply(catalog: Catalog, request: dict[str, Any]) -> dict[str, Any]:
    original = read_catalog(catalog.path)
    intent = tomllib.loads(original)
    changes = desired_state(intent, request)
    if changes:
        doc = tomlkit.parse(original)
        for (table, target), desired in changes.items():
            target_table = doc.setdefault(table, tomlkit.table())
            if table == "repos":
                owner, _, name = target.partition("/")
                target_table[owner][name] = desired["tags"]
            else:
                target_table[target] = tomlkit.item(desired)
        output = doc.as_string()
        try:
            parse_catalog(catalog.path, output, {**os.environ, "REPOMOD_ROOT": str(catalog.root)})
        except CatalogError as error:
            raise ValueError(str(error)) from error
        intent = tomllib.loads(output)
        atomic_write(catalog.path, output)
    return {
        "schema": RESPONSE,
        "op": "apply",
        "intent_revision": intent_revision(intent),
        "changed": bool(changes),
        "changes": [
            {"kind": _KINDS[table], "id": target}
            for table, target in changes
        ],
    }


def dispatch(path: Path, value: Any) -> dict[str, Any]:
    request = record(value, "request")
    if request.get("schema") != SCHEMA or request.get("op") not in ("apply", "snapshot", "validate"):
        raise ValueError(f"expected {SCHEMA} with snapshot or apply operation")
    operation = request["op"]
    content = read_catalog(path)
    catalog = parse_catalog(path, content)
    intent = tomllib.loads(content)
    if operation == "apply":
        return _apply(catalog, request)
    revision = intent_revision(intent)
    if operation == "validate":
        return {"schema": RESPONSE, "op": operation, "intent_revision": revision, "valid": True}
    normalized = normalize_snapshot(request, inventory(intent))
    facts, as_of = collect(catalog, intent, normalized)
    return project(intent, revision, facts, normalized, as_of)


def _reject_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key {key}")
        result[key] = value
    return result


def _reject_constant(value: str) -> None:
    raise ValueError(f"invalid JSON constant {value}")


def _render(response: dict[str, Any], args: argparse.Namespace) -> None:
    operation = args.command
    if operation == "validate":
        print(f"valid catalog ({response['intent_revision']})")
        return
    if "brief" in response["results"]:
        brief = response["results"]["brief"]
        print(f"Fleet brief · {response['as_of']}")
        for key in ("management", "standing", "repositories", "campaigns"):
            print(f"{key}: " + (", ".join(f"{name} {count}" for name, count in sorted(brief[key].items())) or "none"))
        ready = ", ".join(brief["ready"]) or "none"
        print(f"ready: {ready}; blocked: {brief['blocked']}; conflicts: {brief['conflicts']}")
        if brief["staffed"]:
            print(f"staffed: {', '.join(brief['staffed'])}")
        incomplete = [name for name, source in response["sources"].items() if not source["complete"]]
        if incomplete:
            print(f"incomplete: {', '.join(sorted(incomplete))}; see fleet show --json")
    for view, result in response["results"].items():
        if view == "brief":
            continue
        if result["total"]:
            print(f"{view} ({result['total']}):")
            for row in result["items"]:
                print("  " + json.dumps(row, ensure_ascii=False, sort_keys=True))
            if result["next_offset"] is not None:
                print(f"  next offset: {result['next_offset']}")
        else:
            print(f"{view}: none")


def main(argv: Sequence[str] | None = None) -> int:
    if argv is None:
        return _production(sys.argv[1:])
    return _python_main(argv)


def _production(argv: Sequence[str]) -> int:
    command = next(iter(argv), "")
    if command not in _COMMANDS:
        return _python_main(argv)
    engine = os.environ.get("REPOMOD_FLEET_ENGINE")
    if engine == "python":
        if command in _XSH_ONLY:
            print(f"fleet: {command} has no Python engine; unset REPOMOD_FLEET_ENGINE", file=sys.stderr)
            return 1
        return _python_main(argv)
    if engine not in (None, "xsh"):
        print("fleet: REPOMOD_FLEET_ENGINE must be python or xsh", file=sys.stderr)
        return 2
    script = paths.ROOT / "xsh" / "fleet" / "cli.xsh"
    try:
        executable = xsh_runtime.executable()
    except xsh_runtime.XshRuntimeError as error:
        rollback = "" if command in _XSH_ONLY else "; set REPOMOD_FLEET_ENGINE=python to roll back"
        print(f"fleet: {error}{rollback}", file=sys.stderr)
        return 1
    try:
        result = subprocess.run(
            [executable, script, *argv],
            env={**os.environ, "REPOMOD_CATALOG": str(paths.CATALOG)},
            check=False,
        )
    except OSError as error:
        print(f"fleet: cannot start xsh: {error}", file=sys.stderr)
        return 1
    return result.returncode if result.returncode >= 0 else 128 - result.returncode


def _python_main(argv: Sequence[str]) -> int:
    parser = argparse.ArgumentParser(
        prog="fleet", description="Inspect and update Stuff's fleet intent.",
        epilog=OWNED_TOOL_FOOTER, formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("claim", help="claim GitHub issues and pull requests (fleet claim --help)")
    commands.add_parser("prs", help="list open pull requests and what each needs (fleet prs --help)")
    commands.add_parser("changes", help="report fleet changes since the cursor (fleet changes --help)")
    commands.add_parser("todo", help="mirror TODO.md tickets to GitHub issues (fleet todo --help)")
    commands.add_parser("api", help="read one JSON request from stdin")
    validate = commands.add_parser("validate", help="validate local intent without network calls")
    validate.add_argument("--json", action="store_true")
    for name in ("brief", "show", "ready"):
        command = commands.add_parser(name)
        command.add_argument("repos", nargs="*", metavar="OWNER/REPO")
        command.add_argument("--inventory", choices=("all", "managed", "ignored", "pending", "archived"), default="all")
        command.add_argument("--owner", action="append", default=[])
        command.add_argument("--tag", action="append", default=[])
        command.add_argument("--freshness", choices=("cached", "refresh", "offline"), default="cached")
        command.add_argument("--limit", type=int)
        command.add_argument("--offset", type=int, default=0)
        command.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    machine = args.command == "api" or getattr(args, "json", False)
    try:
        if args.command == "api":
            value = json.load(sys.stdin, object_pairs_hook=_reject_duplicates, parse_constant=_reject_constant)
            if isinstance(value, dict) and value.get("op") not in ("snapshot", "apply"):
                raise ValueError("api supports snapshot and apply")
        elif args.command == "validate":
            value = {"schema": SCHEMA, "op": "validate"}
        else:
            views = {
                "brief": ["brief"],
                "ready": ["ready", "blockers"],
                "show": list(VIEWS + EXTRA_VIEWS),
            }
            value = {
                "schema": SCHEMA, "op": "snapshot", "views": views[args.command],
                "freshness": args.freshness, "limit": args.limit, "offset": args.offset,
                "select": {"inventory": args.inventory, "repos": args.repos, "owners": args.owner, "tags": args.tag},
            }
        response = dispatch(paths.CATALOG, value)
    except (ValueError, OSError) as error:
        if isinstance(error, RevisionConflictError):
            code, status, fields = "revision_conflict", 3, {"current_intent_revision": error.current}
        elif isinstance(error, (CatalogError, OSError)):
            code, status, fields = "catalog_error", 1, {}
        else:
            code, status, fields = "invalid_request", 2, {}
        print(f"fleet: {error}", file=sys.stderr)
        if machine:
            print(json.dumps({"schema": RESPONSE, "error": {"code": code, "message": str(error), **fields}}))
        return status
    if machine:
        print(json.dumps(response, ensure_ascii=False, sort_keys=True, separators=(",", ":")))
    else:
        _render(response, args)
    return 0
