##! Reject newly observed nonpreferred provider uses against a specified inventory revision.
use dependency_convergence as audit
use deps

cli main(base: Str, root = p".") [fs, process, env, time, error, io] {
  let {missing, lost, added} = deps.convergence_regressions(root, base)?
  let messages = [@[f"{name} · missing baseline record" for name in missing], @[f"{name} · lost complete coverage" for name in lost], @[audit.describe(item) for item in added]]
  for message in messages |> sort |> collect() { eprint $message }
  fail f"{messages.len()} convergence regressions" unless messages.is_empty()
  print "No new recorded provider uses or losses of complete coverage."
}
