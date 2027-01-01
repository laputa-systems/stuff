##! Native repomod operations.

use apply
use ci
use clean
use conventional_commits
use dependency_apks
use dependency_snapshot
use deps
use discover
use dispatch
use fix
use fleet.api
use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views
use gc
use jsonout
use language_inventory
use language_policy
use lint
use loc
use merge
use musl
use ownedpolicy
use pins
use push
use reference
use release
use rule
use selection
use status
use sync
use tools
use topics
use version
use which
use workflows

proc catalog_file() -> Path {
  fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
}

proc policy_scope(catalog: Path) -> Result[Map[Str]] {
  Ok({REPOMOD_CATALOG: f"{path.absolute(catalog)?}"})
}

proc read_catalog(catalog: Path) -> Result[intent.Object] {
  codec.read("toml", catalog)?.require()
}

proc json_output(value: Any) {
  print (codec.encode("json", value)?)
  Ok()
}

cli main(...arguments: List[Str]) [error, io] with {
  name: "repomod",
  help: reference.full,
} {
  if arguments.is_empty() {
    print $reference.full
    return
  }

  if arguments == ["--version"] or arguments == ["version"] {
    io.write_stdout(version.text("repomod", unix.isatty(fd: 1)))
    return
  }

  io.write_stderr(f"repomod: unsupported command {arguments[0]}\n")
  exit 2
}

cli main deps() [error, io] with {
  name: "repomod deps",
  help: reference.deps_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.deps_page + "\n")
  exit 2
}

cli main tools() [error, io] with {
  name: "repomod tools",
  help: reference.tools_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.tools_page + "\n")
  exit 2
}

cli main ci() [error, io] with {
  name: "repomod ci",
  help: reference.ci_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.ci_page + "\n")
  exit 2
}

cli main musl() [error, io] with {
  name: "repomod musl",
  help: reference.musl_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.musl_page + "\n")
  exit 2
}

cli main pins() [error, io] with {
  name: "repomod pins",
  help: reference.pins_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.pins_page + "\n")
  exit 2
}

cli main topics() [error, io] with {
  name: "repomod topics",
  help: reference.topics_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.topics_page + "\n")
  exit 2
}

cli main loc() [error, io] with {
  name: "repomod loc",
  help: reference.loc_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.loc_page + "\n")
  exit 2
}

cli main languages() [error, io] with {
  name: "repomod languages",
  help: reference.languages_page + "\n\nFull reference: repomod -h",
} {
  io.write_stderr(reference.languages_page + "\n")
  exit 2
}

