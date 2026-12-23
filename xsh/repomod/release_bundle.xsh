##! Write the files that accompany a released Rust binary: the project's licence files, the notices of
##! everything linked into it, and an SPDX 2.3 SBOM. The output depends only on its inputs.

use release_components

## One released binary: the name it is published under, the built file, and what only this binary links.
export type Artifact = {name: Str, file: Path, linked: List[release_components.Component]}

## What the binaries were built from.
export type Origin = {
  project: release_components.Project,
  package: Str,
  components: List[release_components.Component],
  epoch: Int,
}

type Member = {name: Str, file: Path}

type Shared = {body: Str, uses: List[Str]}

## The notices file's name in every bundle.
export const notices_name = "THIRD-PARTY-NOTICES.txt"

const rule = "========================================================================"

pure title(component: release_components.Component) -> Str { f"{component.name} {component.version}".trim_end() }

## Render every component with its declared licence and texts. A text shared by components is printed once.
export pure notices(package: Str, components: List[release_components.Component]) -> Str {
  var texts: List[Shared] = []
  var numbers: Map[Str, Int] = {}
  var entries = []
  for component in components {
    let label = title(component)
    var entry = [
      label,
      f"  Declared licence: {if component.license == "" { "none declared" } else { component.license }}",
    ]
    if component.origin != "" { entry += [f"  Source: {component.origin}"] }
    if component.remark != "" { entry += [f"  Note: {component.remark}"] }
    for text in component.texts {
      if text.body not in numbers {
        texts += [{body: text.body, uses: []}]
        numbers[text.body] = texts.len()
      }

      let number = numbers.get(text.body) ?? 0
      entry += [f"  Text {number}: {text.label}"]
      texts[number - 1] = {body: text.body, uses: [@texts[number - 1].uses, f"{label}: {text.label}"]}
    }

    entries += [entry.join("\n")]
  }

  let bodies: List[Str] = collect {
    for index, text in texts {
      let uses = [f"  {place}" for place in text.uses].join("\n")
      yield f"{rule}\nText {index + 1}, from:\n{uses}\n{rule}\n\n{text.body}"
    }
  }
  let intro = f"Third-party notices for {package}\n\nThe program is built with these components. Each entry gives the licence its authors declare and\nthe numbered texts, below, that its source carries. This file changes no licence terms."
  [intro, @entries, @bodies].join("\n\n")
}

pure identifier(value: Str) -> Str { "SPDXRef-" + rx"[^A-Za-z0-9.-]+".replace(value, with: "-") }

pure declared(license: Str) -> Str { if license == "" { "NOASSERTION" } else { license } }

pure package_row(component: release_components.Component, id: Str) -> Map[Str, Any] {
  var row: Map[Str, Any] = {
    SPDXID: id,
    name: component.name,
    downloadLocation: if component.origin == "" { "NOASSERTION" } else { component.origin },
    filesAnalyzed: false,
    licenseConcluded: "NOASSERTION",
    licenseDeclared: declared(component.license),
    copyrightText: "NOASSERTION",
    externalRefs: [
      {referenceCategory: "PACKAGE-MANAGER", referenceType: "purl", referenceLocator: component.purl},
    ],
  }
  if component.version != "" { row["versionInfo"] = component.version }
  if component.digest != "" { row["checksums"] = [{algorithm: "SHA256", checksumValue: component.digest}] }
  if component.remark != "" { row["comment"] = component.remark }
  row
}

pure relation(from: Str, kind: Str, to: Str) -> Map[Str, Any] {
  {spdxElementId: from, relationshipType: kind, relatedSpdxElement: to}
}

