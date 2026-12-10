##! Native repomod operations.

use deps
use fix
use fleet.api
use fleet.intent
use lint
use pins
use release
use status
use sync
use tools

proc catalog_file() -> Path {
  fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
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
  help: "Native repomod commands: status, sync, lint, fix, release, deps (diff, why), tools, and pins refresh.",
} {
  if ! arguments.is_empty() { io.write_stderr(f"repomod: unsupported command {arguments[0]}\n") }
  exit 2
}

cli main deps diff(root = p".", base = "HEAD", target = "", machine = false) [fs, process, error, io] with {
  name: "repomod deps diff",
  help: "Compare tracked dependency inventories at Git revisions.",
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
  help: "Explain why a package appears in the tracked dependency inventory.",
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
  let filters = lint.Filters(repos: explicit, owners: [], tags:, rules: [], include_private:)
  let result = try { deps.run_why(root, api.load_catalog(catalog)?, filters, package, max_paths, machine)? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

cli main fix(
  catalog = catalog_file(),
  dry_run = false,
  explicit: List[Str] = [],
  owners: List[Str] = [],
  tags: List[Str] = [],
  rules: List[Str] = [],
  workers = 4,
  ...repos: List[Str],
) [fs, env, error, io] with {
  name: "repomod fix",
  help: "Validate fix selection. No native rules currently define a fixer.",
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
  let _ = dry_run
  let result = try {
    fix.preflight(
      api.load_catalog(catalog)?,
      lint.Filters(repos: repos + explicit, owners:, tags:, rules:, include_private: true),
    )?
  }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }
}

cli main release(
  catalog = catalog_file(),
  dry_run = false,
  explicit: List[Str] = [],
  owners: List[Str] = [],
  tags: List[Str] = [],
  machine = false,
  ...repos: List[Str],
) [fs, net, process, env, error, io] with {
  name: "repomod release",
  help: "Plan releases without dispatching workflows (requires --dry-run).",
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
    machine: {
      form: "--json",
    },
  },
} {
  guard dry_run else {
    io.write_stderr("repomod: native release requires --dry-run; no workflow was dispatched\n")
    exit 2
  }
  let filters = lint.Filters(repos: repos + explicit, owners:, tags:, rules: [], include_private: true)
  let result = try { release.run_release(api.load_catalog(catalog)?, filters, machine)? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

cli main sync(catalog = catalog_file(), dry_run = false, workers = 4) [fs, net, process, env, error, io] with {
  name: "repomod sync",
  help: "Synchronize checkouts, or report plans with --dry-run.",
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: jobs must be at least one\n")
    exit 2
  }

  let result = try { sync.run_sync(api.load_catalog(catalog)?, dry_run)? }
  if let Err(problem) = result {
    io.write_stderr(f"repomod: {problem.message}\n")
    exit 2
  }

  let code = result?
  exit code
}

cli main lint(
  catalog = catalog_file(),
  explicit: List[Str] = [],
  owners: List[Str] = [],
  tags: List[Str] = [],
  rules: List[Str] = [],
  include_private = false,
  workers = 16,
  machine = false,
  strict = false,
  ...repos: List[Str],
) [fs, net, env, error, io] with {
  name: "repomod lint",
  help: "Check native repository policies (repo-integrity and repo-template).",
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
    machine: {
      form: "--json",
    },
  },
} {
  guard workers >= 1 else {
    io.write_stderr("repomod: --workers must be at least one\n")
    exit 2
  }

  let filters = lint.Filters(repos: repos + explicit, owners:, tags:, rules:, include_private:)
  let result = try { lint.run_lint(api.load_catalog(catalog)?, filters, machine, strict)? }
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
  help: "Show repository status and cached observations.",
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
    fail "--offline and --refresh cannot be combined" when offline and refresh
    let override = if checkout_path == "" { null } else { fp"{checkout_path}" }
    let filters: status.Selection = status.Selection(repos:, tags:, include_private:)
    let rows = status.collect(read_catalog(catalog)?, filters, offline, override)?
    let selected = [row for row in rows if status.matches(row, dirty, failed)]
    if machine {
      json_output(selected)
    } else {
      status.render(selected, details)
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
  help: "Find owned substitutes for a package, action, URL or label.",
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
  help: "Resolve a command to its producer without running the executable.",
  parameters: {machine: {form: "--json"}},
} {
  let policy = codec.read("toml", fp"{catalog.parent()}/policy/owned-tools.toml")?.require(intent.Object)?
  let found = tools.which(read_catalog(catalog)?, policy, command_name)?
  let state = intent.field(found, "status").require(Str)?
  if machine {
    json_output(found)
  } else {
    print f"{command_name}: {state}"
    for key in ["repository", "url", "upstream", "backlog", "procedure"] {
      if let Ok(value) = intent.field(found, key).require(Str) {
        print f"  {key}: {value}"
      }
    }

    if let Ok(producers) = intent.field(found, "producers").require(List[Str]) {
      print f"  producers: {producers.join(", ")}"
    }
  }

  exit 1 when state != "owned"
  Ok()
}

cli main tools coverage(catalog = catalog_file(), machine = false) [fs, process, env, error, io] with {
  name: "repomod tools coverage",
  help: "Report static owned-tool support declarations.",
  parameters: {machine: {form: "--json"}},
} {
  let policy = codec.read("toml", fp"{catalog.parent()}/policy/owned-tools.toml")?.require(intent.Object)?
  let data = read_catalog(catalog)?
  let rows = tools.coverage(data, policy)?
  let installer_error = tools.missing_installer(data, policy)?
  if machine {
    json_output(rows)
  } else {
    for row in rows { print f"{row.repository}: {row.state}: {row.detail}" }
    if installer_error != null {
      print f"installer inventory unavailable: {installer_error}"
    }
  }

  exit 1 when installer_error != null
  exit 1 unless [row for row in rows if ! (row.state in ["implemented", "not-applicable"])].is_empty()
  Ok()
}

cli main pins refresh(catalog = catalog_file(), only = "", check_only = false) [fs, net, env, error, io] with {
  name: "repomod pins refresh",
  help: "Refresh approved pins or report drift without writing.",
  parameters: {check_only: {form: "--check"}},
} {
  let code = pins.refresh(fp"{catalog.parent()}/policy", only, check_only)?
  exit code
}
