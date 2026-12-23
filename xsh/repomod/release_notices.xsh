##! Report the licence notices, source information and component inventory a released artifact lacks.
##!
##! It compares what artifact_contents finds in the bytes with fleet/policy/licensing.toml. It
##! states what was observed. It does not judge licence compatibility or propose terms.

use artifact_contents
use finding
use fleet.intent
use licensing
use ownedpolicy

## What a row is about; the finding's code.
export enum Code: Str {
    Inventory = "inventory",
    Unreadable = "unreadable",
    Unopened = "unopened",
    NoNotice = "no-notice",
    Removed = "removed-notice",
    RootText = "root-text",
    ScopeText = "scope-text",
    ScopeUnknown = "scope-unknown",
    LibraryNotice = "library-notice",
    CrateNotice = "crate-notice",
    SourceInfo = "source",
    Components = "components",
    Packed = "packed",
    Sbom = "sbom",
}

## One observation. A note is information that never fails the check.
export type Row = {code: Code, message: Str, note: Bool}

## What the release offers beside the artifact, by asset name.
export type Release = {
  documents: List[artifact_contents.Document],
  sources: List[Str],
  sboms: List[artifact_contents.Document],
}

## One asset of a release: a file, or a directory holding an OCI image layout.
export type Asset = {name: Str, file: Path}

## A package an SBOM lists.
export type Package = {name: Str, version: Str}

## A file an SBOM lists; the digest is SHA-256 in hex, empty when the SBOM gives none.
export type Listed = {path: Str, digest: Str}

## The parts of an SPDX document this check reads.
export type Bill = {packages: List[Package], files: List[Listed], digests: List[Str]}

type Text = {path: Str, groups: List[List[Str]]}

type Match = {path: Str, bill: Bill}

type Judged = {rows: List[Row], bill: Match?}

const rule_id = "release-notices"
const source_archive = rx"(?i)(?:^|[-_.])(?:source|sources|src)(?:[-_.][^/]*)?\.(?:tar(?:\.[a-z0-9]+)?|tgz|zip)$"
const metadata = rx"(?i)^SHA(?:256|512)SUMS|^COMMIT$|\.(?:sha256|sha512|sig|asc|json|txt|md)$"
const nested = rx"(?i)(?:^|/)(?:vendor|third[-_]party|node_modules|packages|native)/"
const copyleft = rx"^(?:A?GPL|LGPL|MPL)-"

pure row(code: Code, message: Str, note = false) -> Row { Row(code:, message:, note:) }

pure some(items: List[Str], limit = 6) -> Str {
  return items.join(", ") when items.len() <= limit
  items[..limit].join(", ") + f" and {items.len() - limit} more"
}

pure plural(count: Int, noun: Str) -> Str { if count == 1 { f"1 {noun}" } else { f"{count} {noun}s" } }

pure text(value: Any) -> Str { value.require(Str) ?? "" }

pure hashes(items: Any, algorithm: Str, value: Str) -> List[Str] {
  let rows = items.require(List[intent.Object]) ?? []
  [text(intent.field(item, value)).lower() for item in rows if text(intent.field(item, algorithm)).lower() == "sha256"]
}

pure listed(name: Str, digests: List[Str]) -> Listed {
  let path = if name.starts_with("./") { name[2..] } else { name }
  Listed(path:, digest: if digests.is_empty() { "" } else { digests[0] })
}

pure spdx_2(document: intent.Object) -> Result[Bill, Error] {
  var digests = []
  var packages: List[Package] = []
  var files: List[Listed] = []
  for item in intent.field(document, "packages").require(List[intent.Object])? {
    packages += [Package(name: intent.field(item, "name").require()?, version: text(intent.field(item, "versionInfo")))]
    digests += hashes(intent.field(item, "checksums"), "algorithm", "checksumValue")
  }

  for item in intent.field(document, "files").require(List[intent.Object]) ?? [] {
    let found = hashes(intent.field(item, "checksums"), "algorithm", "checksumValue")
    files += [listed(intent.field(item, "fileName").require()?, found)]
    digests += found
  }

  Ok(Bill(packages:, files:, digests:))
}

