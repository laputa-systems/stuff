from __future__ import annotations

import argparse
import os
import subprocess
import sys
from collections.abc import Sequence
from pathlib import Path
from typing import override

from repomod import paths, xsh_runtime
from repomod.catalog import CatalogError
from repomod.cmd.fix import PULL_REQUEST_CAP, _fix, pull_request_cap
from repomod.cmd.lint import _lint
from repomod.cmd.release import _release
from repomod.cmd.upgrades import register as register_upgrades
from repomod.git import GitError
from repomod.github import RELEASE_STALE_COMMITS, GitHubError
from repomod.policy import PolicyError
from repomod.upgrades.manifest import default_path as upgrades_manifest_path

_XSH_ONLY = frozenset({
    "ci", "clean", "deps", "discover", "gc", "loc", "merge", "musl", "pins", "push", "status", "sync", "tools",
    "topics", "upgrades",
})
_NATIVE_FIXERS = frozenset({
    "buildlib-usage", "mutants-diff-lane", "owned-command-selection", "owned-tool-substitution",
    "alpine-apk-repository", "generated-artifacts", "gha-macos", "gha-settings", "gha-triggers", "gha-ubuntu",
    "audit-upgrades", "compile-cache", "gha-lint-workflow", "gha-test-workflow", "gha-syntax", "laputa-rustix",
    "binary-release-static", "linux-musl-toolchain", "binary-release-notes", "binary-release-standard",
    "cargo-release", "npm-release", "python-release", "python-standard", "typescript-stack", "registry-sources",
    "rust-release-profiles", "rust-toolchain", "tools-lock",
})
_NATIVE_RULES = _NATIVE_FIXERS | frozenset({
    "python-network-tests", "owned-tool-support",
    "audit-lock", "audit-banned", "audit-registry", "audit-vuln",
    "binary-release-tags", "build-make-targets", "build-locks", "build-release-standard",
    "cache-read-without-write", "fork-workflow-names", "mdtool", "mirrored-docs", "repo-integrity", "repo-template",
    "conventional-commits", "coverage-target", "mutation-lane", "strict-profile", "strict-typing-profile",
    "javascript-project", "language-tags", "python-project", "release-archive-format",
    "rust-collections", "rust-project",
    "test-network-isolation",
    "platform-support",
    "make-clean-target", "make-coverage-target", "make-lint-target", "make-test-target", "pytest-parallel",
    "no-formatters",
    "shell-portability",
    "workflow-make-targets", "workflow-redundancy", "workflow-script-checkout",
})

