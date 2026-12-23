##! Collect the components linked into a Rust release binary, with the licence texts their own sources carry.
##!
##! Cargo names the crates; fleet/policy/release-components.toml names what cargo cannot see. A component
##! whose text is missing, unrecognised or ambiguous is an error that names it, never a silent gap.

use artifact_contents
use fleet.intent
use licensing

## A licence or notice text, labelled with the file it came from.
export type Text = {label: Str, body: Str}

## Something linked into the binary. Empty fields are unknown; `digest` is the SHA-256 cargo locked.
export type Component = {
  name: Str,
  version: Str,
  license: Str,
  purl: Str,
  origin: Str,
  digest: Str,
  texts: List[Text],
  remark: Str,
}

## A package cargo resolved: `source` is null for a path crate, `digest` the lockfile checksum.
## `native` says how its manifest shows native code, else it is empty. A crate from a registry is also
## searched for native files, so there only its `links` key counts.
export type Crate = {
  name: Str,
  version: Str,
  license: Str?,
  source: Str?,
  directory: Path,
  digest: Str,
  native: Str,
}

## The repository being released, at the revision being released.
export type Project = {repository: Str, revision: Str, root: Path}

type Quote = {file: Str, first: Str, last: Str}

type Bundle = {
  name: Str,
  license: Str,
  version_file: Str?,
  version: Str?,
  texts: List[Str],
  quotes: List[Quote],
}

type Omission = {path: Str, reason: Str}

type Review = {version: Str, reason: Str}

type Rule = {own_native: Bool, reviewed: Review?, omit: List[Omission], bundles: List[Bundle]}

type Linked = {name: Str, license: Str, marker: Str, text: Str}

## The validated component policy; paths in it are relative to `directory`.
export type Policy = {musl: Map[Str, Str], linked: List[Linked], crates: Map[Str, Rule], directory: Path}

type Dependency = {name: Str, kind: Str?}

type Package = {
  name: Str,
  version: Str,
  license: Str?,
  source: Str?,
  manifest_path: Str,
  links: Str?,
  dependencies: List[Dependency],
}

type Metadata = {packages: List[Package], workspace_root: Str}

## The crates of one target's normal dependency closure and the workspace they were resolved in.
export type Closure = {crates: List[Crate], root: Path}

## Which crates to resolve. `toolchain` is a Rust sysroot whose own cargo and rustc are used.
export type Selection = {
  package: Str,
  target: Str,
  features: Str,
  default_features: Bool,
  toolchain: Path?,
}

const native_name = rx"(?i)\.(?:c|cc|cpp|cxx|m|mm|s|asm|a|o|obj|lib|so|dylib|dll)$"
const native_builders = ["cc", "cmake", "nasm-rs"]
const crates_io = "registry+https://github.com/rust-lang/crates.io-index"

pure only(row: intent.Object, allowed: List[Str], where: Str) -> Result[Unit, Error] {
  let unknown = [key for key in row.keys() if key not in allowed] |> sort |> collect()
  fail f"{where} has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  Ok(())
}

pure text_at(row: intent.Object, key: Str, where: Str) -> Result[Str, Error] {
  intent.string(intent.field(row, key), f"{where}.{key}")
}

pure optional(row: intent.Object, key: Str, where: Str) -> Result[Str?, Error] {
  return Ok(null) unless key in row
  Ok(text_at(row, key, where)?)
}

pure rows_at(row: intent.Object, key: Str, where: Str) -> Result[List[intent.Object], Error] {
  return Ok([]) unless key in row
  guard let rows = intent.field(row, key).require(List[intent.Object]) else { fail f"{where}.{key} must be tables" }
  Ok(rows)
}

pure quote_of(row: intent.Object, where: Str) -> Result[Quote, Error] {
  only(row, ["file", "first", "last"], where)
  Ok({file: text_at(row, "file", where)?, first: text_at(row, "first", where)?, last: text_at(row, "last", where)?})
}

pure bundle_of(row: intent.Object, where: Str) -> Result[Bundle, Error] {
  only(row, ["name", "license", "version_file", "version", "texts", "quotes"], where)
  let texts = if "texts" in row { intent.field(row, "texts").require(List[Str])? } else { [] }
  let quotes = [quote_of(item, f"{where}.quotes")? for item in rows_at(row, "quotes", where)?]
  fail f"{where} needs texts or quotes" when texts.is_empty() and quotes.is_empty()
  Ok(
    {
      name: text_at(row, "name", where)?,
      license: licensing.parse_spdx(text_at(row, "license", where)?)?.canonical,
      version_file: optional(row, "version_file", where)?,
      version: optional(row, "version", where)?,
      texts,
      quotes,
    },
  )
}

