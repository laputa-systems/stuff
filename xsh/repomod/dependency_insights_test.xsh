##! Dependency insight fixtures.
use dependency_convergence as convergence
use dependency_graph as graph
use dependency_insights as insights
use dependency_load as load
use dependency_model as model
use dependency_roles as roles
use fleet.intent

test candidate_policy_cannot_name_an_unregistered_repository [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let catalog = root / "fleet/catalog.toml"
  catalog.parent().mkdir()
  let source = p"fleet/catalog.toml".read_text()?
  catalog.write(source + "\n[policy.'acme/unregistered']\ntier = 2\nstanding = 'campaign-led'\n")
  let checked = convergence.source_regressions("laputa-systems/stuff", p".", root)
  if let Err(problem) = checked {
    assert "unknown repository acme/unregistered" in problem.message, problem.message
  } else {
    fail "unregistered policy accepted"
  }
}

test convergence_ratchets_are_closed_and_required [fs, error] {
  let source = p"fleet/policy/convergence.toml".read_text()?
  let enrolled = "laputa-systems/stuff"
  let bindings = convergence.enrollments(source)?
  assert bindings.get(enrolled)?.len() == 2
  assert bindings.get("other/repo") is Err(_)
  for bad in [
    "version = 1\nratchets = []",
    source.replace("laputa-systems/xsh", with: enrolled),
    source.replace("version = 1", with: "version = 2"),
    source.replace("compile-cache", with: "legacy-scripting"),
    source.replace("legacy-scripting", with: "shell-command"),
  ] {
    assert convergence.enrollments(bad) is Err(_)
  }
}

test candidate_cannot_drop_a_consumer_enrollment [fs, process, env, error] {
  let root = fs.tempdir()?.host_path()?
  let policy = p"fleet/policy/convergence.toml"
  let catalog = p"fleet/catalog.toml"
  (root / policy).parent().mkdir()
  (root / catalog).write(catalog.read_text()?)
  (root / policy).write(policy.read_text()?.replace("laputa-systems/xsh", with: "acme/demo"))
  if let Err(problem) = convergence.source_regressions("laputa-systems/stuff", p".", root) {
    assert "laputa-systems/xsh: lost fleet-policy enrollment" in problem.message, problem.message
  } else {
    fail "removed enrollment accepted"
  }
}

pure instance(ecosystem: Str, name: Str, version: Str, source = "registry") -> model.Instance {
  let purl = f"pkg:{ecosystem}/{name}"
  model.instance(purl + "@" + version + "#", purl + "@" + version, purl, version, source)
}

pure component(item: model.Instance, ecosystem: Str, name: Str) -> model.Component {
  {purl: item.component, ecosystem, name, display_name: name}
}

pure edge(from_id: Str, item: model.Instance, relation = "direct", scope = "runtime") -> model.Edge {
  {
    from_id,
    to_id: item.id,
    relation,
    scope,
    optional: false,
    constraint: null,
    resolved_version: item.version,
    condition: null,
    source_kind: item.source_kind,
    resolution: "resolved",
    evidence: [],
  }
}

pure repo(
  name: Str,
  instances: List[model.Instance],
  components: List[model.Component],
  edges: List[model.Edge],
  tags: List[Str] = [],
) -> model.RepositoryData {
  {
    repository: name,
    tags,
    inputs: [],
    inputs_fingerprint: "fp",
    projects: [{id: ".:cargo", ecosystem: "cargo", directory: "."}],
    components,
    instances,
    edges,
    issues: [],
    schema: 1,
  }
}

pure build(repositories: Map[Str, model.RepositoryData]) -> Result[graph.Graph, Error] {
  let inventory = load.Inventory(path: p".", repositories:, entries: {})
  graph.build_graph(inventory, {}, set.empty())
}