pure spdx_3(document: intent.Object) -> Result[Bill, Error] {
  var digests = []
  var packages: List[Package] = []
  var files: List[Listed] = []
  for item in intent.field(document, "@graph").require(List[intent.Object])? {
    let element = text(intent.field(item, "type"))
    continue unless element in ["software_Package", "software_File"]
    let name = intent.field(item, "name").require(Str)?
    let found = hashes(intent.field(item, "verifiedUsing"), "algorithm", "hashValue")
    digests += found
    if element == "software_File" {
      files += [listed(name, found)]
    } else {
      packages += [Package(name:, version: text(intent.field(item, "software_packageVersion")))]
    }
  }

  Ok(Bill(packages:, files:, digests:))
}

## Read an SPDX 2.3 or 3.0 JSON document.
export pure parse_sbom(source: Str) -> Result[Bill, Error] {
  let document = json.decode(source)?.require(intent.Object)?
  return spdx_2(document) when intent.field(document, "spdxVersion") is "SPDX-2.3"
  let context = json.encode(intent.field(document, "@context"))?
  return spdx_3(document) when "spdx.org/rdf/3.0" in context
  fail "not an SPDX 2.3 or 3.0 JSON document"
}

# The standard texts an expression still lacks. Any one alternative serves an expression that is only OR.
pure lacking(expression: licensing.Expr, present: List[Str]) -> List[Str] {
  let missing = [id for id in expression.ids if id not in present and ! id.starts_with("LicenseRef-")]
  let alternatives = " OR " in expression.canonical and " AND " not in expression.canonical
  if alternatives and missing.len() < expression.ids.len() { [] } else { missing }
}

# One file can hold several licences, ruled off from each other.
pure groups_of(source: Str) -> List[List[Str]] {
  let sections = rx"(?m)^[ \t]*[-=*_]{20,}[ \t]*$".replace(source, with: "\0").split("\0")
  var groups = []
  for section in [source, @sections] {
    groups += [group for group in licensing.recognise(section) if group not in groups]
  }

  groups
}

pure ids_of(texts: List[Text]) -> List[Str] {
  collect {
    for item in texts {
      for group in item.groups { yield @group }
    }
  }
}

pure inside(path: Str, directory: Str) -> Bool {
  path == directory or path.starts_with(directory + "/") or f"/{directory}/" in path or path.ends_with("/" + directory)
}

pure escaped(value: Str) -> Str { rx"[.^$+{}()|\\\[\]?*]".replace(value, with: "\\$0") }

# A target triple in a path or text ends in "musl" without naming the library.
pure names_library(documents: List[artifact_contents.Document], names: List[Str]) -> Result[Bool, Error] {
  let choice = [escaped(name) for name in names].join("|")
  let in_text = regex.compile(f"(?:^|[^a-z0-9_-])(?:{choice})(?:[^a-z0-9_-]|$)")?
  let in_path = regex.compile(f"(?:^|[^a-z0-9])(?:{choice})(?:[^a-z0-9]|$)")?
  for document in documents {
    let path = rx"[a-z0-9_]+-(?:unknown-)?linux-musl".replace(document.path.lower(), with: "")
    return Ok(true) when in_path.matches(path) or in_text.matches(document.text.lower())
  }

  Ok(false)
}

# Crate names are often ordinary words, so a name counts only beside its version or alone on a line.
pure names_crate(corpus: Str, crate: artifact_contents.Crate) -> Result[Bool, Error] {
  let name = escaped(crate.name.lower())
  let version = escaped(crate.version.lower().split("+")[0])
  let versioned = f"(?:^|[^a-z0-9_-]){name}[\"'`*:,)\\]]*[\\s@/=(v-]{{1,3}}[\"'`(]*v?{version}"
  let alone = f"^[\\s#>*|`-]*{name}[\\s`*|:]*$"
  Ok(regex.compile(f"(?m){versioned}|{alone}")?.matches(corpus))
}

pure crate_label(crate: artifact_contents.Crate) -> Str { f"{crate.name} {crate.version}" }

