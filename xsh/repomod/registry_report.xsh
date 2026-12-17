##! Shared registry policy and finding construction.

use finding

## Validated fleet registry policy.
export type Policy = {
  enforce: Bool,
  cargo_source: Str,
  cargo_native: Str,
  npm_registry: Str,
  python_index: Str,
  npm_allowed: List[Str],
  artifact_mirror: Str,
  artifact_alpine: Str,
}

## Build a registry finding with the requested severity and fixability.
export pure row(repository: Str, file: Str, message: Str, fixable = false, severity = "error") -> finding.Finding {
  finding.Finding(
    repository:,
    rule: "registry-sources",
    file:,
    message:,
    severity:,
    fixable:,
    kind: "violation",
    line: null,
    column: null,
    code: null,
  )
}

## Warn about a git source unless the named dependency is explicitly ignored.
export pure git_source(
  repository: Str,
  ignored: List[Str],
  file: Str,
  ecosystem: Str,
  name: Str,
  source: Str,
) -> List[finding.Finding] {
  let key = "registry-sources:git:" + name
  return [] when key in ignored
  [
    row(
      repository,
      file,
      f"{ecosystem} package {name} resolves from git source {source}; publish it to stuff or add {key} to the catalog ignore with an ignore_reason to silence this warning",
      severity: "warning",
    ),
  ]
}

## Report an out-of-repository local source unless the named dependency is ignored.
export pure outside(repository: Str, ignored: List[Str], file: Str, name: Str, message: Str) -> List[finding.Finding] {
  let key = "registry-sources:path:" + name
  if key in ignored {
    []
  } else {
    [
      row(
        repository,
        file,
        message + f"; depend on a published stuff package instead or add {key} to the catalog ignore with an ignore_reason",
      ),
    ]
  }
}

## Summarize packages grouped by an unapproved source.
export pure unapproved(
  repository: Str,
  file: Str,
  ecosystem: Str,
  source: Str,
  names: List[Str],
  approved: Str,
  hint: Str,
  fixable = false,
) -> finding.Finding {
  let sorted = names |> sort |> collect()
  let shown = if sorted.len() > 5 { sorted[..5] } else { sorted }
  let more = if sorted.len() > 5 { f" and {sorted.len() - 5} more" } else { "" }
  row(
    repository,
    file,
    f"{names.len()} {ecosystem} package(s) resolve from {source} ({shown.join(", ")}{more}) instead of {approved}; {hint}",
    fixable:,
  )
}
