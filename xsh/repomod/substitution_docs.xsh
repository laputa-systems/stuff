##! Render the owned-substitution policy table in fleet documentation.
use substitutes

const begin = "<!-- generated: owned-substitutes -->"
const end = "<!-- end generated -->"

## Render the table in policy declaration order.
export pure render(policy: substitutes.Policy) -> Str {
  let rows = [f"| {policy.producers[name].label} | `{name}` |" for name in policy.order]
  [begin, "", "| Upstream tool | Owned producer |", "| --- | --- |", @rows, "", end].join("\n")
}

type Span = {start: Int, finish: Int}

pure locate(source: Str) -> Result[Span, Error] {
  guard let start = source.find(begin) else { fail "docs/fleet.md lacks a generated owned-substitutes block" }
  guard let finish = source.find(end) else { fail "docs/fleet.md lacks a generated owned-substitutes block" }
  fail "docs/fleet.md lacks a generated owned-substitutes block" when finish < start
  fail "docs/fleet.md has more than one generated owned-substitutes block" when source.byte_slice(
    start + begin.byte_len(),
  )
    .find(begin) != null
  Ok({start, finish: finish + end.byte_len()})
}

pure substitute(source: Str, span: Span, policy: substitutes.Policy) -> Str {
  source.byte_slice(0, span.start) + render(policy) + source.byte_slice(span.finish)
}

## Replace the single generated block in a document with the validated policy table.
export pure replace(source: Str, policy: substitutes.Policy) -> Result[Str, Error] {
  Ok(substitute(source, locate(source)?, policy))
}

## Validate policy and atomically update a real documentation file, preserving its mode.
export proc update(policy_file: Path, target: Path) [fs, error] -> Result[Bool, Error] {
  fail f"{target} is a symlink and is not rewritten" when target.is_symlink() ?? false
  let bytes = target.read_text()?
  # Python's universal newline reader normalizes only when an update is needed.
  let source = bytes.replace("\r\n", with: "\n").replace("\r", with: "\n")
  let span = locate(source)?
  let policy = substitutes.load(policy_file)?
  let updated = substitute(source, span, policy)
  return Ok(false) when source == updated
  target.write_atomic(updated)
  Ok(true)
}
