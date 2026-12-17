##! Release handoff resolution with offline network fixtures and disposable Git trees.
use audit_publications as publications
use fleet.github
use fleet.intent
use handoff_model as model
use handoff_resolve as resolve

pure client() -> github.Client { github.Client(base: "https://example.invalid", token: "") }

pure producer() -> model.Producer {
  model.Producer(repository: "acme/producer", packages: {}, publishes_to_crates_io: true, tools: {})
}

pure offline() -> resolve.Fixtures { resolve.Fixtures(release: null, registry: [], archive: null) }

test approved_tools_and_revision [error] {
  let revision = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let row: intent.Object = {repository: "Acme/Producer", tag: "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
  let other: intent.Object = {repository: "acme/other", tag: "release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}
  let entries: Map[Str, intent.Object] = {alpha: row, beta: other}
  let tools = resolve.approved_tools("acme/producer", entries)
  assert tools.len() == 1 and "alpha" in tools
  assert resolve.handoff_revision("fallback", tools)? == revision
  assert resolve.handoff_revision("fallback", {})? == "fallback"
  let conflicting: Map[Str, intent.Object] = {a: row, b: {tag: "release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}
  assert resolve.handoff_revision("fallback", conflicting) is Err(_)
  let bad: Map[Str, intent.Object] = {a: {tag: "v1.2.3"}}
  assert resolve.handoff_revision("fallback", bad) is Err(_)
}

test unused_remote_inputs_are_not_read [fs, net, process, time, error, io] { |ctx|
  let pins: List[model.Pins] = [{crates: [], kinds: set.empty()}]
  let result = resolve.resolve(producer(), "abc", pins, ctx.temp_root, client(), offline())?
  assert result.assets == null and result.crate_versions.is_empty() and result.archive_sha256 == null
}

test registry_and_release_fixtures [fs, net, process, time, error, io] { |ctx|
  let a = model.CrateSource(name: "serde", index: null)
  let b = model.CrateSource(name: "other", index: "sparse+https://index.example")
  let pins: List[model.Pins] = [{crates: [a, b, a], kinds: set.from(["release-asset"])}]
  let release: intent.Object = {
    tag_name: "release-abc",
    assets: [{name: "archive.tar.xz", size: 42, digest: "sha256:abcdef"}],
  }
  let answer = github.Reply(status: 200, value: release, problem: null)
  let replies: List[publications.Reply] = [
    publications.Reply(
      url: "https://index.crates.io/se/rd/serde",
      status: 200,
      body: "{\"name\":\"serde\",\"vers\":\"1.0.0\",\"yanked\":false}\n{\"name\":\"serde\",\"vers\":\"1.1.0\",\"yanked\":false}\n",
      retry_after: null,
    ),
    publications.Reply(
      url: "https://index.example/ot/he/other",
      status: 200,
      body: "{\"name\":\"other\",\"vers\":\"2.0.0\",\"yanked\":false}\n",
      retry_after: null,
    ),
  ]
  let fake = resolve.Fixtures(release: answer, registry: replies, archive: null)
  let result = resolve.resolve(producer(), "abc", pins, ctx.temp_root, client(), fake)?
  assert result.crate_versions.len() == 2
  assert [row.version for row in result.crate_versions if row.source == a] == ["1.1.0"]
  assert [row.version for row in result.crate_versions if row.source == b] == ["2.0.0"]
  guard let assets = result.assets else { fail "expected assets" }
  assert assets.get("archive.tar.xz")?.sha256 == "abcdef" and assets.get("archive.tar.xz")?.size == 42
  let unpublished = resolve.Fixtures(
    release: github.Reply(status: 404, value: null, problem: "missing"),
    registry: replies,
    archive: null,
  )
  assert resolve.resolve(producer(), "abc", pins, ctx.temp_root, client(), unpublished)?.assets == null
  let missing_digest: intent.Object = {tag_name: "release-abc", assets: [{name: "bad", size: 1}]}
  let bad = resolve.Fixtures(
    release: github.Reply(status: 200, value: missing_digest, problem: null),
    registry: replies,
    archive: null,
  )
  assert resolve.resolve(producer(), "abc", pins, ctx.temp_root, client(), bad) is Err(_)
  let no_versions = resolve.Fixtures(release: answer, registry: [], archive: null)
  assert resolve.resolve(producer(), "abc", pins, ctx.temp_root, client(), no_versions) is Err(_)
}

test released_commit_workspace_versions_and_archive [fs, net, process, time, error, io] { |ctx|
  let root = ctx.temp_root / "project"
  (root / "core").mkdir()
  (root / "xtask").mkdir()
  (root / "Cargo.toml").write_atomic(
    "[workspace]\nmembers = ['core', 'xtask']\n[workspace.package]\nversion = '0.4.0'\n",
  )
  (root / "core/Cargo.toml").write_atomic("[package]\nname = 'gluon_core'\nversion.workspace = true\n")
  (root / "xtask/Cargo.toml").write_atomic("[package]\nname = 'xtask'\nversion = '0.0.0'\npublish = false\n")
  assert (run.capture --bytes git -C $root init -q).status.ok
  assert (run.capture --bytes git -C $root add .).status.ok
  assert (run.capture --bytes git -C $root -c user.name=test -c "user.email=test@example.invalid" commit -qm first).status.ok
  let revision = (run.capture --text git -C $root rev-parse HEAD).stdout.trim()
  (root / "Cargo.toml").write_atomic(
    "[workspace]\nmembers = ['core', 'xtask']\n[workspace.package]\nversion = '0.5.0-dev'\n",
  )
  assert (run.capture --bytes git -C $root -c user.name=test -c "user.email=test@example.invalid" commit -qam next).status.ok
  let selected = resolve.producer_of(root, "acme/gluon", ["rust", "crates-io"], {})?
  let expected_packages: Map[Str, Str] = {"gluon-core": "gluon_core"}
  assert selected.packages == expected_packages and selected.publishes_to_crates_io
  assert ! resolve.producer_of(root, "acme/gluon", ["crates-io", "fork"], {})?.publishes_to_crates_io
  let actual = resolve.package_versions_at(root, revision)?
  let expected_versions: Map[Str, Str] = {"gluon-core": "0.4.0", xtask: "0.0.0"}
  assert actual == expected_versions
  let relative = cd (root) { resolve.package_versions_at(p".", revision)? }?
  assert relative == expected_versions
  assert resolve.package_versions_at(root, "ffffffffffffffffffffffffffffffffffffffff") is Err(_)
  let pins: List[model.Pins] = [{crates: [], kinds: set.from(["source-archive"])}]
  let bytes = bytes.from_text("offline archive")
  let fake = resolve.Fixtures(release: null, registry: [], archive: bytes)
  let result = resolve.resolve(selected, revision, pins, root, client(), fake)?
  assert result.package_versions == actual and result.archive_sha256 == bytes.sha256().hex()
}

test producer_excludes_publish_false_and_empty [fs, error] { |ctx|
  let root = ctx.temp_root / "producer"
  (root / "private").mkdir()
  (root / "empty").mkdir()
  (root / "public").mkdir()
  (root / "private/Cargo.toml").write_atomic("[package]\nname = 'private'\nversion = '1'\npublish = false\n")
  (root / "empty/Cargo.toml").write_atomic("[package]\nname = 'empty'\nversion = '1'\npublish = []\n")
  (root / "public/Cargo.toml").write_atomic("[package]\nname = 'public'\nversion = '1'\npublish = ['crates-io']\n")
  let found = resolve.producer_of(root, "acme/producer", ["crates-io"], {})?
  let wanted: Map[Str, Str] = {public: "public"}
  assert found.packages == wanted
}
