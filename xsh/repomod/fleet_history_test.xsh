##! Progress compares the same repositories by the same method and dates changes by their commit.
use dependency_loc_view as loc
use fleet.intent
use fleet_evidence as evidence
use fleet_history as history
use fleet_text as text

const hash_a = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const hash_b = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const zero = "0000000000000000000000000000000000000000"

pure pipeline(name: Str, days: Int, job: Float?, minutes: Float?, sufficient = true) -> evidence.Pipeline {
  evidence.Pipeline(
    name:,
    sufficient:,
    window_days: days,
    job: "ci",
    job_p90: job,
    green_p50: null,
    green_p90: null,
    success: null,
    flakes: null,
    queue_p90: null,
    minutes:,
  )
}

proc catalog(source: Str) -> Result[intent.Object, Error] { codec.decode("toml", source)?.require() }

test git_log_versions_skip_deletions_and_keep_the_last_of_a_day [error] {
  let log = [
    f"{hash_b} 2026-12-02",
    f":100644 100644 {hash_a} {hash_b} M\tf",
    f"{hash_a} 2026-12-02",
    f":100644 100644 {hash_b} {hash_a} M\tf",
    f"{hash_a} 2026-12-01",
    f":100644 000000 {hash_a} {zero} D\tf",
    f"{hash_b} 2026-11-30",
    f":000000 100644 {zero} {hash_a} A\tf",
  ].join("\n")
  let rows = history.versions(log)
  assert [row.date for row in rows] == ["2026-12-02", "2026-12-02", "2026-11-30"]
  let days = history.daily(rows)
  assert [row.date for row in days] == ["2026-11-30", "2026-12-02"]
  assert days[1].blob == hash_b
}

test comparisons_pair_repositories_measured_over_equal_windows [error] {
  let old = [
    pipeline("a", 7, 100.0, 70.0),
    pipeline("b", 7, 200.0, 140.0),
    pipeline("thin", 7, 9000.0, 9000.0, sufficient: false),
    pipeline("window", 28, 9000.0, 9000.0),
    pipeline("gone", 7, 9000.0, 9000.0),
  ]
  let new = [
    pipeline("a", 7, 50.0, 35.0),
    pipeline("b", 7, 150.0, null),
    pipeline("thin", 7, 1.0, 1.0),
    pipeline("window", 7, 1.0, 1.0),
    pipeline("added", 7, 1.0, 1.0),
  ]
  let rows = history.pipelines(old, new, "then", "now")
  assert [row.metric for row in rows] == ["Median critical job, p90", "Runner minutes per day"]
  assert rows[0].before == 150.0 and rows[0].after == 100.0 and rows[0].compared == 2
  assert rows[1].before == 10.0 and rows[1].after == 5.0 and rows[1].compared == 1
  assert history.pipelines(old, [pipeline("added", 7, 1.0, 1.0)], "then", "now").is_empty()
}

test a_campaign_withheld_now_or_before_has_no_history [error] {
  let old = catalog("[campaigns.was-hidden]\nrepositories = [\"acme/open\", \"acme/secret\"]\ndisposition = \"proposed\"\n[campaigns.now-hidden]\nrepositories = [\"acme/open\"]\ndisposition = \"proposed\"\n")?
  let new = catalog("[campaigns.was-hidden]\nrepositories = [\"acme/open\"]\ndisposition = \"active\"\n[campaigns.now-hidden]\nrepositories = [\"acme/open\"]\ndisposition = \"active\"\n")?
  let rule = text.visibility(["acme/open"], ["acme/open", "acme/secret"])
  let rows = history.transitions(old, new, "2026-12-02", set.from(["acme/open"]), rule)?
  assert [row.campaign for row in rows] == ["now-hidden"]
  let record = history.History(events: rows, comparisons: [], gaps: [], dates: {}, orchestration: [], orchestration_from: "")
  assert history.limited(record, set.from(["was-hidden"])).events.is_empty()
}

