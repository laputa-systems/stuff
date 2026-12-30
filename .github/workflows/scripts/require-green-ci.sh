#!/bin/sh
set -eu

: "${GITHUB_REPOSITORY:?repository required}" "${SHA:?commit required}" "${WORKFLOW:?workflow required}"
verdict=$(WORKFLOW="$WORKFLOW" gh api --method GET "repos/$GITHUB_REPOSITORY/actions/runs" \
  -f "head_sha=$SHA" -F per_page=100 -F exclude_pull_requests=true --jq '
  def run_record:
    if type != "object" then false
    else (.name | type == "string" and length > 0)
      and (.event | type == "string" and length > 0)
      and (.status | type == "string" and length > 0)
      and has("conclusion") and (.conclusion | type == "string" or type == "null")
    end;
  if type != "object" or (.workflow_runs | type != "array") then error("invalid CI run list")
  elif (.total_count | if type == "number" then . < 0 or floor != . else true end)
    then error("invalid CI run count")
  elif (.workflow_runs | length) != .total_count
    then error("invalid incomplete CI run page")
  elif (all(.workflow_runs[]; run_record) | not) then error("invalid CI run record")
  else
    [.workflow_runs[] | select(.name != $ENV.WORKFLOW and (.name != "ci" or .event != "workflow_dispatch"))] as $ci
    | if ($ci | length) == 0 then "no CI runs on this commit"
      elif ($ci | any(.status != "completed" or (.conclusion != "success" and .conclusion != "skipped" and .conclusion != "neutral"))) then "red or incomplete CI"
      else "green" end
  end')
printf '%s\n' "$verdict"
test "$verdict" = green
exec sh fleet/xsh xsh/ci/path_filter.xsh -- release .github/ci-changed-paths.txt \
  "$GITHUB_REPOSITORY" .github/workflows/ci.yml "${DEFAULT_BRANCH:?default branch required}" "$SHA"