pure sbom_rows(contents: artifact_contents.Contents, release: Release, digest: Str) -> Judged {
  var rows: List[Row] = []
  var selected: Match? = null
  let candidates = contents.sboms + release.sboms
  if candidates.is_empty() {
    return Judged([row(.Sbom, "no SPDX SBOM in the artifact or the release")], null)
  }

  for document in candidates {
    guard let bill = parse_sbom(document.text) else { |problem|
      rows += [row(.Sbom, f"SBOM {document.path} was not read: {problem.message}")]
      continue
    }
    let present = [item for item in bill.files if item.path in contents.digests]
    let changed = [
      item.path
      for item in present
      if item.digest != "" and item.digest != (contents.digests.get(item.path) ?? "")
    ]
    if ! changed.is_empty() {
      rows += [row(.Sbom, f"SBOM {document.path} records another SHA-256 for {some(changed)}")]
    }

    let members = [path for path in contents.digests.keys() if (contents.digests.get(path) ?? "") in bill.digests]
    let named = digest in bill.digests or ! members.is_empty() or present.len() > changed.len()
    selected = Match(path: document.path, bill:) when named and selected == null
  }

  if selected == null {
    let names = some([document.path for document in candidates])
    rows += [row(.Sbom, f"no readable SBOM names this artifact's digest or a member; found {names}")]
  }

  Judged(rows:, bill: selected)
}

pure agreement(contents: artifact_contents.Contents, found: Match) -> List[Row] {
  let names = [package.name.lower() for package in found.bill.packages]
  let versions = set.from([f"{package.name} {package.version}" for package in found.bill.packages])
  let crates = [crate_label(crate) for crate in contents.crates]
  let unlisted = [library.name for library in contents.libraries if library.name.lower() not in names]
    + [crate for crate in crates if crate not in versions]
  var rows: List[Row] = []
  if ! unlisted.is_empty() {
    let distinct = set.from(unlisted).to_list() |> sort |> collect()
    rows += [row(.Sbom, f"SBOM {found.path} does not list {some(distinct)}, found in the artifact")]
  }

  let libraries = [library.name.lower() for library in contents.libraries]
  let unconfirmed = [
    package.name
    for package in found.bill.packages
    if package.name.lower() not in libraries and f"{package.name} {package.version}" not in crates
  ]
  if ! unconfirmed.is_empty() {
    let count = plural(unconfirmed.len(), "package")
    rows += [row(.Sbom, f"SBOM {found.path} lists {count} that the contents do not confirm", note: true)]
  }

  rows
}

pure root_rows(project: licensing.Project?, texts: List[Text]) -> List[Row] {
  guard let entry = project else {
    return [row(.Inventory, f"unknown: no entry in {licensing.policy_name}, so the expected notices are not known")]
  }
  guard let root = entry.root else {
    return [row(.Inventory, f"unknown: no root licence in {licensing.policy_name}, so its notice is not known")]
  }
  let outer = [item for item in texts if ! nested.matches(item.path)]
  let missing = ids_of(outer) |> lacking(root, _)
  return [] when missing.is_empty()
  [row(.RootText, f"no standard {missing.join(", ")} text found for the root licence {root.canonical}")]
}

type Scoped = {rows: List[Row], shipped: List[licensing.Scope]}

pure scope_rows(
  scopes: List[licensing.Scope],
  contents: artifact_contents.Contents,
  texts: List[Text],
  bill: Match?,
) -> Scoped {
  let components = [
    @[library.name.lower() for library in contents.libraries],
    @[crate.name.lower() for crate in contents.crates],
    @[package.name.lower() for package in bill?.bill?.packages ?? []],
  ]
  let paths = contents.digests.keys()
  var rows: List[Row] = []
  var shipped: List[licensing.Scope] = []
  var unknown: List[licensing.Scope] = []
  for scope in scopes {
    let members = [path for path in paths if inside(path, scope.path)]
    let name = scope.path.split("/")[-1].lower()
    if members.is_empty() and name not in components {
      unknown += [scope]
      continue
    }

    shipped += [scope]
    let near = [item for item in texts if inside(item.path, scope.path) or ! nested.matches(item.path)]
    let missing = ids_of(near) |> lacking(scope, _)
    if ! missing.is_empty() {
      let evidence = if members.is_empty() { f"component {name}" } else { members[0] }
      rows += [
        row(.ScopeText, f"scope {scope.path} is present ({evidence}) but no {missing.join(", ")} text was found for it"),
      ]
    }
  }

  if bill == null and ! unknown.is_empty() {
    let ordered = [scope for scope in unknown if ! [id for id in scope.ids if copyleft.matches(id)].is_empty()]
    let first = [f"{scope.path} ({scope.canonical})" for scope in ordered]
    let rest = [scope.path for scope in unknown if scope.path not in [other.path for other in ordered]]
    let count = plural(unknown.len(), "inventory scope")
    rows += [row(.ScopeUnknown, f"unknown: the contents do not show if they include {count}: {some(first + rest)}")]
  }

  Scoped(rows:, shipped:)
}

