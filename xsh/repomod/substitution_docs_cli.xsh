##! Regenerate the policy-derived table in fleet documentation.
use ownedpolicy
use substitution_docs

const usage = "usage: sh fleet/xsh xsh/repomod/substitution_docs_cli.xsh [-h] [--write-docs]\n"
const help = "\nRegenerate the owned-substitutes table in docs/fleet.md from\nfleet/policy/owned-substitutes.toml.\n\noptions:\n  -h, --help    show this help message and exit\n  --write-docs  rewrite docs/fleet.md\n"

pure parse(arguments: List[Str]) -> Result[Bool, Error] {
  var selected = false
  let unknown = collect {
    for item in arguments {
      let parts = item.split("=", maxsplit: 1)
      let name = parts[0]
      let long = name.starts_with("--") and name != "--"
      let is_help = name == "-h" or (long and "--help".starts_with(name))
      let is_write = long and "--write-docs".starts_with(name)
      if is_help or is_write {
        if parts.len() > 1 {
          let flag = if is_help { "--help" } else { "--write-docs" }
          fail f"argument {flag}: ignored explicit argument {ownedpolicy.repr(parts[1])}"
        }

        return Ok(true) when is_help
        selected = true
      } else {
        yield item
      }
    }
  }
  fail f"unrecognized arguments: {unknown.join(" ")}" unless unknown.is_empty()
  fail "the only supported operation is --write-docs" unless selected
  Ok(false)
}

let parsed = parse(args)

if let Err(problem) = parsed {
  io.write_stderr(usage + f"sh fleet/xsh xsh/repomod/substitution_docs_cli.xsh: error: {problem.message}\n")
  exit 2
}

if parsed {
  io.write_stdout(usage + help)
  exit 0
}

let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
let root = catalog.parent().parent()
let result = substitution_docs.update(root / "fleet/policy/owned-substitutes.toml", root / "docs/fleet.md")

if let Err(problem) = result {
  io.write_stderr(f"repomod: {problem.message}\n")
  exit 2
}

print (if result { "docs/fleet.md: updated" } else { "docs/fleet.md: unchanged" })
