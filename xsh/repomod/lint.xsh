##! Run read-only repository policy checks.

use conventional_commits
use finding
use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views
use rule
use selection

## Reject rules that the native policy engine does not implement.
export pure validate_rules(rules: List[Str]) -> Result[Unit, Error] {
  let available = rule.ids()
  let unsupported = intent.sorted([id for id in set.from(rules) if ! (id in available)])
  fail f"rules not supported by native lint: {unsupported.join(", ")}" unless unsupported.is_empty()
  Ok()
}

pure sort_key(row: finding.Finding) -> Str {
  [row.repository.lower(), row.rule, (row.file ?? "").lower(), row.message].join("\0")
}

## Check the selected native rules that apply to a repository's tags against one canonical checkout.
export proc check(
  repository: Str,
  directory: Path,
  tags: List[Str],
  rules: List[Str],
  private: Bool,
  ignored: List[Str],
) [fs, net, process, env, time, error, io] -> Result[List[finding.Finding], Error] {
  var rows = []
  let target = rule.Repo(name: repository, tags:, private:, ignored:)
  for entry in rule.registry() {
    if entry.id in rules and entry.id not in ignored and rule.applies(entry, tags) {
      rows = rows + rule.check(entry.id, directory, target)?
    }
  }

  Ok(rows)
}

## Evaluate native rules and emit exactly the findings available to this engine.
export proc run_lint(
  data: intent.Object,
  filters: selection.Filters,
  machine: Bool,
  strict: Bool,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  validate_rules(filters.rules)
  let rules = if filters.rules.is_empty() { rule.ids() } else { filters.rules }
  let inventory = views.inventory(data)?
  let selected = selection.repositories(inventory, filters)?
  let client = github.client()
  let remotes = github.metadata(selected, client)?
  var rows = []
  var ignored = []
  let title_repos: List[Str] = collect {
    for name in selected {
      let remote = intent.object_at(remotes, name)?
      let private = intent.field(remote, "private").require(Bool)
      if let Err(_) = private {
        let error_text = intent.field(remote, "error").require(Str) ?? "GitHub did not report it"
        fail f"cannot read the visibility of {name}: {error_text}" when error_text != "repository not found or not accessible"
      }

      continue when (private ?? false) and ! filters.include_private and filters.repos.is_empty()
      let item = inventory.get(name)?
      let override = intent.object_at(item, "overrides")?
      let exclusions = intent.field(override, "ignore").require(List[Str]) ?? []
      if let Ok(reason) = intent.field(override, "ignore_reason").require(Str) {
        ignored = [@ignored, f"ignored {name}: {intent.sorted(exclusions).join(", ")} - {reason}"]
      }

      let directory = checkout.location(data, name)
      if let Ok(root) = directory {
        let tags = intent.field(item, "tags").require(List[Str])?
        rows = rows + check(name, root, tags, rules, private ?? false, exclusions)?
        if "conventional-commits" in rules and "conventional-commits" not in exclusions {
          yield name
        }
      } else if let Err(problem) = directory {
        rows = [
          @rows,
          finding.finding(
            name,
            "repo-integrity",
            null,
            f"cannot resolve canonical checkout: {problem.message}",
            "operational",
          ),
        ]
      }
    }
  }

  if ! title_repos.is_empty() {
    let pulls = github.pull_requests(title_repos, client)?
    for name in title_repos {
      rows += conventional_commits.from_batch(name, pulls)?
    }
  }

  let findings = rows |> sort-by(sort_key) |> collect()
  if machine {
    print (codec.encode("json", findings)?)
  } else {
    var previous = ""
    for row in findings {
      if row.repository != previous {
        if previous != "" { print "" }
        print $row.repository
        previous = row.repository
      }

      let label = if row.file == null { "" } else { row.file + " " }
      print f"    {label}{row.rule} {row.message}"
    }

    for line in ignored { print $line }
    if findings.is_empty() { print "no policy findings" }
  }

  return Ok(2) unless [row for row in findings if row.kind == "operational"].is_empty()
  let errors = [row for row in findings if row.severity == "error" or (strict and row.severity == "warning")]
  Ok(if errors.is_empty() { 0 } else { 1 })
}
