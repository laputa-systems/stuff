##! Extract Orange service bindings from runtime descriptors.
use dependency_cloudflare as cloudflare
use dependency_model as model

## Recognize Orange runtime descriptors.
export pure matches(path: Str) -> Bool { path.split("/")[-1] == "orange.jsonc" }

## Extract Orange service inventory records from supplied descriptors.
export pure extract(inputs: List[model.InputContent]) -> Result[model.AdapterResult, Error] {
  cloudflare.extract_prefixed(inputs, "orange")
}