test a_comparison_that_pairs_nothing_becomes_a_gap [error] {
  let row = history.Comparison(
    group: "CI",
    metric: "m",
    unit: "minutes",
    before: 0.0,
    after: 0.0,
    from: "then",
    to: "now",
    compared: 0,
    better: .Lower,
  )
  let empty = history.settled("CI", history.Part(comparisons: [row], gaps: [], date: "d"))
  assert empty.comparisons.is_empty() and [gap.metric for gap in empty.gaps] == ["CI"]
  let kept = history.settled("CI", history.Part(comparisons: [{...row, compared: 2}], gaps: [], date: "d"))
  assert kept.comparisons.len() == 1 and kept.gaps.is_empty()
}

test campaign_transitions_name_only_visible_campaigns [error] {
  let old = catalog("""
[campaigns.open]
repositories = ["acme/open"]
disposition = "proposed"
[campaigns.hidden]
repositories = ["acme/open", "acme/secret"]
disposition = "proposed"
""")?
  let new = catalog("""
[campaigns.open]
repositories = ["acme/open"]
disposition = "active"
decision = {reason = "after acme/secret", source = "https://github.com/acme/secret/pull/1"}
[[campaigns.open.evidence]]
stage = "implemented"
revision = "abc"
source = "https://github.com/acme/open/pull/1"
[campaigns.hidden]
repositories = ["acme/open", "acme/secret"]
disposition = "active"
[campaigns.fresh]
repositories = ["acme/open"]
disposition = "paused"
""")?
  let rule = text.visibility(["acme/open"], ["acme/open", "acme/secret"])
  let rows = history.transitions(old, new, "2026-12-02", set.from(["acme/open"]), rule)?
  assert set.from([row.campaign for row in rows]) == set.from(["open", "fresh"])
  let moved = [row for row in rows if row.change == .Moved][0]
  assert moved.label == "proposed to active"
  assert moved.detail == "after a repository not shown" and moved.source == "(source not shown)"
  assert [row.label for row in rows if row.change == .Evidenced] == ["implemented"]
  assert [row.label for row in rows if row.change == .Recorded] == ["paused"]
}

pure xsh(code: Int) -> List[loc.Language] {
  [
    {name: "XSH", files: 1, code, comment: 0, blank: 0, shebang: 0},
    {name: "Rust", files: 1, code: 100, comment: 0, blank: 0, shebang: 0},
    {name: "JSON", files: 1, code: 9000, comment: 0, blank: 0, shebang: 0},
  ]
}

pure sized(name: Str, state: loc.BaselineState, date = "2026-09-01") -> loc.Repository {
  let sizes: Map[Str, Int] = {XSH: 10, Rust: 100, JSON: 9000}
  let code = if state == .Counted { sizes } else { null }
  let steps: List[loc.Step] = if state == .Absent { [] } else { [{date, code}] }
  loc.Repository(
    name:,
    commit: null,
    state: .Complete,
    languages: xsh(30),
    error: null,
    history: loc.History(since: date, steps:),
  )
}

test code_size_pairs_repositories_counted_at_both_dates {
  let state: loc.SnapshotState = .Failed
  let failed = {...sized("failed", .Counted), state}
  let rows = [
    sized("a", .Counted),
    sized("b", .Counted),
    sized("new", .Absent),
    sized("lost", .Unknown),
    sized("stale", .Counted, date: "2026-08-01"),
    failed,
  ]
  let found = history.code_sizes(rows, "2026-12-26")
  assert [row.metric for row in found] == ["Lines of code", "Lines of XSH"]
  assert found[0].before == 220.0 and found[0].after == 260.0 and found[0].compared == 2
  assert found[1].before == 20.0 and found[1].after == 60.0 and found[1].from == "2026-09-01"
  assert history.settled("Code size", history.Part(comparisons: history.code_sizes([], ""), gaps: [], date: "")).gaps.len() == 1
}
