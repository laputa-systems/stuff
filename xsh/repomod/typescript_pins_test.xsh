##! TypeScript pin planning against offline release fixtures.

use typescript_pins

const source = "[node]\nversion = \"26.12.1\"\n\n[pnpm]\nversion = \"12.14.0\"\n"

test selects_latest_stable_official_versions {
  let nodes: List[Any] = [{version: "v27.0.0-rc.1"}, {version: "v26.12.1"}, {version: "v27.0.0"}]
  let tags: Map[Str, Any] = {
    latest: "12.18.0",
    "latest-12": "12.18.0",
    "next-12": "12.20.0",
    "latest-11": "11.28.0",
    next: "13.0.0-rc.1",
  }
  let expected = "[node]\nversion = \"27.0.0\"\n\n[pnpm]\nversion = \"12.20.0\"\n"
  assert typescript_pins.plan(source, nodes, tags)? == expected
  assert typescript_pins.plan(expected, nodes, tags)? == expected
}

test rejects_malformed_pins_and_extra_keys {
  let nodes: List[Any] = [{version: "v27.0.0"}]
  let tags: Map[Str, Any] = {latest: "12.20.0"}
  for invalid in [
    "",
    "[node]\nversion = \"1.2.3\"\n",
    source + "extra = 1\n",
    source + "\n[extra]\nx = 1\n",
    "[node]\nversion = \"01.2.3\"\n[pnpm]\nversion = \"12.0.0\"\n",
    "[node]\nversion = 1\n[pnpm]\nversion = \"12.0.0\"\n",
  ] {
    assert typescript_pins.plan(invalid, nodes, tags) is Err(_)
  }
}

test rejects_bad_responses_and_downgrades {
  let nodes: List[Any] = [{version: "v27.0.0"}]
  let tags: Map[Str, Any] = {latest: "12.20.0"}
  assert typescript_pins.plan(source, {}, tags) is Err(_)
  assert typescript_pins.plan(source, nodes, []) is Err(_)
  assert typescript_pins.plan(source, [{version: "v27.0.0-rc.1"}], tags) is Err(_)
  assert typescript_pins.plan(source, nodes, {latest: "13.0.0"}) is Err(_)
  assert typescript_pins.plan(source, [{version: "v25.0.0"}], tags) is Err(_)
  assert typescript_pins.plan(source, nodes, {latest: "12.13.9"}) is Err(_)
}

test ignores_nonstrings_and_compares_unbounded_components {
  let nodes: List[Any] = [
    null,
    7,
    {version: 2},
    {version: "v9999999999999999999999999999999999999.0.0"},
    {version: "v9.0.0"},
  ]
  let tags: Map[Str, Any] = {invalid: false, candidate: "v12.15.0", future: "13.0.0"}
  let result = typescript_pins.plan(source, nodes, tags)?
  assert result == "[node]\nversion = \"9999999999999999999999999999999999999.0.0\"\n\n[pnpm]\nversion = \"12.15.0\"\n"
}

test errors_identify_the_actual_refusal {
  let tags: Map[Str, Any] = {latest: "12.20.0"}
  guard let _ = typescript_pins.plan(source, [{version: "v25.0.0"}], tags) else { |problem|
    assert problem.message == "upstream reported an older Node.js release; refusing to replace 26.12.1 with 25.0.0"
    return
  }
  fail "expected downgrade refusal"
}

test prefixed_current_versions_are_normalized {
  let current = "[node]\nversion = \"v26.12.1\"\n[pnpm]\nversion = \"v12.14.0\"\n"
  let nodes: List[Any] = [{version: "26.12.1"}]
  let tags: Map[Str, Any] = {latest: "v12.14.0"}
  assert typescript_pins.plan(current, nodes, tags)? == source
}

test refresh_refuses_invalid_policy_before_network [net, error] {
  guard let _ = typescript_pins.refresh("[node]\nversion = \"1.2.3\"\n") else { |problem|
    assert problem.message == "typescript-tools.toml must contain exactly [node] and [pnpm] tables"
    return
  }
  fail "expected malformed policy refusal"
}