OWNED_TOOL_FOOTER = """\
Maintained by Joshua Li: https://github.com/laputa-systems/stuff
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""


class _HelpFormatter(argparse.ArgumentDefaultsHelpFormatter, argparse.RawDescriptionHelpFormatter):
    pass


class _ReferenceParser(argparse.ArgumentParser):
    @override
    def _get_formatter(self, file: object = None) -> argparse.HelpFormatter:
        return _HelpFormatter(prog=self.prog)

    @override
    def format_help(self, formatter: argparse.HelpFormatter | None = None) -> str:
        if self.prog != "repomod":
            return super().format_help() + "\nFull reference: repomod -h\n"
        formatter = self._get_formatter()
        formatter.add_usage(self.usage, self._actions, self._mutually_exclusive_groups)
        formatter.add_text(self.description)
        formatter.start_section("Common options")
        formatter.add_arguments([action for action in self._actions if action.option_strings])
        formatter.end_section()
        self._add_reference(formatter, set())
        formatter.add_text(self.epilog)
        return formatter.format_help()

    def _add_reference(self, formatter: argparse.HelpFormatter, described: set[str]) -> None:
        for action in self._actions:
            if not isinstance(action, argparse._SubParsersAction):
                continue
            for choice in action._choices_actions:
                command = action.choices[choice.dest]
                assert isinstance(command, _ReferenceParser)
                reference = command._get_formatter()
                reference.start_section(command.prog)
                reference.add_text(command.description or choice.help)
                own_actions = [
                    option for option in command._actions
                    if not isinstance(option, (argparse._HelpAction, argparse._SubParsersAction))
                ]
                usage_actions = [option for option in command._actions if not isinstance(option, argparse._HelpAction)]
                reference.add_usage(command.usage, usage_actions, command._mutually_exclusive_groups)
                shared = [option for option in own_actions if option.option_strings and repr(option) in described]
                reference.add_arguments([option for option in own_actions if option not in shared])
                described.update(repr(option) for option in own_actions if option.option_strings)
                if shared:
                    reference.add_text(
                        "Shared options (described above): "
                        + ", ".join(option.option_strings[-1] for option in shared)
                    )
                reference.add_text(command.epilog)
                reference.end_section()
                formatter.add_text(reference.format_help())
                command._add_reference(formatter, described)


def _parser() -> argparse.ArgumentParser:
    parser = _ReferenceParser(
        prog="repomod",
        description="Repair policy violations and open pull requests",
        epilog=OWNED_TOOL_FOOTER,
        formatter_class=_HelpFormatter,
    )
    commands = parser.add_subparsers(dest="command", required=True)

    status_parser = commands.add_parser(
        "status",
        epilog="Examples:\n  repomod status --offline",
        help="show CI, release, local, upstream, and pull request status",
    )
    _filters(status_parser)
    _checkout_option(status_parser)
    _private_option(status_parser)
    status_parser.add_argument("--offline", action="store_true", help="use cached data without network requests")
    status_parser.add_argument("--dirty", action="store_true", help="only checkouts with local changes")
    status_parser.add_argument("--failed", action="store_true", help="only failures")
    status_parser.add_argument("--refresh", action="store_true", help="refresh cached data")
    status_parser.add_argument(
        "--details", action="store_true", help="show failed CI checks"
    )
    status_parser.add_argument("--json", action="store_true", help="write structured JSON to stdout")

    lint = commands.add_parser(
        "lint",
        epilog="Examples:\n  repomod lint --repo laputa-systems/stuff --strict",
        help="check declarative repository policies",
    )
    _filters(lint)
    _checkout_option(lint)
    _private_option(lint)
    lint.add_argument("--rule", action="append", default=[], help="policy rule to select (repeatable)")
    lint.add_argument("--workers", help="maximum concurrent operations", type=int, default=16)
    lint.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    lint.add_argument("--strict", action="store_true", help="treat warnings as violations")

    fix = commands.add_parser(
        "fix",
        epilog="Examples:\n  repomod fix --repo laputa-systems/stuff --rule owned-tool-support",
        help="sync selected checkouts, repair policy violations, and open pull requests",
    )
    _filters(fix)
    fix.add_argument("--dry-run", action="store_true", help="check native fix selection without modifying checkouts")
    fix.add_argument("--owner", action="append", default=[], help="select a repository owner (native dry-run only)")
    fix.add_argument("repos", nargs="*", metavar="REPO", help="select repositories (native dry-run only)")
    fix.add_argument(
        "--rule",
        action="append",
        default=[],
        help="policy rule to select (repeatable); compile-cache requires explicit selection",
    )
    fix.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)
    fix.add_argument(
        "--no-mirror",
        action="store_true",
        help="skip publishing missing upgrade targets to stuff before audit-upgrades and python-standard",
    )
    fix.add_argument(
        "--no-auto-merge",
        action="store_true",
        help="open or update pull requests without auto-merge, disabling it on a reused pull request",
    )
    fix.add_argument(
        "--max-pull-requests",
        type=pull_request_cap,
        default=PULL_REQUEST_CAP,
        metavar="N",
        help=(
            f"leave at most N repomod fix pull requests open across the catalog (1 to {PULL_REQUEST_CAP}); "
            "branches past the cap stay local and fail the run until a later run publishes them"
        ),
    )

    sync = commands.add_parser(
        "sync",
        epilog="Examples:\n  repomod sync --dry-run",
        help="clone or safely fast-forward catalogued checkouts",
    )
    sync.add_argument("--dry-run", action="store_true", help="report planned changes without applying them")
    sync.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)

    pins = commands.add_parser(
        "pins",
        epilog="Examples:\n  repomod pins refresh --check",
        help="refresh approved action, tool, and toolchain pins",
    )
    pin_commands = pins.add_subparsers(dest="operation", required=True)
    refresh = pin_commands.add_parser(
        "refresh",
        epilog="Examples:\n  repomod pins refresh --only actions --check",
        help="refresh pin files from their upstream sources",
    )
    refresh.add_argument("--check", action="store_true", help="report drift without writing")
    refresh.add_argument("--only", help="pin group to refresh", choices=("actions", "python", "typescript", "musl"))

    musl = commands.add_parser(
        "musl",
        epilog="Examples:\n  repomod musl build --platform linux/arm64",
        help="build the canonical musl toolchain image",
    )
    musl_commands = musl.add_subparsers(dest="operation", required=True)
    build = musl_commands.add_parser(
        "build",
        epilog="Examples:\n  repomod musl build --platform linux/arm64 --output .work/oci/musl",
        help="build a local OCI layout",
    )
    build.add_argument(
        "--platform", help="target image platform (required)", required=True, choices=("linux/amd64", "linux/arm64")
    )
    build.add_argument(
        "--output", help="OCI layout output directory", type=Path, default=Path(".work/oci/musl"), metavar="PATH"
    )

    push = commands.add_parser(
        "push",
        epilog="Examples:\n  repomod push --repo laputa-systems/stuff",
        help="push checked-out branches that are ahead of their origin upstream",
    )
    _filters(push)
    push.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)

    merge = commands.add_parser(
        "merge",
        epilog="Examples:\n  repomod merge --repo laputa-systems/stuff --dry-run",
        help="merge open pull requests from repomod fix branches",
    )
    _filters(merge)
    merge.add_argument("--dry-run", action="store_true", help="report planned changes without applying them")
    merge.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)

    release = commands.add_parser(
        "release",
        epilog=(
            "Examples:\n  repomod release\n  repomod release --repo laputa-systems/stuff\n"
            "  repomod release --repo laputa-systems/ptytest --propagate"
        ),
        help=(
            f"trigger release builds for the current default-branch HEAD and poll until green; "
            f"without --repo/--tag, target releases at least {RELEASE_STALE_COMMITS} commits behind"
        ),
    )
    _filters(release)
    release.add_argument(
        "--dry-run", action="store_true", help="check selected repositories without dispatching releases",
    )
    release.add_argument("--json", action="store_true", help="write structured dry-run output to stdout")
    release.add_argument("--owner", action="append", default=[], help="select a repository owner (dry-run only)")
    release.add_argument("repos", nargs="*", metavar="REPO", help="select repositories (dry-run only)")
    release.add_argument(
        "--propagate",
        action="store_true",
        help=(
            "after a green release, open pull requests moving every consumer's pins of it to the release; "
            "Ctrl-C lets running consumer fixes finish and starts no others"
        ),
    )
    release.add_argument(
        "--consumer",
        action="append",
        default=[],
        metavar="OWNER/REPO",
        help="limit --propagate to this consumer; repeatable",
    )
    release.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)
    release.add_argument(
        "--no-mirror",
        action="store_true",
        help="skip publishing released crates.io versions to stuff before --propagate",
    )
    release.add_argument(
        "--no-auto-merge",
        action="store_true",
        help="open or update --propagate pull requests without auto-merge",
    )

    gc = commands.add_parser(
        "gc",
        epilog="Examples:\n  repomod gc --dry-run",
        help="remove checkouts the catalog no longer references",
    )
    gc.add_argument("--dry-run", action="store_true", help="report planned changes without applying them")
    gc.add_argument("--force", action="store_true", help="also consider dirty or non-default-branch checkouts")
    gc.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)

    clean = commands.add_parser(
        "clean",
        epilog="Examples:\n  repomod clean --dry-run\n  repomod clean --tag rust",
        help="remove known generated build directories from clean catalogued checkouts",
    )
    _filters(clean)
    clean.add_argument("--dry-run", action="store_true", help="report planned changes without applying them")
    clean.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)

    discover = commands.add_parser(
        "discover", epilog="Examples:\n  repomod discover --owner joshuarli --json",
        help="sync catalogued entries with GitHub, removing archived repositories and adding new ones to pending",
    )
    discover.add_argument("--owner", action="append", default=[], help="GitHub owner to discover (repeatable)")
    discover.add_argument("--json", action="store_true", help="write structured JSON to stdout")

    deps = commands.add_parser(
        "deps",
        epilog="Examples:\n  repomod deps report",
        help="inventory the dependency inputs of catalogued repositories",
    )
    deps_commands = deps.add_subparsers(dest="operation", required=True)
    snapshot = deps_commands.add_parser(
        "snapshot", epilog="Examples:\n  repomod deps snapshot --repo laputa-systems/stuff",
        help="read catalogued checkouts and write fleet/dependencies/v1",
        description=(
            "read the origin/HEAD tree of each selected checkout and write "
            "fleet/dependencies/v1"
        ),
    )
    _filters(snapshot)
    snapshot.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)
    snapshot.add_argument(
        "--strict",
        action="store_true",
        help="exit 1 when a selected repository is failed or unavailable",
    )
    check = deps_commands.add_parser(
        "check", epilog="Examples:\n  repomod deps check --strict",
        help="report inventory drift without writing",
        description=(
            "regenerate the inventory in memory and list files that differ from "
            "fleet/dependencies/v1"
        ),
    )
    _filters(check)
    check.add_argument(
        "--strict",
        action="store_true",
        help="exit 1 when a selected repository is failed or unavailable",
    )
    why = deps_commands.add_parser(
        "why", epilog="Examples:\n  repomod deps why cargo:serde --max-paths 10",
        help="explain why a package is in the inventory",
        description=(
            "read the inventory and print every simple path from each selected "
            "project to the matching package instances"
        ),
    )
    _filters(why)
    _private_option(why)
    why.add_argument("package", help="name, ecosystem:name, or either with @version")
    why.add_argument("--max-paths", help="maximum dependency paths to show", type=int, default=20)
    why.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    report = deps_commands.add_parser(
        "report", epilog="Examples:\n  repomod deps report --json",
        help="summarize the dependency inventory",
        description=(
            "read the inventory and print composition, concentration, divergence, "
            "source risk, scope, first-party, and freshness analyses"
        ),
    )
    _filters(report)
    _private_option(report)
    report.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    ownership = deps_commands.add_parser(
        "ownership",
        epilog="Examples:\n  repomod deps ownership --json",
        help="classify inventory components as owned, mirrored, substitutable, or upstream",
        description=(
            "read the inventory and policy files and classify every component as "
            "owned, mirrored, substitutable, or upstream, per ecosystem and per repository"
        ),
    )
    _filters(ownership)
    _private_option(ownership)
    ownership.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    diff = deps_commands.add_parser(
        "diff", epilog="Examples:\n  repomod deps diff --from HEAD~1 --to HEAD --json",
        help="compare the inventory across Git revisions",
        description=(
            "read fleet/dependencies/v1 at two revisions and list added, removed, "
            "and changed repositories, instances, versions, sources, and issues"
        ),
    )
    diff.add_argument("--from", help="base Git revision", dest="from_rev", metavar="REV")
    diff.add_argument("--to", help="comparison Git revision", dest="to_rev", metavar="REV")
    diff.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    enrich = deps_commands.add_parser(
        "enrich", epilog="Examples:\n  repomod deps enrich --offline",
        help="fetch latest versions and vulnerabilities into the local cache",
        description=(
            "read the inventory and query upstream registries and OSV for resolved Cargo, "
            "Python, npm, and Go components; write ~/.cache/repomod/deps-enrichment.json"
        ),
    )
    enrich.add_argument("--refresh", action="store_true", help="refresh cached data")
    enrich.add_argument("--offline", action="store_true", help="use cached data without network requests")
    enrich.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    mirror = deps_commands.add_parser(
        "mirror", epilog="Examples:\n  repomod deps mirror --repo laputa-systems/stuff --dry-run",
        help="publish to stuff the versions the fleet locks or can upgrade to",
        description=(
            "relock each selected repository against crates.io, npm, and PyPI in a disposable "
            "copy, then publish through stuff every version its current or upgraded lockfiles "
            "need that stuff does not serve; skips private repositories, forks, and "
            "repositories that ignore audit-upgrades"
        ),
    )
    _filters(mirror)
    mirror.add_argument("--workers", help="maximum concurrent operations", type=int, default=8)
    mirror.add_argument("--dry-run", action="store_true", help="list what is missing without publishing")
    apks = deps_commands.add_parser(
        "apks", epilog="Examples:\n  repomod deps apks\n  repomod deps apks --write",
        help="keep every pinned Alpine APK in the stuff artifact mirror and Alpine repository",
        description=(
            "scan the tracked JSON locks of every catalog checkout for Alpine CDN APKs pinned "
            "by SHA-256 and compare them with the generated block of mirror/manifest.toml; then "
            "scan Dockerfiles, shell scripts, Makefiles and workflows of non-fork checkouts for "
            "apk add name=version pins, add them and the musl lock's packages to "
            "mirror/alpine.toml with their dependency closure resolved by apk in the approved "
            "Alpine image (requires docker), and move entries Alpine retired to the stuff "
            "repository's copy; exit 1 when either file is stale unless --write rewrites it"
        ),
    )
    apks.add_argument(
        "--write",
        action="store_true",
        help="rewrite the generated block of mirror/manifest.toml and mirror/alpine.toml",
    )
    render = deps_commands.add_parser(
        "render", epilog="Examples:\n  repomod deps render --output .work/dependencies/dashboard",
        help="write the static dashboard under .work/dependencies/dashboard",
        description=(
            "read the inventory and enrichment cache and write a static dashboard "
            "under .work/dependencies/dashboard"
        ),
    )
    render.add_argument(
        "--output",
        help="output directory (default .work/dependencies/dashboard)",
    )
    _filters(render)
    _private_option(render)
    render.add_argument(
        "--status",
        action="store_true",
        help="also read live CI, release, upstream, pull request, and checkout status",
    )

    loc = commands.add_parser(
        "loc",
        epilog="Examples:\n  repomod loc snapshot --repo laputa-systems/stuff",
        help="count lines of code in catalogued repositories with loc",
    )
    loc_commands = loc.add_subparsers(dest="operation", required=True)
    snapshot_loc = loc_commands.add_parser(
        "snapshot", epilog="Examples:\n  repomod loc snapshot --repo laputa-systems/stuff --strict",
        help="count each selected repository's tracked lines and write fleet/loc/v1",
        description=(
            "run `loc --git . -o json` in each selected checkout and write the "
            "counts under fleet/loc/v1; requires loc on PATH (see ~/repos/loc)"
        ),
    )
    _filters(snapshot_loc)
    snapshot_loc.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)
    snapshot_loc.add_argument(
        "--strict",
        action="store_true",
        help="exit 1 when a selected repository is failed or unavailable",
    )

    tools = commands.add_parser(
        "tools",
        epilog="Examples:\n  repomod tools which stuff",
        help="resolve owned commands to their maintained repositories",
    )
    tool_commands = tools.add_subparsers(dest="operation", required=True)
    tool_which = tool_commands.add_parser(
        "which", epilog="Examples:\n  repomod tools which stuff --json",
        help="resolve a command to its producer, checkout, and installed executable without running it",
    )
    tool_which.add_argument("command_name", metavar="COMMAND", help="executable name or path (required)")
    tool_which.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    tool_coverage = tool_commands.add_parser(
        "coverage",
        epilog="Examples:\n  repomod tools coverage --json",
        help="account for every owned repository's help and support coverage",
    )
    tool_coverage.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    tool_substitute = tool_commands.add_parser(
        "substitute",
        epilog="Examples:\n  repomod tools substitute ninja-build --json",
        help="find the owned producer that replaces an upstream package, action, URL, or label",
        description=(
            "Read fleet/policy/owned-substitutes.toml and print the owned producer "
            "that replaces NAME as tab-separated PRODUCER, KIND, and MATCHED fields."
        ),
    )
    tool_substitute.add_argument(
        "name", metavar="NAME", help="upstream package, action, URL, or label to look up (required)"
    )
    tool_substitute.add_argument("--json", action="store_true", help="write structured JSON to stdout")

    register_upgrades(commands)
    ci = commands.add_parser(
        "ci",
        epilog="Examples:\n  repomod ci refresh\n  repomod ci rank --limit 20",
        help="collect, rank and snapshot fleet CI timings",
    )
    operations = ci.add_subparsers(dest="operation", required=True)
    refresh = operations.add_parser(
        "refresh",
        epilog="Examples:\n  repomod ci refresh --html\n  repomod ci refresh --days 30",
        help="backfill recent GitHub Actions timings for every catalogued repository",
        description=(
            "Run the owned github-actions-report collector into a new dataset under "
            ".work/ci-report/data covering the last DAYS days through today."
        ),
    )
    refresh.add_argument("--days", type=int, default=7, help="days of history to collect")
    refresh.add_argument("--html", action="store_true", help="also build the offline HTML report")

    def window(parser: argparse.ArgumentParser) -> None:
        parser.add_argument("--data", type=Path, metavar="PATH", help="dataset directory (default: newest)")
        parser.add_argument("--days", type=int, help="rank only the last DAYS days of the dataset")

    rank = operations.add_parser(
        "rank",
        epilog="Examples:\n  repomod ci rank --limit 20\n  repomod ci rank --json",
        help="rank repositories by default-branch time-to-green from saved data, offline",
        description=(
            "Time-to-green is a green commit's earliest run creation to latest completion, for "
            "default-branch pushes and separately for pull-request heads; a commit is green when every "
            "workflow's latest attempt succeeded. A commit is flaky when a workflow failed an attempt and "
            "a later attempt on the same SHA succeeded; flake rate is reported and breaks time-to-green ties. "
            "A repository with fewer than 5 default-branch commits in the window is measured over the last "
            "30 days of collected runs. The critical job is the slowest job of a default-branch commit."
        ),
    )
    window(rank)
    rank.add_argument("--limit", type=int, help="show only the slowest N repositories")
    rank.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    steps = operations.add_parser(
        "steps",
        epilog="Examples:\n  repomod ci steps --repo joshuarli/kache",
        help="fetch step timings of a repository's latest critical-path job",
    )
    window(steps)
    steps.add_argument("--repo", required=True, metavar="OWNER/REPO", help="repository (required)")
    steps.add_argument("--json", action="store_true", help="write structured JSON to stdout")
    snapshot = operations.add_parser(
        "snapshot",
        epilog="Examples:\n  repomod ci snapshot",
        help="write public repositories' CI aggregates and fleet-wide totals to fleet/ci/v1/index.json",
    )
    window(snapshot)
    check = operations.add_parser(
        "check",
        epilog="Examples:\n  repomod ci check --baseline fleet/ci/v1/index.json",
        help="fail when a repository's default-branch time-to-green p90 regresses beyond the threshold",
        description=(
            "Compare a dataset or public snapshot with a committed baseline. A sufficient repository fails "
            "when its default-branch time-to-green p90 rises by more than the larger of 20% or 2 minutes. A rise is "
            "reported as a flake regression instead when it is no larger than the increase in flake rate "
            "applied to the baseline p90, because added rerun wait explains it. Repositories absent from "
            "either side, or without a sufficient default-branch sample or p90, are skipped with a reason. A "
            "regression whose repository queue p90 rose by at least half of its time-to-green rise is reported "
            "as explained by queueing and still fails unless --acknowledge-queueing is given."
        ),
    )
    check.add_argument("--baseline", required=True, type=Path, metavar="PATH", help="committed CI snapshot (required)")
    current = check.add_mutually_exclusive_group()
    current.add_argument("--data", type=Path, metavar="PATH", help="dataset directory (default: newest)")
    current.add_argument("--current-snapshot", type=Path, metavar="PATH", help="current public CI snapshot")
    check.add_argument(
        "--acknowledge-queueing",
        action="store_true",
        help="exit 0 for regressions explained by queueing; they are still reported",
    )

    topics = commands.add_parser(
        "topics",
        epilog="Examples:\n  repomod topics diff --repo laputa-systems/stuff",
        help="compare or replace GitHub repository topics",
    )
    topic_commands = topics.add_subparsers(dest="operation", required=True)
    for operation in ("diff", "apply"):
        topic = topic_commands.add_parser(
            operation,
            help="compare repository topics" if operation == "diff" else "replace repository topics",
            epilog=f"Examples:\n  repomod topics {operation} --repo laputa-systems/stuff",
        )
        _filters(topic)
        topic.add_argument("--workers", help="maximum concurrent operations", type=int, default=4)
    return parser


def _filters(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--repo", action="append", default=[], help="owner/repository to select (repeatable)")
    parser.add_argument("--tag", action="append", default=[], help="catalog tag to select (repeatable)")


def _private_option(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--include-private",
        action="store_true",
        help="include private repositories; a repository named with --repo is always included",
    )


def _checkout_option(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--checkout",
        type=Path,
        metavar="PATH",
        help="evaluate this Git work tree instead of the canonical checkout (requires exactly one --repo)",
    )


def _xsh_only(args: argparse.Namespace) -> bool:
    return args.command in _XSH_ONLY


def _native_module(args: argparse.Namespace) -> str | None:
    if _xsh_only(args):
        return "upgrades" if args.command == "upgrades" else "repomod"
    match args.command:
        case "lint":
            if not args.checkout and args.rule and _NATIVE_RULES.issuperset(args.rule):
                return "repomod"
        case "fix":
            if (
                args.rule and _NATIVE_RULES.issuperset(args.rule)
                and (args.dry_run or _NATIVE_FIXERS.isdisjoint(args.rule))
                and not (args.no_mirror or args.no_auto_merge) and args.max_pull_requests == PULL_REQUEST_CAP
                and (args.dry_run or not (args.owner or args.repos))
            ):
                return "repomod"
        case "release":
            if args.propagate or args.consumer or args.no_mirror or args.no_auto_merge:
                return None
            if args.dry_run:
                if (args.repo or args.tag or args.owner or args.repos) and args.workers == 4:
                    return "repomod"
            elif not (args.owner or args.repos or args.json):
                return "repomod"
    return None


def _native_arguments(args: argparse.Namespace, module: str) -> list[str]:
    values = vars(args).copy()
    command = values.pop("command")
    operation = values.pop("operation", None)
    arguments: list[str] = [command] if module == "repomod" else []
    if operation is not None:
        arguments.append(operation)
    positional = values.pop("repos", [])
    for key in ("command_name", "name", "package"):
        if key in values:
            positional.append(values.pop(key))
    for key in ("no_mirror", "no_auto_merge", "max_pull_requests", "propagate", "consumer"):
        values.pop(key, None)
    if command == "deps" and operation not in {"mirror", "apks"}:
        values["root"] = paths.ROOT
    if command == "upgrades" and operation != "baseline":
        values["manifest"] = values["manifest"] or upgrades_manifest_path()
        values["inventory"] = paths.INVENTORY

    for key, value in values.items():
        flag = "--" + {"from_rev": "from", "to_rev": "to"}.get(key, key.replace("_", "-"))
        if value is True:
            arguments.append(flag)
        elif value is not None and value is not False:
            items = value if isinstance(value, list) else [value]
            arguments.extend(f"{flag}={item}" for item in items)
    if positional:
        arguments.extend(["--", *positional])
    return arguments


def _run_xsh(args: argparse.Namespace, module: str) -> int:
    try:
        executable = xsh_runtime.executable()
    except xsh_runtime.XshRuntimeError as error:
        native_only = _xsh_only(args) or args.command == "release"
        rollback = "" if native_only else "; set REPOMOD_ENGINE=python to roll back"
        print(f"repomod: {error}{rollback}", file=sys.stderr)
        return 1
    script = paths.ROOT / "xsh" / module / "cli.xsh"
    try:
        result = subprocess.run(
            [executable, script, *_native_arguments(args, module)],
            env={**os.environ, "REPOMOD_CATALOG": str(paths.CATALOG)},
            check=False,
        )
    except OSError as error:
        print(f"repomod: cannot start xsh: {error}", file=sys.stderr)
        return 1
    return result.returncode if result.returncode >= 0 else 128 - result.returncode


def _python_main(args: argparse.Namespace) -> int:
    if args.command in {"fix", "release"} and (
        args.dry_run or args.owner or args.repos or (args.command == "release" and args.json)
    ):
        raise ValueError(f"{args.command}: these options require a supported native dry-run invocation")
    if _xsh_only(args) or (args.command == "release" and os.getenv("REPOMOD_ENGINE") == "python"):
        command = f"deps {args.operation}" if args.command == "deps" else args.command
        raise ValueError(f"{command} runs only in XSH: unset REPOMOD_ENGINE")
    dispatch = {
        "lint": _lint,
        "fix": _fix,
        "release": _release,
    }
    return dispatch[args.command](args)


def main(argv: Sequence[str] | None = None) -> int:
    arguments = list(sys.argv[1:] if argv is None else argv)
    parser = _parser()
    if not arguments:
        parser.print_help()
        return 0
    args = parser.parse_args(arguments)
    try:
        if argv is None:
            engine = os.environ.get("REPOMOD_ENGINE")
            if engine not in (None, "python", "xsh"):
                raise ValueError("REPOMOD_ENGINE must be python or xsh")
            if engine != "python" and (module := _native_module(args)) is not None:
                return _run_xsh(args, module)
        return _python_main(args)
    except (CatalogError, PolicyError, GitError, GitHubError, OSError, ValueError) as error:
        print(f"repomod: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