pure library_rows(
  contents: artifact_contents.Contents,
  documents: List[artifact_contents.Document],
) -> Result[List[Row], Error] {
  let names = set.from([library.name for library in contents.libraries]).to_list() |> sort |> collect()
  let rows: List[Row] = collect {
    for name in names {
      let found = [library for library in contents.libraries if library.name == name]
      continue when names_library(documents, found[0].names)
      let where = some([library.path for library in found], limit: 3)
      let evidence = found[0].evidence
      yield row(.LibraryNotice, f"{name} found in {where} (\"{evidence}\"); no licence or notice file names it")
    }
  }
  Ok(rows)
}

pure crate_rows(contents: artifact_contents.Contents, corpus: Str) -> Result[List[Row], Error] {
  let unnamed = [crate_label(crate) for crate in contents.crates if ! names_crate(corpus, crate)?]
  return Ok([]) when unnamed.is_empty()
  let total = plural(contents.crates.len(), "Rust crate")
  Ok(
    [
      row(
        .CrateNotice,
        f"{total} recorded in native files; no licence or notice file names {unnamed.len()} of them: {some(unnamed)}",
      ),
    ],
  )
}

pure source_rows(
  project: licensing.Project?,
  shipped: List[licensing.Scope],
  contents: artifact_contents.Contents,
  texts: List[Text],
  release: Release,
) -> List[Row] {
  let evidence: List[Str] = collect {
    for library in contents.libraries |> where .copyleft |> unique-by .name {
      yield f"{library.name} in {library.path} (\"{library.evidence}\")"
    }

    if let entry = project {
      if let root = entry.root {
        for id in root.ids { yield f"root licence {id}" when copyleft.matches(id) }
      }
    }

    for scope in shipped {
      for id in scope.ids { yield f"scope {scope.path} ({id})" when copyleft.matches(id) }
    }

    for item in texts {
      let ids = [group[0].replace("-only", with: "") for group in item.groups if copyleft.matches(group[0])]
      yield f"{ids.join(", ")} text at {item.path}" unless ids.is_empty()
    }
  }
  return [] when evidence.is_empty()
  let offered = contents.offers + [f"release asset {name}" for name in release.sources]
  if offered.is_empty() {
    return [
      row(
        .SourceInfo,
        f"{some(evidence, limit: 3)}; no source offer file in the artifact and no source archive in the release",
      ),
    ]
  }

  [
    row(
      .SourceInfo,
      f"{some(evidence, limit: 3)}; source information found: {some(offered)}; not checked against this build",
      note: true,
    ),
  ]
}

## Compare one artifact's contents with the inventory entry and with the assets beside it.
export pure judge(
  project: licensing.Project?,
  contents: artifact_contents.Contents,
  release: Release,
  digest: Str,
) -> Result[List[Row], Error] {
  let documents = contents.documents + release.documents
  let texts = [Text(document.path, groups_of(document.text)) for document in documents]
  let corpus = [f"{document.path}\n{document.text}" for document in documents].join("\n").lower()
  var rows: List[Row] = []
  if ! contents.removed.is_empty() {
    rows += [row(.Removed, f"a later image layer removes {some(contents.removed)}")]
  }

  if contents.documents.is_empty() and contents.undecoded.is_empty() {
    let companions = [document.path for document in release.documents]
    let message = if companions.is_empty() {
      "no licence or notice file in the artifact or beside it in the release"
    } else {
      f"no licence or notice file in the artifact; the release carries {some(companions)} beside it"
    }
    rows += [row(.NoNotice, message)]
  }

  if ! contents.undecoded.is_empty() {
    rows += [row(.Unopened, f"unknown: present but not decoded: {some(contents.undecoded)}")]
  }

  let bills = sbom_rows(contents, release, digest)
  let scoped = scope_rows(project?.scopes ?? [], contents, texts, bills.bill)
  rows += root_rows(project, texts) + scoped.rows
  rows += library_rows(contents, documents)? + crate_rows(contents, corpus)?
  rows += source_rows(project, scoped.shipped, contents, texts, release)
  if ! contents.unlisted.is_empty() and bills.bill == null {
    let count = plural(contents.unlisted.len(), "native file")
    let message = f"unknown: {count} without a component list, so other components are not determined"
    rows += [row(.Components, f"{message}: {some(contents.unlisted, limit: 3)}")]
  }

  if ! contents.packed.is_empty() {
    let count = plural(contents.packed.len(), "packed member")
    rows += [row(.Packed, f"unknown: {count} not opened: {some(contents.packed, limit: 3)}")]
  }

  rows += bills.rows
  if let found = bills.bill { rows += agreement(contents, found) }
  Ok(rows)
}

