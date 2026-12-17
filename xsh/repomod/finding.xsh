##! Policy findings in the wire format that Python repomod also reads and writes.

## A rule violation or operational finding.
export type Finding = {
  repository: Str,
  rule: Str,
  file: Str?,
  message: Str,
  severity: Str,
  fixable: Bool,
  kind: Str,
  line: Int?,
  column: Int?,
  code: Str?,
}

## An error-severity finding; `kind` is "violation" or "operational".
export pure finding(
  repository: Str,
  rule: Str,
  file: Str?,
  message: Str,
  kind = "violation",
  fixable = false,
) -> Finding {
  Finding(
    repository:,
    rule:,
    file:,
    message:,
    severity: "error",
    fixable:,
    kind:,
    line: null,
    column: null,
    code: null,
  )
}
