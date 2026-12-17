##! Build the canonical musl image into a local OCI layout.

use fleet.intent

const digest_pattern = rx"^sha256:[0-9a-f]{64}$"
const hash_pattern = rx"^[0-9a-f]{64}$"

type Arguments = Map[Str, Str]

## Require a named TOML table.
export pure object(value: Any, name: Str) -> Result[intent.Object, Error] {
  guard let result = value.require(intent.Object) else { fail f"{name} must be a table" }
  Ok(result)
}

## Read a required nested table.
export pure table(value: intent.Object, key: Str) -> Result[intent.Object, Error] {
  object(intent.field(value, key), key)
}

## Read a required nonempty string.
export pure text(value: intent.Object, key: Str) -> Result[Str, Error] {
  guard let field = intent.field(value, key).require(Str) else { fail f"{key} must be a string" }
  fail f"{key} must be a non-empty string" when field.trim() == ""
  Ok(field)
}

pure archive_hash(archives: intent.Object, tool: Str, arch: Str) -> Result[Str, Error] {
  let entry = table(table(archives, tool)?, arch)?
  let url = text(entry, "url")?
  fail f"toolchain.archives.{tool}.{arch}.url must be an https URL" unless url.starts_with("https://") and url.words()
    .len() == 1 and url == url.trim()
  let sha = text(entry, "sha256")?
  fail f"toolchain.archives.{tool}.{arch}.sha256 must be a sha256" unless hash_pattern.matches(sha.lower())
  Ok(sha.lower())
}

pure keys(value: intent.Object, required: List[Str], optional: List[Str], name: Str) -> Result[Unit, Error] {
  let missing = [key for key in required if ! (key in value)] |> sort |> collect()
  fail f"{name} is missing required keys: {missing.join(", ")}" unless missing.is_empty()
  let unknown = [key for key in value.keys() if ! (key in required) and ! (key in optional)] |> sort |> collect()
  fail f"{name} has unknown keys: {unknown.join(", ")}" unless unknown.is_empty()
  Ok()
}

pure relative(value: Str, name: Str) -> Result[Unit, Error] {
  fail f"{name} must be a non-empty string" when value.trim() == ""
  fail f"{name} must be a repository-relative path" when value.starts_with("/") or "\\" in value or ".." in value.split(
    "/",
  )
  Ok()
}

## Reject unquoted temporal literals before decoding TOML.
export pure reject_temporal_values(source: Str) -> Result[Unit, Error] {
  var clean = ""
  var index = 0
  var quote = ""
  var triple = false
  var escaped = false
  var comment = false
  while index < source.count_chars() {
    let char = source[index..index + 1]
    if comment {
      if char == "\n" {
        comment = false
        clean = clean + "\n"
      }

      index = index + 1
      continue
    }

    if quote != "" {
      if escaped {
        escaped = false
        index = index + 1
        continue
      }

      if quote == "\"" and char == "\\" {
        escaped = true
        index = index + 1
        continue
      }

      if triple and index + 3 <= source.count_chars() and source[index..index + 3] == quote + quote + quote {
        quote = ""
        triple = false
        index = index + 3
      } else if ! triple and char == quote {
        quote = ""
        index = index + 1
      } else {
        index = index + 1
      }

      continue
    }

    if char == "#" {
      comment = true
      index = index + 1
    } else if char in ["'", "\""] {
      quote = char
      triple = index + 3 <= source.count_chars() and source[index..index + 3] == char + char + char
      clean = clean + " quoted "
      index = index + (if triple { 3 } else { 1 })
    } else {
      clean = clean + char
      index = index + 1
    }
  }

  let words = clean.replace("=", with: " = ")
    .replace(",", with: " , ")
    .replace("[", with: " [ ")
    .replace("]", with: " ] ")
    .replace("{", with: " { ")
    .replace("}", with: " } ")
    .words()
  for position in range(words.len()) {
    let value = words[position]
    let temporal = rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}".matches(value) or rx"^[0-9]{2}:[0-9]{2}:[0-9]{2}".matches(value)
    if temporal and position > 0 and words[position - 1] in ["=", ",", "["] and (position + 1 >= words.len() or words[position + 1] != "=") {
      fail "musl-toolchain.toml must not contain date or time values"
    }
  }

  Ok()
}

