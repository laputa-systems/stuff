use acceptance

type Expected = {run: acceptance.Run, inputs: acceptance.Inputs}

cli main(receipt: Path, expected: Path) [fs, error, io] with {
  name: "check-work-pilot-acceptance",
  help: "Check a receipt against independently authenticated run and input values.",
} {
  let trusted = json.read(expected)?.require_exact(Expected)?
  acceptance.check(receipt.read_text()?, trusted.run, trusted.inputs)
  print "work-pilot receipt matches expected run and inputs"
}
