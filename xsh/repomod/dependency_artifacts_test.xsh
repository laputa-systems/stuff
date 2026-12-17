##! Artifact URL detection and continued commands.
use dependency_artifacts as artifacts

test logical_lines_and_urls {
  let rows = artifacts.logical_commands("RUN curl https://example.com/a \\\n  && echo done\nNEXT x\n")
  assert rows.len() == 2 and rows[0].line == 1 and rows[0].text == "RUN curl https://example.com/a && echo done"
  let urls = artifacts.find_artifacts("curl https://example.com/a, https://example.com/a; https://example.com/b.")
  assert [row.url for row in urls] == ["https://example.com/a", "https://example.com/b"]
  assert ! urls[0].pinned and ! urls[0].dynamic
  assert artifacts.find_artifacts(r"perl https://docs\.rs/x curl https://ok.example/x").len() == 1
}

test hashes_and_dynamic {
  let hash = "9f4199d4e90b4b125738390ac737c24f5ba6d2335205008c5288bbfe3fc9ddc9"
  let urls = artifacts.find_artifacts(
    "curl https://example.com/a " + hash + " https://example.com/" + r"${VERSION}" + "/b",
  )
  assert urls.len() == 2 and urls[0].pinned and urls[1].dynamic
  assert ! artifacts.find_artifacts("curl https://example.com/a f" + hash)[0].pinned
}