cli main deps snapshot(
  catalog = catalog_file(),
  root = catalog_file().parent().parent(),
  explicit: List[Str] = [],
  tags: List[Str] = [],
  workers = 4,
  strict = false,
) [fs, process, env, error, io] with {
  name: "repomod deps snapshot",
  help: reference.deps_snapshot_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
  },
} {
  let filters = selection.Filters(repos: explicit, owners: [], tags:, rules: [], include_private: true)
  let result = try {
    env (policy_scope(catalog)?) {
      dependency_snapshot.run_inventory(root, api.load_catalog(catalog)?, filters, workers, strict, true)?
    }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps check(
  catalog = catalog_file(),
  root = catalog_file().parent().parent(),
  explicit: List[Str] = [],
  tags: List[Str] = [],
  strict = false,
) [fs, process, env, error, io] with {
  name: "repomod deps check",
  help: reference.deps_check_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
  },
} {
  let filters = selection.Filters(repos: explicit, owners: [], tags:, rules: [], include_private: true)
  let result = try {
    env (policy_scope(catalog)?) {
      dependency_snapshot.run_inventory(root, api.load_catalog(catalog)?, filters, 4, strict, false)?
    }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps diff(root = p".", base = "HEAD", target = "", machine = false) [fs, process, error, io] with {
  name: "repomod deps diff",
  help: reference.deps_diff_page + "\n\nFull reference: repomod -h",
  parameters: {
    base: {
      form: "--from REV",
    },
    target: {
      form: "--to REV",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let revision = if target == "" { null } else { target }
  let result = try { deps.run_diff(root, base, revision, machine)? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }
}

cli main deps ownership(
  root = catalog_file().parent().parent(),
  catalog = catalog_file(),
  explicit: List[Str] = [],
  tags: List[Str] = [],
  include_private = false,
  machine = false,
) [fs, net, process, env, error, io] with {
  name: "repomod deps ownership",
  help: reference.deps_ownership_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let filters = selection.Filters(repos: explicit, owners: [], tags:, rules: [], include_private:)
  let result = try {
    env (policy_scope(catalog)?) { deps.run_ownership(root, api.load_catalog(catalog)?, filters, machine)? }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps enrich(
  root = catalog_file().parent().parent(),
  catalog = catalog_file(),
  offline = false,
  refresh = false,
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod deps enrich",
  help: reference.deps_enrich_page + "\n\nFull reference: repomod -h",
  parameters: {
    machine: {
      form: "--json",
    },
  },
} {
  let result = try {
    env (policy_scope(catalog)?) { deps.run_enrich(root, api.load_catalog(catalog)?, offline, refresh, machine)? }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps apks(write = false) [fs, net, process, env, time, error, io] with {
  name: "repomod deps apks",
  help: reference.deps_apks_page + "\n\nFull reference: repomod -h",
} {
  let catalog = catalog_file()
  let result = try { dependency_apks.run_apks(api.load_catalog(catalog)?, catalog.parent().parent(), write)? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps mirror(
  explicit: List[Str] = [],
  tags: List[Str] = [],
  workers = 8,
  dry_run = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod deps mirror",
  help: reference.deps_mirror_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
  },
} {
  let filters = selection.Filters(repos: explicit, owners: [], tags:, rules: [], include_private: false)
  let result = try { deps.run_mirror(api.load_catalog(catalog_file())?, filters, dry_run, workers)? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps render(
  root = catalog_file().parent().parent(),
  catalog = catalog_file(),
  explicit: List[Str] = [],
  tags: List[Str] = [],
  include_private = false,
  output = ".work/dependencies/dashboard",
  with_status = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod deps render",
  help: reference.deps_render_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
    with_status: {
      form: "--status",
    },
  },
} {
  let filters = selection.Filters(repos: explicit, owners: [], tags:, rules: [], include_private:)
  let result = try {
    env (policy_scope(catalog)?) { deps.run_render(root, api.load_catalog(catalog)?, filters, output, with_status)? }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps report(
  root = catalog_file().parent().parent(),
  catalog = catalog_file(),
  explicit: List[Str] = [],
  tags: List[Str] = [],
  include_private = false,
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod deps report",
  help: reference.deps_report_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let filters = selection.Filters(repos: explicit, owners: [], tags:, rules: [], include_private:)
  let result = try {
    env (policy_scope(catalog)?) { deps.run_report(root, api.load_catalog(catalog)?, filters, machine)? }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main deps why(
  package: Str,
  root = p".",
  catalog = catalog_file(),
  explicit: List[Str] = [],
  tags: List[Str] = [],
  include_private = false,
  max_paths = 20,
  machine = false,
) [fs, net, process, env, error, io] with {
  name: "repomod deps why",
  help: reference.deps_why_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let filters = selection.Filters(repos: explicit, owners: [], tags:, rules: [], include_private:)
  let result = try {
    env (policy_scope(catalog)?) {
      deps.run_why(root, api.load_catalog(catalog)?, filters, package, max_paths, machine)?
    }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

proc rule_failure(problem: Error) [error, io] {
  io.write_stderr(f"repomod: {problem.message}\n")
  exit 2
}

cli main rule list() [error, io] with {
  name: "repomod rule list",
  help: "Print the native rule registry as JSON.",
} {
  json_output(rule.registry())
}

cli main rule titles() [error, io] with {
  name: "repomod rule titles",
  help: "Check a JSON batch of observed pull request titles on standard input.",
} {
  let observations = json.decode(io.stdin_text()?)?.require(github.Pulls)?
  json_output({name: conventional_commits.from_batch(name, observations)? for name in observations.rows.keys()})
}

type WorkflowRequest = {operation: Str, checkout: Str, repository: Str, fork: Bool, changed: List[Str]}

cli main rule workflows() [fs, process, env, error, io] with {
  name: "repomod rule workflows",
  help: "Read a JSON request to list action files, lint them, or validate a changed set.",
} {
  let request = json.decode(io.stdin_text()?)?.require(WorkflowRequest)?
  let root = fp"{request.checkout}"
  if request.operation == "validate" {
    json_output(workflows.validate(root, request.changed, request.fork)?)
  } else {
    fail "expected files, lint or validate" unless request.operation in ["files", "lint"]
    let files = workflows.action_files(root, request.repository, request.fork)?
    if request.operation == "files" or files.paths.is_empty() {
      json_output(files)
    } else {
      let diagnostics = workflows.lint(root, request.repository, files.paths)?
      json_output({paths: files.paths, problems: files.problems + diagnostics})
    }
  }
}

cli main rule check(
  id: Str,
  name: Str,
  checkout: Path,
  tags: List[Str] = [],
  private = false,
  ignored: List[Str] = [],
) [fs, net, process, env, time, error, io] with {
  name: "repomod rule check",
  help: "Run one native rule's check against a checkout and print its findings as JSON.",
  parameters: {
    id: {
      form: "--rule RULE",
    },
    name: {
      form: "--repository NAME",
    },
    checkout: {
      form: "--checkout PATH",
    },
    ignored: {
      form: "--ignore RULE",
    },
    tags: {
      form: "--tag TAG",
    },
  },
} {
  let result = try { rule.check(id, checkout, rule.Repo(name:, tags:, private:, ignored:))? }
  if let Err(problem) = result { rule_failure(problem) }
  json_output(result?)
}

cli main rule plan(
  id: Str,
  name: Str,
  checkout: Path,
  tags: List[Str] = [],
  private = false,
  ignored: List[Str] = [],
) [fs, net, process, env, time, error, io] with {
  name: "repomod rule plan",
  help: "Print one native rule's fix plan (path to new contents) as JSON.",
  parameters: {
    id: {
      form: "--rule RULE",
    },
    name: {
      form: "--repository NAME",
    },
    checkout: {
      form: "--checkout PATH",
    },
    tags: {
      form: "--tag TAG",
    },
    ignored: {
      form: "--ignore RULE",
    },
  },
} {
  let result = try { rule.plan(id, checkout, rule.Repo(name:, tags:, private:, ignored:))? }
  if let Err(problem) = result { rule_failure(problem) }
  json_output(result?)
}

cli main rule validate(
  id: Str,
  name: Str,
  checkout: Path,
  tags: List[Str] = [],
  changed: List[Str] = [],
) [fs, process, env, error, io] with {
  name: "repomod rule validate",
  help: "Run one native rule's validation over changed paths and print the errors as JSON.",
  parameters: {
    id: {
      form: "--rule RULE",
    },
    name: {
      form: "--repository NAME",
    },
    checkout: {
      form: "--checkout PATH",
    },
    tags: {
      form: "--tag TAG",
    },
    changed: {
      form: "--changed PATH",
    },
  },
} {
  let result = try { rule.validate(id, checkout, rule.Repo(name:, tags:, private: false, ignored: []), changed)? }
  if let Err(problem) = result { rule_failure(problem) }
  json_output(result?)
}

cli main rule apply(
  id: Str,
  name: Str,
  checkout: Path,
  tags: List[Str] = [],
  private = false,
  ignored: List[Str] = [],
) [fs, net, process, env, time, error, io] with {
  name: "repomod rule apply",
  help: "Plan, write, validate and commit one native rule's fix in a checkout; print the outcome as JSON.",
  parameters: {
    id: {
      form: "--rule RULE",
    },
    name: {
      form: "--repository NAME",
    },
    checkout: {
      form: "--checkout PATH",
    },
    ignored: {
      form: "--ignore RULE",
    },
    tags: {
      form: "--tag TAG",
    },
  },
} {
  let result = try { apply.apply(checkout, rule.Repo(name:, tags:, private:, ignored:), id)? }
  if let Err(problem) = result { rule_failure(problem) }
  json_output(result?)
}

cli main fix(
  catalog = catalog_file(),
  dry_run = false,
  explicit: List[Str] = [],
  owners: List[Str] = [],
  tags: List[Str] = [],
  rules: List[Str] = [],
  workers = 4,
  no_mirror = false,
  no_auto_merge = false,
  max_pull_requests = 8,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "repomod fix",
  help: reference.fix_page + "\n\nFull reference: repomod -h",
  parameters: {
    explicit: {
      form: "--repo REPO",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    rules: {
      form: "--rule RULE",
    },
  },
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: --workers must be at least one\n")
    exit 2
  }
  if ! dry_run and (! owners.is_empty() or ! repos.is_empty()) {
    io.write_stderr("repomod: --owner and positional repositories require --dry-run\n")
    exit 2
  }

  let result = try {
    env (policy_scope(catalog)?) {
      fix.run_fix(
        api.load_catalog(catalog)?,
        selection.Filters(repos: repos + explicit, owners:, tags:, rules:, include_private: true),
        workers,
        dry_run,
        ! no_mirror,
        ! no_auto_merge,
        max_pull_requests,
      )?
    }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

cli main release(
  catalog = catalog_file(),
  dry_run = false,
  explicit: List[Str] = [],
  owners: List[Str] = [],
  tags: List[Str] = [],
  machine = false,
  workers = 4,
  outcomes = "",
  propagate = false,
  consumers: List[Str] = [],
  no_auto_merge = false,
  no_mirror = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "repomod release",
  help: reference.release_page + "\n\nFull reference: repomod -h",
  parameters: {
    consumers: {
      form: "--consumer REPO",
    },
    explicit: {
      form: "--repo REPO",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    machine: {
      form: "--json",
    },
  },
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: release: --workers must be at least one; see repomod release -h\n")
    exit 2
  }

  if propagate and explicit.is_empty() {
    io.write_stderr("repomod: release: --propagate requires --repo; see repomod release -h\n")
    exit 2
  }

  if ! propagate and (! consumers.is_empty() or no_auto_merge or no_mirror) {
    io.write_stderr(
      "repomod: release: --consumer, --no-mirror and --no-auto-merge require --propagate; see repomod release -h\n",
    )
    exit 2
  }

  if propagate and dry_run {
    io.write_stderr("repomod: release: --propagate cannot be combined with --dry-run\n")
    exit 2
  }

  let propagation = if propagate {
    dispatch.Propagation(consumers:, workers:, mirror: ! no_mirror, auto_merge: ! no_auto_merge)
  } else {
    null
  }
  let preflight_only = ! owners.is_empty() or ! repos.is_empty() or machine
  if ! dry_run and preflight_only {
    io.write_stderr("repomod: release: these options require a supported native dry-run invocation\n")
    exit 2
  }

  let filters = selection.Filters(repos: repos + explicit, owners:, tags:, rules: [], include_private: true)
  let result = try {
    env (policy_scope(catalog)?) {
      let data = api.load_catalog(catalog)?
      if dry_run {
        release.run_release(data, filters, machine)?
      } else {
        dispatch.run_dispatch(data, filters, outcomes, propagation)?
      }
    }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

proc selected(data: intent.Object, repos: List[Str], tags: List[Str]) -> Result[List[Str]] {
  let filters = selection.Filters(repos:, owners: [], tags:, rules: [], include_private: true)
  selection.repositories(views.inventory(data)?, filters)
}

proc maintenance(data: intent.Object, repos: List[Str], tags: List[Str]) -> Result[List[Str]] {
  let inventory = views.inventory(data)?
  let filters = selection.Filters(repos:, owners: [], tags:, rules: [], include_private: true)
  selection.tiered(inventory, selection.repositories(inventory, filters)?, .Maintenance, ! repos.is_empty())
}

cli main clean(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  dry_run = false,
  workers = 4,
) [fs, process, env, error, io] with {
  name: "repomod clean",
  help: reference.clean_page + "\n\nFull reference: repomod -h",
  parameters: {repos: {form: "--repo REPO"}, tags: {form: "--tag TAG"}},
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: --workers must be at least one\n")
    exit 2
  }
  let result = try {
    let data = api.load_catalog(catalog)?
    clean.run_clean(data, maintenance(data, repos, tags)?, dry_run, workers)?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main gc(catalog = catalog_file(), dry_run = false, force = false, workers = 4) [fs, process, env, error, io] with {
  name: "repomod gc",
  help: reference.gc_page + "\n\nFull reference: repomod -h",
} {
  let result = try { gc.collect(api.load_catalog(catalog)?, dry_run, force, workers)? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let rows = result?
  for row in rows { print f"{row.repository}: {row.action}: {row.message}" }
  if rows.is_empty() { print "no unreferenced checkouts" }
  exit 1 unless [row for row in rows if row.failed].is_empty()
}

proc ci_work() -> Result[Path] {
  Ok(path.absolute(catalog_file().parent().parent() / ".work" / "ci-report")?)
}

proc ci_dataset(data: List[Path]) -> Result[ci.Dataset] {
  let source = if data.is_empty() { ci.latest_dataset(ci_work()? / "data")? } else { data[-1] }
  ci.load_dataset(source)
}

pure last_number(values: List[Int]) -> Int? {
  if values.is_empty() { null } else { values[-1] }
}

cli main ci rank(
  data: List[Path] = [],
  days: List[Int] = [],
  limits: List[Int] = [],
  machine = false,
) [fs, env, time, error, io] with {
  name: "repomod ci rank",
  help: reference.ci_rank_page + "\n\nFull reference: repomod -h",
  parameters: {
    data: {
      form: "--data PATH",
    },
    days: {
      form: "--days N",
    },
    limits: {
      form: "--limit N",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let result = try {
    let dataset = ci_dataset(data)?
    let rows = ci.displayed(ci.rank(dataset, last_number(days)), last_number(limits))
    if machine { json_output(ci.rank_json(dataset, rows)?) } else { io.write_stdout(ci.render_rank(rows)?) }
  }
  if let Err(problem) = result { rule_failure(problem) }
}

cli main ci snapshot(data: List[Path] = [], days: List[Int] = []) [fs, env, time, error, io] with {
  name: "repomod ci snapshot",
  help: reference.ci_snapshot_page + "\n\nFull reference: repomod -h",
  parameters: {data: {form: "--data PATH"}, days: {form: "--days N"}},
} {
  let result = try {
    let dataset = ci_dataset(data)?
    let window = last_number(days)
    let snapshot = ci.snapshot(dataset, ci.rank(dataset, window), window)?
    let target = catalog_file().parent() / "ci" / "v1" / "index.json"
    target.parent().mkdir()
    target.write_atomic(jsonout.sorted_value(snapshot, 0)? + "\n")
    print "wrote fleet/ci/v1/index.json"
  }
  if let Err(problem) = result { rule_failure(problem) }
}

cli main ci check(
  baseline: Path,
  data: List[Path] = [],
  snapshots: List[Path] = [],
  acknowledge_queueing = false,
) [fs, env, time, error, io] with {
  name: "repomod ci check",
  help: reference.ci_check_page + "\n\nFull reference: repomod -h",
  parameters: {
    baseline: {
      form: "--baseline PATH",
    },
    data: {
      form: "--data PATH",
    },
    snapshots: {
      form: "--current-snapshot PATH",
    },
  },
} {
  guard snapshots.is_empty() or data.is_empty() else {
    io.write_stderr("repomod: --current-snapshot and --data are mutually exclusive\n")
    exit 2
  }
  let result = try {
    let prior = ci.load_snapshot(baseline)?
    let rows = if snapshots.is_empty() {
      ci.check(prior, ci.rank(ci_dataset(data)?, null))
    } else {
      ci.check_snapshots(prior, ci.load_snapshot(snapshots[-1])?)
    }
    ci.render_check(rows, acknowledge_queueing)?
  }
  if let Err(problem) = result { rule_failure(problem) }
  let report = result?
  io.write_stdout(report.stdout)
  io.write_stderr(report.stderr)
  exit report.status
}

cli main ci steps(
  repo: Str,
  data: List[Path] = [],
  days: List[Int] = [],
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod ci steps",
  help: reference.ci_steps_page + "\n\nFull reference: repomod -h",
  parameters: {
    repo: {
      form: "--repo REPO",
    },
    data: {
      form: "--data PATH",
    },
    days: {
      form: "--days N",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let result = try {
    let rows = ci.rank(ci_dataset(data)?, last_number(days))
    let matches = [row for row in rows if row.repository == repo]
    if matches.is_empty() { null } else { ci.steps(github.client(), matches[0])? }
  }
  if let Err(problem) = result { rule_failure(problem) }
  guard let report = result? else {
    io.write_stderr(f"repomod: no default-branch CI for {repo} in the dataset\n")
    exit 1
  }
  if machine { json_output(ci.steps_json(report)) } else { io.write_stdout(ci.render_steps(report)?) }
}

cli main ci refresh(days = 7, html = false) [fs, process, env, time, error, io] with {
  name: "repomod ci refresh",
  help: reference.ci_refresh_page + "\n\nFull reference: repomod -h",
} {
  guard days > 0 else {
    io.write_stderr("repomod: --days must be positive\n")
    exit 2
  }
  let result = try {
    let data = api.load_catalog(catalog_file())?
    let names = selected(data, [], [])?
    let override = e"CI_REPORT_REPO" ?? ""
    let collector = if override != "" {
      path.absolute(fp"{override}")?
    } else {
      let name = "joshuarli/github-actions-report"
      checkout.location(data, selected(data, [name], [])?[0])?
    }
    let script = collector / "src" / "cli.mts"
    ci.refresh(script, names, ci_work()?, days, html, time.now(), p"node")?
  }
  if let Err(problem) = result { rule_failure(problem) }
  print f"wrote {result?}"
}

cli main musl build(platform: Str, output = p".work/oci/musl") [fs, process, env, error, io] with {
  name: "repomod musl build",
  help: reference.musl_build_page + "\n\nFull reference: repomod -h",
  parameters: {platform: {form: "--platform PLATFORM"}},
} {
  guard platform in ["linux/amd64", "linux/arm64"] else {
    io.write_stderr("repomod: --platform must be linux/amd64 or linux/arm64\n")
    exit 2
  }
  guard let code = musl.run_build(catalog_file().parent().parent(), platform, output) else { |problem|
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }
  exit code
}

cli main merge(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  dry_run = false,
  workers = 4,
) [fs, net, process, env, time, error, io] with {
  name: "repomod merge",
  help: reference.merge_page + "\n\nFull reference: repomod -h",
  parameters: {repos: {form: "--repo REPO"}, tags: {form: "--tag TAG"}},
} {
  let result = try {
    let data = api.load_catalog(catalog)?
    merge.run_merge(maintenance(data, repos, tags)?, dry_run, workers)?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main discover(
  catalog = catalog_file(),
  owners: List[Str] = [],
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod discover",
  help: reference.discover_page + "\n\nFull reference: repomod -h",
  parameters: {owners: {form: "--owner OWNER"}, machine: {form: "--json"}},
} {
  guard let report = discover.collect(catalog, owners, github.client()) else { |problem|
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }
  if machine { json_output(report) } else { print discover.render(report) }
}

cli main loc snapshot(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  workers = 4,
  strict = false,
) [fs, process, env, time, error, io] with {
  name: "repomod loc snapshot",
  help: reference.loc_snapshot_page + "\n\nFull reference: repomod -h",
  parameters: {repos: {form: "--repo REPO"}, tags: {form: "--tag TAG"}},
} {
  guard let binary = process.which("loc") else {
    io.write_stderr(
      "repomod loc: `loc` is required; build it with `cargo install --path .` in ~/repos/loc (see https://github.com/joshuarli/loc)\n",
    )
    exit 2
  }
  let offered = run.capture --text --timeout=30s $binary revisions --help
  if ! offered.status.ok {
    io.write_stderr(
      f"repomod loc: {binary} has no `revisions` command; update ~/repos/loc and run `cargo install --path .` there\n",
    )
    exit 2
  }
  let result = try {
    let data = api.load_catalog(catalog)?
    let names = selected(data, repos, tags)?
    let filtered = ! repos.is_empty() or ! tags.is_empty()
    let now = time.now()
    let today = time.to_calendar_ms(now, utc: true)?
    let window = loc.Window(
      since: loc.history_start(today.year, today.month),
      through: time.format_ms(now, "%Y-%m-%d", utc: true)?,
    )
    loc.snapshot(data, names, catalog.parent() / "loc" / "v1", filtered, workers, window)?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let report = result?
  let rows = report.repositories
  let errors = [item for item in rows if item.state != .Complete]
  let failed = [item for item in errors if item.state == .Failed].len()
  print f"{rows.len()} repositories: complete {rows.len() - errors.len()}, failed {failed}, unavailable {errors.len() - failed}"
  for item in errors { print f"{item.repository}: {item.error ?? "unknown error"}" }
  if report.written.is_empty() {
    print "line counts are current"
  } else {
    print f"wrote {report.written.len()} files"
  }

  if ! report.deleted.is_empty() { print f"deleted {report.deleted.len()} stale files" }
  exit 1 when strict and ! errors.is_empty()
}

cli main languages snapshot(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  workers = 4,
  strict = false,
) [fs, process, env, error, io] with {
  name: "repomod languages snapshot",
  help: reference.languages_snapshot_page + "\n\nFull reference: repomod -h",
  parameters: {repos: {form: "--repo REPO"}, tags: {form: "--tag TAG"}},
} {
  let result = try {
    let data = api.load_catalog(catalog)?
    let inventory = views.inventory(data)?
    let chosen: List[language_inventory.Repository] = [
      language_inventory.Repository(name:, tags: intent.field(inventory.get(name)?, "tags").require()?)
      for name in selected(data, repos, tags)?
    ]
    let policy = language_policy.load(language_policy.policy_file(catalog))?
    env (policy_scope(catalog)?) {
      language_inventory.snapshot(
        data,
        chosen,
        policy,
        catalog.parent() / "languages" / "v1",
        ! repos.is_empty() or ! tags.is_empty(),
        workers,
      )?
    }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let report = result?
  let rows = report.repositories
  let errors = [item for item in rows if item.state != .Complete]
  let failed = [item for item in errors if item.state == .Failed].len()
  let incomplete = [item for item in errors if item.state == .Incomplete].len()
  print f"{rows.len()} repositories: complete {rows.len() - errors.len()}, incomplete {incomplete}, failed {failed}, unavailable {errors.len() - failed - incomplete}"
  for item in errors { print f"{item.repository}: {item.error ?? "unknown error"}" }
  if report.written.is_empty() {
    print "language inventory is current"
  } else {
    print f"wrote {report.written.len()} files"
  }

  if ! report.deleted.is_empty() { print f"deleted {report.deleted.len()} stale files" }
  exit 1 when strict and ! errors.is_empty()
}

cli main languages summary(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  everything = false,
  machine = false,
) [fs, error, io] with {
  name: "repomod languages summary",
  help: reference.languages_summary_page + "\n\nFull reference: repomod -h",
  parameters: {
    repos: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
    everything: {
      form: "--all",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let result = try {
    let data = api.load_catalog(catalog)?
    language_inventory.read(catalog.parent() / "languages" / "v1", selected(data, repos, tags)?)?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let rows = result?
  if machine {
    json_output([{repository: row.repository, state: loc.state_text(row.state), totals: row.totals} for row in rows])
  } else {
    for line in language_inventory.summary(rows, everything) { print $line }
  }
}

proc topic_command(catalog: Path, repos: List[Str], tags: List[Str], workers: Int, apply_changes: Bool) -> Result[Int] {
  let data = api.load_catalog(catalog)?
  let inventory = views.inventory(data)?
  let filters = selection.Filters(repos:, owners: [], tags:, rules: [], include_private: true)
  let matched = selection.repositories(inventory, filters)?
  let names = if apply_changes { selection.tiered(inventory, matched, .Maintenance, ! repos.is_empty())? } else { matched }
  var targets = {
    name: intent.field(inventory.get(name)?, "tags").require(List[Str])?
    for name in names
  }
  topics.run_topics(github.client(), targets, apply_changes, workers)
}

cli main topics diff(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  workers = 4,
) [fs, net, env, time, error, io] with {
  name: "repomod topics diff",
  help: reference.topics_diff_page + "\n\nFull reference: repomod -h",
  parameters: {repos: {form: "--repo REPO"}, tags: {form: "--tag TAG"}},
} {
  let result = topic_command(catalog, repos, tags, workers, false)
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main topics apply(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  workers = 4,
) [fs, net, env, time, error, io] with {
  name: "repomod topics apply",
  help: reference.topics_apply_page + "\n\nFull reference: repomod -h",
  parameters: {repos: {form: "--repo REPO"}, tags: {form: "--tag TAG"}},
} {
  let result = topic_command(catalog, repos, tags, workers, true)
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main push(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  workers = 4,
) [fs, process, env, error, io] with {
  name: "repomod push",
  help: reference.push_page + "\n\nFull reference: repomod -h",
  parameters: {repos: {form: "--repo REPO"}, tags: {form: "--tag TAG"}},
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: --workers must be at least one\n")
    exit 2
  }

  let result = try {
    let data = api.load_catalog(catalog)?
    push.run_push(data, maintenance(data, repos, tags)?, workers)?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  exit result?
}

cli main sync(
  catalog = catalog_file(),
  dry_run = false,
  keep_archived = false,
  machine = false,
  workers = 4,
) [fs, net, process, env, error, io] with {
  name: "repomod sync",
  help: reference.sync_page + "\n\nFull reference: repomod -h",
  parameters: {machine: {form: "--json"}},
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: jobs must be at least one\n")
    exit 2
  }

  let result = try {
    sync.run_sync(
      api.load_catalog(catalog)?,
      catalog,
      sync.Options(dry: dry_run, keep_archived:, machine:, workers:),
    )?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

cli main checkouts(catalog = catalog_file(), workers = 4, ...repos: List[Str]) [fs, net, process, env, error, io] with {
  name: "repomod checkouts",
  help: "Synchronize the named checkouts for a fix or release; results other than current go to stderr.",
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: checkouts: --workers must be at least one\n")
    exit 2
  }

  let result = try { sync.run_checkouts(api.load_catalog(catalog)?, repos, workers, github.client())? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

cli main lint(
  catalog = catalog_file(),
  checkout_path = "",
  explicit: List[Str] = [],
  owners: List[Str] = [],
  tags: List[Str] = [],
  rules: List[Str] = [],
  include_private = false,
  workers = 16,
  machine = false,
  strict = false,
  ...repos: List[Str],
) [fs, net, process, env, time, error, io] with {
  name: "repomod lint",
  help: reference.lint_page + "\n\nFull reference: repomod -h",
  parameters: {
    checkout_path: {
      form: "--checkout PATH",
    },
    explicit: {
      form: "--repo REPO",
    },
    owners: {
      form: "--owner OWNER",
    },
    tags: {
      form: "--tag TAG",
    },
    rules: {
      form: "--rule RULE",
    },
    machine: {
      form: "--json",
    },
  },
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: --workers must be at least one\n")
    exit 2
  }

  let filters = selection.Filters(repos: repos + explicit, owners:, tags:, rules:, include_private:)
  let override = if checkout_path == "" { null } else { fp"{checkout_path}" }
  let result = try {
    env (policy_scope(catalog)?) {
      lint.run_lint(api.load_catalog(catalog)?, filters, machine, strict, workers, override)?
    }?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

cli main status(
  catalog = catalog_file(),
  repos: List[Str] = [],
  tags: List[Str] = [],
  checkout_path = "",
  offline = false,
  include_private = false,
  refresh = false,
  dirty = false,
  failed = false,
  details = false,
  machine = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod status",
  help: reference.status_page + "\n\nFull reference: repomod -h",
  parameters: {
    repos: {
      form: "--repo REPO",
    },
    tags: {
      form: "--tag TAG",
    },
    checkout_path: {
      form: "--checkout PATH",
    },
    machine: {
      form: "--json",
    },
  },
} {
  let result = try {
    let override = if checkout_path == "" { null } else { fp"{checkout_path}" }
    let filters = selection.Filters(repos:, owners: [], tags:, rules: [], include_private:)
    let report = status.collect(
      read_catalog(catalog)?,
      status.Options(filters:, offline:, refresh:, checkout_override: override),
    )?
    let rows = [row for row in report.rows if status.matches(row, dirty, failed)]
    if machine {
      json_output(rows)
    } else {
      status.render(rows, report.checks, details)
    }
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  Ok()
}

cli main tools substitute(name: Str, catalog = catalog_file(), machine = false) [fs, env, error, io] with {
  name: "repomod tools substitute",
  help: reference.tools_substitute_page + "\n\nFull reference: repomod -h",
  parameters: {machine: {form: "--json"}},
} {
  let source = fp"{catalog.parent()}/policy/owned-substitutes.toml"
  let matches = tools.substitute(source.read_text()?, name)?
  if machine {
    json_output(matches)
  } else {
    for item in matches { print f"{item.producer}\t{item.kind}\t{item.matched}" }
  }

  if matches.is_empty() {
    io.write_stderr(f"repomod: no owned substitute for '{name}'\n")
    exit 1
  }

  Ok()
}

cli main tools which(command_name: Str, catalog = catalog_file(), machine = false) [fs, process, env, error, io] with {
  name: "repomod tools which",
  help: reference.tools_which_page + "\n\nFull reference: repomod -h",
  parameters: {machine: {form: "--json"}},
} {
  let result = try {
    let data = api.load_catalog(catalog)?
    let policy = ownedpolicy.load(fp"{catalog.parent()}/policy/owned-tools.toml")?
    which.resolve(data, policy, command_name)?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let report = result?
  if machine {
    print which.render_json(report)
  } else {
    for line in which.render_text(report) { print $line }
  }

  exit 1 unless report.status == "owned"
  Ok()
}

cli main tools coverage(catalog = catalog_file(), machine = false) [fs, process, env, error, io] with {
  name: "repomod tools coverage",
  help: reference.tools_coverage_page + "\n\nFull reference: repomod -h",
  parameters: {machine: {form: "--json"}},
} {
  let result = try {
    let data = api.load_catalog(catalog)?
    let policy = ownedpolicy.load(fp"{catalog.parent()}/policy/owned-tools.toml")?
    let found = tools.installed(data, policy)?
    {rows: tools.coverage(data, policy, found.repositories)?, problem: found.problem}
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let report = result?
  if machine {
    print tools.coverage_json(report.rows)
  } else {
    for row in report.rows { print f"{row.repository}: {row.state}: {row.detail}" }
    if let problem = report.problem {
      print f"installer inventory unavailable: {problem}"
    }
  }

  exit 1 when report.problem != null or ! tools.all_covered(report.rows)
  Ok()
}

cli main pins refresh(
  catalog = catalog_file(),
  only = "",
  check_only = false,
) [fs, net, process, env, time, error, io] with {
  name: "repomod pins refresh",
  help: reference.pins_refresh_page + "\n\nFull reference: repomod -h",
  parameters: {check_only: {form: "--check"}},
} {
  let code = pins.refresh(fp"{catalog.parent()}/policy", only, check_only)?
  exit code
}