test distribution_separates_packages_from_library_lookups {
  let apk = instance("apk", "zlib", "1")
  let next = instance("apk", "zlib", "2")
  let entries = [
    component(apk, "apk", "zlib"),
    component(instance("system", "apt/git", "1"), "system", "apt/git"),
    component(instance("system", "ZLIB", "1"), "system", "ZLIB"),
    component(instance("docker", "fleet/alpine", "1"), "docker", "fleet/alpine"),
    component(instance("command", "apk", "1"), "command", "apk"),
    component(instance("cargo", "alpine", "1"), "cargo", "alpine"),
  ]
  let snapshot = repo("acme/one", [apk, next], entries, [edge(".:repo", apk), edge(".:repo", next)])
  let groups = convergence.distribution(snapshot)
  assert groups.apk == [entries[0]] and groups.packages == [entries[1]]
  assert groups.libraries == [entries[2]] and groups.images == [entries[3]]
  assert groups.commands == 1
}

test provider_ratchet_tracks_scope_and_ignores_mirrors_as_ownership [fs, error] {
  let policy = roles.load_roles(p"fleet/dependency-roles.toml")?
  let owned = instance("cargo", "laputa-rustix", "1")
  let abi = instance("cargo", "libc", "1")
  let other = {...instance("cargo", "rustix", "1"), repository_url: "https://mirror.example"}
  let name = "acme/one"
  let snapshot = repo(name, [owned, abi, other], [
    component(owned, "cargo", "laputa-rustix"),
    component(abi, "cargo", "libc"),
    component(other, "cargo", "rustix"),
  ], [edge(".:cargo", owned), edge(".:cargo", abi), edge(owned.id, other, relation: "transitive")])
  let old: Map[Str, model.RepositoryData] = {"acme/one": snapshot}
  let initial = convergence.scan(policy, old, [name])
  assert initial.uses["system-calls"].len() == 2
  assert convergence.debt(policy, initial).is_empty()
  let current: model.RepositoryData = {...snapshot, edges: [@snapshot.edges, edge(".:cargo", other), edge(".:cargo", other), edge(".:cargo", other, scope: "dev")]}
  let census = convergence.scan(policy, old.set(name, current), [name])
  assert census.direct == 3 and census.identities == 3
  let review = convergence.Choice(repository: name, role: "system-calls", option: "upstream-rustix", scope: "runtime")
  assert convergence.debt(policy, census) == [review, {...review, scope: "dev"}]
  let alone: model.RepositoryData = {...snapshot, edges: [edge(".:cargo", abi)]}
  let without_preferred = convergence.scan(policy, old.set(name, alone), [name])
  assert convergence.debt(policy, without_preferred) == [{...review, option: "libc"}]
  let partial: model.RepositoryData = {...current, issues: [model.issue("missing_lock", "no lock")]}
  assert convergence.comparable(old, old.set(name, partial), [name]).is_empty()
  assert convergence.comparable(old, old.set(name, current), [name]) == [name]
}

