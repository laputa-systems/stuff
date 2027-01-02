##! Offline handoff orchestration, using injected remote and sync observations.
use fleet.github
use fleet.intent
use handoff_consumers as handoff
use handoff_resolve as resolve

pure client() -> github.Client { github.Client(base: "https://unused.invalid", token: "") }

pure catalog(root: Path) -> intent.Object {
  {
    workspace: {
      root: f"{root}",
      personal_owner: "acme",
    },
    repos: {
      acme: {
        producer: [
          "tool",
        ],
        consumer: [
          "library",
          "rust",
        ],
        empty: [
          "tool",
        ],
        archived: [
          "tool",
        ],
        remoteerror: [
          "tool",
        ],
        missing: [
          "tool",
        ],
        syncfail: [
          "tool",
        ],
      },
    },
    overrides: {
      "acme/consumer": {
        ignore: [
          "example-rule",
        ],
      },
    },
    archived: {},
    policy: {"acme/producer": {tier: 1}, "acme/consumer": {tier: 1}, "acme/empty": {tier: 1}, "acme/archived": {tier: 1}, "acme/remoteerror": {tier: 1}, "acme/missing": {tier: 1}, "acme/syncfail": {tier: 1}},
  }
}

pure fixtures(sync_failed: Bool = false) -> handoff.Fixtures {
  let remotes: intent.Object = {
    "acme/producer": {private: false, archived: false, error: null},
    "acme/consumer": {private: true, archived: false, error: null},
    "acme/empty": {private: false, archived: false, error: null},
    "acme/archived": {private: false, archived: true, error: null},
    "acme/remoteerror": {private: false, archived: false, error: "remote failure"},
    "acme/missing": {private: false, archived: false, error: null},
    "acme/syncfail": {private: false, archived: false, error: null},
  }
  handoff.Fixtures(remotes:, sync_failed:, resolution: resolve.Fixtures(release: null, registry: [], archive: null))
}

proc setup(root: Path) [fs, error] {
  (root / "policy").mkdir()
  (root / "policy/tools-lock.toml").write_atomic("version = 1\n[tools]\n")
  (root / "producer").mkdir()
  (root / "consumer").mkdir()
  (root / "empty").mkdir()
  (root / "syncfail").mkdir()
  (root / "consumer/Cargo.toml").write_atomic(
    "[dependencies]\nproducer={git='https://github.com/acme/producer',rev='aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'}\n",
  )
  Ok()
}

test handoff_rejects_frozen_consumers_before_sync [fs, net, process, env, time, error, io] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  setup(root)
  let data = catalog(root).set("policy", {"acme/producer": {tier: 1}, "acme/consumer": {tier: 3}})
  env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}", REPOMOD_ROOT: f"{root}"}) {
    let result = handoff.prepare(data, "acme/producer", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", ["acme/consumer"], 1, client(), fixtures())
    assert result is Err(_)
  }
}

test prepares_selected_git_consumers [fs, net, process, env, time, error, io] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  setup(root)
  env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}", REPOMOD_ROOT: f"{root}"}) {
    let result = handoff.prepare(
      catalog(root),
      "acme/producer",
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      ["consumer", "empty"],
      2,
      client(),
      fixtures(),
    )?
    assert ! result.failed
    assert result.repositories.len() == 1 and result.repositories[0].name == "acme/consumer"
    assert result.repositories[0].private and result.repositories[0].ignored == ["example-rule"]
    guard let resolved = result.resolved else { fail "expected handoff" }
    assert resolved.revision == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    assert resolved.producer.repository == "acme/producer" and resolved.assets == null
    assert "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" in (root / "consumer/Cargo.toml").read_text()?
  }?
}

test preserves_partial_failures_and_skips_archived [fs, net, process, env, time, error, io] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  setup(root)
  env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}", REPOMOD_ROOT: f"{root}"}) {
    let result = handoff.prepare(
      catalog(root),
      "acme/producer",
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      ["consumer", "archived", "remoteerror", "missing", "syncfail"],
      2,
      client(),
      fixtures(true),
    )?
    assert result.failed and result.repositories.len() == 1 and result.resolved != null
    let no_matches = handoff.prepare(
      catalog(root),
      "acme/producer",
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      ["empty", "archived"],
      1,
      client(),
      fixtures(),
    )?
    assert ! no_matches.failed and no_matches.resolved == null and no_matches.repositories.is_empty()
  }?
}

test approved_revision_and_failed_resolution [fs, net, process, env, time, error, io] {
  let temp = fs.tempdir()?
  defer { temp.close() }
  let root = temp.host_path()?
  setup(root)
  let tool_policy = "version = 1\n[tools.producer]\nrepository = 'acme/producer'\ntag = 'release-cccccccccccccccccccccccccccccccccccccccc'\nproduct = 'producer'\nversion = '1.0'\n[tools.producer.assets.linux]\nname = 'producer.tar'\nsize = 1\nsha256 = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'\n"
  (root / "policy/tools-lock.toml").write_atomic(tool_policy)
  env ({REPOMOD_CATALOG: f"{root / "catalog.toml"}", REPOMOD_ROOT: f"{root}"}) {
    let selected = handoff.prepare(
      catalog(root),
      "acme/producer",
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      ["consumer"],
      1,
      client(),
      fixtures(),
    )?
    assert ! selected.failed
    guard let actual = selected.resolved else { fail "expected handoff" }
    assert actual.revision == "cccccccccccccccccccccccccccccccccccccccc"
    (root / "consumer/sources.lock.json").write_atomic(
      "{\"url\":\"https://github.com/acme/producer/releases/download/release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/producer.tar\"}",
    )
    let missing = handoff.prepare(
      catalog(root),
      "acme/producer",
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      ["consumer"],
      1,
      client(),
      fixtures(),
    )?
    assert missing.failed and missing.resolved == null and missing.repositories.is_empty()
    (root / "policy/tools-lock.toml").write_atomic("version = 2\n[tools]\n")
    let invalid = handoff.prepare(
      catalog(root),
      "acme/producer",
      "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      ["consumer"],
      1,
      client(),
      fixtures(),
    )?
    assert invalid.failed and invalid.resolved == null
  }?
}
