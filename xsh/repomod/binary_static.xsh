##! Plan and check the shared static ELF verifier in prerelease workflows.

use alpine_repository as alpine
use binary_notes
use casefold
use finding
use fleet.intent
use musl
use release_contract
use workflows

const id = "binary-release-static"
const smoke_name = "Verify Linux ELF artifacts are fully static"
const script_body = r"""
  import argparse
  import hashlib
  import os
  import re
  import struct
  import sys
  from pathlib import Path, PurePosixPath

  MACHINES = {62: "x86_64", 183: "aarch64"}
  ELFCLASS64 = 2
  ELFDATA2LSB = 1
  ET_EXEC = 2
  ET_DYN = 3
  PT_LOAD = 1
  PT_DYNAMIC = 2
  PT_INTERP = 3
  PF_X = 1
  DT_NULL = 0
  DT_NEEDED = 1
  DT_STRTAB = 5
  DT_STRSZ = 10
  DT_SONAME = 14
  DT_FLAGS_1 = 0x6ffffffb
  DF_1_PIE = 0x08000000
  SHT_NOBITS = 8
  GCC_COMMENT_PREFIX = b"GCC:"
  TRACE_REQUIRED = ("/usr/lib/libc.a", "crtbegin")
  RUST_SYSROOT_MARKER = "/rustlib/"
  TRACE_FORBIDDEN = (
      ".rustup/",
      "/self-contained/",
      "-linux-gnu/",
      "libc.so",
  )


  class NotElfError(ValueError):
      pass


  def fail(message):
      print(f"verify-static-elf: {message}", file=sys.stderr)
      return 1


  def read_elf(data):
      if data[:4] != b"\x7fELF":
          return None
      if len(data) < 64:
          raise ValueError("ELF header is truncated")
      if data[4] != ELFCLASS64 or data[5] != ELFDATA2LSB:
          raise ValueError("not a little-endian ELF64 file")
      machine = struct.unpack_from("<H", data, 18)[0]
      if machine not in MACHINES:
          raise ValueError(f"unsupported ELF machine {machine}")
      program_offset = struct.unpack_from("<Q", data, 32)[0]
      entry_size = struct.unpack_from("<H", data, 54)[0]
      entries = struct.unpack_from("<H", data, 56)[0]
      headers = []
      if entries:
          if entry_size < 56:
              raise ValueError("program header table is truncated")
          for index in range(entries):
              offset = program_offset + index * entry_size
              if offset + 56 > len(data):
                  raise ValueError("program header table is truncated")
              kind, flags = struct.unpack_from("<II", data, offset)
              file_offset, virtual_address = struct.unpack_from("<QQ", data, offset + 8)
              file_size = struct.unpack_from("<Q", data, offset + 32)[0]
              headers.append((kind, flags, file_offset, virtual_address, file_size))
      return machine, headers


  def dynamic_entries(data, offset, size, strict=False):
      end = min(len(data), offset + size)
      entries = []
      while offset + 16 <= end:
          tag, value = struct.unpack_from("<qQ", data, offset)
          if tag == DT_NULL:
              return entries
          entries.append((tag, value))
          offset += 16
      if strict:
          raise ValueError("ELF dynamic segment has no DT_NULL")
      return entries


  def virtual_to_file_offset(headers, address):
      for kind, _flags, file_offset, virtual_address, file_size in headers:
          if kind == PT_LOAD and virtual_address <= address < virtual_address + file_size:
              return file_offset + address - virtual_address
      raise ValueError("dynamic string table is outside every loadable segment")


  def dynamic_strings(data, headers, entries):
      values = dict(reversed(entries))
      if DT_STRTAB not in values:
          return [], [], b""
      start = virtual_to_file_offset(headers, values[DT_STRTAB])
      table = data[start : start + values.get(DT_STRSZ, 0)]

      def name(index):
          if index >= len(table):
              raise ValueError("dynamic string index is outside the string table")
          return table[index:].split(b"\0", 1)[0].decode("utf-8", errors="replace")

      needed = [name(value) for tag, value in entries if tag == DT_NEEDED]
      sonames = [name(value) for tag, value in entries if tag == DT_SONAME]
      return needed, sonames, table


  def forbidden_library(name):
      if name.startswith("libgcc_s"):
          return "libgcc_s"
      if name == "libc.so.6" or name.startswith("ld-linux"):
          return "glibc"
      return None


  def gcc_comments(data):
      section_offset = struct.unpack_from("<Q", data, 40)[0]
      entry_size = struct.unpack_from("<H", data, 58)[0]
      count = struct.unpack_from("<H", data, 60)[0]
      names_index = struct.unpack_from("<H", data, 62)[0]
      if not section_offset or not count:
          return []
      if entry_size < 64 or section_offset + count * entry_size > len(data):
          raise ValueError("section header table is truncated")
      sections = [
          struct.unpack_from("<IIQQQQ", data, section_offset + index * entry_size)
          for index in range(count)
      ]
      if names_index >= count:
          raise ValueError("section name table index is out of range")
      names_offset, names_size = sections[names_index][4], sections[names_index][5]
      names = data[names_offset : names_offset + names_size]
      found = []
      for name_index, kind, _flags, _address, offset, size in sections:
          if kind == SHT_NOBITS or names[name_index:].split(b"\0", 1)[0] != b".comment":
              continue
          for entry in data[offset : offset + size].split(b"\0"):
              if entry.startswith(GCC_COMMENT_PREFIX):
                  found.append(entry.decode("utf-8", errors="replace"))
      return found


  def check_executable(data, headers, dynamic, sonames):
      elf_type = struct.unpack_from("<H", data, 16)[0]
      pie = elf_type == ET_DYN and not sonames and any(
          tag == DT_FLAGS_1 and value & DF_1_PIE for tag, value in dynamic
      )
      if elf_type != ET_EXEC and not pie:
          raise ValueError("not an ELF executable (expected ET_EXEC or PIE)")
      entry = struct.unpack_from("<Q", data, 24)[0]
      if not entry or not any(
          kind == PT_LOAD and flags & PF_X and address <= entry < address + size
          and offset + size <= len(data)
          for kind, flags, offset, address, size in headers
      ):
          raise ValueError("ELF entry point is outside every file-backed executable segment")


  def check_elf(path, machine_name=None, checksum=None):
      data = path.read_bytes()
      if checksum is not None and hashlib.sha256(data).hexdigest() != checksum:
          raise ValueError("SHA-256 mismatch")
      parsed = read_elf(data)
      if parsed is None:
          raise NotElfError("not an ELF file")
      machine, headers = parsed
      strict = machine_name is not None
      dynamic = None
      for kind, _flags, offset, _address, size in headers:
          if kind == PT_DYNAMIC:
              if strict:
                  if dynamic is not None:
                      raise ValueError("multiple ELF dynamic segments")
                  if offset + size > len(data) or size % 16:
                      raise ValueError("invalid ELF dynamic segment")
              dynamic = dynamic_entries(data, offset, size, strict)
      dynamic = dynamic or []
      if strict and any(tag == DT_NEEDED for tag, _value in dynamic):
          raise ValueError("declares a dynamic library dependency (DT_NEEDED)")
      needed, sonames, table = dynamic_strings(data, headers, dynamic)
      for name in needed:
          reason = forbidden_library(name)
          if reason is not None:
              raise ValueError(f"has a {reason} runtime dependency: DT_NEEDED {name}")
      for name in sonames:
          if name.startswith("libgcc_s"):
              raise ValueError(f"bundles a libgcc_s library: SONAME {name}")
      for entry in table.split(b"\0"):
          if entry.startswith(b"GLIBC_"):
              raise ValueError(f"requires glibc symbol version {entry.decode()}")
      if any(kind == PT_INTERP for kind, _flags, _offset, _address, _size in headers):
          raise ValueError("has a dynamic ELF interpreter")
      if needed:
          raise ValueError("has a dynamic library dependency")
      if machine_name is not None:
          if MACHINES[machine] != machine_name:
              raise ValueError(f"expected {machine_name}, found {MACHINES[machine]}")
          check_executable(data, headers, dynamic, sonames)
      comments = gcc_comments(data)
      if comments:
          raise ValueError("links GCC-built objects: .comment contains " + "; ".join(comments))
      return machine


  def inside_link_directory(line):
      path = PurePosixPath(line.strip())
      return not path.is_absolute() and ".." not in path.parts


  def trace_failure(trace):
      try:
          source = trace.read_text(encoding="utf-8", errors="replace")
      except OSError as error:
          return f"cannot read linker trace {trace}: {error}"
      for marker in TRACE_FORBIDDEN:
          if marker in source:
              return f"linker trace contains a non-builder path: {marker}"
      for line in source.splitlines():
          if RUST_SYSROOT_MARKER in line and not inside_link_directory(line):
              return f"linker trace contains a non-builder path: {RUST_SYSROOT_MARKER}"
      for marker in TRACE_REQUIRED:
          if marker not in source:
              return f"linker trace does not name {marker}"
      return None


  def main():
      parser = argparse.ArgumentParser(prog="verify-static-elf", allow_abbrev=False)
      parser.add_argument("--trace", type=Path)
      parser.add_argument("--machine", choices=MACHINES.values(), help="expected machine of one packaged executable")
      parser.add_argument("--sha256", help="expected SHA-256 of that packaged executable")
      parser.add_argument("artifacts", nargs="+", type=Path)
      args = parser.parse_args()
      if (args.machine is None) != (args.sha256 is None):
          parser.error("--machine and --sha256 must be supplied together")
      if args.sha256 is not None:
          if re.fullmatch("[0-9a-fA-F]{64}", args.sha256) is None:
              parser.error("--sha256 expected 64 hexadecimal digits")
          args.sha256 = args.sha256.lower()
          if len(args.artifacts) != 1 or not args.artifacts[0].is_file():
              return fail("--machine and --sha256 require one explicit regular file")
      explicit = []
      scanned = []
      for artifact in args.artifacts:
          if artifact.is_symlink():
              return fail(f"symlink is not followed: {artifact}")
          if not artifact.exists():
              return fail(f"artifact does not exist: {artifact}")
          if artifact.is_dir():
              for directory, names, filenames in os.walk(artifact, followlinks=False):
                  current = Path(directory)
                  names[:] = [name for name in names if not (current / name).is_symlink()]
                  for name in filenames:
                      path = current / name
                      if path.is_file() and not path.is_symlink():
                          scanned.append(path)
          else:
              explicit.append(artifact)
      machines = set()
      verified = 0
      for path in explicit:
          try:
              machines.add(check_elf(path, args.machine, args.sha256))
              verified += 1
          except (OSError, ValueError, struct.error) as error:
              return fail(f"{path}: {error}")
      for path in scanned:
          try:
              machine = check_elf(path)
          except NotElfError:
              continue
          except (OSError, ValueError, struct.error) as error:
              return fail(f"{path}: {error}")
          machines.add(machine)
          verified += 1
      if any(artifact.is_dir() for artifact in args.artifacts):
          missing = sorted(set(MACHINES.values()) - set(MACHINES[machine] for machine in machines))
          if missing:
              return fail("expected at least one artifact for " + ", ".join(missing))
      if not machines:
          return fail("no static ELF artifacts found")
      if args.trace is not None:
          error = trace_failure(args.trace)
          if error is not None:
              return fail(error)
      if args.machine is None:
          print(f"verified {verified} ELF artifacts")
      else:
          print(f"verified static ELF and SHA-256 for {args.machine}")
      return 0


  if __name__ == "__main__":
      raise SystemExit(main())
  """

