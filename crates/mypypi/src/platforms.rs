#![forbid(unsafe_code)]

use crate::error::{Error, Kind, Result, Stage};
use crate::models::Target;
use rustc_hash::{FxHashMap, FxHashSet};
use std::str::FromStr;
use std::sync::OnceLock;
use stuff_catalog::platform::{Host, MACOS_DEPLOYMENT_TARGET};

/// `MACOSX_DEPLOYMENT_TARGET` text for macOS targets.
pub fn macos_deployment_target_text() -> String {
    format!("{}.{}", MACOS_DEPLOYMENT_TARGET.0, MACOS_DEPLOYMENT_TARGET.1)
}
pub const MUSLLINUX_POLICY: &str = "musllinux_1_2";

/// The target platform name that selects wheels for a floor host.
pub fn floor_platform(host: Host) -> &'static str {
    match host {
        Host::LinuxX86_64Musl => "linux-musl-x86_64",
        Host::LinuxAarch64Musl => "linux-musl-aarch64",
        Host::DarwinAarch64 => "macos-arm64",
    }
}

/// Targets a published manifest may still record from before the fleet platform floor. They are
/// carried forward and skipped when planning; no command builds, validates or repairs for them.
pub const RETIRED_TARGETS: &[&str] = &["macos-x86_64", "linux-x86_64", "linux-aarch64"];

/// Every platform name mypypi builds, validates and repairs for: the fleet platform floor.
pub fn floor_platforms() -> Vec<&'static str> {
    Host::FLOOR.into_iter().map(floor_platform).collect()
}

fn host_of(platform: &str) -> Option<Host> {
    Host::FLOOR.into_iter().find(|host| floor_platform(*host) == platform)
}

