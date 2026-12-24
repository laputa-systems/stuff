##! Native diff dashboard parity and privacy fixtures.
use dependency_changes as changes

test rich_python_parity [error] {
  let decoded = codec.decode(
    "json",
    "{\"baseline\":true,\"from\":\"<base>\",\"to\":\"head&\",\"repositories\":[{\"repository\":\"acme/a<&\",\"status\":\"added\",\"state\":{\"old\":null,\"new\":\"failed\"},\"versions\":[{\"name\":\"<down>\",\"old\":\"3&\",\"new\":\"2\\\"\",\"direction\":\"downgrade\"},{\"name\":\"unknown\",\"old\":\"old\",\"new\":\"new\",\"direction\":\"changed\"},{\"name\":\"good\",\"old\":\"1\",\"new\":\"2\",\"direction\":\"upgrade\"},{\"name\":\"added\",\"old\":null,\"new\":\"1\",\"direction\":\"added\"},{\"name\":\"removed\",\"old\":\"2\",\"new\":null,\"direction\":\"removed\"}],\"sources\":[{\"component\":\"pkg:cargo/<x>\",\"old\":\"registry\",\"new\":\"git\"}],\"issues\":{\"new\":[{\"kind\":\"parse_error\",\"path\":\"x<&.toml\"}],\"resolved\":[{\"kind\":\"missing_lock\",\"path\":null}]}},{\"repository\":\"acme/clean\",\"status\":\"changed\",\"state\":{\"old\":\"complete\",\"new\":\"complete\"},\"versions\":[],\"sources\":[],\"issues\":{\"new\":[],\"resolved\":[]}}],\"summary\":{\"repositories\":{\"value\":99999}}}",
  )?
  let value: Map[Str, Any] = decoded.require()?
  assert changes.page(value)?.markup == "<header class=\"ui-page-header\"><h1>Changes</h1></header><p class=\"page-sub\">&lt;base&gt; → head&amp; · 2 repositories · 1 upgraded · 1 downgraded · 1 changed · 1 added · 1 removed · 1 source changes · 1 new issues · 1 resolved issues</p>\n<section class=\"ui-panel\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Needs a look</h2></div><div class=\"ui-panel-meta\">downgrades, source changes and new issues</div></div><div class=\"ui-panel-body\"><ul class=\"lines\"><li data-item><span><a href=\"repos/acme/a&lt;&amp;/index.html\" class=\"mono\">acme/a&lt;&amp;</a></span><span class=\"line-detail\"><span class=\"mono\">&lt;down&gt;</span> 3&amp; → 2&quot; · downgrade</span></li><li data-item><span><a href=\"repos/acme/a&lt;&amp;/index.html\" class=\"mono\">acme/a&lt;&amp;</a></span><span class=\"line-detail\"><span class=\"mono\">unknown</span> old → new · changed</span></li><li data-item><span><a href=\"repos/acme/a&lt;&amp;/index.html\" class=\"mono\">acme/a&lt;&amp;</a></span><span class=\"line-detail\"><span class=\"mono\">pkg:cargo/&lt;x&gt;</span> registry → git · source changed</span></li><li data-item><span><a href=\"repos/acme/a&lt;&amp;/index.html\" class=\"mono\">acme/a&lt;&amp;</a></span><span class=\"line-detail\">parse_error <span class=\"mono\">x&lt;&amp;.toml</span> · new issue</span></li></ul></div></section>\n<section class=\"ui-panel\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Every change</h2></div><div class=\"ui-panel-meta\">2 repositories, by name</div></div><div class=\"ui-panel-body ui-panel-flush\"><ul class=\"change-list\"><li class=\"change-repo\"><div><a href=\"repos/acme/a&lt;&amp;/index.html\" class=\"mono\">acme/a&lt;&amp;</a><div class=\"note\">8 changes · repository added · scan absent → failed</div></div><div><div class=\"change-group\">Downgraded · 1</div><ul class=\"plain-list\"><li><span class=\"mono\">&lt;down&gt;</span> 3&amp; → 2&quot;</li></ul><div class=\"change-group\">Changed, not comparable · 1</div><ul class=\"plain-list\"><li><span class=\"mono\">unknown</span> old → new</li></ul><div class=\"change-group\">Upgraded · 1</div><ul class=\"plain-list\"><li><span class=\"mono\">good</span> 1 → 2</li></ul><div class=\"change-group\">Added · 1</div><ul class=\"plain-list\"><li><span class=\"mono\">added</span> 1</li></ul><div class=\"change-group\">Removed · 1</div><ul class=\"plain-list\"><li><span class=\"mono\">removed</span> 2</li></ul><div class=\"change-group\">Sources changed · 1</div><ul class=\"plain-list\"><li><span class=\"mono\">pkg:cargo/&lt;x&gt;</span> registry → git</li></ul><div class=\"change-group\">New issues · 1</div><ul class=\"plain-list\"><li>parse_error <span class=\"mono\">x&lt;&amp;.toml</span></li></ul><div class=\"change-group\">Resolved issues · 1</div><ul class=\"plain-list\"><li>missing_lock</li></ul></div></li><li class=\"change-repo\"><div><a href=\"repos/acme/clean/index.html\" class=\"mono\">acme/clean</a><div class=\"note\">0 changes</div></div><div><p class=\"note\">only the recorded commit moved</p></div></li></ul></div></section>"
}

