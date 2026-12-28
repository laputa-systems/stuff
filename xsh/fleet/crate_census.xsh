##! Print the local Rust displacement census, one JSON object per Cargo package.
use intent
use repomod.crate_census as census

cli main() {
  let catalog = toml.decode(p"fleet/catalog.toml".read_text()?)?.require(intent.Object)?
  let reviews = toml.decode(p"fleet/policy/crate-reviews.toml".read_text()?)?.require(Map[Str, census.Review])?
  census.collect(catalog, reviews)
}
