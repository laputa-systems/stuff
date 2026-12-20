##! Discovery reconciliation and catalog mutation behavior.

use discover
use fleet.api
use fleet.github
use fleet.intent

const catalog = """
  version = 4
  [workspace]
  root = "~/repos"
  personal_owner = "acme"
  [repos."acme"]
  keep = ["tool"]
  old = ["IGNORE"]
  waiting = []
  # retained description
  """

const fake_server = """
cli main(port_file: Path) {
  let listener = linux.socket(2, 1)?
  linux.bind(listener, {family: "inet", address: "127.0.0.1", port: 0, scope_id: 0})
  linux.listen(listener)
  let port = linux.getsockname(listener)?.port
  port_file.write_atomic(f"{port}")
  while true {
    let fd = linux.accept(listener)?.fd
    let request = unix.read_fd(fd, 65536)?.utf8()?
    let path = request.split(" ")[1]
    let body: Any = if path == "/graphql" {
      {data: {r0: {isArchived: true, isPrivate: false, defaultBranchRef: null, parent: null}}}
    } else if path == "/users/acme" {
      {login: "acme", type: "User"}
    } else if path == "/user" {
      {login: "acme", type: "User"}
    } else if path.starts_with("/users/acme/repos?") and ! ("&page=2" in path) {
      [{full_name: "acme/first", owner: {login: "acme"}, archived: false}]
    } else if path.starts_with("/users/acme/repos?") and path.ends_with("&page=2") {
      [{full_name: "acme/last", owner: {login: "acme"}, archived: false}, {full_name: "acme/old", owner: {login: "acme"}, archived: true}, {full_name: "other/repo", owner: {login: "other"}, archived: false}]
    } else if path.starts_with("/user/repos?") {
      [{full_name: "acme/private", owner: {login: "acme"}, archived: false}, {full_name: "acme/last", owner: {login: "acme"}, archived: false}]
    } else {
      fail f"unexpected route {path}"
    }
    let link = if path.starts_with("/users/acme/repos?") and ! ("&page=2" in path) { f"Link: <http://127.0.0.1:{port}/users/acme/repos?type=all&per_page=100&page=2>; rel=\\\"next\\\"\\r\\n" } else { "" }
    let encoded = codec.encode("json", body)?
    let wire = bytes.from_text(f"HTTP/1.1 200 OK\\r\\nContent-Type: application/json\\r\\n{link}Content-Length: {bytes.from_text(encoded).len()}\\r\\nConnection: close\\r\\n\\r\\n{encoded}")
    var sent = 0
    while sent < wire.len() { sent += unix.write_fd(fd, wire[sent..])? }
    unix.close_fd(fd)
  }
}

"""

test reconciles_case_and_owners [error] {
  let data: intent.Object = {repos: {acme: {keep: ["tool"], old: ["IGNORE"], waiting: []}, beta: {other: ["tool"]}}}
  let result = discover.reconcile(data, ["acme"], ["ACME/keep", "acme/OLD", "acme/new"], [])?
  assert result.uncatalogued == ["acme/new"]
  assert result.missing == []
  assert result.pending == ["acme/new", "acme/waiting"]
  assert discover.render(result) == "added to pending (1):\n  acme/new\npending review (2):\n  acme/new\n  acme/waiting"
}

test updates_catalog_and_retains_comments [fs, env, error] { |ctx|
  let root = ctx.temp_root
  let file = root / "catalog.toml"
  file.write_atomic(catalog)
  let result = discover.update(file, ["ACME/KEEP", "acme/new"], ["acme/old"])?
  assert result.uncatalogued == ["acme/new"]
  assert result.removed == ["acme/old"]
  let text = file.read_text()?
  assert "# retained description" in text
  let data = api.load_catalog(file)?
  let repos = intent.object_at(data, "repos")?
  let acme = intent.object_at(repos, "acme")?
  assert intent.field(acme, "new").require(List[Str])? == []
  assert intent.field(intent.object_at(data, "archived")?, "acme/old") is true
  let again = discover.update(file, ["ACME/NEW"], ["ACME/OLD"])?
  assert again.uncatalogued == [] and again.removed == []
  assert file.read_text()? == text
}

test deletes_legacy_archived_entries_and_overrides [fs, env, error] { |ctx|
  let file = ctx.temp_root / "catalog.toml"
  let source = """
    version = 3
    [workspace]
    root = "~/repos"
    personal_owner = "acme"
    [repos."acme"]
    keep = ["tool"]
    gone = ["tool"]
    # retained description
    [overrides."acme/gone"]
    autofix = false
    reason = "upstream"
    """
  file.write_atomic(source)
  let result = discover.update(file, ["acme/new"], ["ACME/GONE"])?
  assert result.removed == ["acme/gone"]
  let text = file.read_text()?
  assert "# retained description" in text
  let data = api.load_catalog(file)?
  let entries = intent.object_at(intent.object_at(data, "repos")?, "acme")?
  assert ! ("gone" in entries) and "new" in entries
  assert ! ("acme/gone" in intent.object_at(data, "overrides")?)
}

