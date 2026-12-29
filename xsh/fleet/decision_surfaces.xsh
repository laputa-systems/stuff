##! Enumerate unreviewed local refs and worktree state for a restricted owner inventory.
use api
use checkout
use intent

type Source = {repo: Str, remote: Str?}
type Coverage = {observations: List[Source]}
type Inventory = {coverage: Coverage}
type Tree = {path_digest: Str, revision: Str, dirty: Bool?}
type Branch = {name: Str, revision: Str}
type Inputs = {branches: List[Branch], worktrees: List[Tree], execution_paths: List[Str]?}

proc read(root: Path, args: List[Str]) -> Result[Str, Error] {
  let result = checkout.git(root, ["--no-replace-objects", @args])?
  fail "unavailable Git surface" unless result.ok
  Ok(result.stdout)
}

proc observe(data: intent.Object, source: Source) -> Result[Inputs, Error] {
  let root = checkout.validated(checkout.location(data, source.repo)?, source.repo)?
  let refs = read(root, ["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads", "refs/remotes/origin"])?
  let branches: List[Branch] = collect {
    for line in refs.lines() {
      let fields = line.words()
      fail "invalid Git reference" unless fields.len() == 2
      yield {name: fields[1], revision: fields[0]}
    }
  }
  let trees = read(root, ["worktree", "list", "--porcelain", "-z"])?
  let worktrees: List[Tree] = collect {
    for entry in trees.split("\0\0") {
      continue when entry == ""
      let fields = entry.split("\0")
      guard fields.len() >= 2 and fields[0].starts_with("worktree ") and fields[1].starts_with("HEAD ") else {
        fail "invalid Git worktree"
      }
      let location = fields[0][9..]
      let revision = fields[1][5..]
      let dirty = try {
        let path = checkout.validated(fp"{location}", source.repo)?
        let changes = read(path, ["status", "--porcelain", "-z"])?
        fail "worktree moved" unless read(path, ["rev-parse", "HEAD"])?.trim() == revision
        !changes.is_empty()
      }
      yield {path_digest: bytes.from_text(location).sha256().hex(), revision, dirty: dirty ?? null}
    }
  }
  let paths = if let revision = source.remote {
    fail "invalid input commit" unless rx"^[0-9a-f]{40}$".matches(revision)
    if let Ok(listing) = read(root, ["ls-tree", "-rz", "--name-only", revision]) {
      [path for path in listing.split("\0") if rx"(?i)(^|/)(agents[.]md|roadmap[^/]*|todo[^/]*|handoff[^/]*|campaign[^/]*|work/(tickets|decisions)/.*|[.]github/workflows/.*)$".matches(path)]
    } else { null }
  } else { null }
  Ok({branches, worktrees, execution_paths: paths})
}

cli main(inventory: Path) {
  let data = api.load_catalog(p"fleet/catalog.toml")?
  let sources = json.read(inventory)?.require(Inventory)?.coverage.observations
  for source in sources {
    let inputs = observe(data, source) ?? null
    print (json.encode({repo: source.repo, remote: source.remote, inputs, complete: false})?)
  }
}
