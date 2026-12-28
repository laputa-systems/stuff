##! Print the local Rust displacement census, one JSON object per Cargo package.
use intent
use repomod.crate_census as census

cli main() {
  let catalog = toml.decode(p"fleet/catalog.toml".read_text()?)?.require(intent.Object)?
  let reviews = census.reviews(p"fleet/policy/crate-reviews.toml".read_text()?)?
  census.collect(catalog, reviews)
}