const smoke = rx"(?u)^([ ]*)-\s+name:\s*Verify Linux ELF artifacts are fully static\s*$"
const download = rx"(?u)^([ ]*)-\s+uses:\s*actions/download-artifact@"
const prerelease = rx"(?u)(?im)\bgh\s+release\s+create\b[\s\S]*?(?:^|\s)--prerelease\b"
const action = rx"(?u)(?i)\bsoftprops/action-gh-release\b"
const action_pre = rx"(?u)(?im)^\s*prerelease\s*:\s*true\b"
const trace_writer = rx"""(?u)(?:>|\btee\b)\s*["']?\$\{?RUNNER_TEMP\}?/linker-trace\b"""
const legacy_regular = "26a76e6c8ab1121cc64d190b91ac6f6e481e828aa954ad5c0e18dabb178ae46b"
const legacy_image = "07ebfbd9c8080590c8683a851a7236bef8c08bf21940d10db996a0747144c726"

type Edit = {start: Int, end: Int, block: List[Str]}

type Slice = {start: Int, end: Int}

type Source = {file: Str, text: Str}

type Read = {files: List[Source], problems: List[finding.Finding]}

pure spaces(count: Int) -> Str { [" " for _ in range(count)].join("") }

## Render the exact shared verifier step at a given indentation.
export pure render_step(indentation: Int, image_mode: Bool) -> List[Str] {
  let prefix = spaces(indentation)
  let code = prefix + "    "
  let trace = if image_mode { " --trace \"$RUNNER_TEMP/linker-trace\"" } else { "" }
  let invocation = code + "python3 -" + trace + " dist <<'PY'"
  let lines = binary_notes.normalized(script_body)
  [
    prefix + "- name: " + smoke_name,
    prefix + "  run: |",
    code + "set -euo pipefail",
    invocation,
    @[if line == "" { "" } else { code + line } for line in lines],
    code + "PY",
  ]
}

