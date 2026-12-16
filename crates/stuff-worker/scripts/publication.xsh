##! Publish a prepared directory without exposing partial output.

## Atomically install a prepared directory.
export proc publish(prepared: Path, destination: Path) -> Result[Unit, Error] {
  if destination.exists()? {
    fs.rename_exchange(prepared, destination)?
  } else {
    fs.rename_noreplace(prepared, destination)?
  }
  Ok()
}