pure report(repository: Str, asset: Str?, item: Row, enforce: Bool) -> finding.Finding {
  let base = finding.finding(repository, rule_id, asset, item.message)
  {...base, severity: if enforce and ! item.note { "error" } else { "info" }, code: f"{item.code}"}
}

pure operational(repository: Str, asset: Str?, message: Str) -> finding.Finding {
  {...finding.finding(repository, rule_id, asset, message, kind: "operational"), code: f"{Unreadable}"}
}

proc beside(assets: List[Asset]) -> Result[Release, Error] {
  var documents: List[artifact_contents.Document] = []
  var sboms: List[artifact_contents.Document] = []
  for asset in assets {
    let is_sbom = artifact_contents.sbom(asset.name)
    continue unless is_sbom or (artifact_contents.legal(asset.name) and artifact_contents.kind(asset.file)? == .OtherFile)
    let document = artifact_contents.Document(path: asset.name, text: asset.file.read_text()?)
    if is_sbom { sboms += [document] } else { documents += [document] }
  }

  Ok(Release(documents:, sources: [asset.name for asset in assets if source_archive.matches(asset.name)], sboms:))
}

## Check the assets of one release. Each asset is opened below its own new directory in `work`. An
## unreadable asset or policy is an operational error; other rows fail only when the repository's
## entry sets `enforce_release_notices`.
export proc check(
  repository: Str,
  assets: List[Asset],
  policy_file: Path,
  work: Path,
) [fs, error] -> Result[List[finding.Finding], Error] {
  guard let policy = licensing.load(policy_file) else { |problem|
    return Ok([operational(repository, licensing.policy_name, f"cannot load licensing policy: {problem.message}")])
  }
  let project = if repository in policy.projects { policy.projects.get(repository)? } else { null }
  let enforce = project?.enforce ?? false
  guard let release = beside(assets) else { |problem|
    return Ok([operational(repository, null, f"cannot read a release asset: {problem.message}")])
  }
  let beside_names = [document.path for document in release.documents + release.sboms]
  let artifacts = [asset for asset in assets if asset.name not in beside_names and ! metadata.matches(asset.name)]
  if artifacts.is_empty() {
    return Ok([report(repository, null, row(.Unopened, "unknown: no released artifact to check"), enforce)])
  }

  var results: List[finding.Finding] = []
  for index, asset in artifacts {
    if artifact_contents.kind(asset.file)? == .OtherFile {
      let message = "unknown: not an archive, native file or OCI layout this check opens"
      results += [report(repository, asset.name, row(.Unopened, message), enforce)]
      continue
    }

    let scratch = work / f"open-{index}"
    guard let parts = artifact_contents.read(asset.file, scratch) else { |problem|
      results += [operational(repository, asset.name, f"cannot read {asset.name}: {problem.message}")]
      scratch.remove()
      continue
    }
    scratch.remove()
    let digest = if asset.file.is_dir() { "" } else { hash.sha256(asset.file)?.hex() }
    for part in parts {
      let name = if part.label == "" { asset.name } else { f"{asset.name} ({part.label})" }
      for item in judge(project, part.contents, release, digest)? {
        results += [report(repository, name, item, enforce)]
      }
    }
  }

  Ok(results)
}