pure line_indent(value: Str) -> Int { value.count_chars() - rx"^ *".replace(value, with: "").count_chars() }

pure step_end(lines: List[Str], start: Int, end: Int, indentation: Int) -> Int {
  for index in range(start + 1, end) {
    let row = lines[index]
    if row.trim() != "" and line_indent(row) == indentation and row[indentation..].starts_with("-") { return index }
  }

  end
}

pure has_prerelease(source: Str) -> Bool {
  prerelease.matches(source) or (action.matches(source) and action_pre.matches(source))
}

pure publish_jobs(lines: List[Str]) -> List[binary_notes.Job] {
  [job for job in binary_notes.jobs(lines) if has_prerelease(lines[job.start..job.end].join("\n"))]
}

pure rstrip(value: Str) -> Str { rx"(?u)\s+$".replace(value, with: "") }

pure dedent(lines: List[Str]) -> Str {
  var prefix = null
  for line in lines {
    continue when line.trim() == ""
    let indent = rx"^[ \t]*".find(line)[0].text
    if let old = prefix {
      var count = 0
      while count < old.count_chars() and count < indent.count_chars() and old[count..count + 1] == indent[count..count + 1] {
        count += 1
      }

      prefix = old[..count]
    } else {
      prefix = indent
    }
  }

  let length = (prefix ?? "").count_chars()
  [if line.trim() == "" { "" } else { line[length..] } for line in lines].join("\n")
}

