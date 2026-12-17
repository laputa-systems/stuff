##! Dockerfile rewrites preserve source layout and decline unsafe shell.
use owned_dockerfile as docker
use substitutes

const prefix = "COPY --from=oci.example/owned-tools@sha256:new /opt/laputa /opt/laputa\nENV PATH=$PATH:/opt/laputa/bin\n"

pure fixture() -> docker.Context {
  let sub = substitutes.ProducerSub(
    packages: {
      apk: ["git", "cmake", "meson", "ninja-build", "samurai", "mold", "^clang-?\\d+$", "^lld-?\\d+$", "^llvm-?\\d+$"],
    },
    actions: set.empty(),
    urls: [],
    manifests: {},
    label: "Owned",
  )
  let policy = substitutes.Policy(producers: {"owner/tool": sub}, order: ["owner/tool"], exempt: {})
  docker.Context(
    image: "oci.example/owned-tools@sha256:new",
    packages: ["git", "cmake", "meson", "ninja-build", "samurai", "mold", "^clang-?\\d+$", "^lld-?\\d+$", "^llvm-?\\d+$"],
    repository: "owner/user",
    policy:,
  )
}

pure change(text: Str) -> Result[docker.Rewrite, Error] {
  guard let result = docker.rewrite(text, fixture())? else { fail "missing proposal" }
  Ok(result)
}

test source_layout_and_removals [error] {
  let result = change("FROM alpine:3.20 AS build\nRUN apk add --no-cache \\\n    git=2 cmake=3 curl\n")?
  assert result.text == "FROM alpine:3.20 AS build\n" + prefix + "RUN apk add --no-cache \\\n    curl\n"
  assert {line: 2, package: "git"} in result.removed and {line: 2, package: "cmake"} in result.removed
  let last = change("FROM alpine\nRUN apk add --no-cache curl \\\n    git\n")?
  assert last.text == "FROM alpine\n" + prefix + "RUN apk add --no-cache curl\n"
}

test safe_chains_and_empty_commands [error] {
  let input = "FROM alpine\nRUN apk add git && make deps\nRUN make deps && apk add mold\nRUN apk add meson ninja-build samurai\n"
  let result = change(input)?
  assert result.text == "FROM alpine\n" + prefix + "RUN make deps\nRUN make deps\n"
  assert result.removed.len() == 5
  let pattern = change("FROM alpine\nRUN apk add clang19=1 lld-20 llvm21 curl\n")?
  assert pattern.text == "FROM alpine\n" + prefix + "RUN apk add curl\n"
}

test unsafe_and_non_alpine_are_untouched [error] {
  for command in [
    "if apk add git; then make; fi",
    "apk add git | tee log",
    "apk add git &",
    "sh -c 'apk add git'",
    "apk add $(cat list)",
    "apk add git # comment",
    "apk add --unknown-flag git",
    "apk add git || echo fail",
  ] {
    let input = "FROM alpine\nRUN " + command + "\n"
    assert change(input)?.text == input
  }

  let other = "FROM busybox\nRUN apk add git\n"
  assert change(other)?.text == other
}

test stale_and_path_and_multiple_stages [error] {
  let old = "oci.example/owned-tools@sha256:old"
  let input = "FROM alpine\nCOPY --from=" + old + " /opt/laputa /opt/laputa\nENV PATH=/opt/laputa/bin:$PATH\nRUN apk add curl\n"
  let result = change(input)?
  assert result.text == "FROM alpine\nCOPY --from=oci.example/owned-tools@sha256:new /opt/laputa /opt/laputa\nENV PATH=$PATH:/opt/laputa/bin\nRUN apk add curl\n"
  assert 2 in result.stale and 3 in result.prepended
  let stages = change(
    "FROM alpine AS a\nRUN apk add git\nFROM alpine AS b\nRUN apk add curl\nFROM alpine AS c\nRUN apk add cmake\n",
  )?
  assert stages.text.split("COPY --from=").len() == 3
}