pure omission_of(row: intent.Object, where: Str) -> Result[Omission, Error] {
  only(row, ["path", "reason"], where)
  Ok({path: text_at(row, "path", where)?, reason: text_at(row, "reason", where)?})
}

pure rule_of(row: intent.Object, where: Str) -> Result[Rule, Error] {
  only(row, ["own_native", "reviewed", "omit", "bundles"], where)
  let own_native = "own_native" in row and intent.field(row, "own_native").require(Bool)?
  let bundles = [bundle_of(item, f"{where}.bundles")? for item in rows_at(row, "bundles", where)?]
  let reviewed: Review? = if "reviewed" in row {
    let item = intent.object_at(row, "reviewed")?
    only(item, ["version", "reason"], f"{where}.reviewed")
    {
      version: text_at(item, "version", f"{where}.reviewed")?,
      reason: text_at(item, "reason", f"{where}.reviewed")?,
    }
  } else {
    null
  }
  let omit = [omission_of(item, f"{where}.omit")? for item in rows_at(row, "omit", where)?]
  Ok({own_native, reviewed, omit, bundles})
}

pure linked_of(row: intent.Object, where: Str) -> Result[Linked, Error] {
  only(row, ["name", "license", "marker", "text"], where)
  Ok(
    {
      name: text_at(row, "name", where)?,
      license: licensing.parse_spdx(text_at(row, "license", where)?)?.canonical,
      marker: text_at(row, "marker", where)?,
      text: text_at(row, "text", where)?,
    },
  )
}

## Validate and decode the component policy.
export pure parse(source: Str, directory: Path) -> Result[Policy, Error] {
  let data = toml.decode(source)?.require(intent.Object)?
  only(data, ["version", "musl", "linked", "crates"], "component policy")
  fail "component policy version must be 1" unless intent.field(data, "version") is 1
  let table = intent.object_at(data, "crates")?
  let rules = {name: rule_of(intent.object_at(table, name)?, f"crates.{name}")? for name in table.keys()}
  let releases = intent.object_at(data, "musl")?
  let texts = {version: text_at(releases, version, "musl")? for version in releases.keys()}
  let libraries = [linked_of(item, "linked")? for item in rows_at(data, "linked", "component policy")?]
  Ok({musl: texts, linked: libraries, crates: rules, directory})
}

## Read `NAME vVERSION` from `cargo tree --prefix none --format {p}` lines, once each.
export pure tree_keys(output: Str) -> List[Str] {
  let keys = collect {
    for line in output.lines() {
      let words = line.words()
      yield f"{words[0]} {words[1][1..]}" when words.len() >= 2
    }
  }
  set.from(keys).to_list() |> sort |> collect()
}

pure native_of(package: Package) -> Str {
  if let library = package.links { return f"links {library}" }
  return "" when (package.source ?? "").starts_with("registry+")
  let builders = [item.name for item in package.dependencies if item.kind == "build" and item.name in native_builders]
  if builders.is_empty() { "" } else { f"builds with {builders[0]}" }
}

## Match the tree's packages with their manifests. Two sources for one name and version are ambiguous.
export pure join(keys: List[Str], metadata: Str, lock: Str) -> Result[Closure, Error] {
  let found = json.decode(metadata)?.require(Metadata)?
  let locked = intent.field(toml.decode(lock)?.require()?, "package").require(List[intent.Object])?
  let resolved: List[Crate] = collect {
    for key in keys {
      let matches = [item for item in found.packages if f"{item.name} {item.version}" == key]
      fail f"cargo metadata does not describe {key}" when matches.is_empty()
      fail f"{key} comes from {matches.len()} sources, so its licence text is ambiguous" when matches.len() > 1
      let {name, version, license, source, manifest_path} = matches[0]
      let native = native_of(matches[0])
      let entries = [
        item
        for item in locked
        if intent.field(item, "name") == name and intent.field(item, "version") == version
      ]
      fail f"Cargo.lock does not describe {key}" when entries.is_empty()
      let digest = intent.field(entries[0], "checksum").require(Str) ?? ""
      yield Crate(name:, version:, license:, source:, directory: fp"{manifest_path}".parent(), digest:, native:)
    }
  }
  Ok({crates: resolved, root: fp"{found.workspace_root}"})
}

