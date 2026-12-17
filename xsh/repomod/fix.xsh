##! Qualify rule selection before any fix can write to a checkout.

use fleet.intent
use fleet.views
use lint
use rule
use selection

## Reject plans when the selected native rules have no automatic fixer. Native publication is not
## ported yet, so a selection with a native fixer is refused too: the Python fix flow runs native
## fixers through `repomod rule` until it is.
export pure select_fixers(rules: List[Str]) -> Result[Unit, Error] {
  lint.validate_rules(rules)
  let selected = if rules.is_empty() { rule.ids() } else { rules }
  let fixers = [entry.id for entry in rule.registry() if entry.fixer and entry.id in selected]
  fail "selected rules have no automatic fixer" when fixers.is_empty()
  fail f"native fix publication is not ported yet; set REPOMOD_ENGINE=python to fix {fixers.join(", ")}"
}

## Check selectors and fixer availability before either mode can make changes.
export pure preflight(data: intent.Object, filters: selection.Filters) -> Result[Unit, Error] {
  let _ = selection.repositories(views.inventory(data)?, filters)?
  select_fixers(filters.rules)
}
