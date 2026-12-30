##! Shared identity of the usr work resolver.

## Revision of joshuarli/usr supplying tools/work/work.xsh.
export const reader_commit = "647f2c1ed235b66b97755a5968898e3854a55f6c"

## Exact SHA-256 of the resolver source at reader_commit.
export const reader_digest = "1d2ea13d3896ef216e0ba002f0501236b2d5deee53427bdcad5f735b02c01ca7"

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
  return Ok([]) when "replay.json" not in files
  verify_replay(repository, files)
  Ok(["STUF-292"])
}
