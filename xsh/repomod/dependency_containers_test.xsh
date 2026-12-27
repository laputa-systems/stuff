##! Dockerfile image, Alpine and artifact inventory.
use dependency_containers as containers
use dependency_model as model
const digest = "sha256:020dfcbaaf4cc1078bf2d9c7ba31a8466e334061dcd2f248001d68f79e52c000"
const checksum = "9f4199d4e90b4b125738390ac737c24f5ba6d2335205008c5288bbfe3fc9ddc9"

pure extract(text: Str) -> Result[model.AdapterResult, Error] {
  containers.extract([model.input_content("Dockerfile", text)])
}

test image_parser_and_matching {
  assert containers.matches("Dockerfile") and containers.matches("docker/x.Dockerfile") and containers.matches(
    "Dockerfile.alpine",
  ) and ! containers.matches("dockerfile")
  guard let image = containers.parse_image("ghcr.io/owner/image:1.0@" + digest) else { fail "missing image" }
  assert image.name == "owner/image" and image.tag == "1.0" and image.digest == digest
  assert image.qualifiers.get("repository_url")? == "https://ghcr.io/"
  let ref = containers.image_ref(image, "vendored")
  assert ref.source_kind == "vendored" and "repository_url=" in containers.ref_component(ref)?
}

test image_arg_and_multistage {
  let source = "ARG BASE=alpine:3.24\nFROM \${BASE}@" + digest + " AS build\nFROM scratch AS final\nCOPY --from=build /out /out\nCOPY --from=busybox:1.36 /bin/busybox /bin/busybox\n"
  let result = extract(source)?
  assert result.issues.is_empty() and result.instances.len() == 2 and result.edges.len() == 2
  assert result.instances[0].version == "3.24" and result.edges[0].resolution == "resolved" and result.edges[0].scope == "image"
  assert result.instances[1].purl == "pkg:docker/busybox@1.36" and result.edges[1].resolution == "declared_only"
}

test apk_redirect_is_not_a_package {
  let result = extract("RUN apk add git >/dev/null\n")?
  assert [item.name for item in result.components] == ["git"]
  assert result.issues.len() == 1 and result.issues[0].kind == "dynamic_value"
}

test apk_packages_and_downloads {
  let source = "FROM alpine:3.24\nRUN apk add --no-cache --repositories-file /dev/null bash=5.3.9-r1 curl file\nRUN curl https://example.com/tool.tar.gz && echo " + checksum + " | sha256sum -c -\nRUN curl https://example.com/other.tar.gz\n"
  let result = extract(source)?
  assert result.issues.is_empty()
  assert [i for i in result.instances if i.component == "pkg:apk/bash"][0].version == "5.3.9-r1"
  assert [e for e in result.edges if e.to_id == "pkg:apk/bash@5.3.9-r1#"][0].resolution == "resolved"
  assert [e for e in result.edges if e.to_id == "pkg:apk/curl#"][0].resolution == "declared_only"
  assert [e for e in result.edges if "tool.tar.gz" in e.to_id][0].resolution == "resolved"
  assert [e for e in result.edges if "other.tar.gz" in e.to_id][0].resolution == "declared_only"
}

test dynamic_and_registry_identity {
  let dynamic = extract("FROM alpine-\${TARGETARCH}\n")?
  assert dynamic.issues.len() == 1 and dynamic.issues[0].kind == "dynamic_value"
  let result = extract("FROM ghcr.io/acme/tool:1 AS first\nFROM quay.io/acme/tool:1\n")?
  assert result.issues.is_empty() and result.instances.len() == 2 and result.instances[0].purl != result.instances[1].purl
  let redacted = containers.artifact_ref("https://user:secret@example.com/tool.tar.gz?token=secret", false)
  let component = containers.ref_component(redacted)?
  assert component == "pkg:artifact/tool.tar.gz?download_url=https%3A%2F%2Fexample.com%2Ftool.tar.gz"
}

test dynamic_apk_vendored_and_stage_reuse {
  let source = """
    ARG V=3.2
    FROM alpine:\${V} AS build
    FROM build AS build
    COPY --from=0 /x /y
    COPY --from=\${UNKNOWN} /x /y
    RUN apk add --virtual .build --repository url bash=\$MISSING \$PKG

    """
  let result = containers.extract([model.input_content("docker/Dockerfile", source, vendored: true)])?
  assert result.instances.len() == 2 and result.edges.len() == 2
  assert result.instances[0].source_kind == "vendored" and result.instances[1].source_kind == "vendored"
  assert result.edges[1].to_id == "pkg:apk/bash#" and result.edges[1].resolution == "declared_only"
  assert result.issues.len() == 3
  assert "COPY --from image" in result.issues[0].message
  assert "apk version for bash" in result.issues[1].message
  assert "apk package" in result.issues[2].message
}

test dynamic_artifact_issues_drop_credentials {
  let result = extract("FROM scratch\nRUN curl https://user:secret@example.com/\${VERSION}/file?key=query#fragment\n")?
  assert result.issues.len() == 1
  let message = result.issues[0].message
  assert "example.com" in message and "secret" not in message and "query" not in message and "fragment" not in message
}