proc cargo(directory: Path, toolchain: Path?, arguments: List[Str]) -> Result[Str, Error] {
  let program = if let root = toolchain { f"{root}/bin/cargo" } else { "cargo" }
  let compiler: Map[Str, Str] = if let root = toolchain { {RUSTC: f"{root}/bin/rustc"} } else { {} }
  let result = env (compiler) { cd (directory) { run.capture --text $program @arguments }? }?
  fail f"cargo {arguments[0]} failed in {directory}: {result.stderr.trim()}" unless result.status.ok
  Ok(result.stdout)
}

## Resolve the crates cargo links into the package for the target: no build, development or macro crates.
export proc resolve(directory: Path, choice: Selection) [fs, process, env, error] -> Result[Closure, Error] {
  let defaults = if choice.default_features { [] } else { ["--no-default-features"] }
  let features = [@defaults, "--features", choice.features]
  let tree = [
    "tree",
    "--locked",
    "--package",
    choice.package,
    "--target",
    choice.target,
    "--edges",
    "normal,no-proc-macro",
  ]
  let output = cargo(directory, choice.toolchain, [@tree, "--prefix", "none", "--format", "{p}", @features])?
  let shape = ["metadata", "--locked", "--format-version", "1", "--filter-platform", choice.target]
  let named = choice.features.replace(",", with: " ").words()
  let wanted = [if "/" in name { name } else { f"{choice.package}/{name}" } for name in named]
  let metadata = cargo(directory, choice.toolchain, [@shape, @defaults, "--features", wanted.join(",")])?
  let root = json.decode(metadata)?.require(Metadata)?.workspace_root
  join(tree_keys(output), metadata, fp"{root}/Cargo.lock".read_text()?)
}

pure normal(source: Str) -> Str { source.replace("\r\n", with: "\n").trim_end() + "\n" }

proc text_of(file: Path, label: Str) -> Result[Text, Error] {
  guard let body = file.read_text() else { |problem| fail f"cannot read {file}: {problem.message}" }
  Ok({label, body: normal(body)})
}

proc every_file(directory: Path) -> Result[List[Str], Error] {
  Ok(
    [entry.path.relative_to(directory).display() for entry in fs.files(
      directory,
      gitignore: false,
      stat: false,
      hidden: true,
    )?] |> sort |> collect(),
  )
}

proc top_level(directory: Path, label: Str) -> Result[List[Text], Error] {
  let names = [
    entry.name
    for entry in fs.children(directory)?
    if entry.kind == "file" and artifact_contents.legal(entry.name)
  ]
  Ok([text_of(directory / name, label + name)? for name in names |> sort |> collect()])
}

## The licence and notice files at the root of the repository being released.
export proc project_texts(root: Path) [fs, error] -> Result[List[Text], Error] {
  let texts = top_level(root, "")?
  fail f"no licence or notice file at the root of {root}" when texts.is_empty()
  Ok(texts)
}

# A crate below a repository is covered by the nearest directory that has licence files.
proc nearest(directory: Path, root: Path) -> Result[List[Text], Error] {
  var current = directory
  loop {
    fail f"{directory} is outside {root}" unless current == root or current.starts_with(root)
    let label = if current == root { "" } else { current.relative_to(root).display() + "/" }
    let texts = top_level(current, label)?
    return Ok(texts) when ! texts.is_empty() or current == root
    current = current.parent()
  }
}

proc checkout_root(directory: Path) -> Result[Path, Error] {
  var current = directory
  while ! (current / ".git").exists() {
    fail f"{directory} is not in a git checkout" when current == current.parent()
    current = current.parent()
  }

  Ok(current)
}

pure recognised(texts: List[Text]) -> List[Str] {
  collect {
    for text in texts {
      for group in licensing.recognise(text.body) { yield @group }
    }
  }
}

pure escape(value: Str) -> Str { value.replace("+", with: "%2B") }

pure purl_of(crate: Crate, project: Project) -> Str {
  let name = f"pkg:cargo/{crate.name}@{escape(crate.version)}"
  if let source = crate.source { return if source == crates_io { name } else { f"{name}?vcs_url={source}" } }
  let inside = crate.directory.relative_to(project.root).display()
  let base = f"pkg:github/{project.repository.lower()}@{project.revision}"
  if inside == "." { base } else { f"{base}#{inside}" }
}

pure origin_of(crate: Crate) -> Str {
  return "" unless crate.source == crates_io
  f"https://static.crates.io/crates/{crate.name}/{crate.name}-{escape(crate.version)}.crate"
}