test upgrade_only_python_parity [error] {
  let decoded = codec.decode(
    "json",
    "{\"baseline\":true,\"from\":\"main\",\"to\":\"working tree\",\"repositories\":[{\"repository\":\"acme/up\",\"status\":\"changed\",\"state\":{\"old\":\"complete\",\"new\":\"complete\"},\"versions\":[{\"name\":\"safe\",\"old\":\"1\",\"new\":\"2\",\"direction\":\"upgrade\"}],\"sources\":[],\"issues\":{\"new\":[],\"resolved\":[]}}],\"summary\":{\"repositories\":{\"value\":99999}}}",
  )?
  let value: Map[Str, Any] = decoded.require()?
  assert changes.page(value)?.markup == "<header class=\"ui-page-header\"><h1>Changes</h1></header><p class=\"page-sub\">main → working tree · 1 repository · 1 upgraded</p>\n<section class=\"ui-panel\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Needs a look</h2></div><div class=\"ui-panel-meta\">downgrades, source changes and new issues</div></div><div class=\"ui-panel-body ui-panel-flush\"><div class=\"ui-empty-state\"><div class=\"ui-empty-body\"><div class=\"ui-empty-text\"><p class=\"ui-empty-title\">No downgrades, source changes or new issues</p></div></div></div></div></section>\n<section class=\"ui-panel\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Every change</h2></div><div class=\"ui-panel-meta\">1 repository, by name</div></div><div class=\"ui-panel-body ui-panel-flush\"><ul class=\"change-list\"><li class=\"change-repo\"><div><a href=\"repos/acme/up/index.html\" class=\"mono\">acme/up</a><div class=\"note\">1 change</div></div><div><div class=\"change-group\">Upgraded · 1</div><ul class=\"plain-list\"><li><span class=\"mono\">safe</span> 1 → 2</li></ul></div></li></ul></div></section>"
}

test empty_python_parity [error] {
  let decoded = codec.decode(
    "json",
    "{\"baseline\":true,\"from\":\"base\",\"to\":\"head\",\"repositories\":[],\"summary\":{\"repositories\":{\"value\":99999}}}",
  )?
  let value: Map[Str, Any] = decoded.require()?
  assert changes.page(value)?.markup == "<header class=\"ui-page-header\"><h1>Changes</h1></header><p class=\"page-sub\">base → head · no changes</p>\n<section class=\"ui-panel\"><div class=\"ui-panel-head\"><div class=\"ui-panel-title\"><h2>Changes</h2></div></div><div class=\"ui-panel-body ui-panel-flush\"><div class=\"ui-empty-state\"><div class=\"ui-empty-body\"><div class=\"ui-empty-text\"><p class=\"ui-empty-title\">Nothing changed</p></div></div></div></div></section>"
}

