##! Bundle released Rust binaries with their licence files, third-party notices and SPDX SBOM.
use release_bundle
use release_components

type Binary = {name: Str, file: Path}

type Options = {
  repository: Str,
  revision: Str,
  epoch: Int,
  package: Str,
  target: Str,
  features: Str,
  default_features: Bool,
  std_features: Str,
  libc: Path?,
  source: Path,
  output: Path,
  artifacts: List[Binary],
}

const help = """usage: release-bundle --repository OWNER/REPO --revision SHA --epoch SECONDS --package NAME --target TRIPLE
  --output DIR [--source DIR] [--features LIST] [--no-default-features] [--std-features LIST] [--libc FILE]
  NAME=FILE...

Write DIR/NAME/ for each binary: the binary, the repository's licence files, THIRD-PARTY-NOTICES.txt and
NAME.spdx.json. Run it after the build, in the same environment, with the same package, target and features.
  --epoch         the released commit's time, recorded in the SBOM
  --source        the checkout that was built (default: the working directory)
  --std-features  the standard library's features: what -Z build-std-features was given, empty included
                  (default: panic-unwind,backtrace, as in a prebuilt standard library)
  --libc          the libc.a a Linux build linked (default: the toolchain's own)
The exit status is 1 when a component's licence text is missing or unresolved, and nothing is written.
"""

const valued = [
  "--repository",
  "--revision",
  "--epoch",
  "--package",
  "--target",
  "--output",
  "--source",
  "--features",
  "--std-features",
  "--libc",
]

pure parse(arguments: List[Str]) -> Result[Options, Error] {
  var values: Map[Str, Str] = {}
  var default_features = true
  var artifacts: List[Binary] = []
  var index = 0
  while index < arguments.len() {
    let word = arguments[index]
    if word == "--no-default-features" {
      default_features = false
    } else if word in valued {
      index += 1
      fail f"{word} requires a value" when index >= arguments.len()
      values[word] = arguments[index]
    } else {
      let parts = rx"^([A-Za-z0-9][A-Za-z0-9._+-]*)=(.+)$".captures(word)
      fail f"expected NAME=FILE, found {word}" when parts.is_empty()
      artifacts += [Binary(name: parts[1], file: fp"{parts[2]}")]
    }

    index += 1
  }

  for name in valued[..6] { fail f"{name} is required" unless name in values }
  fail "expected at least one NAME=FILE" when artifacts.is_empty()
  let repository = values.get("--repository")?
  let revision = values.get("--revision")?
  fail f"expected OWNER/REPO, found {repository}" unless rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(repository)
  fail f"expected a full commit SHA, found {revision}" unless rx"^[0-9a-f]{40}$".matches(revision)
  let target = values.get("--target")?
  fail f"no component rules for {target}" unless target.ends_with("-linux-musl") or target.ends_with("-apple-darwin")
  Ok(
    {
      repository,
      revision,
      epoch: values.get("--epoch")? as Int,
      package: values.get("--package")?,
      target,
      features: values.get("--features") ?? "",
      default_features,
      std_features: values.get("--std-features") ?? "panic-unwind,backtrace",
      libc: if "--libc" in values { fp"{values.get("--libc")?}" } else { null },
      source: fp"{values.get("--source") ?? "."}",
      output: fp"{values.get("--output")?}",
      artifacts,
    },
  )
}

proc execute(options: Options) -> Result[Unit, Error] {
  let policy_file = process.script_path()?.resolve()?.parent().parent() / "fleet/policy/release-components.toml"
  let policy = release_components.parse(policy_file.read_text()?, policy_file.parent())?
  let source = options.source.resolve()?
  let closure = release_components.resolve(
    source,
    {
      package: options.package,
      target: options.target,
      features: options.features,
      default_features: options.default_features,
      toolchain: null,
    },
  )?
  let project = release_components.Project(
    repository: options.repository,
    revision: options.revision,
    root: closure.root,
  )
  let sysroot = Path((cd (source) { run.text rustc --print sysroot }?).trim())
  let standard = release_components.standard_library(sysroot, options.target, options.std_features, policy)?
  let system = if options.target.ends_with("-linux-musl") {
    let own = sysroot / f"lib/rustlib/{options.target}/lib/self-contained/libc.a"
    [release_components.musl(options.libc ?? own, policy)?]
  } else {
    []
  }
  let found = release_components.crates(closure, project, policy)? + standard + system
  let components = found |> unique-by .purl |> sort-by { {name: .name, version: .version} } |> collect()
  let artifacts: List[release_bundle.Artifact] = [
    {name: item.name, file: item.file, linked: release_components.linked(item.file, policy)?}
    for item in options.artifacts
  ]
  release_bundle.write(
    {project, package: options.package, components, epoch: options.epoch},
    artifacts,
    options.output,
  )
}

if args.is_empty() or "-h" in args or "--help" in args {
  io.write_stdout(help)
  exit 0
}

let options = parse(args)

if let Err(problem) = options {
  io.write_stderr(f"release-bundle: {problem.message}\n")
  exit 2
}

let outcome = execute(options?)

if let Err(problem) = outcome {
  io.write_stderr(f"release-bundle: {problem.message}\n")
  exit 1
}