test bind_xsh_observations_to_the_packaged_bytes_and_native_job [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "XSH proof")?
  let policy = root / "fleet/policy"
  policy.mkdir(true)
  (policy / "platforms.toml").write("platform_pairs = ['linux/arm64']")
  let revision = "1234567890123456789012345678901234567890"
  let runtime = "abcdefabcdefabcdefabcdefabcdefabcdefabcd"
  let sysroot = bytes.from_text("archive").sha256().hex()
  let triple = "aarch64-unknown-linux-musl"
  let url = f"https://github.com/joshuarli/crabc/releases/download/release-{runtime}/crabc-static-{triple}.tar.xz"
  let job = "https://github.com/laputa-systems/xsh/actions/runs/123/job/456"
  json.write(root / "job.json", {id: 456, run_id: 123, html_url: job, head_sha: revision, workflow_name: "Crabc release dry run", name: f"Package {triple}", conclusion: "success"})
  (root / "crabc.lock").write(f"{triple} {url} 7 {sysroot} {runtime}\n")
  var rows = "targets = []\n"
  var log = f"time [crabc-install target={triple}] {url}\ntime [docker-dist target={triple}] docker run -e XSH_SOURCE_REVISION={revision}\n"
  for binary in ["xsh", "xsht"] {
    (root / binary).write(binary)
    let digest = hash.sha256(root / binary)?.hex()
    rows += f"""[[artifacts]]
repository = "laputa-systems/xsh"
binary = "{binary}"
revision = "{revision}"
target = "linux-arm64"
sha256 = "{digest}"
linkage = "static PIE"
runtime = "Crabc"
source = "https://github.com/laputa-systems/xsh/blob/{revision}/dev/crabc.lock"
build_class = "ci"
runtime_revision = "{runtime}"
sysroot_sha256 = "{sysroot}"
job = "{job}"
"""
    log += f"time [verify-crabc-link target={triple}] {binary} sha256={digest} libc.a members=1 trace=/out/{binary}.crabc-link-trace\n"
  }
  (policy / "convergence.toml").write(rows)
  let transcript = root / "native.log"
  transcript.write(log)
  convergence.verify_xsh_links(root, root)
  for field in [sysroot, runtime, "static PIE", "linux-arm64", "ci"] {
    let altered = match field {
      "ci" => "release"
      "static PIE" => "dynamic"
      else => "wrong"
    }
    (policy / "convergence.toml").write(rows.replace(field, with: altered))
    assert convergence.verify_xsh_links(root, root) is Err(_), field
  }
  (policy / "convergence.toml").write(rows)
  for part in [revision, runtime, triple, "sha256=", "members=1", "/xsht.crabc-link-trace"] {
    transcript.write(log.replace(part, with: "wrong"))
    assert convergence.verify_xsh_links(root, root) is Err(_), part
  }
  transcript.write(log + log)
  assert convergence.verify_xsh_links(root, root) is Err(_)
  transcript.write(log)
  (root / "xsht").write("other")
  assert convergence.verify_xsh_links(root, root) is Err(_)
  (root / "xsht").write("xsht")
  let metadata = root / "job.json"
  let original = metadata.read_text()?
  for part in ["success", "Crabc release dry run", revision, "/job/456"] {
    metadata.write(original.replace(part, with: "other"))
    assert convergence.verify_xsh_links(root, root) is Err(_), part
  }
}

test validate_every_artifact_before_filtering [fs, error] {
  let source = p"fleet/policy/convergence.toml".read_text()?
  let platforms = ["linux/amd64", "linux/arm64", "darwin/arm64"]
  assert convergence.decode_policy(source, platforms) is Ok(_)
  for field in ["sysroot_sha256", "runtime_revision", "job", "build_class"] {
    let broken = source.replace(f"{field} = \"", with: f"{field} = \"!")
    assert convergence.decode_policy(broken, platforms) is Err(_), field
  }
  let cross_repo = source.replace("laputa-systems/xsh/actions/", with: "laputa-systems/stuff/actions/")
  assert convergence.decode_policy(cross_repo, platforms) is Err(_)
  for pattern in ["linux-arm64", "dynamic", "musl", "sha256 = \"", "revision = \"", "https://github.com/"] {
    let broken = source.replace(pattern, with: pattern + "!")
    assert convergence.decode_policy(broken, platforms) is Err(_), pattern
  }
  assert convergence.decode_policy(source + "\ncrypto = 'typo'\n", platforms) is Err(_)
}

