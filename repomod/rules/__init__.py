from __future__ import annotations

from pathlib import Path

from repomod.rules.actions import action_rules
from repomod.rules.binary_release import binary_release_rules
from repomod.rules.native_bridge import native_rule
from repomod.rules.python_standard import python_standard_rules
from repomod.rules.registry_sources import registry_sources_rules
from repomod.rules.template import template_rules
from repomod.rules.tools_lock import tools_lock_rules
from repomod.rules.typescript_standard import typescript_standard_rules
from repomod.types import Finding, Repository, Rule, TagPredicate


def _topics_placeholder(root: Path, repository: Repository) -> list[Finding]:
    return []


def _protection_placeholder(root: Path, repository: Repository) -> list[Finding]:
    return []


def rules() -> tuple[Rule, ...]:
    return (
        *action_rules(),
        native_rule(
            "alpine-apk-repository",
            "Install pinned Alpine packages from the signed stuff Alpine repository",
            TagPredicate(),
            fixer=True,
            commit_message="build(apk): install pinned Alpine packages from the stuff repository",
            allowed_paths=(
                "Dockerfile", "*/Dockerfile", "Dockerfile.*", "*/Dockerfile.*", "*.Dockerfile",
                "Containerfile", "*/Containerfile",
            ),
        ),
        native_rule("audit-lock", "Require the lockfile each managed ecosystem needs", TagPredicate()),
        native_rule("audit-banned", "Reject banned dependencies and package managers", TagPredicate()),
        native_rule("audit-registry", "Reject filesystem dependencies and warn on git dependencies", TagPredicate()),
        native_rule("audit-vuln", "Report locked dependencies with known OSV vulnerabilities", TagPredicate()),
        native_rule(
            "audit-upgrades",
            "Upgrade locked registry dependencies to their latest stable releases",
            TagPredicate(any_of=frozenset({"python", "typescript", "javascript", "rust", "go"})),
            fixer=True,
            commit_message="chore(repomod): upgrade dependencies",
            allowed_paths=(
                "uv.lock", "pnpm-lock.yaml", "*/pnpm-lock.yaml", "package.json", "*/package.json",
                "Cargo.lock", "Cargo.toml", "*/Cargo.toml", "go.mod", "go.sum",
            ),
        ),
        *binary_release_rules(),
        native_rule(
            "build-make-targets",
            "Require build, verify, lint, and clean targets in build repositories",
            TagPredicate(all_of=frozenset({"build"})),
        ),
        native_rule(
            "build-locks",
            "Check the pinned-input lock files of build repositories",
            TagPredicate(all_of=frozenset({"build"})),
        ),
        native_rule(
            "build-release-standard",
            "Check the standard release workflow of build repositories",
            TagPredicate(all_of=frozenset({"build"})),
        ),
        native_rule(
            "buildlib-usage",
            "Enforce the approved laputa-buildlib pin, bootstrap provenance, and declared entrypoints",
            TagPredicate(),
            fixer=True,
            commit_message="build(buildlib): pin the approved laputa-buildlib wheel",
            allowed_paths=(
                "pyproject.toml",
                "uv.lock",
                "sources.lock.json",
                "bootstrap/buildlib-run",
                "bootstrap/python.lock",
                ".github/workflows/*.yml",
                ".github/workflows/*.yaml",
                ".github/workflows/actions.lock",
            ),
            validator=True,
        ),
        native_rule(
            "cache-read-without-write",
            "Report workflow caches that are read but never written",
            TagPredicate(),
        ),
        native_rule(
            "compile-cache", "Require a persisted buildlib kache store for Cargo workflow jobs", TagPredicate(),
            fixer=True, commit_message="ci(kache): persist the rust compilation cache",
            allowed_paths=(
                ".github/tools.lock.json", ".github/workflows/actions.lock",
                ".github/workflows/*.yml", ".github/workflows/*.yaml",
            ),
            validator=True,
        ),
        native_rule(
            "generated-artifacts",
            "Check tracked generated files and composed ignore coverage",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): ignore generated artifact directories",
            allowed_paths=(".gitignore",),
        ),
        native_rule(
            "workflow-make-targets",
            "Check literal workflow make targets against the root Makefile",
            TagPredicate(),
        ),
        native_rule(
            "conventional-commits", "Require Conventional Commit subjects on open pull requests", TagPredicate(),
        ),
        native_rule(
            "no-formatters",
            "Ban language formatters, SwiftLint, and their commands and configuration",
            TagPredicate(),
        ),
        native_rule("language-tags", "Check catalog language tags against detected first-party source", TagPredicate()),
        native_rule(
            "rust-project",
            "Check Cargo manifests, workspace inheritance, Rust tool config, and binary lockfiles",
            TagPredicate(),
        ),
        native_rule(
            "javascript-project",
            "Check JavaScript and TypeScript package-manager metadata and configuration",
            TagPredicate(),
        ),
        native_rule("python-project", "Check Python metadata and uv lock coherence", TagPredicate()),
        native_rule(
            "gha-lint-workflow", "Require a lint workflow that runs make lint", TagPredicate(),
            fixer=True, commit_message="chore(repomod): add lint workflow",
            allowed_paths=(".github/workflows/lint.yml", ".github/tools.lock.json", ".github/workflows/actions.lock"),
            validator=True,
        ),
        *(
            native_rule(f"make-{target}-target", f"Require a root Makefile {target} target", TagPredicate())
            for target in ("lint", "test", "clean")
        ),
        native_rule(
            "gha-test-workflow", "Require a pull request workflow that runs make test", TagPredicate(),
            fixer=True, commit_message="ci(repomod): run make test on pull requests",
            allowed_paths=(".github/workflows/ci.yml", ".github/workflows/actions.lock"),
            validator=True,
        ),
        native_rule(
            "make-coverage-target",
            "Require a coverage make target in hardened Rust repositories",
            TagPredicate(),
        ),
        native_rule(
            "mutants-diff-lane",
            "Require the pull_request mutants-diff lane pinned to the approved cargo-mutants",
            TagPredicate(),
            fixer=True,
            commit_message="ci(deslop): add the mutants-diff lane",
            allowed_paths=(
                "Makefile",
                ".github/workflows/*.yml",
                ".github/workflows/*.yaml",
                ".github/workflows/actions.lock",
                "scripts/mutants_gate.py",
                "scripts/test_mutants_gate.py",
            ),
            validator=True,
        ),
        native_rule(
            "strict-typing-profile",
            "Require the fleet-wide strict typing settings where the deslop pass adopted them",
            TagPredicate(),
        ),
        native_rule("mutation-lane", "Retain mutation-lane", TagPredicate()),
        native_rule("coverage-target", "Retain coverage-target", TagPredicate()),
        native_rule("strict-profile", "Retain strict-profile", TagPredicate()),
        native_rule(
            "gha-macos",
            "Require xcode-27 GitHub Actions runners",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): update macos runners",
            allowed_paths=(".github/workflows/*.yml", ".github/workflows/*.yaml"),
            validator=True,
        ),
        native_rule(
            "gha-ubuntu",
            "Require Ubuntu 26.04 runners",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): update ubuntu runners",
            allowed_paths=(".github/workflows/*.yml", ".github/workflows/*.yaml"),
            validator=True,
        ),
        native_rule("mdtool", "Audit repository documentation with the local mdtool script", TagPredicate()),
        native_rule(
            "mirrored-docs",
            "Reject agent doc trees mirrored by copy instead of symlink",
            TagPredicate(),
        ),
        native_rule(
            "linux-musl-toolchain",
            "Check every musl build input against the approved toolchain lock",
            TagPredicate(),
            fixer=True,
            commit_message="fix(musl): align builders with the approved toolchain lock",
            allowed_paths=(
                "**/Dockerfile",
                "**/Dockerfile.*",
                "**/*.Dockerfile",
                ".github/workflows/*.yml",
                ".github/workflows/*.yaml",
            ),
        ),
        native_rule(
            "owned-tool-support",
            "Require owned agent-facing commands to name their maintained repository in help",
            TagPredicate(),
        ),
        native_rule(
            "owned-command-selection",
            "Require hosted workflow jobs to select the locked owned commands they invoke",
            TagPredicate(),
            fixer=True,
            commit_message="ci(tools): select owned commands through buildlib setup",
            allowed_paths=(
                ".github/tools.lock.json",
                ".github/workflows/actions.lock",
                ".github/workflows/*.yml",
                ".github/workflows/*.yaml",
            ),
            validator=True,
        ),
        native_rule(
            "owned-tool-substitution",
            "Block upstream installs of tools an owned producer ships",
            TagPredicate(),
            fixer=True,
            commit_message="fix(owned-tools): acquire python through the buildlib setup action",
            allowed_paths=(
                ".github/workflows/*.yml",
                ".github/workflows/*.yaml",
                ".github/tools.lock.json",
                ".github/workflows/actions.lock",
                "*Dockerfile*",
                "*dockerfile*",
                "*DOCKERFILE*",
                "*Containerfile*",
                "*containerfile*",
                "*CONTAINERFILE*",
            ),
        ),
        *python_standard_rules(),
        native_rule(
            "pytest-parallel",
            "Require Python test suites to run pytest through the owned pytest-parallel runner",
            TagPredicate(all_of=frozenset({"python"})),
        ),
        native_rule(
            "python-network-tests",
            "Require a reasoned @pytest.mark.enable_network on tests that use network APIs",
            TagPredicate(all_of=frozenset({"python"})),
        ),
        native_rule(
            "test-network-isolation",
            "Report test jobs whose tests run without an OS-level network denial",
            TagPredicate(),
        ),
        *template_rules(),
        *tools_lock_rules(),
        *typescript_standard_rules(),
        native_rule(
            "workflow-script-checkout",
            "Require a checkout before a workflow step uses a repository script or local action",
            TagPredicate(),
        ),
        native_rule(
            "workflow-redundancy",
            "Reject workflows that repeat make lint already run by the lint workflow",
            TagPredicate(),
        ),
        native_rule(
            "gha-settings",
            "Require concurrency cancellation and bash run shell defaults",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): enforce workflow settings",
            allowed_paths=(".github/workflows/*.yml", ".github/workflows/*.yaml"),
            validator=True,
        ),
        native_rule(
            "gha-triggers",
            "Require scoped push triggers alongside pull_request",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): scope workflow push triggers",
            allowed_paths=(".github/workflows/*.yml", ".github/workflows/*.yaml"),
            validator=True,
        ),
        native_rule(
            "fork-workflow-names",
            "Require forks to use fleet workflow names",
            TagPredicate(all_of=frozenset({"fork"})),
        ),
        *registry_sources_rules(),
        native_rule(
            "laputa-rustix",
            "Prefer laputa-rustix over the crates.io rustix crate",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): prefer laputa-rustix over rustix",
            allowed_paths=("Cargo.toml", "*/Cargo.toml", "Cargo.lock", "*/Cargo.lock", ".cargo/config.toml"),
        ),
        native_rule(
            "cargo-release",
            "Check crate metadata and version bump procedure",
            TagPredicate(all_of=frozenset({"crates-io"})),
            fixer=True,
            commit_message="chore(repomod): adopt cargo-release policy",
            allowed_paths=("**/Cargo.toml",),
        ),
        native_rule(
            "npm-release",
            "Check npm package and lockfile version ownership",
            TagPredicate(all_of=frozenset({"npm"})),
            fixer=True,
            commit_message="chore(repomod): adopt npm-release policy",
            allowed_paths=("package-lock.json", "npm-shrinkwrap.json"),
        ),
        native_rule(
            "python-release",
            "Check PyPI build, version and release conventions",
            TagPredicate(all_of=frozenset({"pypi"})),
            fixer=True,
            commit_message="chore(repomod): adopt python-release policy",
            allowed_paths=("pyproject.toml",),
        ),
        native_rule("release-archive-format", "Require tar.xz release archives", TagPredicate()),
        native_rule(
            "rust-toolchain",
            "Require the pinned nightly Rust toolchain and rust-src and clippy components",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): enforce rust toolchain policy",
            allowed_paths=("rust-toolchain.toml",),
        ),
        native_rule(
            "rust-release-profiles",
            "Require thin release profiles for CI and fat dist profiles for prereleases",
            TagPredicate(),
            fixer=True,
            commit_message="chore(repomod): enforce release and dist profiles",
            allowed_paths=("Cargo.toml",),
            validator=True,
        ),
        native_rule(
            "rust-collections",
            "Ban std::collections BTreeMap and BTreeSet in Rust source",
            TagPredicate(),
        ),
        native_rule(
            "shell-portability",
            "Require portable shell commands and options on macOS, glibc, and Alpine",
            TagPredicate(),
        ),
        native_rule(
            "platform-support",
            "software targets only the supported platforms in fleet/policy/platforms.toml",
            TagPredicate(),
        ),
        Rule(
            "topics",
            "Compare GitHub repository topics with catalog tags",
            TagPredicate(),
            _topics_placeholder,
            None,
            None,
            (),
        ),
        Rule(
            "github-protection",
            "Require zero approving reviews on protected branches",
            TagPredicate(),
            _protection_placeholder,
            None,
            None,
            (),
        ),
    )
