##! Read pinned source paths offline, including untagged repositories.
use checkout
use intent
use repomod.language_policy

enum PinState: Str { Complete = "complete", Incomplete = "incomplete", Failed = "failed", Unavailable = "unavailable" }
type Pin = {commit: Str, state: PinState, loc_fingerprint: Str}
type Index = {schema: Int, loc_version: Str, repositories: Map[Str, Pin]}
enum Role: Str {
  Vendor = "vendor",
  Fixture = "fixture",
  Test = "test",
  Generated = "generated",
  Tool = "tool",
  Unclassified = "unclassified",
}

pure role(path: Str) -> Role {
  let parts = path.split("/")
  if "vendor" in parts or "third_party" in parts { return .Vendor }
  if "fixtures" in parts or "fixture" in parts { return .Fixture }
  if "tests" in parts or "benches" in parts or "oracle" in parts or path.ends_with("_test.rs") or path.ends_with("_tests.rs") { return .Test }
  if "generated" in parts or path.ends_with(".generated.rs") { return .Generated }
  if "xtask" in parts or "tools" in parts or "scripts" in parts { return .Tool }
  .Unclassified
}

cli main() {
  let catalog = toml.decode(p"fleet/catalog.toml".read_text()?)?.require(intent.Object)?
  let index = json.decode(p"fleet/loc/v1/index.json".read_text()?)?.require(Index)?
  let policy = language_policy.load(p"fleet/policy/language-policy.toml")?
  fail "unsupported LOC inventory schema" unless index.schema == 1
  for item in index.repositories {
    let repository = item.key
    let commit = item.value.commit
    fail f"missing pin for {repository}" unless item.value.state == Complete and rx"\A[0-9a-f]{40}\z".matches(commit)
    let directory = checkout.location(catalog, repository)?
    let tree = checkout.git(directory, ["ls-tree", "-r", "-z", "--name-only", commit], 60s)?
    fail f"{repository} at {commit}: {tree.stderr}" unless tree.ok
    let paths = tree.stdout.split("\0")
    let manifests = set.from([p for p in paths if p == "Cargo.toml" or p.ends_with("/Cargo.toml")])
    let files = collect {
      for path in paths {
        continue unless path.ends_with(".rs")
        let build = (path == "build.rs" or path.ends_with("/build.rs")) and path[..path.count_chars() - "build.rs".count_chars()] + "Cargo.toml" in manifests
        yield {path, role: role(path), adjacent_build: build, disposition: language_policy.rust_disposition(policy, repository, path)}
      }
    }
    print (json.encode({repository, commit, manifests: manifests.to_list() |> sort(), files})?)
  }
}
