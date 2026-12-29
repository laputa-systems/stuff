##! Verify STUF-292's lifecycle in an isolated Git export and return the unchanged open packet.
use fleet.work_reader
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
  let files = ["work/tickets/STUF-292.json", "work/tickets/inbox.json", "work/tickets/inbox-linux-arm64.json"]
  let listing = run.text git --no-replace-objects ls-tree -r $revision -- @files
  fail "unreviewed replay inputs" unless bytes.from_text(listing).sha256().hex() == "ce3bdf601e9e9b3cd72b17431b53a1b9f5f65ad9ad879771b8f5364d4e6b3f58"
  let usr = e"FLEET_WORK_READER_CHECKOUT"?
  let code = run.text git --no-replace-objects -C $usr show f"{work_reader.reader_commit}:tools/work/work.xsh"
  fail "unverified usr reader" unless bytes.from_text(code).sha256().hex() == work_reader.reader_digest
  let reader = root / "work.xsh"
  reader.write(code)
  let directory = root / "tickets"
  directory.mkdir()
  for file in files {
    let contents = run.text git --no-replace-objects show f"{revision}:{file}"
    (directory / file.split("/")[2]).write(contents)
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