pure smoke_valid(lines: List[Str], image_mode: Bool) -> Bool {
  let source = lines.join("\n")
  let download_hit = rx"(?um)^ *-\s+uses:\s*actions/download-artifact@".find(source)
  let smoke_hit = rx"(?um)^ *-\s+name:\s*Verify Linux ELF artifacts are fully static\s*$".find(source)
  return false when download_hit.is_empty() or smoke_hit.is_empty()
  let publisher_a = prerelease.find(source)
  let publisher_b = action.find(source)
  return false when publisher_a.is_empty() and publisher_b.is_empty()
  let publication = if publisher_a.is_empty() {
    publisher_b[0].start
  } else if publisher_b.is_empty() {
    publisher_a[0].start
  } else if publisher_a[0].start < publisher_b[0].start {
    publisher_a[0].start
  } else {
    publisher_b[0].start
  }
  let location = smoke_hit[0].start
  return false unless download_hit[0].start < location and location < publication
  let start = source.byte_slice(0, length: location).split("\n").len() - 1
  let indent = line_indent(lines[start])
  let end = step_end(lines, start, lines.len(), indent)
  let block = lines[start..end]
  if rstrip(block.join("\n")) == rstrip(render_step(indent, image_mode).join("\n")) { return true }
  let old = hash.sha256(bytes.from_text(rstrip(dedent(block)))).hex()
  old == (if image_mode { legacy_image } else { legacy_regular })
}

