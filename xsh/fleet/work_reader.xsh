##! Shared identity of the usr work resolver.

## Revision of joshuarli/usr supplying tools/work/work.xsh.
export const reader_commit = "c4a531fe0ca2fe6f5f85f17a26170f332034ea39"

## Exact SHA-256 of the resolver source at reader_commit.
export const reader_digest = "06da827c7107a291ae93264f399615bcdebe76b828544c3b2865635a287fab02"

## Independent lock on the campaign, gate and authenticated local_packet --closure output.
export pure verify_replay(repository: Str, files: Map[Str]) -> Result[Unit, Error] {
  fail "unregistered acceptance repository" unless repository == "laputa-systems/stuff"
  let inputs = files.get("inbox.json")? + files.get("inbox-linux-arm64.json")?
  let output = files.get("STUF-292.json")? + files.get("replay.json")?
  fail "unverified inbox replay" unless bytes.from_text(inputs + output).sha256().hex() == "2b5ac13fd80b905a306761ead0a5b835a71332a688083f7f9becbb9416627fce"
  Ok(())
}

## Return only ticket IDs covered by an independently locked acceptance.
export pure verified_tickets(repository: Str, files: Map[Str]) -> Result[List[Str], Error] {
  if "replay.json" not in files { return Ok([]) }
  verify_replay(repository, files)?
  Ok(["STUF-292"])
}
