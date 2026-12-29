##! Restricted source reads must distinguish malformed trees from absent records.
use decision_sources

test only_complete_regular_blobs_at_the_requested_revision [error] {
  let commit = {oid: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
  let object = {isTruncated: false, text: "sentinel"}
  let entry = {name: "gate.json", mode: 33188, object}
  let valid = {commit, records: {entries: [entry]}}
  assert decision_sources.records(valid, commit.oid)?.get(entry.name)? == object.text
  assert decision_sources.records(valid, "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb") is Err(_)
  assert decision_sources.records({commit, records: null}, commit.oid)?.is_empty()
  assert decision_sources.records({commit}, commit.oid) is Err(_)
  assert decision_sources.records({commit, records: {entries: [entry, entry]}}, commit.oid) is Err(_)
  let link = {name: "gate.json", mode: 40960, object}
  let unsafe = {name: "../gate.json", mode: 33188, object}
  let partial = {name: "gate.json", mode: 33188, object: {isTruncated: true, text: "clipped"}}
  for bad in [link, unsafe, partial] {
    assert decision_sources.records({commit, records: {entries: [bad]}}, commit.oid) is Err(_)
  }
}