# The verifier step's rows, or null when the job has none.
pure smoke_rows(lines: List[Str]) -> Slice? {
  for index in range(lines.len()) {
    if smoke.matches(lines[index]) {
      return Slice(start: index, end: step_end(lines, index, lines.len(), line_indent(lines[index])))
    }
  }

  null
}

pure trace_rows(lines: List[Str]) -> List[Int] {
  let step = smoke_rows(lines) ?? Slice(start: 0, end: 0)
  [index for index in range(lines.len()) if trace_writer.matches(lines[index]) and (index < step.start or index >= step.end)]
}

# Why a repair would break this publishing job, or null when it is safe.
pure blocker(lines: List[Str], image_mode: Bool) -> Str? {
  if let step = smoke_rows(lines) {
    let shared = "verify-static-elf:" in lines[step.start..step.end].join("\n")
    return "its own verifier step may check more; merge the two by hand" unless shared
  }

  return null unless image_mode and trace_rows(lines).is_empty()
  "the job must first write the image build's linker trace to $RUNNER_TEMP/linker-trace"
}

pure ready(lines: List[Str], image_mode: Bool) -> Bool {
  return false unless smoke_valid(lines, image_mode)
  return true unless image_mode
  let step = smoke_rows(lines) ?? Slice(start: 0, end: 0)
  ! [row for row in trace_rows(lines) if row < step.start].is_empty()
}

pure edit_key(edit: Edit) -> Str {
  let start = f"0000000000{edit.start}"
  let end = f"0000000000{edit.end}"
  start[start.count_chars() - 10..] + end[end.count_chars() - 10..] + edit.block.join("\0")
}

pure apply_edits(lines: List[Str], edits: List[Edit]) -> Str {
  var current = lines
  let sorted = edits |> sort-by(edit_key) |> collect()
  for index in range(sorted.len()) {
    let edit = sorted[sorted.len() - index - 1]
    var before = current[..edit.start]
    var after = current[edit.end..]
    while ! before.is_empty() and before[-1].trim() == "" { before = before[..before.len() - 1] }
    while ! after.is_empty() and after[0].trim() == "" { after = after[1..] }
    current = [@before, "", @edit.block, "", @after]
  }

  current.join("\n") + "\n"
}

## Generate a source-preserving repair when each publishing job downloads artifacts.
export pure insert(source: Str, image_mode: Bool) -> Str? {
  let lines = binary_notes.normalized(source)
  let clean = binary_notes.uncommented(lines)
  let jobs = publish_jobs(clean)
  return null when jobs.is_empty()
  let edits: List[Edit] = collect {
    for job in jobs {
      let part = clean[job.start..job.end]
      continue when ready(part, image_mode)
      return null when blocker(part, image_mode) != null
      var download_line = -1
      var indentation = 0
      for index in range(job.start, job.end) {
        let found = download.captures(clean[index])
        if ! found.is_empty() {
          download_line = index
          indentation = found[1].count_chars()
          break
        }
      }

      return null when download_line < 0
      var after = step_end(lines, download_line, job.end, indentation)
      if image_mode {
        for row in trace_rows(part) {
          let end = step_end(lines, job.start + row, job.end, indentation)
          if end > after { after = end }
        }
      }

      for index in range(job.start, job.end) {
        if smoke.matches(clean[index]) {
          yield {start: index, end: step_end(lines, index, job.end, indentation), block: []}
        }
      }

      yield {start: after, end: after, block: render_step(indentation, image_mode)}
    }
  }
  apply_edits(lines, edits)
}

