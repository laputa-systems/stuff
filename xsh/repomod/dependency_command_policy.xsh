##! Command baseline and owned producer policy helpers.

use casefold
use ownedpolicy

pure producer_key(item: ownedpolicy.Producer) -> Str { casefold.fold(item.repo) }

## Map each owned command to the first producer in case-folded repository order.
export pure owned_commands(policy: ownedpolicy.Policy) -> Map[Str, Str] {
  var result: Map[Str, Str] = {}
  for producer in (policy.producers |> sort-by(producer_key) |> collect()) {
    for command in producer.commands {
      if command.name not in result { result = result.set(command.name, producer.repo) }
    }
  }

  result
}
