##! Summarize gaps in the observed merge and check rules.
use queue

enum GapKind: Str { EffectiveRules = "effective_rules", QueueParameters = "queue_parameters", ClassicProtection = "classic_protection", ClassicChecks = "classic_checks" }
type Gap = {kind: GapKind, ruleset_id: Int?}
enum Schema: Str { SettingsV1 = "stuff.repoctl.settings-evidence.v1" }

## Evidence and its known gaps, limited to the observed rule types.
export type Report = {schema: Schema, observation: queue.Observation, gaps: List[Gap]}

## Preserve rule provenance and identify unavailable evidence.
export pure resolve(observation: queue.Observation) -> Report {
  var gaps: List[Gap] = []
  if observation.effective == null {
    gaps += [Gap(.EffectiveRules, null)]
  } else {
    for rule in observation.effective {
      gaps += [Gap(.QueueParameters, rule.source.ruleset_id)] when rule.queue and rule.settings == null
    }
  }
  if observation.protection_status != 200 {
    gaps += [Gap(.ClassicProtection, null)]
  } else if observation.classic == null {
    gaps += [Gap(.ClassicChecks, null)]
  }
  Report(schema: .SettingsV1, observation:, gaps:)
}