test version_order {
  assert insights.release("cargo", "1-alpha") == null
  assert insights.release("cargo", "v1.002-alpha") == ["1", "2"]
  assert insights.release("pypi", "1!01.002rc1") == ["1", "2"]
  for pair in [["0.0.99", "0.0.101"], ["0.4.0", "0.5.0"], ["3.0.0-next.9", "3.0.0-next.57"], ["3.0.0-next.57", "3.0.0"]] {
    assert insights.is_behind("cargo", pair[0], pair[1])
    assert ! insights.is_behind("cargo", pair[1], pair[0])
  }

  assert ! insights.is_behind("cargo", "git-main", "1.0.0")
  for pair in [
    ["1.0.dev1", "1.0a1.dev1"],
    ["1.0a1.dev1", "1.0a1"],
    ["1.0rc2", "1.0rc10"],
    ["1.0rc10", "1.0"],
    ["1.0", "1.0.post1.dev1"],
    ["1.0.post1.dev1", "1.0.post1"],
    ["1.0+2", "1.0+10"],
    ["2.0", "1!1.0"],
  ] {
    assert insights.is_behind("pypi", pair[0], pair[1])
    assert ! insights.is_behind("pypi", pair[1], pair[0])
  }
}

test declarations_outdated_and_splits [error] {
  let a = instance("cargo", "log", "0.3.0")
  let b = instance("cargo", "log", "0.4.0")
  let local = instance("cargo", "local", "1", "path")
  let r1 = repo(
    "acme/one",
    [a, local],
    [component(a, "cargo", "log"), component(local, "cargo", "local")],
    [edge(".:cargo", a), edge(".:cargo", a, scope: "dev"), edge(".:cargo", local)],
  )
  let r2 = repo("acme/two", [b], [component(b, "cargo", "log")], [edge(".:cargo", b)], tags: ["fork"])
  let data = build({"acme/one": r1, "acme/two": r2})?
  let found = insights.declarations(data)
  assert found.len() == 2 and found[0].scopes == set.from(["runtime", "dev"])
  assert insights.forks(data) == ["acme/two"] and insights.owned(data, found).len() == 1
  let enrichment: Map[Str, intent.Object] = {"pkg:cargo/log@0.3.0": {latest: "0.4.0"}}
  let stale = insights.outdated(found, enrichment)
  assert stale.len() == 1 and stale[0].latest == "0.4.0" and insights.outdated_repositories(stale[0]) == 1
  let split = insights.splits(found, enrichment, {})
  assert split.len() == 1 and split[0].basis == .Latest and insights.off_target(split[0]) == ["acme/one"]
  assert insights.drift(split, stale).is_empty()
  let pin = insights.splits(found, {}, {})
  assert pin[0].basis == .NewestInUse and pin[0].target == "0.4.0"
}

test roles_vulnerabilities_and_scorecards [error] {
  let lexopt = instance("cargo", "lexopt", "1")
  let clap = instance("cargo", "clap", "1")
  let tokio = instance("cargo", "tokio", "1")
  let a = repo(
    "acme/mixed",
    [lexopt, clap, tokio],
    [component(lexopt, "cargo", "lexopt"), component(clap, "cargo", "clap"), component(tokio, "cargo", "tokio")],
    [edge(".:cargo", lexopt), edge(".:cargo", clap), edge(".:cargo", tokio)],
  )
  let b = repo(
    "acme/locked",
    [clap, tokio],
    [component(clap, "cargo", "clap"), component(tokio, "cargo", "tokio")],
    [edge(".:cargo", clap), edge(clap.id, tokio, relation: "transitive")],
  )
  let data = build({"acme/mixed": a, "acme/locked": b})?
  let text = "[cli]\necosystem='cargo'\npreferred='lexopt'\n[cli.options]\nlexopt=['lexopt']\nclap=['clap']\n[cli.exceptions]\n'acme/locked'='exception'\n"
  let raw = codec.decode("toml", text)?
  let document: intent.Object = raw.require()?
  let policy = roles.parse_roles_ordered(document, "fixture", text)?
  let found = insights.declarations(data)
  let role_rows = insights.role_uses(policy, found)
  let role = role_rows[0]
  assert insights.overlapping(role) == ["acme/mixed"] and insights.off_preferred(role) == ["acme/mixed"]
  assert role.options.get("clap")? == ["acme/locked", "acme/mixed"]
  assert role.packages.get("acme/mixed")?.get("clap")? == ["clap"]
  let enrichment: Map[Str, intent.Object] = {"pkg:cargo/tokio@1": {latest: "2", vulns: [{id: "RUSTSEC-1"}]}}
  let affected = insights.vulnerable(data, found, enrichment)
  assert affected.len() == 1 and affected[0].advisories == ["RUSTSEC-1"]
  assert affected[0].direct_in == ["acme/mixed"] and affected[0].transitive_in == ["acme/locked"]
  let cards = insights.scorecards(
    ["acme/locked", "acme/mixed"],
    insights.outdated(found, enrichment),
    affected,
    [],
    [role],
  )
  assert cards[0].repository == "acme/mixed" and cards[0].vulnerable == 1 and cards[0].behind == 1
  assert cards[0].mixed_roles == ["cli"] and cards[1].vulnerable == 1
}