test no_baseline_python_parity [error] {
  let decoded = codec.decode(
    "json",
    "{\"baseline\":false,\"from\":\"base\",\"to\":\"head\",\"repositories\":[],\"summary\":{\"repositories\":{\"value\":99999}}}",
  )?
  let value: Map[Str, Any] = decoded.require()?
  assert changes.page(value)?.markup == "<header class=\"ui-page-header\"><h1>Changes</h1></header><p class=\"unknown\">no baseline: the previous revision has no dependency inventory</p>"
}

test invalid_and_absent_diff [error] {
  assert changes.page(null)?.markup == "<header class=\"ui-page-header\"><h1>Changes</h1></header><p class=\"unknown\">no baseline: the previous revision has no dependency inventory</p>"
  let bad: Map[Str, Any] = {
    baseline: true,
    from: "a",
    to: "b",
    repositories: [
      {
        repository: "acme/x",
        status: "oops",
        state: {},
        versions: [],
        sources: [],
        issues: {
          new: [],
          resolved: [],
        },
      },
    ],
  }
  assert changes.page(bad) is Err(_)
}

test recorded_native_diff [error] {
  let raw = codec.decode(
    "json",
    "{\"baseline\":true,\"from\":\"22b43ae877ea37b529c610ab2cc3f9a02b1a8d23\",\"inventory\":\"data/dependencies/v1\",\"repositories\":[{\"commit\":{\"new\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\",\"old\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"},\"instances\":{\"added\":[{\"component\":\"pkg:cargo/foo\",\"id\":\"pkg:cargo/foo@1.1.0#\",\"purl\":\"pkg:cargo/foo@1.1.0\",\"source_kind\":\"registry\",\"version\":\"1.1.0\"}],\"removed\":[{\"component\":\"pkg:cargo/foo\",\"id\":\"pkg:cargo/foo@1.0.0#\",\"purl\":\"pkg:cargo/foo@1.0.0\",\"source_kind\":\"registry\",\"version\":\"1.0.0\"}]},\"issues\":{\"new\":[],\"resolved\":[]},\"repository\":\"acme/tool\",\"sources\":[],\"state\":{\"new\":\"complete\",\"old\":\"complete\"},\"status\":\"changed\",\"versions\":[{\"component\":\"pkg:cargo/foo\",\"direction\":\"upgrade\",\"ecosystem\":\"cargo\",\"name\":\"foo\",\"new\":\"1.1.0\",\"old\":\"1.0.0\"}]}],\"summary\":{\"instances_added\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":1},\"instances_removed\":{\"denominator\":\"all instances\",\"unit\":\"instances\",\"value\":1},\"issues_new\":{\"denominator\":\"all coverage issues\",\"unit\":\"issues\",\"value\":0},\"issues_resolved\":{\"denominator\":\"all coverage issues\",\"unit\":\"issues\",\"value\":0},\"repositories\":{\"denominator\":\"selected repositories\",\"unit\":\"repositories\",\"value\":1},\"sources_changed\":{\"denominator\":\"all instances\",\"unit\":\"sources\",\"value\":0},\"versions_added\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_changed\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_downgraded\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_removed\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":0},\"versions_upgraded\":{\"denominator\":\"all version changes\",\"unit\":\"version changes\",\"value\":1}},\"to\":\"working tree\"}\n",
  )?
  let document: Map[Str, Any] = raw.require()?
  let html = changes.page(document)?.markup
  assert "1 repository · 1 upgraded" in html and "acme/tool" in html
  assert "<span class=\"mono\">foo</span> 1.0.0 → 1.1.0" in html
}
