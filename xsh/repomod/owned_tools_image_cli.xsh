##! Check or refresh generated owned-tools image inputs.
use owned_tools_image as image

type Options = {root: Path, policy: Path?, write: Bool}

pure parse(arguments: List[Str]) -> Result[Options, Error] {
  var root = p"."
  var policy = null
  var write = false
  var index = 0
  while index < arguments.len() {
    let argument = arguments[index]
    if argument == "--write" {
      write = true
    } else if argument in ["--root", "--policy"] {
      index += 1
      fail f"{argument} requires a path" when index >= arguments.len()
      if argument == "--root" { root = fp"{arguments[index]}" } else { policy = fp"{arguments[index]}" }
    } else {
      fail f"unrecognized argument: {argument}"
    }

    index += 1
  }

  Ok(Options(root:, policy:, write:))
}

proc execute(options: Options) -> Result[Int, Error] {
  let root = path.absolute(options.root)?
  let policy = if let directory = options.policy { path.absolute(directory)? } else { root / "fleet/policy" }
  if options.write {
    for item in image.planned_files(root, policy)? {
      item.path.parent().mkdir()
      item.path.write(item.text)
      print f"wrote {item.path}"
    }

    return Ok(0)
  }

  let problems = image.drift(root, policy)?
  for problem in problems { io.write_stderr(f"repomod: {problem}\n") }
  return Ok(1) unless problems.is_empty()
  let count = image.image_tools(policy)?.len()
  print f"owned-tools image inputs match fleet policy ({count} tools)"
  Ok(0)
}

if "--help" in args or "-h" in args {
  print "usage: owned-tools-image [--write] [--root DIR] [--policy DIR]"
  print "Check generated image inputs, or refresh them from fleet policy with --write."
  exit 0
}

let options = parse(args)

if let Err(problem) = options {
  io.write_stderr(f"repomod: {problem.message}\n")
  exit 2
}

let result = execute(options?)

if let Err(problem) = result {
  io.write_stderr(f"repomod: {problem.message}\n")
  exit 1
}

exit result?
