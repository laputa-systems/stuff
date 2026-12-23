##! The release bundle on crates written by each test, checked by the released-artifact check.
use finding
use fleet.intent
use release_bundle
use release_components
use release_notices

const mit = """
MIT License

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies.
"""

const crates_io = "registry+https://github.com/rust-lang/crates.io-index"
const revision = "0123456789abcdef0123456789abcdef01234567"
const binary = b"\x7fELF\0No error information\0Illegal byte sequence\0Domain error\0/root/.cargo/registry/src/index.crates.io-1/dep-1.0.0/src/lib.rs\0"

type Files = Map[Str, Str]

proc tree(root: Path, files: Files) -> Result[Path, Error] {
  root.mkdir()
  for {key: name, value: content} in files {
    let file = root / name
    file.parent().mkdir()
    file.write(content)
  }

  Ok(root)
}

proc crate(base: Path, name: Str, license: Str?, files: Files) -> Result[release_components.Crate, Error] {
  let directory = tree(base / f"registry/{name}-1.0.0", files)?
  Ok({name, version: "1.0.0", license, source: crates_io, directory, digest: "ab", native: ""})
}

pure policy(directory: Path, crates: Str) -> Result[release_components.Policy, Error] {
  release_components.parse(
    f"version = 1\n[musl]\n'1.2.6' = 'musl.txt'\n[[linked]]\nname = 'Runtime Lib'\nlicense = 'MIT'\nmarker = 'runtime: %s'\ntext = 'runtime.txt'\n[crates]\n{crates}",
    directory,
  )
}

pure project(root: Path) -> release_components.Project { {repository: "Acme/tool", revision, root} }

proc components(
  base: Path,
  crates: List[release_components.Crate],
  rules: Str,
) -> Result[List[release_components.Component], Error] {
  release_components.crates({crates, root: base}, project(base), policy(base, rules)?)
}

proc refusal(base: Path, item: release_components.Crate, rules: Str) -> Result[Str, Error] {
  match components(base, [item], rules) {
    Ok(_) => Ok("")
    Err(problem) => Ok(problem.message)
  }
}

test a_missing_or_wrong_licence_text_names_the_crate [fs, error] { |ctx|
  let root = ctx.temp_root
  let none = crate(root, "bare", "MIT", {"src/lib.rs": ""})?
  assert refusal(root, none, "")? == "bare 1.0.0 is unresolved: it has no licence text"
  let wrong = crate(root, "wrong", "Apache-2.0", {LICENSE: mit})?
  assert refusal(root, wrong, "")? == "wrong 1.0.0 is unresolved: it has no recognised Apache-2.0 text"
  let either = crate(root, "either", "MIT/Apache-2.0", {"LICENSE-MIT": mit})?
  assert components(root, [either], "")?[0].license == "Apache-2.0 OR MIT"

  let review = "bare = { reviewed = { version = '1.0.0', reason = 'Upstream states MIT in its README.' } }\n"
  let accepted = components(root, [none], review)?
  assert accepted[0].texts.is_empty() and accepted[0].remark.ends_with("Upstream states MIT in its README.")
  let stale = review.replace("1.0.0", with: "0.9.0")
  assert "the policy entry is for 0.9.0" in refusal(root, none, stale)?

  match components(root, [none, wrong], "") {
    Ok(_) => assert false
    Err(problem) => assert problem.message.lines().len() == 2
  }
}

