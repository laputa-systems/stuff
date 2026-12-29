##! Restricted, authenticated GitHub observations for the owner inbox.
use github
use intent

type Blob = {isTruncated: Bool, text: Str}
type Entry = {name: Str, mode: Int, object: Blob}
type Tree = {entries: List[Entry]}
type Commit = {oid: Str}
type Objects = {commit: Commit, records: Tree?}

## A successful empty tree is distinct from an unavailable or malformed reply.
export type Remote = {revision: Str?, files: Map[Str, Str]?}

pure query(batch: List[Str], revisions: Map[Str, Str]) -> Result[Str, Error] {
  let clauses = collect {
    for index, name in batch {
      let parts = name.split("/")
      let owner = json.encode(parts[0])?
      let repo = json.encode(parts[1])?
      let revision = revisions.get(name)?
      let oid = json.encode(revision)?
      let path = json.encode(revision + ":work/decisions")?
      yield f"r{index}: repository(owner: {owner}, name: {repo}) " +
        " { commit: object(oid: " + oid + ") { oid } records: object(expression: " + path +
        ") { ... on Tree { entries { name mode object { ... on Blob { isTruncated text } } } } } }"
    }
  }
  Ok("query { " + clauses.join(" ") + " }")
}

## Accept only ordinary, untruncated decision blobs alongside the requested commit.
export pure records(raw: Any, revision: Str) -> Result[Map[Str, Str], Error] {
  guard "records" in raw.require(intent.Object)? else { fail "omitted decision tree" }
  let source = raw.require_exact(Objects)?
  guard source.commit.oid == revision else { fail "mismatched decision source" }
  var files: Map[Str, Str] = {}
  if let tree = source.records {
    for entry in tree.entries {
      guard entry.mode == 33188 and !entry.object.isTruncated and entry.name not in files and
        rx"^[a-zA-Z0-9._-]+[.]json$".matches(entry.name) else { fail "invalid decision entry" }
      files = files.set(entry.name, entry.object.text)
    }
  }
  Ok(files)
}

## Reconcile every catalog entry with accessible repositories in both namespaces.
export proc discover(inventory: Map[Str, intent.Object]) [process, env, net, time, error] -> Result[Map[Str, Remote], Error] {
  let client = github.client()
  guard client.base == github.public_api and client.token != "" else { fail "authenticated GitHub access required" }
  var names = {[item.key.lower()]: item.key for item in inventory}
  let repos = github.read_list(client, "user/repos?per_page=100", "repository")?
  for raw in repos {
    let name = raw.require(intent.Object)?.get("full_name")?.require(Str)?
    if rx"^(joshuarli|laputa-systems)/[a-z0-9_.-]+$".matches(name.lower()) and name.lower() not in names {
      names = names.set(name.lower(), name)
    }
  }
  let all = intent.sorted([item.value for item in names])
  let heads = github.metadata(all, client, hidden_is_inaccessible: true)?
  var revisions: Map[Str, Str] = {}
  var sources: Map[Str, Remote] = {}
  for name in all {
    let metadata = intent.object_at(heads, name)?
    let revision = intent.field(metadata, "sha").require(Str?)?
    sources = sources.set(name, Remote(revision:, files: null))
    if let oid = revision {
      if intent.field(metadata, "error") == null and rx"^[a-f0-9]{40}$".matches(oid) {
        revisions = revisions.set(name, oid)
      }
    }
  }
  let available = intent.sorted(revisions.keys())
  let batches = [[available[i] for i in indexes] for indexes in github.batch_indices(available.len())]
  let calls = [github.Call(path: "graphql", query: query(batch, revisions)?) for batch in batches]
  let replies = github.exchange(client, calls)?
  for position, batch in batches {
    let reply = replies[position]
    continue when reply.error != null
    guard let response = reply.value.require(intent.Object) else { continue }
    continue when "errors" in response
    guard let data = intent.field(response, "data").require(intent.Object) else { continue }
    for index, name in batch {
      let revision = revisions.get(name)?
      guard let files = records(intent.field(data, f"r{index}"), revision) else { continue }
      sources = sources.set(name, Remote(revision:, files:))
    }
  }
  Ok(sources)
}