pure quoted(source: Str, item: Quote, where: Str) -> Result[Str, Error] {
  var body = []
  for line in source.lines() {
    continue when body.is_empty() and item.first not in line
    body += [rx"^\s*\*+ ?".replace(line, with: "")]
    return Ok(normal(body.join("\n"))) when item.last in line
  }

  fail f"{where}: {item.file} has no text from {item.first} to {item.last}"
}

proc bundled(crate: Crate, item: Bundle) -> Result[Component, Error] {
  let where = f"{crate.name} {crate.version} bundle {item.name}"
  let version = if let pattern = item.version {
    let source = if let file = item.version_file { (crate.directory / file).read_text()? } else { crate.version }
    let hit = regex.compile(pattern)?.captures(source)
    fail f"{where}: no version matches {pattern}" unless hit.len() == 2
    hit[1]
  } else {
    ""
  }
  let whole = [text_of(crate.directory / name, name)? for name in item.texts]
  let parts: List[Text] = collect {
    for quote in item.quotes {
      let source = (crate.directory / quote.file).read_text()?
      yield {label: f"quoted from {quote.file}", body: quoted(source, quote, where)?}
    }
  }
  let suffix = if version == "" { "" } else { f"@{version}" }
  Ok(
    {
      name: item.name,
      version,
      license: item.license,
      purl: f"pkg:generic/{item.name.lower()}{suffix}",
      origin: "",
      digest: "",
      texts: whole + parts,
      remark: f"built from the source in {crate.name} {crate.version}",
    },
  )
}

proc described(crate: Crate, project: Project, rule: Rule?) -> Result[Component, Error] {
  let label = f"{crate.name} {crate.version}"
  let covered = (rule?.own_native ?? false) or ! (rule?.bundles ?? []).is_empty()
  if crate.native != "" and ! covered {
    fail f"{label} is unresolved: it {crate.native} and has no entry in release-components.toml"
  }

  var remark = ""
  let texts = if crate.source == null {
    nearest(crate.directory, project.root)?
  } else if crate.source.starts_with("git+") {
    nearest(crate.directory, checkout_root(crate.directory)?)?
  } else {
    let files = every_file(crate.directory)?
    let omitted = rule?.omit ?? []
    for item in omitted {
      fail f"{label}: omitted file {item.path} is not in the crate" unless item.path in files
      remark = f"{item.path} is not reproduced: {item.reason}"
    }

    let native = [name for name in files if native_name.matches(name)]
    if ! native.is_empty() and ! covered {
      fail f"{label} is unresolved: it has native code ({native[0]}) and no entry in release-components.toml"
    }

    let skip = [item.path for item in omitted]
    let names = [name for name in files if artifact_contents.legal(name) and name not in skip]
    [text_of(crate.directory / name, name)? for name in names]
  }
  let expression = if let declared = crate.license {
    guard let parsed = licensing.parse_spdx(declared) else { |problem| fail f"{label}: {problem.message}" }
    parsed
  } else {
    null
  }
  let missing = if let declared = expression { licensing.lacking(declared, recognised(texts)) } else { [] }
  if texts.is_empty() or ! missing.is_empty() {
    let review = rule?.reviewed
    let problem = if texts.is_empty() { "has no licence text" } else { f"has no recognised {missing.join(", ")} text" }
    fail f"{label} is unresolved: it {problem}" when review == null
    fail f"{label} is unresolved: it {problem}, and the policy entry is for {review.version}" unless review.version == crate.version
    remark = f"The crate {problem}. {review.reason}"
  }

  Ok(
    {
      name: crate.name,
      version: crate.version,
      license: expression?.canonical ?? "",
      purl: purl_of(crate, project),
      origin: origin_of(crate),
      digest: crate.digest,
      texts,
      remark,
    },
  )
}

## Every crate of a closure as a component, with the code its crates bundle.
export proc crates(closure: Closure, project: Project, policy: Policy) [fs, error] -> Result[List[Component], Error] {
  var problems = []
  let found: List[Component] = collect {
    for crate in closure.crates {
      let rule = if crate.name in policy.crates { policy.crates.get(crate.name)? } else { null }
      guard let component = described(crate, project, rule) else { |problem|
        problems += [problem.message]
        continue
      }
      yield component
      for item in rule?.bundles ?? [] { yield bundled(crate, item)? }
    }
  }
  fail problems.join("\n") unless problems.is_empty()
  Ok(found)
}

pure plain(html: Str) -> Str {
  let bare = rx"<[^>]*>".replace(html, with: "")
  let decoded = bare.replace("&lt;", with: "<")
    .replace("&gt;", with: ">")
    .replace("&quot;", with: "\"")
    .replace("&amp;", with: "&")
  let lines = [line.trim() for line in decoded.lines()]
  [line for line in lines if line != ""].join("\n") + "\n"
}