## Validate the shared build and refresh lock schema.
export pure validate_lock(lock: intent.Object) -> Result[Unit, Error] {
  fail "musl-toolchain.toml version must be 1" unless intent.field(lock, "version") is 1
  keys(
    lock,
    ["version", "upstream", "channels", "toolchain", "adapters"],
    ["image", "alpine_image", "stock_alpine_exemptions", "owner_rebuilds"],
    "musl-toolchain.toml",
  )
  let upstream = table(lock, "upstream")?
  keys(upstream, ["version", "released"], [], "upstream")
  let version = text(upstream, "version")?
  fail f"upstream.version must be a release version, got {version}" unless rx"^[0-9]+\.[0-9]+\.[0-9]+$".matches(version)
  let released = text(upstream, "released")?
  fail "upstream.released must be an ISO date" unless rx"^[0-9]{4}-[0-9]{2}-[0-9]{2}$".matches(released)
  let date = released.split("-")
  let year = date[0] as Int
  let month = date[1] as Int
  let day = date[2] as Int
  let leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
  let days = [31, if leap { 29 } else { 28 }, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  fail "upstream.released must be an ISO date" when year < 1 or month < 1 or month > 12
  fail "upstream.released must be an ISO date" when day < 1 or day > days[month - 1]
  let channels = table(lock, "channels")?
  keys(channels, ["stable"], [], "channels")
  let stable = table(channels, "stable")?
  keys(stable, ["branch", "image", "index_digest", "release", "manifests", "packages"], [], "channels.stable")
  let branch = text(stable, "branch")?
  fail "channels.stable.branch must be a major.minor Alpine branch" unless rx"^[0-9]+\.[0-9]+$".matches(branch)
  let _ = text(stable, "image")?
  let _ = text(stable, "release")?
  let digest = text(stable, "index_digest")?
  fail "channels.stable.index_digest must be a sha256" unless digest_pattern.matches(digest)
  let manifests = table(stable, "manifests")?
  keys(manifests, ["amd64", "arm64"], [], "channels.stable.manifests")
  for arch in ["amd64", "arm64"] {
    fail f"channels.stable.manifests.{arch} must be a sha256" unless digest_pattern.matches(text(manifests, arch)?)
  }

  let packages = table(stable, "packages")?
  keys(packages, ["x86_64", "aarch64"], [], "channels.stable.packages")
  for arch in ["x86_64", "aarch64"] {
    let values = table(packages, arch)?
    fail f"channels.stable.packages.{arch} must approve at least one package" when values.is_empty()
    for pair in values { let _ = text(values, pair.key)? }
    let libc = text(values, "musl")?
    let headers = text(values, "musl-dev")?
    fail f"channels.stable.packages.{arch} pins different musl and musl-dev" unless libc == headers
    fail f"channels.stable.packages.{arch} musl does not match upstream musl" unless libc == version or libc.starts_with(
      f"{version}-",
    )
  }

  let tools = table(lock, "toolchain")?
  keys(
    tools,
    ["llvm_version", "llvm_release", "mold_version", "mold_release", "rustup_version", "musl_sha256", "archives"],
    [],
    "toolchain",
  )
  for field in ["llvm_version", "llvm_release", "mold_version", "mold_release", "rustup_version"] {
    let _ = text(tools, field)?
  }

  fail "toolchain.musl_sha256 must be a sha256" unless hash_pattern.matches(text(tools, "musl_sha256")?.lower())
  let archives = table(tools, "archives")?
  keys(archives, ["llvm", "mold", "rustup"], [], "toolchain.archives")
  for tool in ["llvm", "mold", "rustup"] {
    let item = table(archives, tool)?
    keys(item, ["x86_64", "aarch64"], [], f"toolchain.archives.{tool}")
    for arch in ["x86_64", "aarch64"] {
      let entry = table(table(archives, tool)?, arch)?
      keys(entry, ["url", "sha256"], [], f"toolchain.archives.{tool}.{arch}")
      let _ = archive_hash(archives, tool, arch)?
    }
  }

  let adapters = table(lock, "adapters")?
  for pair in adapters {
    let parts = pair.key.split("/")
    fail f"adapter {pair.key} must be a repository id" unless parts.len() == 2 and parts[0] != "" and parts[1] != ""
    let item = object(pair.value, pair.key)?
    let kind = text(item, "kind")?
    let required = match kind {
      "cmake-build" => ["lock", "dockerfile"],
      "python-build" => ["lock"],
      "chromium-build" => ["lock"],
      "node-build" => ["workflow"],
      "git-build" => ["dockerfile"],
      "zzz" => ["zig_version", "zig_archive_sha256"],
      else => { fail f"adapters.{pair.key}.kind is invalid" },
    }
    keys(item, ["kind", @required], [], f"adapters.{pair.key}")
    for field in required {
      let value = text(item, field)?
      if field in ["lock", "workflow", "dockerfile"] { relative(value, f"adapters.{pair.key}.{field}") }
      if field == "zig_archive_sha256" {
        fail "zig_archive_sha256 must be a sha256" unless hash_pattern.matches(value.lower())
      }
    }
  }

  for image in ["image", "alpine_image"] {
    if image in lock {
      let item = table(lock, image)?
      keys(item, ["reference", "digest"], [], image)
      let _ = text(item, "reference")?
      fail f"{image}.digest must be a sha256" unless digest_pattern.matches(text(item, "digest")?)
    }
  }

  if "owner_rebuilds" in lock {
    let rebuilds = table(lock, "owner_rebuilds")?
    for pair in rebuilds {
      let parts = pair.key.split("/")
      fail "owner_rebuilds repository must be a repository id" unless parts.len() == 2 and parts[0] != "" and parts[1] != ""
      let paths = object(pair.value, pair.key)?
      for entry in paths {
        relative(entry.key, pair.key)
        let _ = text(paths, entry.key)?
      }
    }
  }

  if "stock_alpine_exemptions" in lock {
    let exemptions = intent.field(lock, "stock_alpine_exemptions").require(List[Any])?
    for value in exemptions {
      let item = object(value, "stock_alpine_exemptions")?
      keys(item, ["repository", "paths", "reason"], [], "stock_alpine_exemptions")
      let repository = text(item, "repository")?
      let parts = repository.split("/")
      fail "stock_alpine_exemptions repository must be a repository id" unless parts.len() == 2 and parts[0] != "" and parts[1] != ""
      let _ = text(item, "reason")?
      let paths = intent.field(item, "paths").require(List[Str])?
      fail "stock_alpine_exemptions paths must be a non-empty list" when paths.is_empty()
      for entry in paths { relative(entry, "stock_alpine_exemptions paths") }
    }
  }

  Ok()
}

pure build_arguments(lock: intent.Object) -> Result[Arguments, Error] {
  let upstream = table(lock, "upstream")?
  let stable = table(table(lock, "channels")?, "stable")?
  let tools = table(lock, "toolchain")?
  let archives = table(tools, "archives")?
  let image = text(stable, "image")?
  let digest = text(stable, "index_digest")?
  fail "channels.stable.index_digest must be a sha256" unless digest_pattern.matches(digest)
  let musl = text(tools, "musl_sha256")?
  Ok({
    BASE_IMAGE: f"{image}@{digest}",
    MUSL_VERSION: text(upstream, "version")?,
    MUSL_SHA256: musl.lower(),
    LLVM_VERSION: text(tools, "llvm_version")?,
    LLVM_RELEASE_SHA: text(tools, "llvm_release")?,
    LLVM_X86_64_SHA256: archive_hash(archives, "llvm", "x86_64")?,
    LLVM_AARCH64_SHA256: archive_hash(archives, "llvm", "aarch64")?,
    MOLD_VERSION: text(tools, "mold_version")?,
    MOLD_RELEASE_SHA: text(tools, "mold_release")?,
    MOLD_X86_64_SHA256: archive_hash(archives, "mold", "x86_64")?,
    MOLD_AARCH64_SHA256: archive_hash(archives, "mold", "aarch64")?,
    RUSTUP_VERSION: text(tools, "rustup_version")?,
    RUSTUP_X86_64_SHA256: archive_hash(archives, "rustup", "x86_64")?,
    RUSTUP_AARCH64_SHA256: archive_hash(archives, "rustup", "aarch64")?,
  })
}

pure layout_digest(source: Str, platform: Str, index: Path) -> Result[Str, Error] {
  guard let decoded = json.decode(source) else { |problem| fail f"cannot read OCI index at {index}: {problem.message}" }
  let document = decoded.require(intent.Object) ?? {}
  guard let manifests = intent.field(document, "manifests").require(List[Any]) else {
    fail f"OCI index at {index} has no manifests"
  }
  let parts = platform.split("/")
  let arch = parts[-1]
  for item in manifests {
    guard let entry = item.require(intent.Object) else { continue }
    guard let digest = intent.field(entry, "digest").require(Str) else { continue }
    if let Ok(target) = intent.field(entry, "platform").require(intent.Object) {
      continue unless (intent.field(target, "architecture").require(Str) ?? "") == arch
    }

    fail f"OCI index at {index} has no manifest digest for {platform}" unless digest_pattern.matches(digest)
    return Ok(digest)
  }

  fail f"OCI index at {index} has no manifest digest for {platform}"
}

pure logical_lines(source: Str) -> List[Str] {
  var result = []
  var current = ""
  for line in source.lines() {
    let trimmed = line.trim()
    if current == "" and (trimmed.trim() == "" or trimmed.trim().starts_with("#")) { continue }
    if trimmed.ends_with("\\") {
      current = current + trimmed[..trimmed.count_chars() - 1] + " "
    } else {
      current = current + trimmed
      result = [@result, current]
      current = ""
    }
  }

  if current != "" { result = [@result, current] }
  result
}

pure shell_words(source: Str) -> List[Str] {
  var words = []
  var word = ""
  var active = false
  var quote = ""
  var escaped = false
  for index in range(source.count_chars()) {
    let char = source[index..index + 1]
    if escaped {
      word = word + char
      active = true
      escaped = false
    } else if char == "\\" and quote != "'" {
      active = true
      escaped = true
    } else if quote != "" {
      if char == quote { quote = "" } else { word = word + char }
    } else if char == "'" or char == "\"" {
      quote = char
      active = true
    } else if char in [" ", "\t", "\r", "\n"] {
      if active {
        words = [@words, word]
        word = ""
        active = false
      }
    } else if char in [";", "&", "|", "(", ")"] {
      if active {
        words = [@words, word]
        word = ""
        active = false
      }

      words = [@words, ";"]
    } else {
      word = word + char
      active = true
    }
  }

  if active { words = [@words, word] }
  words
}

pure validate_packages(lock: intent.Object, lines: List[Str]) -> Result[Unit, Error] {
  let packages = table(table(table(lock, "channels")?, "stable")?, "packages")?
  let x86 = table(packages, "x86_64")?
  let arm = table(packages, "aarch64")?
  var differing = []
  for key in set.from(x86.keys() + arm.keys()) {
    if intent.field(x86, key) != intent.field(arm, key) { differing = [@differing, key] }
  }

  if ! differing.is_empty() {
    let sorted = differing |> sort |> collect()
    fail f"canonical image requires one approved stable version per architecture: {sorted.join(", ")}"
  }

  for line in lines {
    let stripped = line.trim()
    continue unless stripped.upper().starts_with("RUN ")
    let words = shell_words(stripped[4..])
    var index = 0
    while index < words.len() {
      if words[index] != "apk" or (index > 0 and words[index - 1] != ";") or index + 1 >= words.len() or words[index + 1] != "add" {
        index = index + 1
        continue
      }

      index = index + 2
      while index < words.len() and words[index] != ";" {
        let word = words[index]
        if word in [
          "--virtual",
          "-t",
          "--repositories-file",
          "--keys-dir",
          "--cache-dir",
          "--root",
          "-p",
          "--arch",
          "--repository",
          "-X",
        ] {
          index = index + 2
          continue
        }

        index = index + 1
        continue when word.starts_with("-")
        let fields = word.split("=")
        let package = fields[0]
        fail f"canonical image package {package} puts GCC objects in the build image" when package in [
          "gcc",
          "g++",
          "build-base",
        ]
        guard let expected = intent.field(x86, package).require(Str) else {
          fail f"canonical image package {package} is not in the approved stable package table"
        }
        fail f"canonical image package {package} must be {package}={expected}" unless fields.len() >= 2 and fields[1..].join(
          "=",
        ) == expected
      }
    }
  }

  Ok()
}

pure expand(value: Str, values: Arguments) -> Str {
  var output = ""
  var index = 0
  while index < value.count_chars() {
    let char = value[index..index + 1]
    if char != r"$" or index + 1 >= value.count_chars() {
      output = output + char
      index = index + 1
      continue
    }

    let start = index
    index = index + 1
    let braced = value[index..index + 1] == "{"
    if braced { index = index + 1 }
    let begin = index
    while index < value.count_chars() and rx"^[A-Za-z0-9_]$".matches(value[index..index + 1]) { index = index + 1 }
    let name = value[begin..index]
    let valid = rx"^[A-Za-z_][A-Za-z0-9_]*$".matches(name)
    if braced {
      if index >= value.count_chars() or value[index..index + 1] != "}" {
        output = output + value[start..index]
        continue
      }

      index = index + 1
    }

    if valid and name in values {
      output = output + (values.get(name) ?? "")
    } else {
      output = output + value[start..index]
    }
  }

  output
}

pure validate_definition(
  lock: intent.Object,
  dockerfile: Str,
  rust_source: Str,
  arguments: Arguments,
) -> Result[Unit, Error] {
  let lines = logical_lines(dockerfile)
  var defaults: Map[Str, Str] = {}
  for line in lines {
    let trimmed = line.trim()
    continue unless trimmed.upper().starts_with("ARG ")
    let fields = trimmed[4..].split("=")
    if fields.len() >= 2 {
      var value = fields[1..].join("=").trim()
      if value.count_chars() >= 2 {
        let first = value[0..1]
        if first in ["'", "\""] and value.ends_with(first) { value = value[1..value.count_chars() - 1] }
      }

      if value != "" { defaults = defaults.set(fields[0].trim(), expand(value, defaults)) }
    }
  }

  for pair in arguments {
    fail f"canonical image ARG {pair.key} must default to {pair.value}" unless (defaults.get(pair.key) ?? "") == pair.value
  }

  validate_packages(lock, lines)
  let markers: Map[Str, Str] = {
    [r"FROM ${BASE_IMAGE}"]: "canonical image must use the locked BASE_IMAGE argument",
    ["sha256sum -c"]: "canonical image must verify every toolchain archive with sha256",
    ["rustup toolchain install"]: "canonical image must install a Rust toolchain",
    ["x86_64-unknown-linux-musl"]: "canonical image must install the x86_64 musl target",
    ["aarch64-unknown-linux-musl"]: "canonical image must install the aarch64 musl target",
    ["rust-src"]: "canonical image must install rust-src",
    ["musl-cargo"]: "canonical image must provide the musl-cargo wrapper",
    ["crtbegin"]: "canonical image must provide musl CRT stubs",
    ["libutil.a"]: "canonical image must stub libutil.a",
    ["libunwind.a"]: "canonical image must provide the LLVM libunwind",
    ["musl-llvm"]: "canonical image must build musl libc with clang",
  }
  for marker in [
    r"FROM ${BASE_IMAGE}",
    "sha256sum -c",
    "rustup toolchain install",
    "x86_64-unknown-linux-musl",
    "aarch64-unknown-linux-musl",
    "rust-src",
    "musl-cargo",
    "crtbegin",
    "libutil.a",
    "libunwind.a",
    "musl-llvm",
  ] {
    fail markers.get(marker)? unless marker in dockerfile
  }

  guard let parsed = toml.decode(rust_source) else { |problem|
    fail f"canonical image rust-toolchain.toml is invalid TOML: {problem.message}"
  }
  let document = object(parsed, "rust-toolchain.toml")?
  guard let toolchain = intent.field(document, "toolchain").require(intent.Object) else {
    fail "canonical image rust-toolchain.toml must contain [toolchain]"
  }
  fail "canonical image rust-toolchain.toml must pin a nightly channel" unless text(toolchain, "channel")?.starts_with(
    "nightly-",
  )
  let components = intent.field(toolchain, "components").require(List[Str]) ?? []
  fail "canonical image rust-toolchain.toml must include rust-src" unless "rust-src" in components
  Ok()
}

proc pinned_source(source: Path) -> Result[Str, Error] {
  fail f"canonical image source is missing or not a regular file: {source}" when (source.is_symlink() ?? false) or ! (source.is_file() ?? false)
  guard let contents = source.read_text() else { |problem|
    fail f"cannot read canonical image source {source}: {problem.message}"
  }
  Ok(contents)
}

## Build an OCI layout from the checked-in musl definition, without publishing it.
export proc run_build(
  repo_root: Path,
  platform: Str,
  output: Path,
) [fs, process, env, error, io] -> Result[Int, Error] {
  let image = repo_root / "docker" / "musl"
  let dockerfile_path = image / "Dockerfile"
  let toolchain_path = image / "rust-toolchain.toml"
  let lock_path = repo_root / "fleet" / "policy" / "musl-toolchain.toml"
  fail f"musl-toolchain.toml is a symlink: {lock_path}" when lock_path.is_symlink() ?? false
  guard let source = lock_path.read_text() else { |problem|
    fail f"cannot read musl-toolchain.toml at {lock_path}: {problem.message}"
  }
  reject_temporal_values(source)
  guard let parsed = toml.decode(source) else { |problem|
    fail f"musl-toolchain.toml is invalid TOML: {problem.message}"
  }
  let lock = object(parsed, "musl-toolchain.toml")?
  validate_lock(lock)
  let arguments = build_arguments(lock)?
  let dockerfile = pinned_source(dockerfile_path)?
  let toolchain = pinned_source(toolchain_path)?
  validate_definition(lock, dockerfile, toolchain, arguments)
  guard let docker = process.which("docker") else { fail "docker is required to build the canonical musl image" }
  let scratch = fp"{e"TMPDIR" ?? f"{repo_root}/.work/tmp"}"
  scratch.mkdir()
  fail f"musl build scratch path is not a regular directory: {scratch}" when (scratch.is_symlink() ?? false) or ! (scratch.is_dir() ?? false)
  let temp = fs.tempdir_in(scratch)?
  defer { temp.close() }
  let layout = fp"{temp.host_path()?}/layout"
  var argv = [
    "buildx",
    "build",
    "--platform",
    platform,
    "--output",
    f"type=oci,dest={layout},tar=false",
    "-f",
    f"{dockerfile_path}",
  ]
  for name in [
    "BASE_IMAGE",
    "MUSL_VERSION",
    "MUSL_SHA256",
    "LLVM_VERSION",
    "LLVM_RELEASE_SHA",
    "LLVM_X86_64_SHA256",
    "LLVM_AARCH64_SHA256",
    "MOLD_VERSION",
    "MOLD_RELEASE_SHA",
    "MOLD_X86_64_SHA256",
    "MOLD_AARCH64_SHA256",
    "RUSTUP_VERSION",
    "RUSTUP_X86_64_SHA256",
    "RUSTUP_AARCH64_SHA256",
  ] {
    let value = arguments.get(name)?
    argv = [@argv, "--build-arg", f"{name}={value}"]
  }

  argv = [@argv, f"{image}"]
  let attempt = try run.capture --text --timeout=3600s $docker @argv
  guard let result = attempt else { |problem|
    fail "docker build timed out after 60 minutes" when problem is Timeout
    fail f"cannot run docker build: {problem.message}"
  }
  if ! result.status.ok {
    let detail = if result.stderr.trim() != "" {
      result.stderr.trim()
    } else if result.stdout.trim() != "" {
      result.stdout.trim()
    } else {
      f"docker exited {result.status.shell_code()?}"
    }
    fail f"docker build failed: {detail}"
  }

  let index = layout / "index.json"
  fail f"build did not write an OCI index at {index}" when (index.is_symlink() ?? false) or ! (index.is_file() ?? false)
  guard let contents = index.read_text() else { |problem| fail f"cannot read OCI index at {index}: {problem.message}" }
  let digest = layout_digest(contents, platform, index)?
  fail f"output path is a symlink: {output}" when output.is_symlink() ?? false
  output.remove()
  output.parent().mkdir()
  layout.rename(to: output)
  print f"{output}: {digest}"
  Ok(0)
}
