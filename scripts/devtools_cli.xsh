##! Command-line entry point for the locked developer tools.
use devtools
use tool_cache

enum Action { Install, Prove }
type Options = {action: Action, names: List[Str], lock: Path, cache: Path?, receipt: Path?, buildlib_receipt: Path?}
const help = "usage: owned-tools ACTION [TOOL ...] [--lock PATH] [--cache PATH] [--receipt PATH] [--buildlib-receipt PATH]\n\n  install  install locked tools and print shell exports\n  prove    prove PATH selects locked tools\n"
pure parse(arguments: List[Str]) -> Result[Options, Error] {
  let raw_action = arguments[0]
  fail "expected install or prove" unless raw_action in ["install", "prove"]
  let action: Action = if raw_action == "install" { .Install } else { .Prove }
  var lock = p".github/tools.lock.json"
  var cache = null
  var receipt = null
  var buildlib_receipt = null
  var index = 1
  var positional_only = false
  let names: List[Str] = collect {
    while index < arguments.len() {
      let value = arguments[index]
      if value == "--" and ! positional_only {
        positional_only = true
        index += 1
        continue
      }

      if value.starts_with("--") and ! positional_only {
        let pieces = value.split("=", maxsplit: 1)
        let flag = pieces[0]
        fail f"unrecognized argument {flag}" unless flag in ["--lock", "--cache", "--receipt", "--buildlib-receipt"]
        fail "--buildlib-receipt is only valid for prove" when flag == "--buildlib-receipt" and action != .Prove
        var argument = ""
        if pieces.len() == 2 {
          argument = pieces[1]
        } else {
          index += 1
          fail f"{flag} requires a value" when index >= arguments.len()
          argument = arguments[index]
        }

        if flag == "--lock" { lock = fp"{argument}" }
        if flag == "--cache" { cache = fp"{argument}" }
        if flag == "--receipt" { receipt = fp"{argument}" }
        if flag == "--buildlib-receipt" { buildlib_receipt = fp"{argument}" }
      } else if value.starts_with("-") and ! positional_only {
        fail f"unrecognized argument {value}"
      } else {
        yield value
      }

      index += 1
    }
  }
  fail "prove requires at least one TOOL" when action == .Prove and names.is_empty()
  Ok(Options(action:, names:, lock:, cache:, receipt:, buildlib_receipt:))
}
proc execute(options: Options) {
  let cache = if let value = options.cache { value } else { tool_cache.default_cache_directory()? }
  let outcome = devtools.select(options.lock, options.names, cache, options.action == .Install, e"PATH" ?? "")?
  if options.action == .Install {
    io.write_stdout(devtools.shell_lines(outcome.directories))
  } else {
    if let file = options.buildlib_receipt {
      fail f"{file}: buildlib setup wrote no receipt" unless file.is_file() ?? false
      let previous = codec.decode("json", file.read_text()?)?
      devtools.check_receipt(previous, outcome.receipt)
      io.write_stderr(f"owned-tools: {file} records the same selection\n")
    }
    io.write_stdout(devtools.render(outcome.receipt)?)
  }
  if let file = options.receipt {
    file.parent().mkdir()
    file.write(devtools.render(outcome.receipt)?)
  }
  Ok(())
}
if args.is_empty() or args[0] in ["-h", "--help"] { io.write_stdout(help); exit 0 }
if "--help" in args or "-h" in args { io.write_stdout(help); exit 0 }
let options = parse(args)
if let Err(problem) = options { io.write_stderr(f"owned-tools: {problem.message}\n"); exit 2 }
let result = execute(options?)
if let Err(problem) = result { io.write_stderr(f"owned-tools: {problem.message}\n"); exit 1 }
