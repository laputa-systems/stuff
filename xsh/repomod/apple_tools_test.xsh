##! Apple developer tool policy and stale exception checks.

use apple_tools

const policy = "version = 1\nenforce = false\n"
const except = "\n[[exception]]\nrepository = \"acme/demo\"\npath = \"scripts/fat.sh\"\ncode = \"lipo\"\nowner = \"release\"\nreason = \"universal binary\"\nremoval = \"when x86_64 is retired\"\n"

pure source(path: Str, text: Str) -> apple_tools.Source { apple_tools.Source(path:, text:) }

test finds_calls_and_stale_exceptions [error] {
  let sources = [
    source("scripts/fat.sh", "#!/bin/sh\ncodesign --sign id app\nlipo -create a b -output app\n"),
    source("Makefile", "build:\n\txcrun clang main.c\n"),
    source("README.md", "xcodebuild\n"),
    source("scripts/linux/setup.sh", "#!/bin/sh\n/usr/bin/strip app\n"),
    source("src/build.rs", "fn main() { std::process::Command::new(\"xcodebuild\"); }\n"),
    source(".github/workflows/ci.yml", "jobs:\n  build:\n    runs-on: xcode-27\n    steps:\n      - run: xcode-select -p\n"),
    source(".cargo/config.toml", "[target.aarch64-apple-darwin]\nlinker = \"rust-lld\"\nrustflags = [\"-C\", \"link-arg=-Wl,-dead_strip\"]\n"),
    source("scripts/build.xsh", "env ({CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER: \"clang\"}) {\n  run cargo build\n}\n"),
  ]
  let all = apple_tools.inspect("acme/demo", sources, policy)?
  assert [row.code ?? "" for row in all] == ["lipo", "xcrun", "xcodebuild", "xcode-runner", "xcode-select", "ld64-wl", "linker-override"], json.encode(all)?
  assert [row.severity for row in all] == ["warning", "warning", "warning", "warning", "warning", "warning", "warning"]
  let covered = apple_tools.inspect("acme/demo", sources, policy + except)?
  assert covered.len() == 6
  let stale = apple_tools.inspect("acme/demo", sources[1..], policy + except)?
  assert stale.len() == 7
  assert stale[-1].severity == "error" and "stale exception" in stale[-1].message
  let enforced = apple_tools.inspect("acme/demo", sources, policy.replace("false", with: "true"))?
  assert enforced[0].severity == "error"
}

test only_linker_arguments_with_configured_lld_are_reported [error] {
  let args = source(".cargo/config.toml", "[target.aarch64-apple-darwin]\nlinker = \"cc\"\nrustflags = [\"-Clink-arg=-Wl,-dead_strip\"]\n")
  assert apple_tools.inspect("acme/demo", [args], policy)?.is_empty()
  assert apple_tools.inspect("acme/demo", [source("README.md", "xcrun\n"), source("scripts/linux.sh", "# xcrun\necho xcrun\n")], policy)?.is_empty()
}