pure declaration(repository: Str, ecosystem: Str, name: Str, version: Str) -> insights.Declaration {
  let item = instance(ecosystem, name, version)
  {repository, instance: item, component: component(item, ecosystem, name), version, scopes: set.from(["runtime"])}
}

test alignment_fallback_pins_and_stale_cache {
  let found = [
    declaration("one", "github", "actions/checkout", "v4"),
    declaration("two", "github", "actions/checkout", "v5"),
    declaration("one", "github", "toolchain", "master"),
    declaration("two", "github", "toolchain", "master"),
    declaration("three", "github", "toolchain", "commit"),
  ]
  let rows = insights.splits(found, {}, {"actions/checkout": "v4"})
  assert rows.len() == 2
  let action = [row for row in rows if row.component.name == "actions/checkout"][0]
  let toolchain = [row for row in rows if row.component.name == "toolchain"][0]
  assert action.basis == .ApprovedPin and action.target == "v4" and insights.off_target(action) == ["two"]
  assert toolchain.basis == .MostCommon and toolchain.target == "master"
  assert insights.drift([action], []).len() == 1
  let values: Map[Str, intent.Object] = {"pkg:github/actions/checkout@v4": {latest: "v3"}}
  let nonpin = insights.splits(found, values, {})
  let latest = [row for row in nonpin if row.component.name == "actions/checkout"][0]
  assert latest.target == "v5" and latest.basis == .NewestInUse
}

test docker_digests_and_alpine [error] {
  let image1 = model.instance(
    "docker1",
    "pkg:docker/alpine@3.19?digest=sha256%3Aaaa",
    "pkg:docker/alpine?digest=sha256%3Aaaa",
    "3.19",
    "registry",
  )
  let image2 = model.instance(
    "docker2",
    "pkg:docker/alpine@3.20?digest=sha256%3Abbb",
    "pkg:docker/alpine?digest=sha256%3Abbb",
    "3.20",
    "registry",
  )
  let alpine1 = instance("apk", "git", "1")
  let alpine2 = instance("apk", "git", "2")
  let r1 = repo(
    "one",
    [image1, alpine1],
    [component(image1, "docker", "alpine?digest=sha256:aaa"), component(alpine1, "apk", "git")],
    [edge(".:cargo", image1), edge(".:cargo", alpine1)],
  )
  let r2 = repo(
    "two",
    [image2, alpine2],
    [component(image2, "docker", "alpine?digest=sha256:bbb"), component(alpine2, "apk", "git")],
    [edge(".:cargo", image2), edge(".:cargo", alpine2)],
  )
  let data = build({one: r1, two: r2})?
  let found = insights.declarations(data)
  let rows = insights.splits(found, {}, {})
  assert rows.len() == 1 and rows[0].component.name == "alpine"
  assert rows[0].target == "3.20@sha256:bbb" and rows[0].uses.len() == 2
}

