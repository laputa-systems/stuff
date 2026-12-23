##! Dependency discovery from isolated tree entries.

use dependency_discovery as discovery
use stdlib.git

test recognizes_inventory_names {
  for item in [
    {name: "Cargo.toml", ecosystem: "cargo", label: "Cargo.toml"},
    {name: "nested/Cargo.lock", ecosystem: "cargo", label: "Cargo.lock"},
    {name: "pyproject.toml", ecosystem: "pypi", label: "pyproject.toml"},
    {name: "uv.lock", ecosystem: "pypi", label: "uv.lock"},
    {name: "requirements-dev.txt", ecosystem: "pypi", label: "requirements*.txt"},
    {name: "pnpm-lock.yaml", ecosystem: "npm", label: "pnpm-lock.yaml"},
    {name: "package-lock.json", ecosystem: "npm", label: "package-lock.json"},
    {name: "package.json", ecosystem: "npm", label: "package.json"},
    {name: "yarn.lock", ecosystem: "npm", label: "yarn.lock"},
    {name: "bun.lock", ecosystem: "npm", label: "bun.lock"},
    {name: "bun.lockb", ecosystem: "npm", label: "bun.lockb"},
    {name: "go.mod", ecosystem: "golang", label: "go.mod"},
    {name: "go.sum", ecosystem: "golang", label: "go.sum"},
    {name: "go.work", ecosystem: "golang", label: "go.work"},
    {name: "Package.swift", ecosystem: "swift", label: "Package.swift"},
    {name: "Package.resolved", ecosystem: "swift", label: "Package.resolved"},
    {name: "docker/linux.Dockerfile", ecosystem: "docker", label: "Dockerfile"},
    {name: "Dockerfile.alpine", ecosystem: "docker", label: "Dockerfile"},
    {name: ".github/workflows/ci.yaml", ecosystem: "github", label: ".github/workflows/*.yml"},
    {name: "x/wrangler.dev.jsonc", ecosystem: "generic", label: "wrangler.*.jsonc"},
    {name: "x/module.pc", ecosystem: "generic", label: "*.pc"},
    {name: ".gitmodules", ecosystem: "generic", label: ".gitmodules"},
  ] {
    assert discovery.classify(item.name) == {path: item.name, ecosystem: item.ecosystem, label: item.label}, item.name
  }

  for name in [
    "build.zig.zon",
    "rust-toolchain.toml",
    ".node-version",
    ".python-version",
    ".tool-versions",
    ".nvmrc",
    "CMakeLists.txt",
    "orange.jsonc",
    "wrangler.toml",
    "wrangler.json",
    "wrangler.jsonc",
    "meson.build",
    "conanfile.py",
    "conanfile.txt",
    "vcpkg.json",
    "flake.nix",
    "Makefile",
    "makefile",
    "GNUmakefile",
    "build.gradle",
    "build.gradle.kts",
    "settings.gradle",
    "settings.gradle.kts",
    "pom.xml",
    "Gemfile",
  ] {
    assert discovery.classify(name) == {path: name, ecosystem: "generic", label: name}, name
  }

  for name in [
    "x/.gitmodules",
    "src/main.rs",
    "README.md",
    ".github/workflows/nested/ci.yml",
    ".github/workflows/CI.YML",
    "requirements.txt.bak",
  ] {
    assert discovery.classify(name) == null, name
  }
}

test fixture_filter_and_root_boundaries {
  let entries: List[git.TreeEntry] = [
    {path: "fixtures/Cargo.toml", object_id: "a", kind: .Blob, executable: false},
    {path: "foo/testdata/package.json", object_id: "b", kind: .Blob, executable: false},
    {path: "foo/fixtures", object_id: "c", kind: .Blob, executable: false},
    {path: "tests/e2e/Cargo.toml", object_id: "d", kind: .Blob, executable: false},
    {path: "Fixtures/go.mod", object_id: "e", kind: .Blob, executable: false},
  ]
  assert [entry.path for entry in discovery.without_fixtures(entries)] == [
    "foo/fixtures",
    "tests/e2e/Cargo.toml",
    "Fixtures/go.mod",
  ]
  assert discovery.vendored_roots(
    ["vendor/a/Cargo.toml", "third_party/b/x", "third-party/c/y", "src/x", "vendor/a/third_party/pkg/file", "vendor"],
  ) == ["third-party", "third_party", "vendor", "vendor/a/third_party"]
}

test discovers_sorted_inputs_symlinks_and_unknown_vendors {
  let found = discovery.discover(
    [
      {path: "z/package.json", object_id: "a", kind: .Blob, executable: false},
      {path: "vendor/pkg/readme", object_id: "b", kind: .Blob, executable: false},
      {path: "vendor/pkg/Cargo.toml", object_id: "c", kind: .Symlink, executable: false},
      {path: "third_party/pkg/go.mod", object_id: "d", kind: .Blob, executable: false},
      {path: "third-party/pkg/readme", object_id: "e", kind: .Blob, executable: false},
      {path: "sub/vendor/pkg/Cargo.toml", object_id: "f", kind: .Gitlink, executable: false},
      {path: "Cargo.toml", object_id: "g", kind: .Blob, executable: false},
      {path: "a/go.mod", object_id: "h", kind: .Symlink, executable: false},
    ],
  )
  assert [item.path for item in found.inputs] == ["Cargo.toml", "third_party/pkg/go.mod", "z/package.json"]
  assert [item.path for item in found.symlinks] == ["a/go.mod", "vendor/pkg/Cargo.toml"]
  assert found.vendored_roots == ["third-party", "third_party", "vendor"]
  assert found.vendored_unknown == ["third-party", "vendor"]
}
