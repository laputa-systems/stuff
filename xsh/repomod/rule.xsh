##! The native rule interface: rule metadata, one registry, and dispatch to each rule's check,
##! fix plan and plan validation.
##!
##! Register each rule in `registry` and dispatch it in `check`. Fixers also supply
##! a plan and any rule-specific validation. `apply.xsh` checks the plan before committing.

use action_fix
use apple_tools
use action_policy
use alpine_repository
use audit_collection
use audit_policy
use audit_upgrades
use binary_notes
use binary_standard
use binary_static
use build_release
use build_repos
use buildlib_usage
use cargo_release
use ci_workflow
use compile_cache
use deslop
use finding
use fleet.api
use fleet.cache
use fleet.intent
use fleet.views
use fleet_policy
use fnmatch
use formatters
use generated_artifacts
use handoff
use handoff_model as model
use language_policy
use language_sources
use laputa_rustix
use legacy_scripting
use licensing
use lint_workflow
use mdtool
use mirrored_docs
use musl_toolchain
use network_isolation
use npm_release
use owned_command_selection
use owned_substitution
use owned_support
use ownedpolicy
use owner_gate
use platform_support
use projects
use pytest_parallel
use python_network
use python_release
use python_requirements
use python_standard
use registry_policy
use registry_sources
use release_archive
use release_contract
use release_policy
use repo_template
use retention
use runners
use rust_collections
use rust_profiles
use rust_project
use rust_toolchain
use selection
use shell_portability
use tools_lock
use typescript_stack
use workflow_checkout
use workflow_make
use workflow_redundancy
use workflow_settings
use workflows

## Catalog identity, visibility and policy exclusions for the checkout.
export type Repo = {name: Str, tags: List[Str], private: Bool, ignored: List[Str]}

## What a rule declares, mirroring Python's `repomod.types.Rule`. A rule applies to a repository
## when the repository has every tag in `all_of` and, when `any_of` is not empty, one of those.
export type Rule = {
  id: Str,
  description: Str,
  all_of: List[Str],
  any_of: List[Str],
  fixer: Bool,
  validator: Bool,
  commit_message: Str?,
  allowed_paths: List[Str],
}

## A fix plan: the full new text of each file it changes, by path relative to the checkout.
export type FixPlan = Map[Str, Str]

pure entry(id: Str, description: Str, any_of: List[Str] = [], all_of: List[Str] = []) -> Rule {
  Rule(
    id:,
    description:,
    all_of:,
    any_of:,
    fixer: false,
    validator: false,
    commit_message: null,
    allowed_paths: [],
  )
}

pure workflow_fixer(id: Str, description: Str, message: Str) -> Rule {
  Rule(
    id:,
    description:,
    all_of: [],
    any_of: [],
    fixer: true,
    validator: true,
    commit_message: message,
    allowed_paths: [".github/workflows/*.yml", ".github/workflows/*.yaml"],
  )
}