test native_code_needs_a_policy_entry [fs, error] { |ctx|
  let root = ctx.temp_root
  let source = "/*\n * Copyright Ada\n * Free to use.\n */\nint x;\n"
  let item = crate(
    root,
    "x-sys",
    "MIT",
    {LICENSE: mit, "vendor/COPYING": mit, "vendor/x.c": source, "vendor/x.h": "#define X \"3.1\"\n"},
  )?
  assert "native code (vendor/x.c)" in refusal(root, item, "")?
  let linking = {...crate(root, "path", "MIT", {LICENSE: mit})?, source: null, native: "links x"}
  assert "path 1.0.0 is unresolved: it links x" in refusal(root, linking, "")?

  let quote = "quotes = [{ file = 'vendor/x.c', first = 'Copyright', last = 'Free to use.' }]"
  let entry = f"{{ name = 'X', license = 'ISC', version_file = 'vendor/x.h', version = 'X \"([0-9.]+)\"', {quote} }}"
  let omit = "omit = [{ path = 'vendor/COPYING', reason = 'Not the option used.' }]"
  let found = components(root, [item], f"x-sys = {{ {omit}, bundles = [{entry}] }}\n")?
  assert [part.name for part in found] == ["x-sys", "X"]
  assert [text.label for text in found[0].texts] == ["LICENSE"] and "Not the option used." in found[0].remark
  assert found[1].version == "3.1" and found[1].purl == "pkg:generic/x@3.1"
  assert found[1].texts[0].body == "Copyright Ada\nFree to use.\n"

  let moved = quote.replace("Free to use.", with: "Not there")
  assert "no text from Copyright to Not there" in refusal(
    root,
    item,
    f"x-sys = {{ bundles = [{{ name = 'X', license = 'ISC', {moved} }}] }}\n",
  )?
  let gone = omit.replace("vendor/COPYING", with: "vendor/GONE")
  assert "omitted file vendor/GONE is not in the crate" in refusal(
    root,
    item,
    f"x-sys = {{ own_native = true, {gone} }}\n",
  )?
}

test the_policy_rejects_unknown_and_empty_entries [fs, error] { |ctx|
  for rules in [
    "x = { ignore = true }\n",
    "x = { reviewed = { version = '1.0.0' } }\n",
    "x = { bundles = [{ name = 'X', license = 'MIT' }] }\n",
    "x = { bundles = [{ name = 'X', license = 'Nonsense-9', texts = ['L'] }] }\n",
  ] {
    match policy(ctx.temp_root, rules) {
      Ok(_) => assert false, rules
      Err(_) => assert true
    }
  }
}

pure manifest(name: Str, extra: Str) -> Str {
  f"[package]\nname = '{name}'\nversion = '1.0.0'\nedition = '2021'\nlicense = 'MIT'\n{extra}"
}

test only_normal_dependencies_of_the_target_are_components [fs, process, env, error] { |ctx|
  let root = ctx.temp_root
  let needs = """
[dependencies]
used = { path = "../used" }
extra = { path = "../extra", optional = true }

[target.'cfg(windows)'.dependencies]
foreign = { path = "../foreign" }

[build-dependencies]
builder = { path = "../builder" }

[dev-dependencies]
tester = { path = "../tester" }
"""
  var files: Files = {
    "Cargo.toml": "[workspace]\nresolver = \"2\"\nmembers = [\"*\"]\nexclude = [\"target\", \"extra\"]\n",
  }
  files["tool/Cargo.toml"] = manifest("tool", needs)
  files["tool/src/main.rs"] = "fn main() {}\n"
  for name in ["used", "extra", "foreign", "builder", "tester"] {
    files[f"{name}/Cargo.toml"] = manifest(name, "")
    files[f"{name}/src/lib.rs"] = ""
  }

  let _ = tree(root, files)?
  cd (root) { run.text cargo generate-lockfile --offline }
  let choice = release_components.Selection(
    package: "tool",
    target: "x86_64-unknown-linux-musl",
    features: "",
    default_features: true,
    toolchain: null,
  )
  let plain = release_components.resolve(root, choice)?
  assert [item.name for item in plain.crates] == ["tool", "used"]
  let more = release_components.resolve(root, {...choice, features: "extra"})?
  assert [item.name for item in more.crates] == ["extra", "tool", "used"]
}