/// Whether `platform` is in the fleet platform floor.
pub fn is_floor_platform(platform: &str) -> bool {
    host_of(platform).is_some()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Family {
    Musllinux,
    Macos,
}

fn family_of(platform: &str) -> Result<Family> {
    match host_of(platform) {
        Some(Host::LinuxX86_64Musl | Host::LinuxAarch64Musl) => Ok(Family::Musllinux),
        Some(Host::DarwinAarch64) => Ok(Family::Macos),
        None => Err(Error::new(
            Kind::Incompatible,
            format!(
                "unsupported build target {platform}: outside the fleet platform floor ({})",
                floor_platforms().join(", ")
            ),
            Stage::Build,
        )),
    }
}

fn arch_of(platform: &str) -> &str {
    match host_of(platform) {
        Some(Host::LinuxX86_64Musl) => "x86_64",
        Some(Host::LinuxAarch64Musl) => "aarch64",
        Some(Host::DarwinAarch64) => "arm64",
        None => "unknown",
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LinuxLibc {
    Glibc,
    Musl,
}

/// The floor platform a host runs, or `None` for a host outside the floor (glibc Linux, Intel macOS).
fn platform_name(os: &str, arch: &str, libc: LinuxLibc) -> Option<String> {
    let host = match (os, arch, libc) {
        ("macos", "aarch64", _) => Host::DarwinAarch64,
        ("linux", "x86_64", LinuxLibc::Musl) => Host::LinuxX86_64Musl,
        ("linux", "aarch64", LinuxLibc::Musl) => Host::LinuxAarch64Musl,
        _ => return None,
    };
    Some(floor_platform(host).to_string())
}

/// The file range of an ELF executable's program interpreter, from its header and program headers.
fn elf_interpreter_range(content: &[u8]) -> Option<std::ops::Range<usize>> {
    if content.len() < 64 || !content.starts_with(b"\x7fELF") || content[4] != 2 {
        return None;
    }
    let little = match content[5] {
        1 => true,
        2 => false,
        _ => return None,
    };
    let rd16 = |at: usize| -> Option<usize> {
        let b: [u8; 2] = content.get(at..at.checked_add(2)?)?.try_into().ok()?;
        Some(usize::from(if little { u16::from_le_bytes(b) } else { u16::from_be_bytes(b) }))
    };
    let rd32 = |at: usize| -> Option<usize> {
        let b: [u8; 4] = content.get(at..at.checked_add(4)?)?.try_into().ok()?;
        usize::try_from(if little { u32::from_le_bytes(b) } else { u32::from_be_bytes(b) }).ok()
    };
    let rd64 = |at: usize| -> Option<usize> {
        let b: [u8; 8] = content.get(at..at.checked_add(8)?)?.try_into().ok()?;
        usize::try_from(if little { u64::from_le_bytes(b) } else { u64::from_be_bytes(b) }).ok()
    };
    let table = rd64(32)?;
    let entry_size = rd16(54)?;
    let count = rd16(56)?;
    if entry_size < 56 {
        return None;
    }
    for index in 0..count {
        let entry = table.checked_add(index.checked_mul(entry_size)?)?;
        if rd32(entry)? == 3 {
            let offset = rd64(entry.checked_add(8)?)?;
            let size = rd64(entry.checked_add(32)?)?;
            return Some(offset..offset.checked_add(size)?);
        }
    }
    None
}

fn elf_interpreter(content: &[u8]) -> Option<&[u8]> {
    let bytes = content.get(elf_interpreter_range(content)?)?;
    Some(bytes.split(|b| *b == 0).next().unwrap_or(bytes))
}

fn libc_of_interpreter(interpreter: &[u8]) -> LinuxLibc {
    let name = interpreter.rsplit(|b| *b == b'/').next().unwrap_or(interpreter);
    if name.starts_with(b"ld-musl-") { LinuxLibc::Musl } else { LinuxLibc::Glibc }
}

fn libc_of_executable(content: &[u8]) -> Option<LinuxLibc> {
    Some(libc_of_interpreter(elf_interpreter(content)?))
}

/// The libc of an ELF file whose first 64 KiB are `head`. The program headers sit in that head, but
/// the interpreter string itself can follow them by a whole page: a 64 KiB-aligned aarch64 link puts
/// it at offset 0x10000, so the string is read from the file when the head does not hold it.
fn libc_of_elf_file(file: &std::fs::File, head: &[u8]) -> Option<LinuxLibc> {
    use std::os::unix::fs::FileExt as _;
    const MAX_INTERPRETER: usize = 4096;
    let range = elf_interpreter_range(head)?;
    if let Some(libc) = libc_of_executable(head) {
        return Some(libc);
    }
    let (Ok(offset), true) = (u64::try_from(range.start), range.len() <= MAX_INTERPRETER) else {
        return None;
    };
    let mut bytes = vec![0; range.len()];
    file.read_exact_at(&mut bytes, offset).ok()?;
    Some(libc_of_interpreter(bytes.split(|b| *b == 0).next().unwrap_or(&bytes)))
}

const MAX_SHEBANG_HOPS: usize = 4;

fn shebang_interpreter(content: &[u8]) -> Option<String> {
    let line = content.strip_prefix(b"#!")?;
    let line = line.split(|b| *b == b'\n').next().unwrap_or(line);
    let line = std::str::from_utf8(line).ok()?;
    let mut words = line.split_whitespace();
    let program = words.next()?;
    if program.rsplit('/').next() == Some("env") {
        return words.find(|word| !word.starts_with('-') && !word.contains('=')).map(str::to_string);
    }
    Some(program.to_string())
}

fn libc_of_program(program: &str, hops: usize) -> Option<LinuxLibc> {
    use std::io::Read as _;
    let path = path_lookup(program)?;
    let file = std::fs::File::open(path).ok()?;
    let mut head = Vec::new();
    (&file).take(64 * 1024).read_to_end(&mut head).ok()?;
    if let Some(libc) = libc_of_elf_file(&file, &head) {
        return Some(libc);
    }
    if hops == 0 {
        return None;
    }
    libc_of_program(&shebang_interpreter(&head)?, hops - 1)
}

fn host_linux_libc() -> LinuxLibc {
    libc_of_program(&python_binary(), MAX_SHEBANG_HOPS).unwrap_or(LinuxLibc::Glibc)
}

pub fn current_platform() -> Option<String> {
    let libc = if std::env::consts::OS == "linux" { host_linux_libc() } else { LinuxLibc::Glibc };
    platform_name(std::env::consts::OS, std::env::consts::ARCH, libc)
}

fn probed_micro(major: u64, minor: u64) -> Option<u64> {
    static CACHE: OnceLock<Option<(u64, u64, u64)>> = OnceLock::new();
    let cached = CACHE.get_or_init(|| {
        let out = std::process::Command::new(python_binary())
            .args(["-c", "import sys; print(sys.version_info.major, sys.version_info.minor, sys.version_info.micro)"])
            .output();
        match out {
            Ok(o) if o.status.success() => {
                let text = String::from_utf8_lossy(&o.stdout);
                let mut parts = text.split_whitespace().filter_map(|p| p.parse::<u64>().ok());
                match (parts.next(), parts.next(), parts.next()) {
                    (Some(a), Some(b), Some(c)) => Some((a, b, c)),
                    _ => None,
                }
            }
            _ => None,
        }
    });
    match *cached {
        Some((a, b, c)) if a == major && b == minor => Some(c),
        _ => None,
    }
}

pub fn target_python_version(target: &Target) -> pep440_rs::Version {
    let release = target.python_version.release();
    if release.len() < 2 {
        return target.python_version.clone();
    }
    let (major, minor) = (release[0], release[1]);
    if current_platform().as_deref() == Some(target.platform.as_str())
        && let Some(micro) = probed_micro(major, minor)
            && let Ok(v) = pep440_rs::Version::from_str(&format!("{major}.{minor}.{micro}")) {
                return v;
            }
    pep440_rs::Version::new([major, minor, 0])
}

fn mac_binary_formats(arch: &str) -> Vec<String> {
    vec![arch.to_string(), "universal2".to_string()]
}

/// The platform policy a repaired wheel must satisfy on `target`.
pub fn repair_policy(target: &Target) -> String {
    match family_of(target.platform.as_str()) {
        Ok(Family::Musllinux) => MUSLLINUX_POLICY.to_string(),
        Ok(Family::Macos) => format!("macosx_{}", macos_deployment_target_text().replace('.', "_")),
        Err(_) => String::new(),
    }
}

pub fn target_platform_tags(target: &Target) -> Result<Vec<String>> {
    match family_of(target.platform.as_str())? {
        Family::Musllinux => {
            let arch = arch_of(target.platform.as_str());
            Ok((0..=2).rev().map(|minor| format!("musllinux_1_{minor}_{arch}")).collect())
        }
        Family::Macos => {
            let arch = arch_of(target.platform.as_str());
            let (floor_major, _) = MACOS_DEPLOYMENT_TARGET;
            let mut out = Vec::new();
            for major in (11..=floor_major).rev() {
                out.extend(mac_binary_formats(arch)
                    .into_iter()
                    .map(|format| format!("macosx_{major}_0_{format}")));
            }
            for minor in (4..=16).rev() {
                out.push(format!("macosx_10_{minor}_universal2"));
            }
            Ok(out)
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct TagTriple {
    pub interpreter: String,
    pub abi: String,
    pub platform: String,
}

impl TagTriple {
    pub fn as_string(&self) -> String {
        format!("{}-{}-{}", self.interpreter, self.abi, self.platform)
    }
}

pub fn ordered_target_tags(target: &Target) -> Result<Vec<TagTriple>> {
    let release = target.python_version.release();
    if release.len() < 2 {
        return Err(Error::incompatible(
            format!("target Python version has no minor release: {}", target.python_version),
            Stage::Build,
        ));
    }
    let (major, minor) = (release[0], release[1]);
    let platforms = target_platform_tags(target)?;
    let py_xy = format!("cp{major}{minor}");
    let mut out: Vec<TagTriple> = Vec::new();
    let mut push = |interpreter: &str, abi: &str, platform: &str| {
        let t = TagTriple {
            interpreter: interpreter.to_string(),
            abi: abi.to_string(),
            platform: platform.to_string(),
        };
        if !out.contains(&t) {
            out.push(t);
        }
    };
    for plat in &platforms {
        push(&py_xy, &py_xy, plat);
    }
    for plat in &platforms {
        push(&py_xy, "abi3", plat);
    }
    for plat in &platforms {
        push(&py_xy, "none", plat);
    }
    for older in (2..minor).rev() {
        let interpreter = format!("cp{major}{older}");
        for plat in &platforms {
            push(&interpreter, "abi3", plat);
        }
    }
    for version in py_interpreter_range(major, minor) {
        for plat in &platforms {
            push(&version, "none", plat);
        }
    }
    push(&py_xy, "none", "any");
    for version in py_interpreter_range(major, minor) {
        push(&version, "none", "any");
    }
    Ok(out)
}

fn py_interpreter_range(major: u64, minor: u64) -> Vec<String> {
    let mut out = vec![format!("py{major}{minor}"), format!("py{major}")];
    for older in (0..minor).rev() {
        out.push(format!("py{major}{older}"));
    }
    out
}

pub fn ordered_tag_strings(target: &Target) -> Result<Vec<String>> {
    Ok(ordered_target_tags(target)?
        .iter()
        .map(|t| t.as_string())
        .collect())
}

pub fn tag_preference(target: &Target) -> Result<FxHashMap<String, usize>> {
    let mut map = FxHashMap::default();
    for (i, t) in ordered_target_tags(target)?.iter().enumerate() {
        map.entry(t.as_string()).or_insert(i);
    }
    Ok(map)
}

pub fn wheel_tag_triples(filename: &str) -> Result<Vec<TagTriple>> {
    let stem = filename
        .strip_suffix(".whl")
        .ok_or_else(|| Error::configuration("wheel filename must end in .whl"))?;
    let parts: Vec<&str> = stem.split('-').collect();
    let (py, abi, plat) = match parts.len() {
        5 => (parts[2], parts[3], parts[4]),
        6 => (parts[3], parts[4], parts[5]),
        _ => return Err(Error::configuration("invalid wheel filename")),
    };
    let mut out = Vec::new();
    for p in py.split('.') {
        for a in abi.split('.') {
            for pl in plat.split('.') {
                if p.is_empty() || a.is_empty() || pl.is_empty() {
                    return Err(Error::configuration("invalid wheel tag"));
                }
                out.push(TagTriple {
                    interpreter: p.to_string(),
                    abi: a.to_string(),
                    platform: pl.to_string(),
                });
            }
        }
    }
    Ok(out)
}

pub fn wheel_rank(filename: &str, preference: &FxHashMap<String, usize>) -> Option<usize> {
    let triples = wheel_tag_triples(filename).ok()?;
    triples
        .iter()
        .filter_map(|t| preference.get(&t.as_string()).copied())
        .min()
}

#[derive(Debug)]
pub struct NativeFormatError(pub String);

impl std::fmt::Display for NativeFormatError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}

impl std::error::Error for NativeFormatError {}

fn u16le(b: &[u8]) -> u16 {
    u16::from_le_bytes([b[0], b[1]])
}
fn u16be(b: &[u8]) -> u16 {
    u16::from_be_bytes([b[0], b[1]])
}
fn u32le(b: &[u8]) -> u32 {
    u32::from_le_bytes([b[0], b[1], b[2], b[3]])
}
fn u32be(b: &[u8]) -> u32 {
    u32::from_be_bytes([b[0], b[1], b[2], b[3]])
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ImageFormat {
    Elf,
    MachO,
    Pe,
}

impl ImageFormat {
    pub fn is_loaded_by_a_supported_target(self) -> bool {
        match self {
            ImageFormat::Elf | ImageFormat::MachO => true,
            ImageFormat::Pe => false,
        }
    }
}

#[derive(Debug)]
pub struct NativeImage {
    pub format: ImageFormat,
    pub architectures: FxHashSet<String>,
}

impl NativeImage {
    fn new(format: ImageFormat, architectures: impl IntoIterator<Item = String>) -> Option<Self> {
        Some(NativeImage { format, architectures: architectures.into_iter().collect() })
    }
}

pub fn native_image_from_bytes(content: &[u8]) -> std::result::Result<Option<NativeImage>, NativeFormatError> {
    let err = |m: &str| NativeFormatError(m.to_string());
    if content.starts_with(b"\x7fELF") {
        if content.len() < 16 {
            return Err(err("truncated ELF identification"));
        }
        let class = content[4];
        if class != 1 && class != 2 {
            return Err(err("invalid ELF class"));
        }
        let little = match content[5] {
            1 => true,
            2 => false,
            _ => return Err(err("invalid ELF byte order")),
        };
        if content[6] != 1 {
            return Err(err("invalid ELF version"));
        }
        let header_size: usize = if class == 1 { 52 } else { 64 };
        if content.len() < header_size {
            return Err(err("truncated ELF header"));
        }
        let u16 = if little { u16le } else { u16be };
        let u32 = if little { u32le } else { u32be };
        let machine = u16(&content[18..20]);
        let version = u32(&content[20..24]);
        let declared: u16 = if class == 1 { u16(&content[40..42]) } else { u16(&content[52..54]) };
        if version != 1 || declared as usize != header_size {
            return Err(err("invalid ELF header"));
        }
        let arch = match machine {
            3 => "x86",
            62 => "x86_64",
            183 => "aarch64",
            40 => "arm",
            _ => return Ok(NativeImage::new(ImageFormat::Elf, [format!("elf-{machine}")])),
        };
        return Ok(NativeImage::new(ImageFormat::Elf, [arch.to_string()]));
    }
    let macho: Option<(bool, usize)> = match &content.get(..4) {
        Some(b"\xfe\xed\xfa\xce") => Some((false, 28)),
        Some(b"\xce\xfa\xed\xfe") => Some((true, 28)),
        Some(b"\xfe\xed\xfa\xcf") => Some((false, 32)),
        Some(b"\xcf\xfa\xed\xfe") => Some((true, 32)),
        _ => None,
    };
    if let Some((little, header_size)) = macho {
        if content.len() < header_size {
            return Err(err("truncated Mach-O header"));
        }
        let cpu = if little { u32le(&content[4..8]) } else { u32be(&content[4..8]) };
        let arch = match cpu {
            7 => "x86",
            0x01000007 => "x86_64",
            12 => "arm",
            0x0100000C => "arm64",
            _ => return Ok(NativeImage::new(ImageFormat::MachO, [format!("mach-o-{cpu}")])),
        };
        return Ok(NativeImage::new(ImageFormat::MachO, [arch.to_string()]));
    }
    let fat: Option<(bool, usize)> = match &content.get(..4) {
        Some(b"\xca\xfe\xba\xbe") => Some((false, 20)),
        Some(b"\xbe\xba\xfe\xca") => Some((true, 20)),
        Some(b"\xca\xfe\xba\xbf") => Some((false, 32)),
        Some(b"\xbf\xba\xfe\xca") => Some((true, 32)),
        _ => None,
    };
    if let Some((little, size)) = fat {
        if content.len() < 8 {
            return Err(err("truncated universal Mach-O header"));
        }
        let count = if little { u32le(&content[4..8]) } else { u32be(&content[4..8]) };
        if count == 0 || count > 64 {
            return Err(err("invalid universal Mach-O architecture count"));
        }
        let rec = size;
        if content.len() < 8 + count as usize * rec {
            return Err(err("truncated universal Mach-O header"));
        }
        let mut result = FxHashSet::default();
        for i in 0..count as usize {
            let off = 8 + i * rec;
            let cpu = if little { u32le(&content[off..off + 4]) } else { u32be(&content[off..off + 4]) };
            let arch = match cpu {
                7 => "x86",
                0x01000007 => "x86_64",
                12 => "arm",
                0x0100000C => "arm64",
                _ => &format!("mach-o-{cpu}"),
            };
            result.insert(arch.to_string());
        }
        return Ok(NativeImage::new(ImageFormat::MachO, result));
    }
    if content.starts_with(b"MZ") {
        if content.len() < 64 {
            return Err(err("truncated PE DOS header"));
        }
        let offset = u32le(&content[60..64]) as usize;
        if offset < 64
            || offset + 6 > content.len()
            || &content[offset..offset + 4] != b"PE\x00\x00"
        {
            return Err(err("invalid PE header"));
        }
        let machine = u16le(&content[offset + 4..offset + 6]);
        let arch = match machine {
            0x014C => "x86",
            0x8664 => "x86_64",
            0xAA64 => "arm64",
            _ => return Ok(NativeImage::new(ImageFormat::Pe, [format!("pe-{machine}")])),
        };
        return Ok(NativeImage::new(ImageFormat::Pe, [arch.to_string()]));
    }
    Ok(None)
}

pub fn expected_architectures(filename: &str) -> Result<FxHashSet<String>> {
    let stem = filename
        .strip_suffix(".whl")
        .ok_or_else(|| Error::configuration("wheel filename must end in .whl"))?;
    let parts: Vec<&str> = stem.split('-').collect();
    let plat_group = match parts.len() {
        5 => parts[4],
        6 => parts[5],
        _ => return Err(Error::configuration("invalid wheel filename")),
    };
    let mut result = FxHashSet::default();
    for tag in plat_group.split('.') {
        if tag == "any" {
            continue;
        }
        let mut matched = None;
        for (name, arch) in [
            ("x86_64", "x86_64"),
            ("aarch64", "aarch64"),
            ("arm64", "arm64"),
            ("universal2", "universal2"),
            ("intel", "x86_64"),
        ] {
            if tag.ends_with(name) {
                matched = Some(arch);
                break;
            }
        }
        match matched {
            Some("universal2") => {
                result.insert("x86_64".to_string());
                result.insert("arm64".to_string());
            }
            Some(a) => {
                result.insert(a.to_string());
            }
            None => {
                return Err(Error::integrity(
                    format!("cannot determine architecture from wheel tag {tag}"),
                    Stage::Build,
                ));
            }
        }
    }
    Ok(result)
}

pub fn python_binary() -> String {
    std::env::var("PYTHON").unwrap_or_else(|_| "python3".to_string())
}

pub fn verify_repair_tool(target: &Target, env: &FxHashMap<String, String>) -> Result<String> {
    let family = family_of(target.platform.as_str()).map_err(|e| {
        Error::new(Kind::Incompatible, e.detail, Stage::Repair)
    })?;
    let (distribution, module, options, prerequisites) = match family {
        Family::Musllinux => (
            "auditwheel",
            "auditwheel",
            vec!["--plat", "--wheel-dir"],
            vec!["patchelf", "readelf"],
        ),
        Family::Macos => (
            "delocate",
            "delocate.cmd.delocate_wheel",
            vec!["--wheel-dir"],
            vec!["otool", "install_name_tool"],
        ),
    };
    let installed = installed_distribution(distribution).ok_or_else(|| {
        Error::dependency(
            format!("{distribution} is unavailable; provision it with deploy/provision-mypypi-repair.sh"),
            Stage::Repair,
        )
    })?;
    for exe in &prerequisites {
        if path_lookup(exe).is_none() {
            return Err(Error::dependency(
                format!("{exe} is required by {distribution} on {}", target.platform),
                Stage::Repair,
            ));
        }
    }
    let help_cmd: Vec<String> = if family == Family::Musllinux {
        vec![
            python_binary(),
            "-m".to_string(),
            module.to_string(),
            "repair".to_string(),
            "--help".to_string(),
        ]
    } else {
        vec![
            python_binary(),
            "-m".to_string(),
            module.to_string(),
            "--help".to_string(),
        ]
    };
    let out = crate::process_policy::run_capture(&help_cmd, None, env, None, 30).map_err(|e| {
        Error::dependency(
            format!("could not verify {distribution} {installed} repair options: {e}"),
            Stage::Repair,
        )
    })?;
    if !out.success() {
        return Err(Error::dependency(
            format!("could not verify {distribution} {installed} repair options"),
            Stage::Repair,
        ));
    }
    let help = format!("{}\n{}", out.stdout, out.stderr);
    let missing: Vec<&str> = options.iter().filter(|o| !help.contains(**o)).copied().collect();
    if !missing.is_empty() {
        return Err(Error::dependency(
            format!("{distribution} {installed} lacks required repair options: {}", missing.join(", ")),
            Stage::Repair,
        ));
    }
    Ok(format!("{distribution} {installed} ({}, {})", target.platform, arch_of(target.platform.as_str())))
}

fn installed_distribution(name: &str) -> Option<String> {
    let command = vec![
        python_binary(),
        "-c".to_string(),
        format!("import importlib.metadata as m; print(m.version({name:?}))"),
    ];
    let environment = crate::process_policy::uv_environment(None);
    let output = crate::process_policy::run_capture(&command, None, &environment, None, 10).ok()?;
    if !output.success() {
        return None;
    }
    let version = output.stdout.trim().to_string();
    if version.is_empty() { None } else { Some(version) }
}

pub fn path_lookup(exe: &str) -> Option<std::path::PathBuf> {
    if exe.contains('/') {
        let p = std::path::PathBuf::from(exe);
        if p.is_file() {
            return Some(p);
        }
        return None;
    }
    let paths = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&paths) {
        let cand = dir.join(exe);
        if cand.is_file() {
            return Some(cand);
        }
    }
    None
}

pub fn repair_command(target: &Target, wheel: &std::path::Path, output: &std::path::Path) -> Result<Vec<String>> {
    match family_of(target.platform.as_str())? {
        Family::Musllinux => {
            let arch = arch_of(target.platform.as_str());
            let policy = repair_policy(target);
            Ok(vec![
                python_binary(),
                "-mauditwheel".to_string(),
                "repair".to_string(),
                format!("--plat={policy}_{arch}"),
                format!("--wheel-dir={}", output.display()),
                format!("{}", wheel.display()),
            ])
        }
        Family::Macos => Ok(vec![
            python_binary(),
            "-mdelocate.cmd.delocate_wheel".to_string(),
            format!("{}", wheel.display()),
            "--wheel-dir".to_string(),
            format!("{}", output.display()),
        ]),
    }
}

#[cfg(test)]
pub(crate) mod image_fixtures {
    pub fn pe(machine: u16) -> Vec<u8> {
        let mut image = vec![0u8; 64];
        image[..2].copy_from_slice(b"MZ");
        image[60..64].copy_from_slice(&64u32.to_le_bytes());
        image.extend_from_slice(b"PE\x00\x00");
        image.extend_from_slice(&machine.to_le_bytes());
        image
    }

    pub fn elf(machine: u16) -> Vec<u8> {
        let mut image = vec![0u8; 64];
        image[..4].copy_from_slice(b"\x7fELF");
        image[4] = 2;
        image[5] = 1;
        image[6] = 1;
        image[18..20].copy_from_slice(&machine.to_le_bytes());
        image[20..24].copy_from_slice(&1u32.to_le_bytes());
        image[52..54].copy_from_slice(&64u16.to_le_bytes());
        image
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    fn target(platform: &str) -> Target {
        Target::new("3.15", platform).unwrap()
    }

    #[test]
    fn targets_outside_the_fleet_platform_floor_are_unsupported() {
        for outside in ["linux-x86_64", "linux-aarch64", "macos-x86_64", "windows-x86_64", "freebsd-x86_64"] {
            let t = target(outside);
            for error in [
                target_platform_tags(&t).unwrap_err(),
                ordered_tag_strings(&t).unwrap_err(),
                repair_command(&t, Path::new("w.whl"), Path::new("out")).unwrap_err(),
                verify_repair_tool(&t, &FxHashMap::default()).unwrap_err(),
            ] {
                assert!(matches!(error.kind, Kind::Incompatible), "{outside}: {:?}", error.kind);
                assert!(error.detail.contains(&format!("unsupported build target {outside}")), "{}", error.detail);
                assert!(error.detail.contains("linux-musl-x86_64, linux-musl-aarch64, macos-arm64"), "{}", error.detail);
            }
        }
        for platform in floor_platforms() {
            assert!(is_floor_platform(platform) && target_platform_tags(&target(platform)).is_ok(), "{platform}");
        }
        assert_eq!(floor_platforms(), ["linux-musl-x86_64", "linux-musl-aarch64", "macos-arm64"]);
    }

    #[test]
    fn sniffs_elf_and_macho() {
        let mut elf = vec![0x7fu8, b'E', b'L', b'F', 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0];
        elf.extend_from_slice(&[2, 0]);
        elf.extend_from_slice(&[62, 0]);
        elf.extend_from_slice(&[1, 0, 0, 0]);
        while elf.len() < 64 {
            elf.push(0);
        }
        elf[52..54].copy_from_slice(&[64, 0]);
        let image = native_image_from_bytes(&elf).unwrap().unwrap();
        assert_eq!(image.format, ImageFormat::Elf);
        assert!(image.architectures.contains("x86_64"));
        let macho = [0xcfu8, 0xfa, 0xed, 0xfe, 0x0c, 0x00, 0x00, 0x01]
            .into_iter()
            .chain(std::iter::repeat_n(0u8, 24))
            .collect::<Vec<_>>();
        let image = native_image_from_bytes(&macho).unwrap().unwrap();
        assert_eq!(image.format, ImageFormat::MachO);
        assert!(image.architectures.contains("arm64"));
        let image = native_image_from_bytes(&image_fixtures::pe(0x014C)).unwrap().unwrap();
        assert_eq!(image.format, ImageFormat::Pe);
        assert!(image.architectures.contains("x86"));
        assert!(native_image_from_bytes(b"plain text").unwrap().is_none());
    }

    #[test]
    fn derives_expected_architectures() {
        let a = expected_architectures("foo-1.0-py3-none-any.whl").unwrap();
        assert!(a.is_empty());
        let a = expected_architectures("foo-1.0-cp315-cp315-musllinux_1_2_x86_64.whl").unwrap();
        assert!(a.contains("x86_64"));
    }

    fn elf_with_interpreter(interpreter: Option<&str>) -> Vec<u8> {
        let mut elf = vec![0u8; 64 + 56 * 2];
        elf[..4].copy_from_slice(b"\x7fELF");
        elf[4] = 2;
        elf[5] = 1;
        elf[6] = 1;
        elf[32..40].copy_from_slice(&64u64.to_le_bytes());
        elf[52..54].copy_from_slice(&64u16.to_le_bytes());
        elf[54..56].copy_from_slice(&56u16.to_le_bytes());
        elf[56..58].copy_from_slice(&2u16.to_le_bytes());
        elf[64..68].copy_from_slice(&1u32.to_le_bytes());
        if let Some(path) = interpreter {
            let offset = elf.len();
            let mut bytes = path.as_bytes().to_vec();
            bytes.push(0);
            elf[120..124].copy_from_slice(&3u32.to_le_bytes());
            elf[128..136].copy_from_slice(&(offset as u64).to_le_bytes());
            elf[152..160].copy_from_slice(&(bytes.len() as u64).to_le_bytes());
            elf.extend_from_slice(&bytes);
        }
        elf
    }

    #[test]
    fn native_platform_follows_the_host_libc() {
        for (arch, musl) in [("x86_64", "linux-musl-x86_64"), ("aarch64", "linux-musl-aarch64")] {
            assert_eq!(platform_name("linux", arch, LinuxLibc::Glibc), None, "glibc {arch} is outside the floor");
            assert_eq!(platform_name("linux", arch, LinuxLibc::Musl).as_deref(), Some(musl));
        }
        assert_eq!(platform_name("macos", "aarch64", LinuxLibc::Musl).as_deref(), Some("macos-arm64"));
        assert_eq!(platform_name("macos", "x86_64", LinuxLibc::Musl), None);
        assert_eq!(platform_name("linux", "riscv64", LinuxLibc::Musl), None);
    }

    #[test]
    fn the_interpreter_string_may_follow_the_program_headers_by_a_page() {
        let mut elf = elf_with_interpreter(Some("/lib/ld-musl-aarch64.so.1"));
        let interpreter_offset = u64::from_le_bytes(elf[128..136].try_into().unwrap()) as usize;
        let padding = 0x10000 - interpreter_offset;
        elf.splice(interpreter_offset..interpreter_offset, std::iter::repeat_n(0u8, padding));
        elf[128..136].copy_from_slice(&0x10000u64.to_le_bytes());
        let range = elf_interpreter_range(&elf).unwrap();
        assert_eq!(range.start, 0x10000);
        assert_eq!(libc_of_executable(&elf), Some(LinuxLibc::Musl));
        assert_eq!(libc_of_executable(&elf[..0x10000]), None, "the head alone cannot name it");

        let dir = tempfile::tempdir().unwrap();
        let python = dir.path().join("python3");
        std::fs::write(&python, &elf).unwrap();
        assert_eq!(libc_of_program(python.to_str().unwrap(), 0), Some(LinuxLibc::Musl));
        let glibc = dir.path().join("glibc-python3");
        std::fs::write(&glibc, elf_with_interpreter(Some("/lib64/ld-linux-x86-64.so.2"))).unwrap();
        assert_eq!(libc_of_program(glibc.to_str().unwrap(), 0), Some(LinuxLibc::Glibc));
    }

    #[test]
    fn libc_comes_from_the_program_interpreter() {
        let musl = elf_with_interpreter(Some("/lib/ld-musl-x86_64.so.1"));
        assert_eq!(libc_of_executable(&musl), Some(LinuxLibc::Musl));
        let glibc = elf_with_interpreter(Some("/lib64/ld-linux-x86-64.so.2"));
        assert_eq!(libc_of_executable(&glibc), Some(LinuxLibc::Glibc));
        assert_eq!(libc_of_executable(&elf_with_interpreter(None)), None);
        assert_eq!(libc_of_executable(b"#!/bin/sh\nexec python\n"), None);
        assert_eq!(libc_of_executable(&musl[..100]), None);
    }

    #[test]
    fn a_launcher_script_takes_the_libc_of_its_interpreter() {
        assert_eq!(shebang_interpreter(b"#!/bin/sh\ncase x in esac\n").as_deref(), Some("/bin/sh"));
        assert_eq!(shebang_interpreter(b"#!/usr/bin/env -S python3 -I\n").as_deref(), Some("python3"));
        assert_eq!(shebang_interpreter(b"#!/usr/bin/env FOO=1 bash\n").as_deref(), Some("bash"));
        assert_eq!(shebang_interpreter(b"\x7fELF"), None);

        let scratch = tempfile::tempdir().unwrap();
        let directory = scratch.path().to_path_buf();
        let musl = directory.join("musl-python");
        std::fs::write(&musl, elf_with_interpreter(Some("/lib/ld-musl-x86_64.so.1"))).unwrap();
        let glibc = directory.join("glibc-python");
        std::fs::write(&glibc, elf_with_interpreter(Some("/lib64/ld-linux-x86-64.so.2"))).unwrap();
        let wrap = |name: &str, target: &std::path::Path| {
            let path = directory.join(name);
            std::fs::write(&path, format!("#!{}\nexec true\n", target.display())).unwrap();
            path
        };
        let musl_wrapper = wrap("musl-wrapper", &musl);
        let nested = wrap("nested-wrapper", &musl_wrapper);
        let glibc_wrapper = wrap("glibc-wrapper", &glibc);
        assert_eq!(libc_of_program(musl_wrapper.to_str().unwrap(), MAX_SHEBANG_HOPS), Some(LinuxLibc::Musl));
        assert_eq!(libc_of_program(nested.to_str().unwrap(), MAX_SHEBANG_HOPS), Some(LinuxLibc::Musl));
        assert_eq!(libc_of_program(glibc_wrapper.to_str().unwrap(), MAX_SHEBANG_HOPS), Some(LinuxLibc::Glibc));
        assert_eq!(libc_of_program(nested.to_str().unwrap(), 0), None);
    }

    #[test]
    fn local_platform_matches_the_python_loader_on_this_host() {
        let expected = match libc_of_program(&python_binary(), MAX_SHEBANG_HOPS) {
            Some(LinuxLibc::Musl) => Some(format!("linux-musl-{}", std::env::consts::ARCH)),
            _ => None,
        };
        if cfg!(target_os = "linux") {
            assert_eq!(current_platform(), expected);
        }
    }

    #[test]
    fn musl_targets_accept_only_musllinux_tags_up_to_1_2() {
        for (platform, arch) in [("linux-musl-x86_64", "x86_64"), ("linux-musl-aarch64", "aarch64")] {
            let t = target(platform);
            let tags = target_platform_tags(&t).unwrap();
            assert_eq!(
                tags,
                vec![
                    format!("musllinux_1_2_{arch}"),
                    format!("musllinux_1_1_{arch}"),
                    format!("musllinux_1_0_{arch}"),
                ]
            );
            let ordered = ordered_tag_strings(&t).unwrap();
            assert_eq!(ordered[0], format!("cp315-cp315-musllinux_1_2_{arch}"));
            assert!(ordered.iter().all(|tag| !tag.contains("manylinux")));
            assert!(!ordered.iter().any(|tag| tag.contains("musllinux_1_3")));
        }
    }

    #[test]
    fn floor_targets_repair_to_their_platform_policy() {
        let t = target("linux-musl-x86_64");
        let command = repair_command(&t, Path::new("w.whl"), Path::new("out")).unwrap();
        assert!(command.contains(&"--plat=musllinux_1_2_x86_64".to_string()), "{command:?}");
        let aarch64 = repair_command(&target("linux-musl-aarch64"), Path::new("w.whl"), Path::new("out")).unwrap();
        assert!(aarch64.contains(&"--plat=musllinux_1_2_aarch64".to_string()), "{aarch64:?}");
        assert_eq!(repair_policy(&t), MUSLLINUX_POLICY);
        assert_eq!(repair_policy(&target("macos-arm64")), "macosx_27_0");
    }

    #[test]
    fn macos_wheels_are_accepted_up_to_the_fleet_deployment_target() {
        let preference = tag_preference(&target("macos-arm64")).unwrap();
        let accepts = |tag: &str| wheel_rank(&format!("foo-1.0-cp315-cp315-{tag}.whl"), &preference).is_some();
        for tag in ["macosx_11_0_arm64", "macosx_26_0_arm64", "macosx_26_0_universal2", "macosx_27_0_arm64"] {
            assert!(accepts(tag), "{tag}");
        }
        for tag in ["macosx_27_1_arm64", "macosx_28_0_arm64", "macosx_28_0_universal2", "macosx_26_0_x86_64"] {
            assert!(!accepts(tag), "{tag}");
        }
    }

    #[test]
    fn derives_expected_architectures_for_musllinux() {
        let a = expected_architectures("foo-1.0-cp315-cp315-musllinux_1_2_aarch64.whl").unwrap();
        assert!(a.contains("aarch64") && a.len() == 1);
    }
}
