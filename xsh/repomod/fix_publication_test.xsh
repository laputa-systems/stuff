##! Publication cap checks over validated GitHub listings.

use fix_publication
use merge

pure branch(name: Str) -> fix_publication.Branch {
  fix_publication.Branch(
    repository: name,
    name: "fix",
    default_branch: "main",
    base: "a",
    head: "b",
    canonical_head: "a",
    canonical_branch: "main",
    replaces: null,
  )
}

pure listed(name: Str, archived = false) -> merge.Listing {
  let pull = merge.Pull(number: 1, url: "url", branch: "fix", sha: "b", draft: true, archived:)
  merge.Listing(repository: name, pulls: [pull, pull], error: null)
}

test count_open_branches_once_and_allow_updates [error] {
  let branches = [branch("org/z"), branch("org/B"), branch("org/a")]
  let listings = [listed("org/z"), listed("org/B", archived: true)]
  let blocked = fix_publication.held(branches, listings, 2)?
  assert blocked.len() == 1 and "org/B" in blocked
  assert "1 repomod fix pull requests were open" in blocked.get("org/B")?
  let full = fix_publication.held(branches, listings, 1)?
  assert full.len() == 2 and "org/z" not in full
  let excess = fix_publication.held(branches, [@listings, listed("org/other")], 1)?
  assert excess.len() == 3
  assert fix_publication.held(branches, [], 0) is Err(_)
  assert fix_publication.held(branches, [], 9) is Err(_)
}

test listing_errors_prevent_all_writes [error] {
  let errors = [
    merge.Listing(repository: "org/z", pulls: [], error: "timeout"),
    merge.Listing(repository: "org/a", pulls: [], error: "invalid"),
  ]
  let blocked = fix_publication.held([branch("org/x"), branch("org/y")], errors, 8)?
  assert blocked.len() == 2
  for entry in blocked {
    assert entry.value == "held: cannot count open repomod fix pull requests (org/a: invalid); rerun repomod fix"
  }
}