test the_standard_library_carries_the_texts_of_its_toolchain [fs, process, env, error] { |ctx|
  let root = tree(
    ctx.temp_root / "sysroot",
    {
      "bin/cargo": "#!/bin/sh\nexec cargo \"$@\"\n",
      "bin/rustc": "#!/bin/sh\nexec rustc \"$@\"\n",
      "share/doc/rust/COPYRIGHT-library.html": "<h2 id=\"in-tree-files\">In</h2><p>core: (MIT) &amp; Ada</p><h2 id=\"out-of-tree-dependencies\">Out</h2><p>gone</p>",
      "share/doc/rust/licenses/MIT.txt": mit,
      "share/doc/rust/licenses/ISC.txt": "not named above\n",
      "lib/rustlib/src/rust/library/Cargo.toml": "[workspace]\nresolver = '2'\nmembers = ['std']\n",
      "lib/rustlib/src/rust/library/std/Cargo.toml": manifest("std", "[features]\nbacktrace = []\n"),
      "lib/rustlib/src/rust/library/std/src/lib.rs": "",
      "lib/rustlib/src/rust/library/portable/LICENSE": "Portable terms\n",
      "lib/rustlib/src/rust/library/vendor/x/LICENSE": "a crate's own\n",
    },
  )?
  for name in ["cargo", "rustc"] { (root / "bin" / name).chmod(0o755) }
  cd (root / "lib/rustlib/src/rust/library") { run.text cargo generate-lockfile --offline }
  let rules = policy(ctx.temp_root, "")?
  let found = release_components.standard_library(root, "x86_64-unknown-linux-musl", "backtrace", rules)?
  assert found.len() == 1 and found[0].license == "MIT"
  assert found[0].purl.starts_with("pkg:github/rust-lang/rust@")
  let labels = [text.label for text in found[0].texts]
  assert labels == ["COPYRIGHT-library.html, in-tree files", "MIT.txt", "library/portable/LICENSE"], labels.join("; ")
  assert "core: (MIT) & Ada" in found[0].texts[0].body and "gone" not in found[0].texts[0].body
}

pure described(source: Str?) -> Result[Str, Error] {
  let builder = "\"dependencies\": [{\"name\": \"cc\", \"kind\": \"build\"}]"
  let rest = f"\"license\": \"MIT\", \"manifest_path\": \"/x/Cargo.toml\", \"links\": null, {builder}"
  Ok(f"{{\"name\": \"dep\", \"version\": \"1.0.0\", \"source\": {json.encode(source)?}, {rest}}}")
}

test a_local_crate_that_builds_with_cc_has_native_code [error] {
  let cases: List[Str?] = [null, "git+https://example.com/dep", crates_io]
  let found: List[Str] = collect {
    for source in cases {
      let metadata = f"{{\"packages\": [{described(source)?}], \"workspace_root\": \"/x\"}}"
      yield release_components.join(["dep 1.0.0"], metadata, "[[package]]\nname = 'dep'\nversion = '1.0.0'\n")?.crates[0].native
    }
  }
  assert found == ["builds with cc", "builds with cc", ""]
}

test two_sources_for_one_version_are_ambiguous [error] {
  let packages = [described(source)? for source in [crates_io, "git+https://example.com/dep"]]
  let metadata = f"{{\"packages\": [{packages.join(", ")}], \"workspace_root\": \"/x\"}}"
  assert release_components.tree_keys("dep v1.0.0\ndep v1.0.0 (*)\n") == ["dep 1.0.0"]
  match release_components.join(["dep 1.0.0"], metadata, "[[package]]\nname = 'dep'\nversion = '1.0.0'\n") {
    Ok(_) => assert false
    Err(problem) => assert "comes from 2 sources" in problem.message
  }
}

test musl_is_identified_by_the_version_in_its_archive [fs, error] { |ctx|
  let root = tree(ctx.temp_root, {"musl.txt": "musl as a whole\n"})?
  (root / "libc.a").write(b"!<arch>\n\01.2.6\0")
  (root / "other.a").write(b"!<arch>\n\01.2.4\0")
  let rules = policy(root, "")?
  assert release_components.musl(root / "libc.a", rules)?.version == "1.2.6"
  match release_components.musl(root / "other.a", rules) {
    Ok(_) => assert false
    Err(problem) => assert "not one musl release" in problem.message
  }
}