## Every native rule, in registration order.
export pure registry(released: model.Handoff? = null) -> List[Rule] {
  let dynamic = if let target = released {
    [
      Rule(
        id: handoff.id,
        description: f"Move the pins of {target.producer.repository} to release-{target.revision}",
        all_of: [],
        any_of: [],
        fixer: true,
        validator: false,
        commit_message: handoff.commit_message(target),
        allowed_paths: handoff.allowed_paths,
      ),
    ]
  } else {
    []
  }
  [
    entry(
      "build-make-targets",
      "Require build, verify, lint, and clean targets in build repositories",
      all_of: [
        "build",
      ],
    ),
    entry("build-release-standard", "Check the standard release workflow of build repositories", all_of: ["build"]),
    entry("build-locks", "Check the pinned-input lock files of build repositories", all_of: ["build"]),
    entry("cache-read-without-write", "Report workflow caches that are read but never written"),
    entry("strict-typing-profile", "Require the fleet-wide strict typing settings where the deslop pass adopted them"),
    entry("mutation-lane", "Retain mutation-lane"),
    entry("make-coverage-target", "Require a coverage make target in hardened Rust repositories"),
    entry("coverage-target", "Retain coverage-target"),
    entry("strict-profile", "Retain strict-profile"),
    Rule(
      id: "fleet-policy",
      description: "Install the pinned fleet source check on enrolled public consumers",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "ci(policy): enforce the pinned fleet check on pull requests and pushes",
      allowed_paths: [".github/workflows/fleet-policy.yml", ".github/workflows/actions.lock"],
    ),
    Rule(
      id: "compile-cache",
      description: "Require a persisted buildlib kache store for Cargo workflow jobs",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "ci(kache): persist the rust compilation cache",
      allowed_paths: [
        ".github/tools.lock.json",
        ".github/workflows/actions.lock",
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    Rule(
      id: "gha-test-workflow",
      description: "Require a pull request workflow that runs make test",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "ci(repomod): run make test on pull requests",
      allowed_paths: [
        ".github/workflows/ci.yml",
        ".github/workflows/actions.lock",
      ],
    ),
    Rule(
      id: "gha-lint-workflow",
      description: "Require a lint workflow that runs make lint",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "chore(repomod): add lint workflow",
      allowed_paths: [
        ".github/workflows/lint.yml",
        ".github/tools.lock.json",
        ".github/workflows/actions.lock",
      ],
    ),
    Rule(
      id: "gha-syntax",
      description: "Check GitHub Actions syntax and repair unapproved action pins",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "chore(repomod): fix github actions",
      allowed_paths: [
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
        ".github/workflows/actions.lock",
        "**/action.yml",
        "**/action.yaml",
        "action.yml",
        "action.yaml",
      ],
    ),
    workflow_fixer("gha-macos", "Require xcode-27 GitHub Actions runners", "chore(repomod): update macos runners"),
    workflow_fixer("gha-ubuntu", "Require Ubuntu 26.04 runners", "chore(repomod): update ubuntu runners"),
    entry("mirrored-docs", "Reject agent doc trees mirrored by copy instead of symlink"),
    entry("repo-integrity", "Check basic repository integrity"),
    entry(
      "repo-template",
      "Check semantic documentation and metadata expectations from repository tags",
      any_of: [
        "app",
        "build",
        "config",
        "data",
        "extension",
        "library",
        "system",
        "tool",
      ],
    ),
    Rule(
      id: "tools-lock",
      description: "Require consumer tools.lock.json entries to match the approved tool releases",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "build(tools): pin approved tool releases",
      allowed_paths: [
        "tools.lock.json",
        ".github/tools.lock.json",
        "tools/sync/tools.lock.json",
      ],
    ),
    entry("rust-project", "Check Cargo manifests, workspace inheritance, Rust tool config, and binary lockfiles"),
    entry("javascript-project", "Check JavaScript and TypeScript package-manager metadata and configuration"),
    entry("python-project", "Check Python metadata and uv lock coherence"),
    entry("topics", "Compare GitHub repository topics with catalog tags"),
    entry("github-protection", "Require zero approving reviews on protected branches"),
    entry("conventional-commits", "Require Conventional Commit subjects on open pull requests"),
    entry("language-tags", "Check catalog language tags against detected first-party source"),
    entry(
      "legacy-scripting",
      "Warn when a migrated surface gains Python, TypeScript, JavaScript or shell orchestration beyond its baseline",
    ),
    entry("apple-tools", "Report Apple developer tool dependencies and incompatible macOS linker options"),
    entry("mdtool", "Audit repository documentation with the local mdtool script"),
    entry("test-network-isolation", "Report test jobs whose tests run without an OS-level network denial"),
    entry("platform-support", "software targets only the supported platforms in fleet/policy/platforms.toml"),
    entry(
      "pytest-parallel",
      "Require Python test suites to run pytest through the owned pytest-parallel runner",
      all_of: [
        "python",
      ],
    ),
    entry("no-formatters", "Ban language formatters, SwiftLint, and their commands and configuration"),
    entry("make-test-target", "Require a root Makefile test target"),
    entry("make-clean-target", "Require a root Makefile clean target"),
    entry("make-lint-target", "Require a root Makefile lint target"),
    entry("shell-portability", "Require portable shell commands and options on macOS, glibc, and Alpine"),
    entry("workflow-make-targets", "Check literal workflow make targets against the root Makefile"),
    entry(
      "workflow-script-checkout",
      "Require a checkout before a workflow step uses a repository script or local action",
    ),
    entry("workflow-redundancy", "Reject workflows that repeat make lint already run by the lint workflow"),
    workflow_fixer(
      "gha-settings",
      "Require concurrency cancellation and bash run shell defaults",
      "chore(repomod): enforce workflow settings",
    ),
    workflow_fixer(
      "gha-triggers",
      "Require scoped push triggers alongside pull_request",
      "chore(repomod): scope workflow push triggers",
    ),
    entry("fork-workflow-names", "Require forks to use fleet workflow names", all_of: ["fork"]),
    Rule(
      id: "generated-artifacts",
      description: "Check tracked generated files and composed ignore coverage",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "chore(repomod): ignore generated artifact directories",
      allowed_paths: [
        ".gitignore",
      ],
    ),
    Rule(
      id: "laputa-rustix",
      description: "Prefer laputa-rustix over the crates.io rustix crate",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "chore(repomod): prefer laputa-rustix over rustix",
      allowed_paths: [
        "Cargo.toml",
        "*/Cargo.toml",
        "Cargo.lock",
        "*/Cargo.lock",
        ".cargo/config.toml",
      ],
    ),
    Rule(
      id: "alpine-apk-repository",
      description: "Install pinned Alpine packages from the signed stuff Alpine repository",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "build(apk): install pinned Alpine packages from the stuff repository",
      allowed_paths: [
        "Dockerfile",
        "*/Dockerfile",
        "Dockerfile.*",
        "*/Dockerfile.*",
        "*.Dockerfile",
        "Containerfile",
        "*/Containerfile",
      ],
    ),
    Rule(
      id: "rust-toolchain",
      description: "Require the pinned nightly Rust toolchain and the rust-src component",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "chore(repomod): enforce rust toolchain policy",
      allowed_paths: [
        "rust-toolchain.toml",
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    Rule(
      id: "rust-release-profiles",
      description: "Require thin release profiles for CI and fat dist profiles for prereleases",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "chore(repomod): enforce release and dist profiles",
      allowed_paths: [
        "Cargo.toml",
      ],
    ),
    Rule(
      id: "cargo-release",
      description: "Check crate metadata and version bump procedure",
      all_of: [
        "crates-io",
      ],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "chore(repomod): adopt cargo-release policy",
      allowed_paths: [
        "**/Cargo.toml",
      ],
    ),
    Rule(
      id: "npm-release",
      description: "Check npm package and lockfile version ownership",
      all_of: [
        "npm",
      ],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "chore(repomod): adopt npm-release policy",
      allowed_paths: [
        "package-lock.json",
        "npm-shrinkwrap.json",
      ],
    ),
    entry("audit-lock", "Require the lockfile each managed ecosystem needs"),
    entry("audit-banned", "Reject banned dependencies and package managers"),
    entry("audit-registry", "Reject filesystem dependencies and warn on git dependencies"),
    entry("audit-vuln", "Report locked dependencies with known OSV vulnerabilities"),
    Rule(
      id: "audit-upgrades",
      description: "Upgrade locked registry dependencies to their latest stable releases",
      all_of: [],
      any_of: [
        "python",
        "typescript",
        "javascript",
        "rust",
        "go",
      ],
      fixer: true,
      validator: false,
      commit_message: "chore(repomod): upgrade dependencies",
      allowed_paths: [
        "uv.lock",
        "pnpm-lock.yaml",
        "*/pnpm-lock.yaml",
        "package.json",
        "*/package.json",
        "Cargo.lock",
        "*/Cargo.lock",
        "Cargo.toml",
        "*/Cargo.toml",
        "go.mod",
        "go.sum",
      ],
    ),
    Rule(
      id: "mutants-diff-lane",
      description: "Require the pull_request mutants-diff lane pinned to the approved cargo-mutants",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "ci(deslop): add the mutants-diff lane",
      allowed_paths: [
        "Makefile",
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
        ".github/workflows/actions.lock",
        "scripts/mutants_gate.py",
        "scripts/test_mutants_gate.py",
      ],
    ),
    entry(
      "python-network-tests",
      "Require a reasoned @pytest.mark.enable_network on tests that use network APIs",
      all_of: [
        "python",
      ],
    ),
    Rule(
      id: "buildlib-usage",
      description: "Enforce the approved laputa-buildlib pin, bootstrap provenance, and declared entrypoints",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "build(buildlib): pin the approved laputa-buildlib wheel",
      allowed_paths: [
        "pyproject.toml",
        "uv.lock",
        "sources.lock.json",
        "bootstrap/buildlib-run",
        "bootstrap/python.lock",
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
        ".github/workflows/actions.lock",
      ],
    ),
    entry("owned-tool-support", "Require owned agent-facing commands to name their maintained repository in help"),
    Rule(
      id: "owned-command-selection",
      description: "Require hosted workflow jobs to select the locked owned commands they invoke",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "ci(tools): select owned commands through buildlib setup",
      allowed_paths: [
        ".github/tools.lock.json",
        ".github/workflows/actions.lock",
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    Rule(
      id: "owned-tool-substitution",
      description: "Block upstream installs of tools an owned producer ships",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "fix(owned-tools): align tool sources with fleet policy",
      allowed_paths: [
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
      ],
    ),
    Rule(
      id: "registry-sources",
      description: "Require dependencies to resolve only from the private stuff registry",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "chore(repomod): resolve dependencies from stuff",
      allowed_paths: [
        ".cargo/config.toml",
        ".npmrc",
        "*/.npmrc",
        "pyproject.toml",
        "*/pyproject.toml",
        "uv.lock",
        "*/uv.lock",
      ],
    ),
    Rule(
      id: "typescript-stack",
      description: "Check TypeScript projects against the pnpm, Node, and TypeScript stack",
      all_of: [
        "typescript",
      ],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "chore(repomod): adopt TypeScript stack policy",
      allowed_paths: [
        "package.json",
        "*/package.json",
      ],
    ),
    Rule(
      id: "python-standard",
      description: f"Require Python {python_requirements.floor} and refreshed uv, Ruff, and ty versions",
      all_of: [
        "python",
      ],
      any_of: [],
      fixer: true,
      validator: true,
      commit_message: "chore(repomod): refresh python standards",
      allowed_paths: [
        "pyproject.toml",
        "uv.lock",
        ".python-version",
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    Rule(
      id: "python-release",
      description: "Check PyPI build, version and release conventions",
      all_of: [
        "pypi",
      ],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "chore(repomod): adopt python-release policy",
      allowed_paths: [
        "pyproject.toml",
      ],
    ),
    Rule(
      id: "linux-musl-toolchain",
      description: "Check every musl build input against the approved toolchain lock",
      all_of: [],
      any_of: [],
      fixer: true,
      validator: false,
      commit_message: "fix(musl): align builders with the approved toolchain lock",
      allowed_paths: [
        "**/Dockerfile",
        "**/Dockerfile.*",
        "**/*.Dockerfile",
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    Rule(
      id: "binary-release-static",
      description: "Require static Linux ELF smoke checks before native binary prereleases",
      all_of: [],
      any_of: [
        "tool",
      ],
      fixer: true,
      validator: false,
      commit_message: "fix(release): verify static Linux artifacts",
      allowed_paths: [
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    Rule(
      id: "binary-release-notes",
      description: "Require commit changelogs in native binary prerelease notes",
      all_of: [],
      any_of: [
        "tool",
      ],
      fixer: true,
      validator: false,
      commit_message: "fix(release): publish commit changelogs in prerelease notes",
      allowed_paths: [
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    Rule(
      id: "binary-release-standard",
      description: "Check the standardized native binary prerelease matrix and format",
      all_of: [],
      any_of: [
        "tool",
      ],
      fixer: true,
      validator: false,
      commit_message: "fix(release): use tar.xz archives",
      allowed_paths: [
        ".github/workflows/*.yml",
        ".github/workflows/*.yaml",
      ],
    ),
    entry("binary-release-tags", "Check curated tags for the supported native binary prerelease workflow"),
    entry("release-archive-format", "Require tar.xz release archives"),
    entry("rust-collections", "Ban std::collections BTreeMap and BTreeSet in Rust source"),
    entry("owner-gate", "Report active owner blockers and unresolved decision references"),
    entry("licensing", "Report declared licence terms, texts, manifest agreement and scope documentation"),
    @dynamic,
  ]
}

## The ids of every native rule.
export pure ids() -> List[Str] {
  [rule.id for rule in registry()]
}

## The native rule with this id.
export pure find(id: Str, released: model.Handoff? = null) -> Result[Rule, Error] {
  for rule in registry(released) {
    return Ok(rule) when rule.id == id
  }

  fail f"no native rule {id}"
}

## Whether a rule applies to a repository with these tags.
export pure applies(rule: Rule, tags: List[Str]) -> Bool {
  let all = [tag for tag in rule.all_of if ! (tag in tags)].is_empty()
  all and (rule.any_of.is_empty() or ! [tag for tag in rule.any_of if tag in tags].is_empty())
}

## Run one rule's check against a checkout. It does not consult `applies`.
export proc check(
  id: Str,
  directory: Path,
  repository: Repo,
  released: model.Handoff? = null,
) [fs, net, process, env, time, error, io] -> Result[List[finding.Finding], Error] {
  if id == handoff.id {
    guard let target = released else { fail "missing resolved producer release" }
    return handoff.check(directory, repository.name, target)
  }

  match id {
    "strict-typing-profile" | "make-coverage-target" | "mutation-lane" | "coverage-target" | "strict-profile" => retention.check(
      id,
      directory,
      repository.name,
      repository.tags,
    )
    "build-make-targets" => build_repos.make_targets(directory, repository.name, repository.private)
    "build-release-standard" => build_release.check(directory, repository.name, repository.tags, repository.private)
    "build-locks" => build_repos.locks(directory, repository.name, repository.private)
    "cache-read-without-write" => workflows.caches(directory, repository.name, repository.tags)
    "tools-lock" => tools_lock.check_policy(directory, repository.name, tools_lock.policy_file())
    "rust-project" => rust_project.check(directory, repository.name, repository.tags, repository.ignored)
    "javascript-project" => projects.javascript(directory, repository.name, repository.tags)
    "python-project" => projects.python(directory, repository.name, repository.tags)
    "conventional-commits" | "topics" | "github-protection" => Ok([])
    "language-tags" => language_sources.check(directory, repository.name, repository.tags)
    "legacy-scripting" => {
      let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
      legacy_scripting.check(directory, repository.name, repository.tags, language_policy.policy_file(catalog))
    }
    "apple-tools" => {
      let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
      apple_tools.check(directory, repository.name, catalog.parent() / "policy/apple-tools.toml")
    }
    "mdtool" => mdtool.check(directory, repository.name, repository.tags, repository.ignored)
    "test-network-isolation" => network_isolation.check(directory, repository.name, repository.tags)
    "platform-support" => platform_support.check(directory, repository.name, repository.tags)
    "pytest-parallel" => pytest_parallel.check(directory, repository.name, repository.tags)
    "no-formatters" => formatters.check(directory, repository.name, repository.tags)
    "make-test-target" => workflow_make.required(directory, repository.name, "test")
    "make-clean-target" => workflow_make.required(directory, repository.name, "clean")
    "make-lint-target" => workflow_make.required(directory, repository.name, "lint")
    "shell-portability" => shell_portability.check(directory, repository.name)
    "workflow-make-targets" => workflow_make.check(directory, repository.name, repository.tags)
    "workflow-script-checkout" => workflow_checkout.check(directory, repository.name)
    "workflow-redundancy" => workflow_redundancy.check(directory, repository.name, repository.tags)
    "fork-workflow-names" => workflows.fork_names(directory, repository.name)
    "gha-settings" | "gha-triggers" => workflow_settings.check(id, directory, repository.name, repository.tags)
    "compile-cache" => compile_cache.check(directory, repository.name)
    "fleet-policy" => fleet_policy.check(directory, repository.name, repository.private)
    "gha-test-workflow" => ci_workflow.check(directory, repository.name, repository.tags)
    "gha-lint-workflow" => lint_workflow.check(directory, repository.name, repository.tags)
    "gha-syntax" => action_policy.check(directory, repository.name, "fork" in repository.tags)
    "gha-macos" => runners.check(id, directory, repository.name, repository.tags)
    "gha-ubuntu" => runners.check(id, directory, repository.name, repository.tags)
    "mirrored-docs" => mirrored_docs.check(directory, repository.name, repository.tags)
    "generated-artifacts" => generated_artifacts.check(directory, repository.name)
    "laputa-rustix" => laputa_rustix.check(directory, repository.name, repository.ignored)
    "audit-lock" => {
      let rows = audit_policy.check(directory, repository.name, repository.tags, repository.ignored, id)?
      Ok(rows + audit_collection.collect_locked(directory, repository.name, repository.tags)?.findings)
    }
    "audit-banned" | "audit-registry" => audit_policy.check(
      directory,
      repository.name,
      repository.tags,
      repository.ignored,
      id,
    )
    "audit-vuln" => audit_collection.vuln_check(
      directory,
      repository.name,
      repository.tags,
      cache.file("audit.json"),
      f"{time.now()}" as Float / 1000.0,
    )
    "audit-upgrades" => {
      if repository.private or "fork" in repository.tags {
        Ok([])
      } else {
        Ok(audit_upgrades.inspect(directory, repository.name, repository.tags, repository.ignored, false)?.findings)
      }
    }
    "mutants-diff-lane" => deslop.check(directory, repository.name, repository.tags)
    "python-network-tests" => python_network.check(directory, repository.name, repository.tags)
    "buildlib-usage" => {
      let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
      let inventory = views.inventory(api.load_catalog(catalog)?)?
      let active = selection.repositories(
        inventory,
        selection.Filters(repos: [], owners: [], tags: [], rules: [], include_private: true),
      )?
      buildlib_usage.check(directory, repository.name, catalog.parent() / "policy/buildlib.toml", active)
    }
    "owned-tool-support" => {
      let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
      guard let policy = ownedpolicy.load(catalog.parent() / "policy/owned-tools.toml") else { |problem|
        return Ok(
          [finding.finding(repository.name, id, "fleet/policy/owned-tools.toml", problem.message, "operational")],
        )
      }
      owned_support.check(directory, repository.name, repository.tags, policy)
    }
    "owned-command-selection" => owned_command_selection.check(directory, repository.name, repository.tags)
    "owned-tool-substitution" => owned_substitution.check(directory, repository.name)
    "registry-sources" => registry_sources.check(
      directory,
      repository.name,
      repository.tags,
      repository.ignored,
      registry_policy.current()?,
    )
    "alpine-apk-repository" => alpine_repository.check(directory, repository.name, repository.tags)
    "rust-toolchain" => rust_toolchain.check(directory, repository.name, repository.tags)
    "cargo-release" => cargo_release.check(directory, repository.name, release_policy.load("cargo")?)
    "npm-release" => npm_release.check(directory, repository.name, release_policy.load("npm")?)
    "typescript-stack" => {
      let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
      typescript_stack.check(directory, repository.name, repository.tags, catalog.parent() / "policy")
    }
    "python-standard" => python_standard.check(directory, repository.name, repository.tags)
    "python-release" => python_release.check(directory, repository.name, release_policy.load("pypi")?)
    "rust-release-profiles" => rust_profiles.check(directory, repository.name, repository.tags)
    "linux-musl-toolchain" => musl_toolchain.check(directory, repository.name, repository.tags, repository.private)
    "binary-release-static" => binary_static.check(directory, repository.name, repository.tags, repository.private)
    "binary-release-notes" => binary_notes.check(directory, repository.name, repository.private)
    "binary-release-standard" => binary_standard.check(
      directory,
      repository.name,
      repository.tags,
      repository.private,
      release_policy.load("binary")?,
    )
    "binary-release-tags" => release_contract.check_tags(
      directory,
      repository.name,
      repository.tags,
      repository.private,
    )
    "release-archive-format" => release_archive.check(directory, repository.name, repository.tags, repository.private)
    "rust-collections" => rust_collections.check(directory, repository.name, repository.tags)
    "owner-gate" => owner_gate.check(directory, repository.name)
    "licensing" => {
      let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
      let inventory = views.inventory(api.load_catalog(catalog)?)?
      let managed = selection.repositories(
        inventory,
        selection.Filters(repos: [], owners: [], tags: [], rules: [], include_private: true),
      )?
      let active = [name for name in managed if intent.field(inventory.get(name)?, "tier").require(Int)? <= 2]
      licensing.check(directory, repository.name, catalog.parent() / "policy/licensing.toml", active)
    }
    "repo-integrity" => Ok(repo_template.integrity(repository.name, directory))
    "repo-template" => repo_template.templates(repository.name, directory, repository.tags)
    else => fail f"no native rule {id}"
  }
}

## Ask one rule's fixer for its plan. A fixer reads the checkout and never writes to it.
export proc plan(
  id: Str,
  directory: Path,
  repository: Repo,
  released: model.Handoff? = null,
) [fs, net, process, env, time, error, io] -> Result[FixPlan, Error] {
  if id == handoff.id {
    guard let target = released else { fail "missing resolved producer release" }
    return handoff.plan(directory, target)
  }

  let rule = find(id)?
  fail f"rule {id} has no fixer" unless rule.fixer
  match id {
    "gha-settings" | "gha-triggers" => workflow_settings.plan(id, directory, repository.name, repository.tags)
    "compile-cache" => compile_cache.plan(directory, repository.name)
    "fleet-policy" => fleet_policy.plan(directory, repository.name, repository.private)
    "gha-test-workflow" => ci_workflow.plan(directory, repository.name, repository.tags)
    "gha-lint-workflow" => lint_workflow.plan(directory, repository.name, repository.tags)
    "gha-syntax" => action_fix.plan(directory, repository.name, "fork" in repository.tags)
    "gha-macos" => runners.plan(id, directory, repository.name, repository.tags)
    "gha-ubuntu" => runners.plan(id, directory, repository.name, repository.tags)
    "generated-artifacts" => generated_artifacts.plan(directory)
    "laputa-rustix" => laputa_rustix.plan(directory, repository.name, repository.tags, repository.ignored)
    "audit-upgrades" => audit_upgrades.plan(directory, repository.name, repository.tags, repository.ignored)
    "buildlib-usage" => {
      let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
      buildlib_usage.plan(directory, repository.name, catalog.parent() / "policy/buildlib.toml")
    }
    "mutants-diff-lane" => deslop.plan(directory, repository.name, repository.tags)
    "owned-command-selection" => owned_command_selection.plan(directory, repository.name, repository.tags)
    "owned-tool-substitution" => owned_substitution.plan(directory, repository.name)
    "registry-sources" => registry_sources.plan(
      directory,
      repository.name,
      repository.tags,
      repository.ignored,
      registry_policy.current()?,
    )
    "alpine-apk-repository" => alpine_repository.plan(directory, repository.tags)
    "rust-toolchain" => rust_toolchain.plan(directory, repository.name, repository.tags)
    "linux-musl-toolchain" => musl_toolchain.plan(directory, repository.name, repository.tags, repository.private)
    "binary-release-static" => binary_static.plan(directory)
    "binary-release-notes" => binary_notes.plan(directory)
    "binary-release-standard" => binary_standard.plan(directory, repository.tags, repository.private)
    "cargo-release" => cargo_release.plan(directory, repository.name)
    "npm-release" => npm_release.plan(directory, release_policy.load("npm")?)
    "typescript-stack" => typescript_stack.plan(directory, repository.name, repository.tags)
    "python-standard" => python_standard.plan(directory, repository.name, repository.tags)
    "python-release" => python_release.plan(directory)
    "rust-release-profiles" => rust_profiles.plan(directory, repository.name, repository.tags)
    "tools-lock" => tools_lock.plan_policy(directory, tools_lock.policy_file())
    else => fail f"rule {id} declares a fixer that is not registered"
  }
}

## Check a written plan before it is committed; each string is one problem.
export proc validate(
  id: Str,
  directory: Path,
  repository: Repo,
  changed: List[Str],
) [fs, process, env, error] -> Result[List[Str], Error] {
  let rule = find(id)?
  return Ok([]) unless rule.validator
  match id {
    "typescript-stack" => typescript_stack.validate(directory, repository.name, repository.tags, changed)
    "python-standard" => Ok(
      [
        row.message
        for row in python_standard.check(directory, repository.name, repository.tags)?
        if row.fixable or row.kind == "operational"
      ],
    )
    "rust-release-profiles" => rust_profiles.validate(directory, repository.name, repository.tags, changed)
    "gha-macos" | "gha-ubuntu" | "gha-settings" | "gha-triggers" | "compile-cache" | "fleet-policy" | "gha-test-workflow" | "gha-lint-workflow" | "gha-syntax" | "buildlib-usage" | "mutants-diff-lane" | "owned-command-selection" | "rust-toolchain" => workflows.validate(
      directory,
      changed,
      "fork" in repository.tags,
    )
    else => fail f"rule {id} declares a validator that is not registered"
  }
}

## Whether a path is inside a rule's declared scope.
## A pattern matches the whole path, and `**/x` also matches `x` at the top level.
export pure allowed(path: Str, patterns: List[Str]) -> Bool {
  for pattern in patterns {
    for candidate in [pattern, @if pattern.starts_with("**/") { [pattern[3..]] } else { [] }] {
      if let Ok(expression) = regex.compile(fnmatch.glob_regex(candidate)) {
        return true when expression.matches(path)
      }
    }
  }

  false
}
