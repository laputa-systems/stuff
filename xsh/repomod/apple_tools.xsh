##! Report build-time reliance on Apple's developer tools and incompatible ld64.lld options.

use checkout_tree
use command_surface
use finding
use fnmatch
use git_reads

type Exception = {repository: Str, path: Str, code: Str, owner: Str, reason: Str, removal: Str}
type Policy = {version: Int, enforce: Bool, exception: List[Exception]?}
## One tracked source file.
export type Source = {path: Str, text: Str}
type Hit = {path: Str, line: Int, code: Str}

const id = "apple-tools"
const policy_name = "fleet/policy/apple-tools.toml"
# The `/usr/bin` names that are xcrun shims on macOS. `codesign` is part of macOS, and `strip` is
# left out because Linux scripts call it too.
const tools = rx"(?:xcrun|xcodebuild|xcode-select|install_name_tool|otool|lipo|dsymutil)"
const command = rx"(?:^|[;&|({`])\s*[@+!-]*(?:(?:env|sudo|exec|command|run|run[.]text|run[.]status|run[.]capture)\s+)*(?:[A-Za-z_][A-Za-z_0-9]*=\S+\s+)*(?:(?:/usr/bin/)?(?:xcrun|xcodebuild|xcode-select|install_name_tool|otool|lipo|dsymutil))(?:\s|$|[;|&)])"
const rust_command = rx"(?:Command|process::Command)::new\s*\(\s*[\x22](?:/usr/bin/)?(?:xcrun|xcodebuild|xcode-select|install_name_tool|otool|lipo|dsymutil)[\x22]"
const developer_path = rx"(?:/Library/Developer/|(?:/[^\s\x22']*)?Xcode[.]app/)"
const label = rx"(?i)\bxcode-[A-Za-z0-9][A-Za-z0-9_.-]*"

pure valid_path(path: Str) -> Bool {
  let parts = path.lower().split("/")
  if ![part for part in parts if part in ["vendor", "third_party", "fixtures", "testdata", "node_modules", "target", "linux"]].is_empty() { return false }
  let name = parts[-1]
  if name.starts_with("linux-") or name.starts_with("linux_") or name.ends_with("-linux.sh") or name.ends_with("_linux.sh") { return false }
  path.starts_with(".github/workflows/") or name in ["makefile", "gnumakefile", "config", "config.toml", "build.rs"] or name.ends_with(".mk") or name.ends_with(".sh") or name.ends_with(".xsh") or name.ends_with(".rs")
}

pure config(path: Str) -> Bool { "/.cargo/config" in "/" + path }

pure report(repository: Str, hit: Hit, enforce: Bool) -> finding.Finding {
  finding.Finding(repository:, rule: id, file: hit.path, message: f"{hit.code}: remove the Apple tool dependency or record a scoped exception in {policy_name}", severity: if enforce { "error" } else { "warning" }, fixable: false, kind: "violation", line: hit.line, column: null, code: hit.code)
}

pure add(hits: List[Hit], path: Str, line: Int, code: Str) -> List[Hit] {
  let hit = Hit(path:, line:, code:)
  if hit in hits { hits } else { [@hits, hit] }
}

pure parse(source: Str) -> Result[Policy] {
  let doc = toml.decode(source)?.require(Map[Any])?
  fail "apple-tools policy has unknown fields" unless [entry.key for entry in doc if entry.key not in ["version", "enforce", "exception"]].is_empty()
  let policy = doc.require(Policy)?
  fail "apple-tools policy version must be 1" unless policy.version == 1
  var seen: Set[Str] = set.empty()
  for item in policy.exception ?? [] {
    fail "apple-tools exception requires repository, path, code, owner, reason and removal" unless rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$".matches(item.repository) and item.path.trim() != "" and item.code.trim() != "" and item.owner.trim() != "" and item.reason.trim() != "" and item.removal.trim() != ""
    let key = f"{item.repository}\0{item.path}\0{item.code}"
    fail "duplicate apple-tools exception" when key in seen
    seen = seen.add(key)
  }
  Ok(policy)
}

