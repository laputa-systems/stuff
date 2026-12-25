##! Approved TypeScript tool versions, and pnpm pin planning against offline release fixtures.

use typescript_pins

const source = "[pnpm]\nversion = \"12.14.0\"\n"

test selects_latest_stable_official_version {
  let tags: Map[Str, Any] = {
    latest: "12.18.0",
    "latest-12": "12.18.0",
    "next-12": "12.20.0",
    "latest-11": "11.28.0",
    next: "13.0.0-rc.1",
  }
  let expected = "[pnpm]\nversion = \"12.20.0\"\n"
  assert typescript_pins.plan(source, tags)? == expected
  assert typescript_pins.plan(expected, tags)? == expected
}

test rejects_malformed_pins_and_extra_keys {
  let tags: Map[Str, Any] = {latest: "12.20.0"}
  for invalid in [
    "",
    "[node]\nversion = \"26.14.0\"\n" + source,
    source + "extra = 1\n",
    source + "\n[extra]\nx = 1\n",
    "[pnpm]\nversion = \"012.0.0\"\n",
    "[pnpm]\nversion = 1\n",
  ] {
    assert typescript_pins.plan(invalid, tags) is Err(_), invalid
  }
}

test rejects_bad_responses_and_downgrades {
  assert typescript_pins.plan(source, []) is Err(_)
  assert typescript_pins.plan(source, {latest: "13.0.0"}) is Err(_)
  guard let _ = typescript_pins.plan(source, {latest: "12.13.9"}) else { |problem|
    assert problem.message == "upstream reported an older pnpm release; refusing to replace 12.14.0 with 12.13.9"
    return
  }
  fail "expected downgrade refusal"
}

test ignores_nonstrings_and_compares_unbounded_components {
  let tags: Map[Str, Any] = {
    invalid: false,
    candidate: "v12.15.0",
    huge: "12.9999999999999999999999999999999999999.0",
    future: "13.0.0",
  }
  let result = typescript_pins.plan(source, tags)?
  assert result == "[pnpm]\nversion = \"12.9999999999999999999999999999999999999.0\"\n"
}

test prefixed_current_version_is_normalized {
  assert typescript_pins.plan("[pnpm]\nversion = \"v12.14.0\"\n", {latest: "v12.14.0"})? == source
}

test refresh_refuses_invalid_policy_before_network [net, error] {
  guard let _ = typescript_pins.refresh("[pnpm]\n") else { |problem|
    assert problem.message == "typescript-tools.toml [pnpm] must contain one exact stable version"
    return
  }
  fail "expected malformed policy refusal"
}

test approved_node_is_the_owned_release_the_tools_lock_pins [fs, error] { |ctx|
  let policy = ctx.temp_root
  let lock = (ctx.file.parent().parent().parent() / "fleet/policy/tools-lock.toml").read_text()?
  (policy / "typescript-tools.toml").write(source)
  let pinned = typescript_pins.approved(ctx.file.parent().parent().parent() / "fleet/policy")?.node
  (policy / "tools-lock.toml").write(lock.replace(f"version = \"{pinned}\"", with: "version = \"98.7.6\""))
  let approved = typescript_pins.approved(policy)?
  assert approved.node == "98.7.6" and approved.pnpm == "12.14.0"
  (policy / "tools-lock.toml").write("version = 1\n[tools]\n")
  guard let _ = typescript_pins.approved(policy) else { |problem|
    assert problem.message == "tools-lock.toml [tools.node] must pin one exact stable version"
    return
  }
  fail "accepted a policy without a Node.js release"
}
