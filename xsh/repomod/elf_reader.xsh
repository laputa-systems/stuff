##! Read the ELF64 little-endian facts that musl linkage policy depends on.

const pt_load = 1
const pt_dynamic = 2
const pt_interp = 3
const dt_needed = 1
const dt_strtab = 5
const dt_strsz = 10
const dt_soname = 14
const dt_rpath = 15
const dt_runpath = 29
const dt_flags_1 = 1879048187
const df_1_pie = 134217728

## The ELF machines the fleet's Linux targets use, by e_machine code.
export pure machine_name(code: Int) -> Str? {
  if code == 62 { "x86_64" } else if code == 183 { "aarch64" } else { null }
}

## kind is "executable", "pie", "shared" or "other"; runpaths holds DT_RPATH and DT_RUNPATH entries.
export type Elf = {
  machine: Str,
  kind: Str,
  interpreter: Str?,
  needed: List[Str],
  soname: Str?,
  runpaths: List[Str],
  glibc: Bool,
}

type Segment = {kind: Int, offset: Int, address: Int, size: Int}

pure u(data: Bytes, offset: Int, width: Int) -> Result[Int, Error] {
  fail "ELF field is outside the file" when offset < 0 or offset + width > data.len()
  bytes.unpack_le(data, width, offset: offset as UInt)
}

pure c_string(table: Bytes, index: Int) -> Result[Str, Error] {
  fail "ELF string index is outside its table" when index < 0 or index >= table.len()
  let rest = table[index..]
  let end = rest.find(b"\0") ?? rest.len()
  rest[..end].utf8()
}

pure file_offset(segments: List[Segment], address: Int) -> Result[Int, Error] {
  for segment in segments {
    if segment.kind == pt_load and segment.address <= address and address < segment.address + segment.size {
      return Ok(segment.offset + address - segment.address)
    }
  }

  fail "ELF dynamic string table is outside every loadable segment"
}

pure named(entries: List[List[Int]], strings: Bytes, tag: Int) -> Result[List[Str], Error] {
  Ok([c_string(strings, entry[1])? for entry in entries if entry[0] == tag])
}

## Parse an ELF image; null means the data is not ELF at all.
export pure parse(data: Bytes) -> Result[Elf?, Error] {
  return Ok(null) unless data.len() >= 4 and data[..4] == b"\x7fELF"
  fail "ELF header is truncated" when data.len() < 64
  fail "not a little-endian ELF64 file" unless data.byte_at(4) == 2 and data.byte_at(5) == 1
  let code = u(data, 18, 2)?
  guard let machine = machine_name(code) else { fail f"unsupported ELF machine {code}" }
  let elf_type = u(data, 16, 2)?
  let table = u(data, 32, 8)?
  let entry_size = u(data, 54, 2)?
  let count = u(data, 56, 2)?
  fail "ELF program header entries are too small" when count > 0 and entry_size < 56
  let segments: List[Segment] = collect {
    for index in range(count) {
      let base = table + index * entry_size
      yield {
        kind: u(data, base, 4)?,
        offset: u(data, base + 8, 8)?,
        address: u(data, base + 16, 8)?,
        size: u(data, base + 32, 8)?,
      }
    }
  }

  var interpreter = null
  var dynamic: Segment? = null
  for segment in segments {
    fail "ELF segment is outside the file" when segment.offset + segment.size > data.len()
    if segment.kind == pt_interp {
      fail "multiple ELF interpreters" when interpreter != null
      interpreter = c_string(data[segment.offset..segment.offset + segment.size], 0)?
    } else if segment.kind == pt_dynamic {
      fail "multiple ELF dynamic segments" when dynamic != null
      dynamic = segment
    }
  }

  let entries: List[List[Int]] = collect {
    if let segment = dynamic {
      fail "invalid ELF dynamic segment" when segment.size % 16 != 0
      var terminated = false
      for index in range(segment.size / 16) {
        let tag = u(data, segment.offset + index * 16, 8)?
        if tag == 0 {
          terminated = true
          break
        }

        yield [tag, u(data, segment.offset + index * 16 + 8, 8)?]
      }

      fail "ELF dynamic segment has no DT_NULL" unless terminated
    }
  }

  var strings = b""
  let strtab = [entry[1] for entry in entries if entry[0] == dt_strtab]
  if ! strtab.is_empty() {
    let start = file_offset(segments, strtab[0])?
    let size = [entry[1] for entry in entries if entry[0] == dt_strsz]
    fail "ELF dynamic string table has no size" when size.is_empty()
    fail "ELF dynamic string table is outside the file" when start + size[0] > data.len()
    strings = data[start..start + size[0]]
  }

  let sonames = named(entries, strings, dt_soname)?
  let pie = [entry for entry in entries if entry[0] == dt_flags_1 and entry[1] / df_1_pie % 2 == 1]
  let kind = if elf_type == 2 {
    "executable"
  } else if elf_type == 3 and sonames.is_empty() and ! pie.is_empty() {
    "pie"
  } else if elf_type == 3 {
    "shared"
  } else {
    "other"
  }
  let runpaths: List[Str] = collect {
    for value in [@named(entries, strings, dt_rpath)?, @named(entries, strings, dt_runpath)?] {
      yield @value.split(":")
    }
  }

  Ok({
    machine,
    kind,
    interpreter,
    needed: named(entries, strings, dt_needed)?,
    soname: if sonames.is_empty() { null } else { sonames[0] },
    runpaths,
    glibc: strings.find(b"GLIBC_") != null,
  })
}

## The bytes of one named section of an ELF64 little-endian image; null when it has none.
export pure section(data: Bytes, name: Str) -> Result[Bytes?, Error] {
  fail "not a little-endian ELF64 file" unless data.len() >= 64 and data[..6] == b"\x7fELF\x02\x01"
  let table = u(data, 40, 8)?
  let entry_size = u(data, 58, 2)?
  let count = u(data, 60, 2)?
  return Ok(null) when table == 0 or count == 0
  fail "ELF section header entries are too small" when entry_size < 64
  let names = table + u(data, 62, 2)? * entry_size
  let start = u(data, names + 24, 8)?
  let end = start + u(data, names + 32, 8)?
  fail "ELF section name table is outside the file" when end > data.len()
  let strings = data[start..end]
  for index in range(count) {
    let base = table + index * entry_size
    continue unless c_string(strings, u(data, base, 4)?)? == name
    let offset = u(data, base + 24, 8)?
    let size = u(data, base + 32, 8)?
    fail f"ELF section {name} is outside the file" when offset + size > data.len()
    return Ok(data[offset..offset + size])
  }

  Ok(null)
}

## Read and parse one file; null means it is not ELF.
export proc read(file: Path) [fs, error] -> Result[Elf?, Error] {
  return Ok(null) unless file.read_prefix(4)? == b"\x7fELF"
  parse(file.read_bytes()?)
}
