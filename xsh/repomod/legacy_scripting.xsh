##! Report new Python, TypeScript, JavaScript or shell orchestration on a migrated surface.
##!
##! A migrated surface (fleet/policy/language-policy.toml) names a repository, or paths of one,
##! whose orchestration is XSH. The scripting present at the surface's baseline commit may stay
##! until it is ported; the rule reports eligible files, CI run blocks and Make recipes the checkout
##! has beyond that baseline. POSIX sh that only acquires and execs the pinned XSH runtime, tool
##! configuration, thin Make shims and real file-dependency graphs are never reported.

use checkout_tree
use finding
use language_class as class
use language_inventory
use language_policy

const rule_id = "legacy-scripting"

pure violation(repository: Str, file: Str?, line: Int?, message: Str) -> finding.Finding {
  finding.Finding(
    repository:,
    rule: rule_id,
    file:,
    message:,
    severity: "error",
    fixable: false,
    kind: "violation",
    line:,
    column: null,
    code: null,
  )
}

pure operational(repository: Str, file: Str?, message: Str) -> finding.Finding {
  {...violation(repository, file, null, message), severity: "warning", kind: "operational"}
}

pure shape_advice(shape: class.Shape) -> Str {
  if shape == .Legacy { "runs a legacy script or interpreter" } else { "inlines shell logic" }
}

pure entry_group(row: class.Entry) -> Str { f"{class.kind_name(row.kind)}\0{row.path}" }

pure entry_order(row: class.Entry) -> Str { f"{entry_group(row)}\0{1000000 + row.line}" }

pure entry_key(row: class.Entry) -> Str { f"{entry_group(row)}\0{row.content}" }

# Whether SHORTER is LONGER with lines removed.
pure only_removes(shorter: Str, longer: Str) -> Bool {
  let wanted = shorter.split("\n")
  var next = 0
  for line in longer.split("\n") {
    if next < wanted.len() and line == wanted[next] { next += 1 }
  }
  next == wanted.len()
}

pure first_true(flags: List[Bool]) -> Int? {
  for index, flag in flags { return index when flag }
  null
}

pure without(rows: List[class.Entry], at: Int) -> List[class.Entry] { rows[..at] + rows[at + 1..] }

pure uncovered_entries(found: class.Inspection) -> List[class.Entry] {
  [row for row in found.entries if row.uncovered] |> sort-by(entry_order) |> collect()
}

pure advice(row: class.Entry) -> Str {
  let what = shape_advice(row.shape)
  if row.kind == .CiRun {
    f"new CI run block {what} in a migrated surface: invoke an XSH entry point instead"
  } else {
    f"new Make recipe {row.name} {what} in a migrated surface: move the orchestration into an XSH task"
  }
}

## The files and entries of the current inspection that the baseline lacks and the policy does not
## cover. The rule fails closed: a new Python, TypeScript, JavaScript or shell file is reported unless
## the policy declares a role for it other than orchestration, or it is POSIX sh that only acquires and
## execs XSH. Run blocks and recipes are compared by their normalized commands as a multiset per file,
## so a replaced block is new, and one that only lost commands is not; a file the baseline could not
## judge is left out.
export pure additions(
  repository: Str,
  current: class.Inspection,
  baseline: class.Inspection,
  paths: List[Str],
) -> List[finding.Finding] {
  let known = set.from([row.path for row in baseline.files])
  var findings: List[finding.Finding] = []
  for row in current.files {
    continue unless class.legacy_language(row.language) and ! row.covered
    continue unless class.any_match(paths, row.path)
    continue when row.path in known
    findings += [
      violation(
        repository,
        row.path,
        null,
        f"new {class.language_name(row.language)} script in a migrated surface that the policy does not cover: write it in XSH, or declare it application, vendored, oracle or config in fleet/policy/language-policy.toml (POSIX sh may only acquire the pinned XSH runtime and exec it)",
      ),
    ]
  }

  let blind = set.from([item.path for item in baseline.problems])
  var remaining = uncovered_entries(baseline)
  var unmatched: List[class.Entry] = []
  for row in uncovered_entries(current) {
    continue unless class.any_match(paths, row.path)
    continue when row.path in blind
    let same = first_true([entry_key(old) == entry_key(row) for old in remaining])
    if same == null { unmatched += [row] } else { remaining = without(remaining, same) }
  }

  for row in unmatched {
    let longer = first_true([entry_group(old) == entry_group(row) and only_removes(row.content, old.content) for old in remaining])
    if longer == null {
      findings += [violation(repository, row.path, row.line, advice(row))]
    } else {
      remaining = without(remaining, longer)
    }
  }

  findings
}

