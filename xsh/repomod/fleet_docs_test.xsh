##! Strategy tables come from the live documents and hidden names never survive redaction.
use fleet_docs as docs
use fleet_text as text

test live_documents_carry_the_strategy_tables [fs, error] {
  let loaded = docs.load(p".")?
  assert [era.number for era in loaded.eras] == [1, 2, 3, 4, 5, 6]
  assert loaded.focus.starts_with("Our current strategic center of gravity")
  assert loaded.layers.len() > 5
  let rows = {item.id: item.requires for item in loaded.sequence}
  assert rows.get("TASK-F2")? == ["TASK-F1"]
  assert rows.get("CI4")? == ["CI1", "CI2"]
}

test a_changed_table_names_its_document [error] {
  let source = "## Sequence\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n"
  if let Err(problem) = docs.table(source, "## Sequence", ["ID", "B"], "docs/x.md") {
    assert problem.message == "docs/x.md: ## Sequence has columns A, B"
  } else {
    fail "accepted unexpected columns"
  }

  if let Err(problem) = docs.table("## Other\n", "## Sequence", ["ID"], "docs/x.md") {
    assert problem.message == "docs/x.md: no table under ## Sequence"
  } else {
    fail "accepted a missing table"
  }

  let escaped = docs.table("## T\n| A |\n| --- |\n| x \\| y |\nend", "## T", ["A"], "d")?
  assert escaped == [["x | y"]]
}

test hidden_repositories_are_withheld_from_text [error] {
  let rule = text.visibility(["acme/open"], ["acme/open", "acme/secret", "other/thing"])
  assert text.redact("see acme/open and Acme/Secret.", rule) == "see acme/open and a repository not shown"
  assert text.redact("https://github.com/acme/secret/pull/3 waits", rule) == "(source not shown) waits"
  assert text.redact("https://github.com/acme/open/pull/3", rule) == "https://github.com/acme/open/pull/3"
  assert text.redact("acme/unlisted", rule) == "a repository not shown"
  assert text.redact("@acme/widgets and docs/plan.md", rule) == "@acme/widgets and docs/plan.md"
  assert text.redact("acme/open.git", rule) == "acme/open.git"
  for form in [
    "_acme/secret_",
    "acme.github.io/secret",
    "acme%2Fsecret",
    "acme/{open,secret}",
    "@acme/secret",
    "https://x.example/?q=acme%2Fsecret",
  ] {
    let printed = text.redact("before " + form + " after", rule)
    assert ! ("secret" in printed.lower()), printed
  }
}

test hidden_short_names_are_withheld_without_touching_prose [error] {
  let rule = text.visibility(
    ["acme/open", "acme/moonbase-kit"],
    ["acme/open", "acme/moonbase-kit", "acme/moonbase", "acme/work", "acme/bt", "other/open"],
  )
  assert text.redact("Port kache → Chromium/Moonbase, then “é” moonbase.", rule) == "Port kache → Chromium/a repository not shown, then “é” a repository not shown"
  assert text.redact("moonbase-managed and moonbase-kit", rule) == "a repository not shown and moonbase-kit"
  assert text.redact("[audit](docs/moonbase.md) done", rule) == "[audit] done"
  assert text.redact("https://example.com/moonbase/x", rule) == "(source not shown)"
  assert text.redact("work on moonbases in bt mode", rule) == "work on moonbases in bt mode"
  assert text.redact("`work` then `bt`", rule) == "a repository not shown then a repository not shown"
  assert text.redact("acme/open and open", rule) == "acme/open and open"
}

test inline_markdown_is_escaped_and_resolved [error] {
  assert text.inline("a <b> `c<d` **e**", "docs/roadmap.md") == "a &lt;b&gt; <code>c&lt;d</code> <strong>e</strong>"
  assert text.inline("[s](../TODO.md#x)", "docs/roadmap.md") == "<a href=\"https://github.com/laputa-systems/stuff/blob/main/TODO.md#x\">s</a>"
  assert text.inline("[s](stack.md)", "docs/roadmap.md") == "<a href=\"https://github.com/laputa-systems/stuff/blob/main/docs/stack.md\">s</a>"
  assert text.inline("[s](javascript:x)", "docs/roadmap.md") == "<a href=\"https://github.com/laputa-systems/stuff/blob/main/docs/javascript:x\">s</a>"
  assert text.plain("a [b](c) `d`") == "a b d"
}
