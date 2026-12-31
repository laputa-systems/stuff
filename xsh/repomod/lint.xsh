##! Run read-only repository policy checks.

use audit_upgrades
use conventional_commits
use dependency_convergence
use finding
use fleet.checkout
use fleet.github
use fleet.intent
use fleet.views
use remote_policy
use rule
use selection
use status
use topics
use workflow_checks

## Reject rules that the native policy engine does not implement.
export pure validate_rules(rules: List[Str]) -> Result[Unit, Error] {
  let available = rule.ids()
  let unsupported = intent.sorted([id for id in set.from(rules) if ! (id in available)])
  fail f"unknown rules: {unsupported.join(", ")}" unless unsupported.is_empty()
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
  let repo = rule.Repo(name: repository, tags:, private:, ignored:)
  for entry in rule.registry() {
    if entry.id in rules and entry.id not in ignored and rule.applies(entry, tags) {
      guard let batch = try { rule.check(entry.id, directory, repo)? } else { |problem|
        rows += [
          finding.finding(repository, entry.id, null, f"rule could not complete: {problem.message}", "operational"),
        ]
        continue
      }
      rows += batch
    }
  }

  Ok(rows)
}

## Validate only the rule codes and the scoped exceptions that policy recognizes.
export pure validate_ignored(repository: Str, ignored: List[Str]) -> Result[Unit, Error] {
  let known = rule.ids()
  let unknown = intent.sorted(
    [
      code
      for code in set.from(ignored)
      if code not in known and ! intent.scoped_ignore(code) and ! rx"^mdtool:[A-Z][0-9]{3}$".matches(code)
    ],
  )
  fail f"unknown ignored rule codes for {repository}: {unknown.join(", ")}" unless unknown.is_empty()
  Ok()
}

## Read the repository's policy exceptions once for lint and repair.
export pure target(name: Str, item: intent.Object, private: Bool) -> Result[rule.Repo, Error] {
  let overrides = intent.object_at(item, "overrides")?
  let ignored = intent.field(overrides, "ignore").require(List[Str]) ?? []
  validate_ignored(name, ignored)
  Ok(rule.Repo(name:, tags: intent.field(item, "tags").require()?, private:, ignored:))
}

pure paint(text: Str, code: Str, color: Bool) -> Str {
  if color { f"[{code}m{text}[0m" } else { text }
}

# The code to print instead of the message, with the message once in the legend. An audit-upgrades code
# names the upgrade, and its message differs between repositories.
pure legend_code(row: finding.Finding) -> Str? { if row.rule == "audit-upgrades" { null } else { row.code } }

pure description(row: finding.Finding) -> Str {
  let text = legend_code(row) ?? f"{row.rule} {row.message}"
  guard let file = row.file else { return text }
  guard let line = row.line else { return f"{file} {text}" }
  f"{file} {line}:{row.column ?? 1} {text}"
}

## Render grouped short diagnostics with a single sorted legend for coded findings.
export pure render(rows: List[finding.Finding], ignored: List[Str], color: Bool) -> List[Str] {
  var previous = ""
  var legend: Map[Str, Str] = {}
  collect {
    for row in rows {
      if row.repository != previous {
        yield "" when previous != ""
        yield paint(row.repository, "36", color)
        previous = row.repository
      }

      if let code = legend_code(row) {
        if code not in legend { legend = legend.set(code, row.message) }
      }

      let hue = if row.kind == "operational" or row.severity == "error" {
        "31"
      } else if row.severity == "warning" {
        "33"
      } else {
        "36"
      }
      yield "    " + paint(description(row), hue, color)
    }

    for code in (legend.keys() |> sort |> collect()) { yield f"{code}: {legend[code]}" }
    yield @audit_upgrades.consumers(rows)
    for line in ignored { yield line }
    yield "no policy findings" when rows.is_empty()
  }
}

type Job = {repo: rule.Repo, root: Path}

pure participating(jobs: List[Job], rules: List[Str], id: Str) -> List[Job] {
  if id in rules { [job for job in jobs if id not in job.repo.ignored] } else { [] }
}