# The first member is the binary.
proc sbom(
  origin: Origin,
  members: List[Member],
  main: release_components.Component,
  linked: List[release_components.Component],
) -> Result[Str, Error] {
  let binary = members[0]
  let document = "SPDXRef-DOCUMENT"
  let root = identifier(f"Release-{binary.name}")
  let rows: List[Map[Str, Any]] = collect {
    for member in members {
      yield {
        SPDXID: identifier(f"File-{member.name}"),
        fileName: f"./{member.name}",
        checksums: [
          {
            algorithm: "SHA1",
            checksumValue: hash.sha1(member.file)?.hex(),
          },
          {
            algorithm: "SHA256",
            checksumValue: hash.sha256(member.file)?.hex(),
          },
        ],
        licenseConcluded: "NOASSERTION",
        copyrightText: "NOASSERTION",
      }
    }
  }
  let sums = [hash.sha1(member.file)?.hex() for member in members] |> sort |> collect()
  let sbom_name = f"{binary.name}.spdx.json"
  let {repository, revision} = origin.project
  let release: Map[Str, Any] = {
    ...package_row(main, root),
    name: binary.name,
    downloadLocation: f"git+https://github.com/{repository}@{revision}",
    filesAnalyzed: true,
    packageVerificationCode: {
      packageVerificationCodeValue: hash.sha1(bytes.from_text(sums.join(""))).hex(),
      packageVerificationCodeExcludedFiles: [
        f"./{sbom_name}",
      ],
    },
  }
  let ids = [identifier(f"Package-{title(component)}") for component in linked]
  fail "two components share an SPDX identifier" unless set.from(ids).to_list().len() == ids.len()
  let packages = [package_row(component, identifier(f"Package-{title(component)}")) for component in linked]
  let relations = [
    relation(document, "DESCRIBES", root),
    @[relation(root, "CONTAINS", identifier(f"File-{member.name}")) for member in members],
    @[relation(root, "DEPENDS_ON", id) for id in ids],
  ]
  let digest = hash.sha256(binary.file)?.hex()
  let content: Map[Str, Any] = {
    spdxVersion: "SPDX-2.3",
    dataLicense: "CC0-1.0",
    SPDXID: document,
    name: binary.name,
    comment: "The components are what the Cargo package links for the target. One of several binaries may link fewer.",
    documentNamespace: f"https://github.com/{repository}/spdx/{binary.name}-{digest}",
    creationInfo: {
      created: time.format(origin.epoch * 1000000000, "%Y-%m-%dT%H:%M:%SZ", utc: true)?,
      creators: [
        "Tool: stuff-release-bundle",
      ],
    },
    packages: [
      release,
      @packages,
    ],
    files: rows,
    relationships: relations,
  }
  Ok(json.encode(content, pretty: true)? + "\n")
}

## Write `output/NAME/` for each artifact: the binary, the project's licence files, the notices and the SBOM.
export proc write(origin: Origin, artifacts: List[Artifact], output: Path) [fs, time, error] -> Result[Unit, Error] {
  let root = origin.project.root
  let licenses = [text.label for text in release_components.project_texts(root)?]
  let mains = [component for component in origin.components if component.name == origin.package]
  fail f"{origin.package} is not in its own closure" unless mains.len() == 1
  let shared = [component for component in origin.components if component != mains[0]]
  for artifact in artifacts {
    let linked = shared + artifact.linked
    let directory = output / artifact.name
    fail f"{directory} already exists" when directory.exists()
    let names = [artifact.name, @licenses, notices_name, f"{artifact.name}.spdx.json"]
    fail f"{artifact.name}: two bundle files share a name" unless set.from(names).to_list().len() == names.len()
    directory.mkdir()
    (directory / artifact.name).write(artifact.file.read_bytes()?, mode: 0o755)
    for name in licenses { (directory / name).write((root / name).read_bytes()?, mode: 0o644) }
    (directory / notices_name).write(notices(origin.package, linked), mode: 0o644)
    let members = [Member(name:, file: directory / name) for name in [artifact.name, @licenses, notices_name]]
    (directory / f"{artifact.name}.spdx.json").write(sbom(origin, members, mains[0], linked)?, mode: 0o644)
  }

  Ok(())
}