proc bundle(base: Path, output: Path, data: Bytes) {
  let _ = tree(
    base,
    {LICENSE: mit, "src/main.rs": "", "musl.txt": "musl as a whole\n", "runtime.txt": "Runtime terms\n"},
  )?
  let main = {...crate(base, "tool", "MIT", {})?, source: null, directory: base}
  let dep = crate(base, "dep", "MIT", {LICENSE: mit})?
  let rules = policy(base, "")?
  (base / "libc.a").write(b"\01.2.6\0")
  (base / "built").write(data)
  let found = components(base, [main, dep], "")? + [release_components.musl(base / "libc.a", rules)?]
  release_bundle.write(
    {project: project(base), package: "tool", components: found, epoch: 1},
    [{name: "tool", file: base / "built", linked: release_components.linked(base / "built", rules)?}],
    output,
  )
}

proc check(base: Path, directory: Path, name: Str) -> Result[List[finding.Finding], Error] {
  let file = base / f"{name}.tar.xz"
  let members = [entry.path.relative_to(directory) for entry in fs.files(directory, gitignore: false)?]
    |> sort
    |> collect()
  archive.create(file, directory, members, .Tar)
  let inventory = base / "licensing.toml"
  inventory.write("version = 2\n[projects.'Acme/tool']\nlicense = 'MIT'\nenforce_release_notices = true\n")
  release_notices.check("Acme/tool", [{name: f"{name}.tar.xz", file}], inventory, base / "work")
}

test a_bundle_passes_the_release_check_until_a_notice_is_removed [fs, time, error] { |ctx|
  let root = ctx.temp_root
  bundle(root / "source", root / "one", binary)
  let made = root / "one/tool"
  let passed = check(root, made, "good")?
  assert passed.is_empty(), [row.message for row in passed].join("; ")

  (made / release_bundle.notices_name).remove()
  let codes = [row.code for row in check(root, made, "cut")? if row.severity == "error"]
  assert "library-notice" in codes and "crate-notice" in codes
}

test the_same_inputs_give_the_same_bytes_and_a_bundle_is_not_overwritten [fs, time, error] { |ctx|
  let root = ctx.temp_root
  bundle(root / "a", root / "one", binary)
  bundle(root / "b", root / "two", binary)
  let names = [entry.name for entry in fs.children(root / "one/tool")?] |> sort |> collect()
  assert names == ["LICENSE", "THIRD-PARTY-NOTICES.txt", "tool", "tool.spdx.json"], names.join(" ")
  for name in names {
    assert (root / "one/tool" / name).read_bytes()? == (root / "two/tool" / name).read_bytes()?, name
  }

  match bundle(root / "a", root / "one", binary) {
    Ok(_) => assert false
    Err(problem) => assert "already exists" in problem.message
  }
}

test shared_texts_are_printed_once_and_linked_libraries_follow_the_binary [fs, time, error] { |ctx|
  let root = ctx.temp_root
  bundle(root / "a", root / "plain", binary)
  bundle(root / "a", root / "linked", bytes.concat([binary, b"runtime: %s\0"]))
  let plain = (root / "plain/tool" / release_bundle.notices_name).read_text()?
  assert "Runtime" not in plain
  let notices = (root / "linked/tool" / release_bundle.notices_name).read_text()?
  assert "Runtime Lib\n  Declared licence: MIT" in notices and "Runtime terms" in notices
  assert notices.split("Permission is hereby granted").len() == 2

  let document = json.decode((root / "linked/tool/tool.spdx.json").read_text()?)?.require(intent.Object)?
  let packages = intent.field(document, "packages").require(List[intent.Object])?
  assert [intent.field(item, "name").require(Str)? for item in packages] == ["tool", "dep", "musl", "Runtime Lib"]
  assert intent.field(intent.object_at(document, "creationInfo")?, "created") == "1970-01-01T00:00:01Z"
}
