##! Verify that history receipts retain locations and digests without bodies.
use decision_history

test projects_body_without_disclosure [error] {
  let raw = json.decode("[{\"id\":42,\"number\":7,\"updated_at\":\"2026-01-01T00:00:00Z\",\"html_url\":\"https://example.invalid/7\",\"body\":\"private fixture\"}]")?
  let rows = decision_history.summarize(raw)?
  assert rows.len() == 1
  assert rows[0].id == 42
  assert rows[0].number == 7
  assert rows[0].body_sha256 == bytes.from_text("private fixture").sha256().hex()
  assert "private fixture" not in json.encode(rows)?
}

test rejects_missing_identifiers [error] {
  let raw = json.decode("[{\"body\":\"private fixture\"}]")?
  assert decision_history.summarize(raw) is Err(_)
}