test role_complements_and_standard_library [error] {
  let policy_text = "[system]\necosystem='cargo'\npreferred='rustix'\ncomplements=['libc']\n[system.options]\nrustix=['rustix']\nlibc=['libc']\nnix=['nix']\n[http]\necosystem='pypi'\npreferred='stdlib'\n[http.options]\nstdlib=[]\nrequests=['requests']\n"
  let decoded = codec.decode("toml", policy_text)?
  let document: intent.Object = decoded.require()?
  let policy = roles.parse_roles_ordered(document, "fixture", policy_text)?
  let found = [
    declaration("both", "cargo", "rustix", "1"),
    declaration("both", "cargo", "libc", "1"),
    declaration("bare", "cargo", "libc", "1"),
    declaration("mixed", "cargo", "rustix", "1"),
    declaration("mixed", "cargo", "nix", "1"),
    declaration("web", "pypi", "requests", "1"),
  ]
  let rows = insights.role_uses(policy, found)
  let systems = [row for row in rows if row.role.name == "system"][0]
  let http = [row for row in rows if row.role.name == "http"][0]
  assert insights.overlapping(systems) == ["mixed"]
  assert insights.off_preferred(systems) == ["bare", "mixed"]
  assert insights.in_use(http) == ["requests"] and insights.off_preferred(http) == ["web"]
}

test drift_does_not_hide_approved_pins {
  let old = declaration("one", "github", "actions/checkout", "v4")
  let new = declaration("two", "github", "actions/checkout", "v5")
  let found = [old, new]
  let enrichment: Map[Str, intent.Object] = {"pkg:github/actions/checkout@v4": {latest: "v5"}}
  let outdated = insights.outdated(found, enrichment)
  let split = insights.splits(found, enrichment, {"actions/checkout": "v5"})
  assert insights.drift(split, outdated).len() == 1
  assert insights.off_target(insights.drift(split, outdated)[0]) == ["one"]
}

test latest_shared_across_partial_cache {
  let one = declaration("one", "cargo", "cc", "1.9.0")
  let two = declaration("two", "cargo", "cc", "1.10.0")
  let three = declaration("three", "cargo", "cc", "1.8.0")
  let found = [one, two, three]
  let enrichment: Map[Str, intent.Object] = {
    "pkg:cargo/cc@1.9.0": {latest: "1.11.1"},
    "pkg:cargo/cc@1.10.0": {latest: "1.10.0"},
  }
  let rows = insights.outdated(found, enrichment)
  assert rows.len() == 1 and rows[0].latest == "1.11.1" and insights.outdated_repositories(rows[0]) == 3
  let split = insights.splits(found, enrichment, {})
  assert split.len() == 1 and split[0].target == "1.11.1" and split[0].basis == .Latest
  assert insights.drift(split, rows).is_empty()
  assert insights.outdated([three, two, one], enrichment) == rows
}

test vulnerable_merges_registries [error] {
  let original = instance("cargo", "rustls", "0.23.45")
  let mirrored = model.instance(
    "mirror",
    "pkg:cargo/rustls@0.23.45?repository_url=mirror",
    "pkg:cargo/rustls?repository_url=mirror",
    "0.23.45",
    "registry",
  )
  let r1 = repo("one", [original], [component(original, "cargo", "rustls")], [edge(".:cargo", original)])
  let r2 = repo("two", [mirrored], [component(mirrored, "cargo", "rustls")], [edge(".:cargo", mirrored)])
  let data = build({one: r1, two: r2})?
  let enrichment: Map[Str, intent.Object] = {
    "pkg:cargo/rustls@0.23.45": {latest: "0.23.46", vulns: [{id: "RUSTSEC-1"}]},
    "pkg:cargo/rustls@0.23.45?repository_url=mirror": {latest: "0.23.46", vulns: [{id: "RUSTSEC-1"}]},
  }
  let found = insights.declarations(data)
  let affected = insights.vulnerable(data, found, enrichment)
  assert affected.len() == 1 and affected[0].direct_in == ["one", "two"] and affected[0].advisories == ["RUSTSEC-1"]
  let stale = insights.outdated(found, enrichment)
  assert stale.len() == 1 and stale[0].uses[0].repositories == ["one", "two"]
}
