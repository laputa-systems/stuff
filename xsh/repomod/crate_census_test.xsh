##! A Cargo workspace is not a crate, and a line count from another commit cannot establish retirement.
use crate_census as census
use dependency_loc_view as loc

test counts_packages_including_workspace_roots [error] {
  assert census.package_name("[workspace]\nmembers = []")? == null
  assert census.package_name("[workspace]\n[package]\nname = 'agent'\nversion.workspace = true")? == "agent"
  assert census.package_name("[package]\nname = ''") is Err(_)
  assert census.package_name("[package]\nversion = '1'") is Err(_)
}

test only_joins_line_counts_at_the_exact_commit {
  let row = loc.Repository(
    name: "fleet/app", commit: "a", state: .Complete,
    languages: [loc.Language(name: "Rust", files: 1, code: 7, comment: 3, blank: 2, shebang: 0)],
    error: null, history: null,
  )
  assert census.rust_lines(row, "a") == 7
  assert census.rust_lines(row, "b") == null
  assert census.rust_lines({...row, state: .Failed}, "a") == null
  assert census.rust_lines({...row, languages: []}, "a") == 0
}

test unrecognized_actions_cannot_become_reviews {
  assert "maybe".require(census.Action) is Err(_)
}

test shared_reviews_require_distinct_explicit_manifests [error] {
  let decision = """
action = "retain"
responsibility = "Device I/O"
requirement = "IRQ handling"
blocker = "No interpreter at boot"
"""
  let group = "[[review]]\nmanifests = ['a/Cargo.toml', 'b/Cargo.toml']\n" + decision
  let reviews = census.reviews(group)?
  assert reviews.len() == 2
  assert reviews.get("a/Cargo.toml")? == reviews.get("b/Cargo.toml")?
  assert reviews.get("c/Cargo.toml") is Err(_)
  assert census.reviews(group + "\n" + group) is Err(_)
  assert census.reviews("[[review]]\nmanifests = []\n" + decision) is Err(_)
}