## The Rust standard library and the crates it links, from the toolchain that built the binary.
export proc standard_library(
  sysroot: Path,
  target: Str,
  features: Str,
  policy: Policy,
) [fs, process, env, error] -> Result[List[Component], Error] {
  let library = sysroot / "lib/rustlib/src/rust/library"
  fail f"{sysroot} has no library source; add the rust-src component" unless library.is_dir()
  let choice = Selection(package: "std", target:, features:, default_features: false, toolchain: sysroot)
  let closure = resolve(library, choice)?
  let own = [crate for crate in closure.crates if crate.source == null]
  let foreign = [crate for crate in closure.crates if crate.source != null]
  let compiler = run.text ${sysroot / "bin/rustc"} -vV
  let release = rx"(?m)^release: (.+)$".captures(compiler)
  let commit = rx"(?m)^commit-hash: ([0-9a-f]{40})$".captures(compiler)
  fail f"rustc in {sysroot} does not report its release and commit" unless release.len() == 2 and commit.len() == 2
  let guide = (sysroot / "share/doc/rust/COPYRIGHT-library.html").read_text()?
  let from = guide.find("<h2 id=\"in-tree-files\">")
  let to = guide.find("<h2 id=\"out-of-tree-dependencies\">")
  guard from != null and to != null else { fail "COPYRIGHT-library.html has no in-tree section" }
  let in_tree = plain(guide[from..to])
  let words = set.from(rx"[()\s]+".replace(in_tree, with: " ").split(" "))
  let names = [
    entry.name
    for entry in fs.children(sysroot / "share/doc/rust/licenses")?
    if entry.name.ends_with(".txt") and entry.name[..entry.name.count_chars() - 4] in words
  ]
  fail "the toolchain has no licence texts" when names.is_empty()
  let shared = [text_of(sysroot / "share/doc/rust/licenses" / name, name)? for name in names |> sort |> collect()]
  let vendored = [
    text_of(library / name, f"library/{name}")?
    for name in every_file(library)?
    if artifact_contents.legal(name) and ! name.starts_with("vendor/")
  ]
  let declared = set.from([licensing.parse_spdx(crate.license ?? "")?.canonical for crate in own]).to_list()
  let license = [if " OR " in item and " AND " not in item { f"({item})" } else { item } for item in declared |> sort]
  let standard = Component(
    name: "Rust standard library",
    version: release[1],
    license: licensing.parse_spdx(license.join(" AND "))?.canonical,
    purl: f"pkg:github/rust-lang/rust@{commit[1]}#library",
    origin: "",
    digest: "",
    texts: [{label: "COPYRIGHT-library.html, in-tree files", body: in_tree}, @shared, @vendored],
    remark: "",
  )
  let project = Project(repository: "rust-lang/rust", revision: commit[1], root: library)
  Ok([standard, @crates(Closure(foreign, library), project, policy)?])
}

## The musl that a static Linux build links, identified by the version string in its libc.a.
export proc musl(libc: Path, policy: Policy) [fs, error] -> Result[Component, Error] {
  let data = libc.read_bytes()?
  let versions = [version for version in policy.musl.keys() if data.find(bytes.from_text(f"\0{version}\0")) != null]
  fail f"{libc} is not one musl release listed in release-components.toml" unless versions.len() == 1
  let version = versions[0]
  Ok(
    {
      name: "musl",
      version,
      license: "MIT",
      purl: f"pkg:generic/musl@{version}",
      origin: f"https://musl.libc.org/releases/musl-{version}.tar.gz",
      digest: "",
      texts: [text_of(policy.directory / policy.musl.get(version)?, "COPYRIGHT")?],
      remark: "",
    },
  )
}

## The policy's `linked` libraries whose marker is in the binary. The binary does not record their versions.
export proc linked(binary: Path, policy: Policy) [fs, error] -> Result[List[Component], Error] {
  let data = binary.read_bytes()?
  let found: List[Component] = collect {
    for item in policy.linked {
      continue when data.find(bytes.from_text(item.marker)) == null
      yield {
        name: item.name,
        version: "",
        license: item.license,
        purl: f"pkg:generic/{item.name.lower().replace(" ", with: "-")}",
        origin: "",
        digest: "",
        texts: [text_of(policy.directory / item.text, "licence")?],
        remark: "the binary does not record its version",
      }
    }
  }
  Ok(found)
}
