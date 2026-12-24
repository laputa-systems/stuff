##! Offline dashboard weight markup and presentation parity fixtures.
use dependency_ui as ui
use dependency_weight as weight
use dependency_weight_view as view

pure totals() -> Map[Str, Map[Str, weight.Total]] {
  var result: Map[Str, Map[Str, weight.Total]] = {}
  for variant in weight.variants() {
    var languages: Map[Str, weight.Total] = {}
    for language in weight.LANGUAGES {
      let npm = language.key == "npm"
      languages = languages.set(
        language.key,
        weight.Total(bytes: if npm { 1234 } else { 0 }, packages: if npm { 1 } else { 0 }, unknown: 0),
      )
    }

    result = result.set(weight.variant_key(variant), languages)
  }

  result
}

pure fixture() -> weight.Repository {
  let package = weight.Package(
    language: "npm",
    ecosystem: "npm",
    purl: "pkg:npm/a%3Cb",
    name: "a<b",
    version: "1.0",
    bytes: 1234,
    kind: "unpacked",
    direct: true,
    dev_only: false,
    platforms: ["darwin-arm64", "linux-x64-musl", "linux-arm64-musl", "all"],
  )
  var frees: Map[Str, weight.Total] = {}
  var shared: Map[Str, weight.Total] = {}
  for variant in weight.variants() {
    let key = weight.variant_key(variant)
    frees = frees.set(key, weight.Total(bytes: 1234, packages: 1, unknown: 0))
    shared = shared.set(key, weight.Total(bytes: 0, packages: 0, unknown: 0))
  }

  let item = weight.Dependency(repository: "acme/<repo>", package:, frees:, shared:)
  weight.Repository(repository: "acme/<repo>", totals: totals(), heaviest: [package], dependencies: [item])
}

test text_and_notes {
  let zero = weight.Total(bytes: 0, packages: 0, unknown: 0)
  let unknown = weight.Total(bytes: 0, packages: 2, unknown: 2)
  let sized = weight.Total(bytes: 1234, packages: 2, unknown: 1)
  assert view.value_text(zero) == "none" and view.note_text(zero) == "no packages"
  assert view.value_text(unknown) == "size unknown" and view.note_text(unknown) == "2 packages · 2 size unknown"
  assert view.value_text(sized) == "1.2 kB" and view.note_text(sized) == "2 packages · 1 size unknown"
  assert view.dependency_note(sized, unknown) == "2 packages only via it · 2 packages shared"
  assert view.dependency_count(0, 0) == "No direct dependency in the selection brings in third-party packages."
  assert view.dependency_count(2, 3) == "Top 2 of 3 direct dependencies."
}

test weight_page_and_repository_panel {
  let row = fixture()
  let page = view.page([row], ui.html("<aside>extra</aside>"))?.markup
  assert "data-weight-row" in page and "data-dep-list" in page and "data-weight-table" in page
  assert "data-t-darwin-arm64-run-npm=\"1234,1,0\"" in page
  assert "data-f-all-dev=\"1234,1,0\"" in page
  assert "data-platform-toggle=\"darwin-arm64\"" in page
  assert "--r:1.0000" in page and "1.2 kB" in page
  assert "acme/&lt;repo&gt;" in page and "a&lt;b" in page
  assert "<repo>" not in page and "a<b" not in page
  assert "pkg%3Anpm%2Fa%253Cb" in page
  assert "<aside>extra</aside>" in page
  let panel = view.repository_panel(row, "../../../")?.markup
  assert "Dependency weight" in panel and "1.2 kB" in panel and "repo=acme/%3Crepo%3E" in panel
}

test empty_and_unsized {
  let empty = view.page([])?.markup
  assert "No repositories" in empty
  let row = fixture()
  let unsized = {...row, heaviest: []}
  let page = view.page([unsized])?.markup
  assert "Package sizes are not looked up yet" in page
  assert "selected languages report no package sizes" in page
}

test sorting_empty_repositories_and_incomplete_data {
  let row = fixture()
  let zero = weight.Total(bytes: 0, packages: 0, unknown: 0)
  var empty_totals: Map[Str, Map[Str, weight.Total]] = {}
  for variant in weight.variants() {
    var values: Map[Str, weight.Total] = {}
    for language in weight.LANGUAGES { values = values.set(language.key, zero) }
    empty_totals = empty_totals.set(weight.variant_key(variant), values)
  }

  let empty = weight.Repository(repository: "acme/empty", totals: empty_totals, heaviest: [], dependencies: [])
  let output = view.page([empty, row])?.markup
  let full_at = output.find("data-repo=\"acme/&lt;repo&gt;\"") ?? -1
  let empty_at = output.find("data-repo=\"acme/empty\"") ?? -1
  assert full_at >= 0 and empty_at > full_at
  assert "1 repository has no third-party dependencies: acme/empty." in output
  let missing_totals: Map[Str, Map[Str, weight.Total]] = {}
  let missing = {...row, totals: missing_totals}
  assert view.page([missing]) is Err(_)
  assert view.repository_panel(missing, "") is Err(_)
}

test direct_dependency_limits_and_dev_variants {
  let row = fixture()
  let original = row.dependencies[0]
  var dependencies: List[weight.Dependency] = []
  for index in range(32) {
    let package = {...original.package, name: f"package-{index}"}
    dependencies += [{...original, package: package}]
  }

  let zero = weight.Total(bytes: 0, packages: 0, unknown: 0)
  let default_key = weight.variant_key(weight.DEFAULT_VARIANT)
  let dev_only = {
    ...original,
    package.name: "only-dev",
    package.dev_only: true,
    frees: original.frees.set(default_key, zero),
  }
  dependencies += [dev_only]
  let output = view.page([{...row, dependencies: dependencies}])?.markup
  assert "Top 30 of 32 direct dependencies." in output
  assert "data-name=\"only-dev\"" in output
  assert "data-f-darwin-arm64-run=\"0,0,0\"" in output
  assert "data-f-darwin-arm64-dev=\"1234,1,0\"" in output
  assert "ui-badge ui-badge-neutral\">dev</span>" in output
}

test equal_byte_counts_rank_more_packages_first {
  let base = fixture()
  let first = {...base, repository: "acme/a"}
  var updated = base.totals
  for {key, value} in base.totals {
    updated = updated.set(key, value.set("npm", weight.Total(bytes: 1234, packages: 2, unknown: 0)))
  }

  let second = {...base, repository: "acme/z", totals: updated}
  let output = view.page([first, second])?.markup
  let z = output.find("data-repo=\"acme/z\"") ?? -1
  let a = output.find("data-repo=\"acme/a\"") ?? -1
  assert z >= 0 and z < a
}
