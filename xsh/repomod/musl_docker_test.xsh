##! Offline musl Dockerfile analysis and editing fixtures.
use musl_docker as docker
use musl_policy as policy

pure lock() -> policy.Lock {
  let stable = policy.Channel(
    branch: "3.20",
    image: "alpine:3.20.3",
    index_digest: "sha256:" + "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    release: "3.20.3",
    manifests: {
      amd64: "sha256:" + "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      arm64: "sha256:" + "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
    },
    packages: {
      x86_64: {musl: "1.2.5-r0", curl: "8.1-r0", varied: "1-r0"},
      aarch64: {musl: "1.2.5-r0", curl: "8.1-r0", varied: "2-r0"},
    },
  )
  let toolchain = policy.Toolchain(
    llvm_version: "",
    llvm_release: "",
    mold_version: "",
    mold_release: "",
    rustup_version: "",
    musl_sha256: "",
    archives: {},
  )
  policy.Lock(
    upstream_version: "1.2.5",
    upstream_released: "2024-01-01",
    channels: {stable: stable},
    toolchain:,
    adapters: {},
    image: policy.Image(
      reference: "acme/musl",
      digest: "sha256:" + "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
    ),
    alpine_image: null,
    stock_alpine_exemptions: [],
    owner_rebuilds: {},
  )
}

pure check(source: Str) -> Result[docker.Analysis, Error] {
  docker.analyze("acme/demo", lock(), "Dockerfile", source, null, true, ["https://mirror/3.20/main"], null)
}

test base_packages_and_edit_spans [error] {
  let source = "FROM alpine:3.20\nRUN apk add --no-cache curl musl=old\n"
  let result = check(source)?
  assert result.findings.len() == 3
  assert result.findings[0].message == "Alpine base must use the approved stable digest sha256:" + "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  assert result.findings[1].message == "package curl must be pinned as curl=8.1-r0"
  assert result.findings[2].message == "package musl=old is stale; use musl=1.2.5-r0"
  assert result.findings[0].line == 1 and result.findings[1].line == 2 and result.findings[2].line == 2
  assert [row.fixable for row in result.findings] == [true, true, true]
  let fixed = docker.apply_edits(source, result.edits)
  assert fixed == """
    FROM alpine:3.20.3@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    RUN apk add --no-cache curl=8.1-r0 musl=1.2.5-r0

    """
  assert (check(fixed)?).findings.is_empty()
}

test unsafe_package_suppresses_package_edits [error] {
  let source = "FROM alpine:3.20\nRUN apk add curl missing\n"
  let result = check(source)?
  assert result.findings.len() == 3
  assert ! result.findings[1].fixable and ! result.findings[2].fixable
  assert docker.apply_edits(source, result.edits) == """
    FROM alpine:3.20.3@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    RUN apk add curl missing

    """
}

test canonical_argument_named_stages_and_unresolved [error] {
  let source = "ARG BASE=acme/musl:old\nFROM $BASE AS builder\nRUN apk add unknown\nFROM builder AS final\nRUN apk add other\n"
  let result = check(source)?
  assert result.findings.len() == 1 and result.findings[0].fixable
  let fixed = docker.apply_edits(source, result.edits)
  assert fixed.starts_with(
    "ARG BASE=acme/musl@sha256:" + "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd",
  )
  assert (check(r"FROM ${UNKNOWN}")?).findings[0].message == "base image uses an unresolved build argument"
  let composed = check("ARG REG=acme\nARG BASE=$REG/musl:old\nFROM $BASE\n")?
  assert composed.findings.len() == 1 and ! composed.findings[0].fixable
}

test edge_redirects_and_repositories [error] {
  assert docker.writes_edge_repository_file(
    "echo https://dl-cdn.alpinelinux.org/alpine/edge/main > /etc/apk/repositories",
    {},
  )
  assert ! docker.writes_edge_repository_file("echo 'https://x/alpine/edge/' ; echo hi > /etc/apk/repositories", {})
  assert ! docker.writes_edge_repository_file("echo 'https://x/alpine/edge/ > /etc/apk/repositories'", {})
  assert docker.dockerfile_in_scope("FROM alpine:edge\n", false)
  assert ! docker.dockerfile_in_scope("FROM alpine:3.20\n# edge\n", false)
  let source = "FROM alpine:edge\nRUN apk add --repository https://bad.invalid/edge curl\n"
  let result = check(source)?
  assert result.findings.len() == 3
  assert "Alpine edge is not approved" in result.findings[0].message
  assert "non-approved repository" in result.findings[1].message
}

test platform_architecture_and_multiline [error] {
  let source = "# café\nFROM --platform=linux/amd64 alpine:3.20 AS builder\nRUN apk add \\\n    curl \\\n    musl=old\n"
  let result = check(source)?
  assert result.findings.len() == 3
  assert "sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" in result.findings[0].message
  let fixed = docker.apply_edits(source, result.edits)
  assert "FROM --platform=linux/amd64 alpine:3.20.3@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" in fixed
  assert "    curl=8.1-r0" in fixed and "    musl=1.2.5-r0" in fixed
  assert (check(fixed)?).findings.is_empty()
}

