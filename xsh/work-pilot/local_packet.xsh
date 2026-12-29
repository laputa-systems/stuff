##! Verify STUF-292's lifecycle in an isolated Git export and return the unchanged open packet.
use local_gate

const repo = "laputa-systems/stuff"
type Packet = {accepted: Bool, ticket: Ticket}
type Ticket = {readiness: Readiness}
enum Eligibility: Str { Ready = "ready", Blocked = "blocked", Ineligible = "not-eligible" }
enum Code: Str { Missing = "evidence-missing", Stale = "evidence-stale", Closed = "ticket-closed" }
type Readiness = {status: Eligibility, reasons: List[Reason]}
type Reason = {code: Code}
type Proof = {id: Str, source_revision: Str, input_digest: Str}

proc show(reader: Path, directory: Path, revision: Str, accepted: Bool, status: Eligibility, codes: List[Code]) -> Result[Str, Error] {
  let result = run.capture --text --timeout=30s XSH_PREPARED_CACHE=off fleet/xsh $reader -- show STUF-292 --source $repo $revision $directory
  fail "pinned usr reader rejected inbox records" unless result.status.ok
  let packet = json.decode(result.stdout)?.require(Packet)?
  let readiness = packet.ticket.readiness
  fail "unexpected inbox acceptance or readiness" unless packet.accepted == accepted
    and readiness.status == status and [reason.code for reason in readiness.reasons] == codes
  Ok(result.stdout)
}

proc verify(root: Path) {
  let revision = (run.text git --no-replace-objects rev-parse HEAD).trim()
  let tree = (run.text git --no-replace-objects rev-parse f"{revision}:work/tickets").trim()
  fail "unreviewed ticket set" unless tree == "4286e016cfc90a4f8c06156268f50e5757f4bc89"
  let usr = e"FLEET_WORK_READER_CHECKOUT"?
  let code = run.text git --no-replace-objects -C $usr show c4a531fe0ca2fe6f5f85f17a26170f332034ea39:tools/work/work.xsh
  fail "unverified usr reader" unless bytes.from_text(code).sha256().hex() == "06da827c7107a291ae93264f399615bcdebe76b828544c3b2865635a287fab02"
  let reader = root / "work.xsh"
  reader.write(code)
  let directory = root / "tickets"
  directory.mkdir()
  for file in ["STUF-292.json", "inbox.json", "inbox-linux-arm64.json"] {
    let contents = run.text git --no-replace-objects show f"{tree}:{file}"
    (directory / file).write(contents)
  }
  let original = show(reader, directory, revision, false, .Ready, [])?
  let ticket = directory / "STUF-292.json"
  let open_record = ticket.read_text()?
  let receipt = local_gate.evidence()?
  let proof = json.decode(receipt)?.require(Proof)?
  let acceptance = {source_revision: proof.source_revision, input_digest: proof.input_digest, evidence_ids: [proof.id]}
  let record = json.decode(open_record)?.require(Map[Any])?
  ticket.write(json.encode(record.set("state", "closed").set("resolution", "accepted").set("acceptance", acceptance))?)
  let _ = show(reader, directory, revision, false, .Blocked, [.Missing, .Closed])?
  let evidence = directory / "replay.json"
  evidence.write(receipt.replace(proof.source_revision, with: "0000000000000000000000000000000000000000"))
  let _ = show(reader, directory, revision, false, .Blocked, [.Stale, .Closed])?
  evidence.write(receipt)
  let _ = show(reader, directory, revision, true, .Ineligible, [.Closed])?
  evidence.remove()
  ticket.write(open_record)
  fail "rollback changed the open packet" unless original == show(reader, directory, revision, false, .Ready, [])?
  print original.trim()
}

tempdir root { verify(root) }
