##! World dashboard body parity and escaping.
use dependency_enrichment as enrich
use dependency_model as model
use dependency_world as world
use dependency_world_view as view

pure fixture() -> world.World {
  let first = model.Component(purl: "pkg:cargo/serde", ecosystem: "cargo", name: "serde", display_name: "serde")
  let second = model.Component(
    purl: "pkg:npm/@acme/lib",
    ecosystem: "npm",
    name: "@acme/lib",
    display_name: "<library>",
  )
  let packages: List[world.Package] = [
    {
      component: first,
      owner: "github.com/serde-rs",
      origin: .ThirdParty,
      in_repo: false,
      direct: true,
      repositories: [
        "acme/a",
        "acme/b",
      ],
      mirror: .Mirrored,
      unmirrored_versions: [],
    },
    {
      component: second,
      owner: "github.com/acme",
      origin: .Yours,
      in_repo: false,
      direct: false,
      repositories: [
        "acme/a",
      ],
      mirror: .Partial,
      unmirrored_versions: [
        "1.0.0",
      ],
    },
  ]
  let mirrors: Map[Str, enrich.MirrorCatalog] = {
    cargo: {url: "https://mirror", fetched_at: 1000.0, packages: {}},
    npm: {url: "https://mirror", fetched_at: 2000.0, packages: {}},
  }
  {packages, repositories: ["acme/a", "acme/b"], owners: set.from(["github.com/acme"]), mirrors}
}

proc render_fixture() -> Result[Str, Error] {
  let instances = [
    model.instance("1", "pkg:cargo/serde@1.0", "pkg:cargo/serde", "1.0", "registry"),
    model.instance("2", "pkg:npm/@acme/lib@2.0", "pkg:npm/@acme/lib", "2.0", "registry"),
  ]
  view.page(fixture(), instances, set.from(["pkg:cargo/serde"]), 1, true)?.markup
}

test world_body_and_mirror_tile [time, error] {
  let value = fixture()
  let result = render_fixture()?
  # Golden digest of render._world for the same offline Python fixture.
  assert bytes.from_text(result).sha256().hex() == "709d36b7b275539abd0b962b4ba519c69fd4e93a1e23a66b54a33568380e04e8"
  assert "&lt;library&gt;" in result and "<library>" not in result
  assert "id=\"ecosystem-cargo\"" in result and "id=\"ecosystem-npm\"" in result
  assert "1970-01-01 00:16 UTC" in result
  assert "tm-vulnerable" in result and "stuff lacks 1.0.0" in result
  assert "packages.html#pkg=pkg%3Anpm%2F%40acme%2Flib" in result
  let tile = view.mirror_tile(value)
  assert tile.value == "1" and tile.note == "50% of 2 Cargo, npm, and PyPI packages · 1 missing versions"
}

test empty_and_unchecked_views [time, error] {
  let value = world.World(packages: [], repositories: [], owners: set.empty(), mirrors: {})
  let empty = view.page(value, [], set.empty(), 0, false)?.markup
  assert "No packages" in empty and "status-strip" not in empty
  assert view.mirror_tile(value).value == "—"
  let partial = fixture()
  let no_mirrors = world.World(
    packages: partial.packages,
    repositories: partial.repositories,
    owners: partial.owners,
    mirrors: {},
  )
  let result = view.page(no_mirrors, [], set.empty(), 0, false)?.markup
  assert "run deps enrich to read the stuff catalogs" in result
  assert "Owners of registry packages are not looked up yet" in result
}

test hostile_owner_names_are_escaped [time, error] {
  let value = world.World(
    packages: [],
    repositories: [],
    owners: set.from(["github.com/<script>alert(1)</script>"]),
    mirrors: {},
  )
  let result = view.page(value, [], set.empty(), 0, false)?.markup
  assert "<script>" not in result and "&lt;script&gt;" in result
}

test drilldown_limits_and_percent_rounding [time, error] {
  let original = fixture()
  let sample = original.packages[0]
  let packages: List[world.Package] = collect {
    for index in range(32) {
      let component = model.Component(
        purl: f"pkg:cargo/item-{index}",
        ecosystem: "cargo",
        name: f"item-{index}",
        display_name: f"item-{index}",
      )
      yield {...sample, component, mirror: if index < 4 { .Mirrored } else { .Missing }}
    }
  }
  let value = world.World(
    packages:,
    repositories: original.repositories,
    owners: original.owners,
    mirrors: original.mirrors,
  )
  let result = view.page(value, [], set.empty(), 0, true)?.markup
  assert "+2 more — search them" in result
  assert "Not fully on stuff · 28" in result and "data-limit=\"25\"" in result
  assert view.mirror_tile(value).note == "12% of 32 Cargo, npm, and PyPI packages"
}