test adds_new_owner_without_losing_existing_catalog [fs, env, error] { |ctx|
  let file = ctx.temp_root / "catalog.toml"
  file.write_atomic(catalog)
  let result = discover.update(file, ["beta/new"], [])?
  assert result.uncatalogued == ["beta/new"]
  let data = api.load_catalog(file)?
  assert intent.field(intent.object_at(intent.object_at(data, "repos")?, "beta")?, "new").require(List[Str])? == []
}

test discovers_paginated_owned_and_private_repositories [fs, net, process, env, time, error] { |ctx|
  guard let probe = linux.socket(2, 1) else { return test.skip("needs Linux sockets") }
  unix.close_fd(probe)
  let port_file = ctx.temp_root / "port"
  let script = ctx.temp_root / "server.xsh"
  script.write_atomic(fake_server)
  let server = spawn run ${ctx.xsh_bin} $script $port_file ?
  defer { server.cancel(signal: "KILL", kill_after: 0ms) }
  for _ in range(500) {
    break when port_file.exists()
    time.sleep(20ms)
  }

  let port = port_file.read_text()?.trim()
  let connection = github.Client(base: f"http://127.0.0.1:{port}", token: "test-token")
  let found = discover.repositories(connection, ["acme"])?
  assert found.len() == 3
  assert "acme/last" in found and "acme/private" in found
  assert ! ("acme/old" in found) and ! ("other/repo" in found)
  let file = ctx.temp_root / "catalog.toml"
  file.write_atomic(catalog.split("keep =")[0] + "gone = []\n")
  let base = connection.base
  let cli = ctx.file.parent() / "cli.xsh"
  let result = run.capture --text --timeout=30s GITHUB_API_URL=$base GH_ENTERPRISE_TOKEN=test-token ${ctx.xsh_bin} \
    $cli discover \
    --owner acme --owner ACME --catalog $file --json
  assert result.status.exit_code()? == 0, result.stderr
  assert result.stdout == "{\"missing\":[],\"owners\":[\"acme\"],\"pending\":[\"acme/first\",\"acme/last\",\"acme/private\"],\"removed\":[\"acme/gone\"],\"uncatalogued\":[\"acme/first\",\"acme/last\",\"acme/private\"]}\n", result.stdout
  let data = api.load_catalog(file)?
  assert intent.field(intent.object_at(data, "archived")?, "acme/gone") is true
}

test concurrent_writers_preserve_both_updates [fs, env, error] { |ctx|
  let file = ctx.temp_root / "catalog.toml"
  file.write_atomic(catalog)
  let results = ["acme/one", "acme/two"] |> par-map(jobs: 2) { |name| discover.update(file, [name], []) } |> collect()
  for result in results { let _ = result? }
  let data = api.load_catalog(file)?
  let entries = intent.object_at(intent.object_at(data, "repos")?, "acme")?
  assert "one" in entries and "two" in entries
  assert "# retained description" in file.read_text()?
}

test legacy_deletion_removes_empty_owner_and_refuses_empty_catalog [fs, env, error] { |ctx|
  let file = ctx.temp_root / "catalog.toml"
  let source = """
    version = 3
    [workspace]
    root = "~/repos"
    personal_owner = "acme"
    [repos."acme"]
    keep = ["tool"]
    [repos."beta"]
    gone = ["tool"]
    """
  file.write_atomic(source)
  let changed = discover.update(file, [], ["beta/gone"])?
  assert changed.removed == ["beta/gone"]
  let data = api.load_catalog(file)?
  assert ! ("beta" in intent.object_at(data, "repos")?)
  let after = file.read_text()?
  assert discover.update(file, [], ["acme/keep"]) is Err(_)
  assert file.read_text()? == after
}

test updates_a_copy_of_the_fleet_catalog [fs, env, error] { |ctx|
  let file = ctx.temp_root / "catalog.toml"
  let source = ctx.file.parent().parent().parent() / "fleet" / "catalog.toml"
  file.write_atomic(source.read_text()?)
  let added = ["laputa-systems/discover-fixture", "fixture-owner/new"]
  let changed = discover.update(file, added, ["laputa-systems/stuff"])?
  assert changed.uncatalogued == added
  assert changed.removed == ["laputa-systems/stuff"]
  let after = file.read_text()?
  let again = discover.update(file, added, changed.removed)?
  assert again.uncatalogued == [] and again.removed == []
  assert file.read_text()? == after
}