# Operational findings for the files an inspection could not judge.
pure unjudged(repository: Str, found: class.Inspection, paths: List[Str], side: Str) -> List[finding.Finding] {
  [operational(
    repository,
    item.path,
    f"{side} {class.fault_name(item.fault)}: its run blocks or recipes are not checked",
  ) for item in found.problems if class.any_match(paths, item.path)]
}

# The regular files of an index listing, and those with mode 100755. Symlinks (120000) and submodules
# (160000) are not files the rule inspects.
type Tracked = {paths: List[Str], executable: List[Str]}

## Parse `git ls-files -s -z` output into the regular files of the index and their executable subset.
export pure index_files(listing: Str) -> Result[Tracked, Error] {
  var paths = []
  var executable = []
  var last = ""
  for record in listing.split("\0") {
    continue when record == ""
    guard let tab = record.find("\t") else { fail "git ls-files returned a record without a path" }
    let mode = record[..tab].split(" ")[0]
    fail f"git ls-files returned an unknown mode {mode}" unless mode in ["100644", "100755", "120000", "160000"]
    let path = record[tab + 1..]
    # Index entries come sorted, so the stages of a conflicted path are adjacent.
    continue when mode in ["120000", "160000"] or path == last
    last = path
    paths += [path]
    if mode == "100755" { executable += [path] }
  }

  Ok(Tracked(paths:, executable:))
}

# Git skips a directory it cannot open with a warning and exit 0, so any warning fails the listing.
proc listing(root: Path, args: List[Str]) -> Result[Str, Error] {
  let listed = run.capture --text --timeout=60s GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0 git -C $root ls-files -z @args
  fail f"git ls-files failed: {listed.stderr.trim()}" unless listed.status.ok and listed.stderr == ""
  Ok(listed.stdout)
}

proc working_tree(root: Path, ctx: class.Context) [fs, process, env, error] -> Result[class.Inspection, Error] {
  let tracked = listing(root, ["-s"])? |> index_files(_)?
  var paths = []
  var executable = tracked.executable
  for path in tracked.paths { paths += [path] when (root / path).kind()? == "file" }

  for path in listing(root, ["--others", "--exclude-standard"])?.split("\0") {
    continue unless path != "" and (root / path).kind()? == "file"
    let info = fs.stat(root / path, follow_symlinks: false)?
    paths += [path]
    # Owner execute bit (0o100).
    executable += [path] when info.mode % 128 >= 64
  }

  var texts: Map[Str, Str] = {}
  for path in paths {
    continue unless class.wants_text(ctx, path)
    # A file that is not UTF-8 text is not a script the classifier reads.
    if let text = checkout_tree.text(root, path)? { texts = texts.set(path, text) }
  }

  Ok(class.inspect(ctx, paths |> sort |> collect(), texts, executable))
}

pure empty() -> class.Inspection {
  class.Inspection(files: [], entries: [], needs: [], surfaces: [], problems: [])
}

## Check one checkout against the migrated surfaces its repository has in the policy.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  policy_file: Path,
  previous: Path? = null,
) [fs, process, env, error] -> Result[List[finding.Finding], Error] {
  guard let policy = language_policy.load(policy_file) else { |problem|
    return Ok([finding.finding(repository, rule_id, null, problem.message, "operational")])
  }
  let surfaces = if previous != null {
    [language_policy.Surface(repository:, paths: ["*"], baseline: "", reason: "Compare enrolled source against the event base")]
  } else {
    [
      @[item for item in policy.migrated if item.repository == repository and item.baseline == ""],
      @[item for item in policy.migrated if item.repository == repository and item.baseline != ""],
    ]
  }
  return Ok([]) when surfaces.is_empty()
  let ctx = language_policy.context(policy, repository, tags)
  guard let current = working_tree(root, ctx) else { |problem|
    return Ok([operational(repository, null, f"cannot inspect the checkout: {problem.message}")])
  }

  var findings: List[finding.Finding] = []
  var claimed: Set[Str] = set.empty()
  for surface in surfaces {
    var baseline = empty()
    if previous != null {
      baseline = working_tree(previous, ctx)?
    } else if surface.baseline != "" {
      guard let found = language_inventory.committed(root, ctx, surface.baseline) else { |problem|
        findings += [
          operational(
            repository,
            null,
            f"cannot read the legacy baseline {surface.baseline} of {surface.paths.join(", ")}: {problem.message}",
          ),
        ]
        continue
      }
      baseline = found
    }

    findings += unjudged(repository, current, surface.paths, "the checkout's file is")
    findings += unjudged(repository, baseline, surface.paths, f"the baseline {surface.baseline}'s file is")
    for row in additions(repository, current, baseline, surface.paths) {
      let key = f"{row.file ?? ""}\0{row.line ?? 0}"
      continue when key in claimed
      claimed = claimed.add(key)
      findings += [if previous == null and surface.baseline != "" { {...row, severity: "warning"} } else { row }]
    }
  }

  Ok(findings)
}