test exemption_preserves_package [error] {
  var ctx = fixture()
  ctx = {...ctx, repository: "owner/tool"}
  guard let result = docker.rewrite("FROM alpine\nRUN apk add git curl\n", ctx)? else { fail "missing proposal" }
  assert result.removed.is_empty()
}

test real_policy_context_and_fixture [fs, env, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let catalog = root / "fleet/catalog.toml"
  let policy = substitutes.load(root / "fleet/policy/owned-substitutes.toml")?
  let result = env ({REPOMOD_CATALOG: f"{catalog}"}) { docker.context("acme/consumer", policy)? }?
  guard let approved = result else { fail "expected image context" }
  assert approved.image.starts_with("oci.17166969.xyz/owned-tools@sha256:")
  assert "git" in approved.packages
  let fixture_dir = root / "tests/repomod/fixtures/owned_dockerfile"
  let image_text = (fixture_dir / "image-policy.toml").read_text()?
  let temp = ctx.temp_root / "fleet/policy"
  temp.mkdir()
  (temp / "owned-tools-image.toml").write_atomic(image_text)
  (temp / "tools-lock.toml").write_atomic((root / "fleet/policy/tools-lock.toml").read_text()?)
  let fixture_catalog = ctx.temp_root / "fleet/catalog.toml"
  let special = env ({REPOMOD_CATALOG: f"{fixture_catalog}"}) { docker.context("acme/consumer", policy)? }?
  guard let context = special else { fail "expected fixture context" }
  let before = (fixture_dir / "before/consumer/Dockerfile").read_text()?
  let after = (fixture_dir / "after/consumer/Dockerfile").read_text()?
  guard let rewritten = docker.rewrite(before, context)? else { fail "missing fixture rewrite" }
  assert rewritten.text == after
}

test invalid_policy_refuses_context [fs, env, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let catalog = ctx.temp_root / "fleet/catalog.toml"
  let directory = ctx.temp_root / "fleet/policy"
  directory.mkdir()
  (directory / "tools-lock.toml").write_atomic((root / "fleet/policy/tools-lock.toml").read_text()?)
  let file = directory / "owned-tools-image.toml"
  let original = (root / "tests/repomod/fixtures/owned_dockerfile/image-policy.toml").read_text()?
  let policy = fixture().policy
  for bad in [
    original.replace("[packages.apk]", with: "[packages.unsupported]"),
    original.replace("git = \"git\"", with: "git = \"unshipped\""),
    original.replace("git = \"git\"", with: "\"^[\" = \"git\""),
  ] {
    file.write_atomic(bad)
    let attempt = env ({REPOMOD_CATALOG: f"{catalog}"}) { docker.context("acme/consumer", policy) }?
    assert attempt is Err(_)
  }

  file.remove()
  file.symlink(to: root / "tests/repomod/fixtures/owned_dockerfile/image-policy.toml")
  let linked = env ({REPOMOD_CATALOG: f"{catalog}"}) { docker.context("acme/consumer", policy) }?
  assert linked is Err(_)
}

test exemption_and_from_refresh [error] {
  let original = fixture()
  let exception = substitutes.Exemption(producer: "OWNER/TOOL", reason: "testing", reassess: "later")
  let policy = substitutes.Policy(
    producers: original.policy.producers,
    order: original.policy.order,
    exempt: {"OWNER/USER": [exception]},
  )
  let context = docker.Context(image: original.image, packages: original.packages, repository: "owner/user", policy:)
  guard let result = docker.rewrite("FROM alpine\nRUN apk add git curl\n", context)? else { fail "missing proposal" }
  assert result.removed.is_empty()
  let source = "FROM --platform=$BUILDPLATFORM oci.example/owned-tools@sha256:old AS tools\nFROM alpine\n"
  let refreshed = change(source)?
  assert refreshed.text == "FROM --platform=$BUILDPLATFORM oci.example/owned-tools@sha256:new AS tools\nFROM alpine\n"
  assert 1 in refreshed.stale
}