proc uses_image(root: Path) -> Result[Bool, Error] {
  let catalog = fp"{e"REPOMOD_CATALOG" ?? "fleet/catalog.toml"}"
  let lock_file = catalog.parent() / "policy" / "musl-toolchain.toml"
  return Ok(false) when lock_file.is_symlink() ?? false
  guard let raw = lock_file.read_text() else { return Ok(false) }
  guard let decoded = codec.decode("toml", raw) else { return Ok(false) }
  guard let lock = decoded.require(intent.Object) else { return Ok(false) }
  return Ok(false) when musl.validate_lock(lock) is Err(_)
  guard let image = intent.field(lock, "image").require(intent.Object) else { return Ok(false) }
  let reference = intent.field(image, "reference").require(Str) ?? ""
  let digest = intent.field(image, "digest").require(Str) ?? ""
  let dockerfile = root / "Dockerfile"
  return Ok(false) when dockerfile.kind()? != "file"
  guard let text = dockerfile.read_text() else { return Ok(false) }
  let lines = alpine.logical_lines(text)
  let args = alpine.arg_values(lines)
  for line in lines {
    guard let instruction = alpine.from_instruction(line.text, args) else { continue }
    let pair = instruction.image.split("@")
    continue unless pair.len() == 2 and pair[1] == digest
    var name = pair[0]
    let last = name.split("/")[-1]
    if let colon = last.find(":") {
      let characters = last.byte_slice(0, length: colon).count_chars()
      name = name[..name.count_chars() - last.count_chars() + characters]
    }

    return Ok(true) when casefold.fold(name) == casefold.fold(reference)
  }

  Ok(false)
}

proc read_sources(root: Path, repository: Str) -> Result[Read, Error] {
  let listing = workflows.files(root, repository, id, false)?
  var files: List[Source] = []
  var problems = listing.problems
  for file in listing.paths {
    let contents = (root / file).read_text()
    if let Ok(source) = contents {
      files += [{file, text: source}]
    } else if let Err(problem) = contents {
      problems += [finding.finding(repository, id, file, f"cannot read workflow: {problem.message}", "operational")]
    }
  }

  Ok({files, problems})
}

## Check all public non-macOS binary prereleases for the verifier.
export proc check(
  root: Path,
  repository: Str,
  tags: List[Str],
  private: Bool,
) [fs, env, error] -> Result[List[finding.Finding], Error] {
  return Ok([]) when private or "macos" in tags
  let mode = uses_image(root)?
  let sources = read_sources(root, repository)?
  var findings = sources.problems
  for item in sources.files {
    let clean = binary_notes.uncommented(binary_notes.normalized(item.text))
    continue unless release_contract.release_kind(root, clean.join("\n"))? == "binary"
    let jobs = publish_jobs(clean)
    if ! jobs.is_empty() and [job for job in jobs if ! ready(clean[job.start..job.end], mode)].is_empty() {
      continue
    }

    let reasons: List[Str] = collect {
      for job in jobs {
        let part = clean[job.start..job.end]
        continue when ready(part, mode)
        if let reason = blocker(part, mode) { yield reason }
      }
    }
    let fixable = reasons.is_empty() and ! jobs.is_empty() and [job for job in jobs if [line for line in clean[job.start..job.end] if download.matches(
      line,
    )].is_empty()].is_empty()
    let message = "binary prerelease must run the shared static ELF verifier on downloaded Linux artifacts before publication"
    let detail = if reasons.is_empty() { message } else { message + ": " + reasons[0] }
    findings += [finding.finding(repository, id, item.file, detail, fixable:)]
  }

  Ok(findings)
}

## Plan workflow repairs without modifying the checkout.
export proc plan(root: Path) [fs, env, error] -> Result[Map[Str, Str], Error] {
  let mode = uses_image(root)?
  let sources = read_sources(root, "")?
  var edits: Map[Str, Str] = {}
  for item in sources.files {
    let clean = binary_notes.uncommented(binary_notes.normalized(item.text)).join("\n")
    continue unless release_contract.release_kind(root, clean)? == "binary"
    if let changed = insert(item.text, mode) { if changed != item.text { edits = edits.set(item.file, changed) } }
  }

  Ok(edits)
}
