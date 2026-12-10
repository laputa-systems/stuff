##! Qualify rule selection before any fix can write to a checkout.

use fleet.intent
use fleet.views
use lint

## Reject plans when the selected native rules have no automatic fixer.
export pure select_fixers(rules: List[Str]) -> Result[Unit, Error] {
  lint.validate_rules(rules)
  fail "selected rules have no automatic fixer"
}

## Check selectors and fixer availability before either mode can make changes.
export pure preflight(data: intent.Object, filters: lint.Filters) -> Result[Unit, Error] {
  let _ = lint.select(views.inventory(data)?, filters)?
  select_fixers(filters.rules)
}
