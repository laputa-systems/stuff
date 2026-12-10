##! Native status, owned-tool queries and pin refresh.

use fleet.intent
use pins
use status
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
  help: "Native repomod commands: status, tools (which, coverage, substitute), and pins refresh.",
} {
  if ! arguments.is_empty() { io.write_stderr(f"repomod: unsupported command {arguments[0]}\n") }
  exit 2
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
