##! Emit bounded location and content-digest observations from GitHub.
use intent

type Item = {id: Int, number: Int?, updated_at: Str?, url: Str, body_sha256: Str?}

## Project GitHub rows to identifiers, locations and body digests.
export pure summarize(value: Any) -> Result[List[Item], Error] {
  let rows = value.require(List[intent.Object])?
  let items: List[Item] = collect {
    for row in rows {
      let body = intent.field(row, "body").require(Str) ?? ""
      let digest = if intent.field(row, "body") is null { null } else { bytes.from_text(body).sha256().hex() }
      yield {id: intent.field(row, "id").require(Int)?, number: intent.field(row, "number").require(Int) ?? null,
        updated_at: intent.field(row, "updated_at").require(Str) ?? null,
        url: intent.field(row, "html_url").require(Str)?, body_sha256: digest}
    }
  }
  Ok(items)
}
