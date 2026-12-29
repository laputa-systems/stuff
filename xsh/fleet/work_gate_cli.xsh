##! Print proposed closure records for the exact checked-out main push.
use work_gate

cli main(ticket: Str, workflow_run: Int, attempt: Int, job: Int) {
  print (json.encode(work_gate.propose(ticket, work_gate.Run(id: workflow_run, attempt:, job:))?)?)
}