test stock_and_exemptions [error] {
  let fleet = policy.Image(
    reference: "acme/alpine",
    digest: "sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
  )
  let chosen = {...lock(), alpine_image: fleet}
  let result = docker.analyze("Acme/Demo", chosen, "Dockerfile", "FROM alpine:3.20\n", null, true, [], null)?
  assert result.findings.len() == 2 and result.findings[0].severity == "warning"
  let exemption = policy.StockAlpineExemption(repository: "acme/demo", paths: ["Dockerfile"], reason: "migration")
  let rows = docker.apply_stock_exemptions("Acme/Demo", result.findings, [exemption])
  assert rows.len() == 2 and rows[1].severity == "info"
  assert rows[1].message == "1 stock Alpine finding exempted under Dockerfile: migration"
  let unexempt = docker.apply_stock_exemptions("Acme/Demo", result.findings, [])
  assert unexempt[0].code == null
  let other = {...result.findings[0], code: "other-policy"}
  let unaffected = docker.apply_stock_exemptions("Acme/Demo", [other], [exemption])
  assert unaffected[0].code == "other-policy" and unaffected.len() == 2
  let stale = docker.apply_stock_exemptions("acme/demo", [], [exemption])
  assert stale.len() == 1 and "stale stock Alpine exemption" in stale[0].message
  let approved = docker.analyze(
    "acme/demo",
    chosen,
    "Dockerfile",
    "FROM acme/alpine@sha256:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee\nRUN apk add musl=old\n",
    null,
    true,
    [],
    null,
  )?
  assert approved.findings.len() == 1 and "musl=old is stale" in approved.findings[0].message
}

test manual_updates_and_toolchain_checks [error] {
  let rebuilds: Map[Str, Map[Str, Str]] = {"acme/demo": {Dockerfile: "manual build"}}
  let chosen = {...lock(), owner_rebuilds: rebuilds}
  let source = "FROM alpine:3.20\nRUN apk add curl\nRUN apt-get install curl\n# rustup/archive/x\n"
  let result = docker.analyze("acme/demo", chosen, "Dockerfile", source, null, true, [], null)?
  assert result.findings.len() == 4 and result.edits.is_empty()
  assert ! result.findings[0].fixable and "owner rebuild required: manual build" in result.findings[0].message
  assert "apt-get" in result.findings[2].message and "verify every remote toolchain archive" in result.findings[3].message
  let custom = docker.analyze("acme/demo", lock(), "container.recipe", "FROM alpine:3.20\n", null, true, [], null)?
  assert custom.edits.is_empty() and "Dockerfile path requires a manual update" in custom.findings[0].message
}

test architecture_disagreement_and_unknown_registry [error] {
  let result = check("FROM alpine:3.20\nRUN apk add varied=1-r0 curl --repository https://bad.invalid/main\n")?
  assert result.findings.len() == 4
  assert "non-approved repository" in result.findings[1].message
  assert "different approved versions per architecture" in result.findings[2].message
  assert ! result.findings[3].fixable
  assert result.edits.len() == 1
}

test image_and_network_refusals [error] {
  let digest = "sha256:ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  let owned = policy.Image(reference: "acme/tools", digest:)
  let source = "FROM acme/tools@" + digest + "\nRUN apk add unknown\n"
  assert (docker.analyze("acme/demo", lock(), "Dockerfile", source, null, true, [], owned)?).findings.is_empty()
  let host = check("FROM ubuntu:latest\nRUN apk add curl\n")?
  assert "Debian or Ubuntu host image must be digest-pinned" in host.findings[0].message
  assert "must be pinned as name=version" in host.findings[1].message
  let source2 = "FROM alpine:3.20@notsha\nRUN apk add https://invalid.test/tool.apk\nRUN curl https://sh.rustup.rs\nRUN echo aarch64-unknown-linux-gnu\n"
  let failures = check(source2)?
  assert "base digest is not a sha256 digest" in failures.findings[0].message
  assert ! [row for row in failures.findings if "direct .apk URL" in row.message].is_empty()
  assert ! [row for row in failures.findings if "unverified installer" in row.message].is_empty()
  assert ! [row for row in failures.findings if "unknown-linux-gnu" in row.message].is_empty()
}

test option_values_and_approved_repositories [error] {
  let source = "FROM alpine:3.20\nRUN apk add --virtual build --arch x86_64 --repository https://mirror/3.20/main curl=8.1-r0\n"
  let result = check(source)?
  assert result.findings.len() == 1
  assert "Alpine base must use" in result.findings[0].message
}

test malformed_quote_does_not_crash [error] {
  let result = check("FROM alpine:3.20\nRUN apk add 'curl\n")?
  assert ! result.findings.is_empty()
  assert ! docker.writes_edge_repository_file("echo 'unterminated > /etc/apk/repositories", {})
}