pure command_hits(path: Str, text: Str, first: Int) -> List[Hit] {
  var hits: List[Hit] = []
  for index, line in text.split("\n") {
    let code = line.trim()
    continue when code.starts_with("#") or code.starts_with("//") or code.starts_with("*")
    if command.matches(code) or rust_command.matches(code) {
      let found = tools.find(code)
      if !found.is_empty() { hits = add(hits, path, first + index, found[0].text) }
    }
    if developer_path.matches(code) and (command.matches(code) or rust_command.matches(code) or rx"(?:^|\s)(?:run|exec|export|[A-Za-z_][A-Za-z_0-9]*=|Command::new|let\s)".matches(code)) {
      hits = add(hits, path, first + index, "developer-path")
    }
  }
  hits
}

## Inspect supplied tracked sources, applying the policy to each concrete occurrence.
export pure inspect(repository: Str, sources: List[Source], policy_text: Str) -> Result[List[finding.Finding], Error] {
  let policy = parse(policy_text)?
  let configured = ![source for source in sources if config(source.path) and "apple-darwin" in source.text and "rust-lld" in source.text].is_empty()
  var hits: List[Hit] = []
  for source in sources {
    let name = source.path
    continue unless valid_path(name)
    let workflow = name.starts_with(".github/workflows/")
    if workflow {
      for index, line in source.text.split("\n") {
        let code = line.split("#")[0]
        if label.matches(code) and rx"(?:runs-on|runner|os|platform)\s*:|^\s*-\s*[\x22']?xcode-".matches(code) { hits = add(hits, name, index + 1, "xcode-runner") }
      }
    }
    if let surface = command_surface.surface_file(name, source.text) {
      if surface.kind in ["workflow", "makefile", "shell"] {
        for fragment in command_surface.located(surface.kind, name, source.text)? {
          hits += command_hits(name, fragment.text, fragment.line)
        }
      }
    } else if name.ends_with(".xsh") or name.ends_with(".rs") {
      hits += command_hits(name, source.text, 1)
    }
    if config(name) or name.ends_with(".rs") or name.ends_with(".xsh") or workflow or name.ends_with(".sh") or name.ends_with("Makefile") {
      for index, line in source.text.split("\n") {
        let code = line.trim()
        continue when code.starts_with("#") or code.starts_with("//")
        if configured and "-Wl," in code { hits = add(hits, name, index + 1, "ld64-wl") }
        if configured and "CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER" in code and ! ("rust-lld" in code) { hits = add(hits, name, index + 1, "linker-override") }
        if config(name) and developer_path.matches(code) { hits = add(hits, name, index + 1, "developer-path") }
      }
    }
  }
  let exceptions = [item for item in policy.exception ?? [] if item.repository == repository]
  var used: Set[Int] = set.empty()
  let rows: List[finding.Finding] = collect {
  for hit in hits {
    var covered = false
    for index, item in exceptions {
      let pattern = regex.compile(fnmatch.glob_regex(item.path))?
      if item.code == hit.code and pattern.matches(hit.path) { used = used.add(index); covered = true }
    }
    yield report(repository, hit, policy.enforce) unless covered
  }
  for index, item in exceptions {
    if index not in used {
      yield finding.finding(repository, id, policy_name, f"stale exception {item.path} {item.code}: matches no finding")
    }
  }
  }
  Ok(rows)
}

## Read only tracked regular files; failures are operational findings.
export proc check(root: Path, repository: Str, policy_file: Path) [fs, process, error] -> Result[List[finding.Finding], Error] {
  guard let result = try {
    fail "apple-tools policy is a symlink" when policy_file.is_symlink() ?? false
    let policy_text = policy_file.read_text()?
    let paths = git_reads.listed(root)?
    let sources: List[Source] = collect {
    for name in paths {
      continue unless valid_path(name) and (root / name).kind()? == "file"
      guard let text = checkout_tree.text(root, name)? else { fail f"cannot decode {name}" }
      yield Source(path: name, text:)
    }
    }
    inspect(repository, sources, policy_text)?
  } else { |problem|
    return Ok([finding.finding(repository, id, null, problem.message, "operational")])
  }
  Ok(result)
}
