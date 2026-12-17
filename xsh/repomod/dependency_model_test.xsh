##! Dependency identity and coverage model contracts.

use dependency_model as model

test purl_encoding_and_validation [error] {
  assert model.purl("cargo", "serde", version: "1.0.219")? == "pkg:cargo/serde@1.0.219"
  assert model.purl("npm", "@scope/pkg", version: "1.0.0")? == "pkg:npm/%40scope/pkg@1.0.0"
  assert model.purl("service", "cloudflare-d1/binding")? == "pkg:service/cloudflare-d1/binding"
  assert model.purl("cargo", "serde", version: "1.0.0", qualifiers: {zeta: "z", alpha: "a b"})? == "pkg:cargo/serde@1.0.0?alpha=a%20b&zeta=z"
  assert model.purl("github", "actions/checkout", subpath: ".github/workflows")? == "pkg:github/actions/checkout#.github/workflows"
  assert model.purl("generic", "é/雪", version: "a+b", subpath: "a/é")? == "pkg:generic/%C3%A9/%E9%9B%AA@a%2Bb#a/%C3%A9"
  for name in ["", "/abc", "abc/"] { assert model.purl("cargo", name) is Err(_) }
  assert model.purl("generic", "a//b")? == "pkg:generic/a//b"
}

test url_redaction {
  let secret = "https://user:secret@example.com/path?key=value#fragment"
  assert model.redact_url(secret) == "https://example.com/path?key=value#fragment"
  assert model.redact_url(secret, drop_query_and_fragment: true) == "https://example.com/path"
  assert model.redact_url("git@github.com:acme/tool.git") == "git@github.com:acme/tool.git"
  assert model.redact_url("https://user@[bad/path") == "[redacted-invalid-url]"
  assert model.redact_url("https://u:p@[bad]/p") == "[redacted-invalid-url]"
  assert model.redact_url("http://u:p@ho／st/x") == "[redacted-invalid-url]"
  assert model.redact_url("https://u:p@[::1]/p") == "https://[::1]/p"
  assert model.redact_url("https://é.com/p?x", drop_query_and_fragment: true) == "https://é.com/p"
  assert model.redact_url("https://host/?#frag") == "https://host/#frag"
  assert model.redact_urls("https://u:p@host/path?secret=x\u{a0}trailer") == "https://host/path\u{a0}trailer"
  assert model.redact_urls("é https://u:p@example.com/path?token=secret#x and https://a:b@host/x#s") == "é https://example.com/path and https://host/x"
  assert model.redact_urls("x https://u:p@host/a\" tail") == "x https://host/a\" tail"
}

test url_qualifier_redaction [error] {
  assert model.purl(
    "generic",
    "pkg",
    qualifiers: {repository_url: "git+https://u:password@host/path?token=secret#frag"},
  )? == "pkg:generic/pkg?repository_url=git%2Bhttps%3A%2F%2Fhost%2Fpath"
}

test coverage_priority_and_defaults {
  let gap = model.issue("missing_lock", "missing")
  let failure = model.issue("parse_error", "broken")
  let unavailable = model.issue("checkout_missing", "missing checkout")
  assert model.severity("missing_lock") == "gap"
  assert model.severity("parse_error") == "error"
  assert model.state([]) == "complete"
  assert model.state([gap]) == "partial"
  assert model.state([gap, failure]) == "failed"
  assert model.state([failure, unavailable]) == "unavailable"
  assert model.project_key(".", "generic") == ".:repo"
  assert model.project_key("src", "cargo") == "src:cargo"
  assert model.instance("id", "purl", "component", null, "registry").first_party == false
  assert model.input_content("a", "b").gitlinks.is_empty()
  assert model.adapter_result().projects.is_empty()
  assert model.repository_data("a/b", [], [], "fp").schema == 1
}

test bracketed_url_authorities {
  for host in ["::", "::1", "fe80::1%eth0", "::ffff:192.0.2.42", "a:b:c:d:0:1:2:3", "v1.some-host", "VF.x:y"] {
    assert model.redact_url(f"https://user:secret@[{host}]:443/url") == f"https://[{host}]:443/url"
  }

  for host in [
    "1:2",
    "1::2::3",
    ":::",
    "1:2:3:4:5:6:7::8",
    "::1%",
    "::1%x%y",
    "::256.0.0.1",
    "::1.2.3.4:1.2.3.4",
    "::1.01.1.1",
    "127.0.0.1",
    "vZ.host",
    "v1.",
  ] {
    assert model.redact_url(f"https://user:secret@[{host}]/url") == "[redacted-invalid-url]"
  }
}
