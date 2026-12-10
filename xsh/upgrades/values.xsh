##! Structured values and canonical fingerprints for upgrade inputs.

## A decoded object at the TOML or JSON boundary.
export type Object = Map[Str, Any]

## Read a nullable field from a decoded object.
export pure field(row: Object, key: Str) -> Any {
  row.get(key) ?? null
}

## Read an optional object; a missing key is the empty object.
export pure table(row: Object, key: Str) -> Result[Object, Error] {
  let empty: Object = {}
  (row.get(key) ?? empty).require()
}

## Read a nullable text value.
export pure text(row: Object, key: Str) -> Str? {
  if let Ok(value) = field(row, key).require(Str) { value } else { null }
}

## Read an optional array of records; a missing key is the empty array.
export pure rows(row: Object, key: Str) -> Result[List[Object], Error] {
  let empty: List[Object] = []
  (row.get(key) ?? empty).require()
}

## Compute the raw hexadecimal fingerprint used by the upgrade protocol.
export pure fingerprint(value: Any) -> Result[Str, Error] {
  Ok(hash.sha256(bytes.from_text(codec.encode("json", value)?)).hex())
}