proc remote_rows(
  jobs: List[Job],
  rules: List[Str],
  client: github.Client,
  workers: Int,
) -> Result[List[finding.Finding], Error] {
  var rows = []
  let titles = [job.repo.name for job in participating(jobs, rules, "conventional-commits")]
  if ! titles.is_empty() {
    let pulls = github.pull_requests(titles, client)?
    for name in titles { rows += conventional_commits.from_batch(name, pulls)? }
  }

  let desired = {job.repo.name: job.repo.tags for job in participating(jobs, rules, "topics")}
  if ! desired.is_empty() {
    for diff in topics.topic_diff(client, desired, intent.sorted(desired.keys()), workers)? {
      rows += remote_policy.topics_findings(diff.name, diff)
    }
  }

  let roots = {job.repo.name: job.root for job in participating(jobs, rules, "github-protection")}
  if ! roots.is_empty() {
    let enrolled = dependency_convergence.enrollments(p"fleet/policy/convergence.toml".read_text()?)?
    for item in remote_policy.protection_many(client, intent.sorted(roots.keys()), workers)? {
      let produced = if item.error == null and item.count == 0 and ! item.contexts.is_empty() {
        workflow_checks.produced_check_names(roots.get(item.name)?, required: item.contexts)?
      } else {
        null
      }
      rows += remote_policy.protection_findings(item.name, item, produced, enrolled: item.name in enrolled)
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
  workers: Int,
  override: Path?,
) [fs, net, process, env, time, error, io] -> Result[Int, Error] {
  validate_rules(filters.rules)
  let rules = if filters.rules.is_empty() { rule.ids() } else { filters.rules }
  let inventory = views.inventory(data)?
  let matched = selection.repositories(inventory, filters)?
  let selected = if filters.repos.is_empty() { selection.tiered(inventory, matched, .Maintenance, false)? } else { matched }
  if override != null and (filters.repos.len() != 1 or selected.len() != 1) {
    fail "--checkout requires exactly one --repo that selects one repository"
  }

  let client = github.client()
  let remotes = github.metadata(selected, client)?
  var rows = []
  var ignored = []
  let jobs: List[Job] = collect {
    for name in selected {
      let remote = intent.object_at(remotes, name)?
      let private = intent.field(remote, "private").require(Bool)
      if let Err(_) = private {
        let error_text = intent.field(remote, "error").require(Str) ?? "GitHub did not report it"
        fail f"cannot read the visibility of {name}: {error_text}" when error_text != "repository not found or not accessible"
      }

      continue when (private ?? false) and ! filters.include_private and filters.repos.is_empty()
      let item = inventory.get(name)?
      let repo = target(name, item, private ?? false)?
      let policy = intent.object_at(item, "overrides")?
      if let Ok(reason) = intent.field(policy, "ignore_reason").require(Str) {
        ignored = [@ignored, f"ignored {name}: {intent.sorted(repo.ignored).join(", ")} - {reason}"]
      }

      if let requested = override {
        yield Job(repo:, root: checkout.validated(requested, name)?)
      } else {
        guard let root = checkout.location(data, name) else { |problem|
          rows += [
            finding.finding(
              name,
              "repo-integrity",
              null,
              f"cannot resolve canonical checkout: {problem.message}",
              "operational",
            ),
          ]
          continue
        }
        yield Job(repo:, root:)
      }
    }
  }

  let local = jobs
    |> par-map(jobs: workers) check(.repo.name, .root, .repo.tags, rules, .repo.private, .repo.ignored)
    |> collect()
  for batch in local { rows += batch? }
  rows += remote_rows(jobs, rules, client, workers)?
  let findings = rows |> sort-by(sort_key) |> collect()
  if machine {
    print (codec.encode("json", findings)?)
  } else {
    for line in render(findings, ignored, status.color_enabled()) { print $line }
  }

  return Ok(2) unless [row for row in findings if row.kind == "operational"].is_empty()
  let errors = [row for row in findings if row.severity == "error" or (strict and row.severity == "warning")]
  Ok(if errors.is_empty() { 0 } else { 1 })
}
