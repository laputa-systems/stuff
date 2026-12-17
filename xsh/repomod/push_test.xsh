##! Refuse unavailable checkouts and invalid worker counts.

use fleet.intent
use push

test missing_checkout_is_skipped [fs, process, env, error, io] { |ctx|
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"}}
  assert push.run_push(data, ["acme/missing"], 1)? == 0
}

test invalid_worker_count_is_rejected [fs, process, env, error, io] { |ctx|
  let data: intent.Object = {workspace: {root: f"{ctx.temp_root}", personal_owner: "acme"}}
  assert push.run_push(data, [], 0) is Err(_)
}
