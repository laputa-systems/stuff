use std::io::Read;

use base64::Engine as _;
use sha1::Digest as _;

use crate::alpine::Arch;
use crate::error::{Error, Result};

const MAX_CONTROL_BYTES: u64 = 16 * 1024 * 1024;
const PKGINFO: &str = ".PKGINFO";
const SIGNATURE_PREFIX: &str = ".SIGN.";
const NOARCH: &str = "noarch";

/// One `APKINDEX` record, derived from a package's own bytes the way `apk index` derives it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct IndexRecord {
    identity: String,
    name: String,
    version: String,
    arch: String,
    size: u64,
    installed_size: u64,
    description: String,
    url: String,
    license: String,
    origin: String,
    maintainer: String,
    build_time: u64,
    commit: String,
    provider_priority: u64,
    depends: Vec<String>,
    provides: Vec<String>,
    install_if: Vec<String>,
}

impl IndexRecord {
    /// Reads an APK v2 package: an optional signature gzip member, the control member holding
    /// `.PKGINFO`, then the data member. The record's `C:` identity is the SHA-1 of the
    /// compressed control member, which apk checks a downloaded package against.
    pub(crate) fn from_package(bytes: &[u8], arch: Arch, label: &str) -> Result<Self> {
        let (first, rest) = gzip_member(bytes, label)?;
        let (control, control_tar) = if is_signature(&first.decompressed, label)? {
            let (control, _) = gzip_member(rest, label)?;
            let compressed = &rest[..control.compressed_len];
            (compressed, control.decompressed)
        } else {
            (&bytes[..first.compressed_len], first.decompressed)
        };
        let pkginfo = pkginfo(&control_tar, label)?;
        let identity = format!(
            "Q1{}",
            base64::engine::general_purpose::STANDARD.encode(sha1::Sha1::digest(control))
        );
        let mut record = IndexRecord {
            identity,
            name: String::new(),
            version: String::new(),
            arch: String::new(),
            size: bytes.len() as u64,
            installed_size: 0,
            description: String::new(),
            url: String::new(),
            license: String::new(),
            origin: String::new(),
            maintainer: String::new(),
            build_time: 0,
            commit: String::new(),
            provider_priority: 0,
            depends: Vec::new(),
            provides: Vec::new(),
            install_if: Vec::new(),
        };
        for line in pkginfo.lines() {
            if line.starts_with('#') {
                continue;
            }
            let Some((key, value)) = line.split_once(" = ") else {
                continue;
            };
            let number = |value: &str| {
                value
                    .parse::<u64>()
                    .map_err(|_| Error::archive(format!("{label}: .PKGINFO {key} is not a number: {value}")))
            };
            match key {
                "pkgname" => record.name = value.to_string(),
                "pkgver" => record.version = value.to_string(),
                "pkgdesc" => record.description = value.to_string(),
                "url" => record.url = value.to_string(),
                "size" => record.installed_size = number(value)?,
                "license" => record.license = value.to_string(),
                "arch" => record.arch = value.to_string(),
                "origin" => record.origin = value.to_string(),
                "maintainer" => record.maintainer = value.to_string(),
                "builddate" => record.build_time = number(value)?,
                "commit" => record.commit = value.to_string(),
                "provider_priority" => record.provider_priority = number(value)?,
                "depend" => record.depends.extend(value.split_whitespace().map(str::to_string)),
                "provides" => record.provides.extend(value.split_whitespace().map(str::to_string)),
                "install_if" => record.install_if.extend(value.split_whitespace().map(str::to_string)),
                _ => {}
            }
        }
        if record.name.is_empty() || record.version.is_empty() {
            return Err(Error::archive(format!("{label}: .PKGINFO has no pkgname or pkgver")));
        }
        if record.arch == NOARCH {
            record.arch = arch.as_str().to_string();
        } else if record.arch != arch.as_str() {
            return Err(Error::archive(format!(
                "{label}: package arch {} does not belong in the {} index",
                record.arch,
                arch.as_str()
            )));
        }
        Ok(record)
    }

    pub(crate) fn name(&self) -> &str {
        &self.name
    }

    pub(crate) fn version(&self) -> &str {
        &self.version
    }

    /// Renders the record in `apk index` field order, followed by the blank separator line.
    pub(crate) fn render(&self) -> String {
        use std::fmt::Write as _;
        let mut out = String::new();
        let mut field = |key: char, value: &str| {
            writeln!(out, "{key}:{value}").expect("writing to a String cannot fail");
        };
        field('C', &self.identity);
        field('P', &self.name);
        field('V', &self.version);
        field('A', &self.arch);
        field('S', &self.size.to_string());
        field('I', &self.installed_size.to_string());
        field('T', &self.description);
        field('U', &self.url);
        field('L', &self.license);
        if !self.origin.is_empty() {
            field('o', &self.origin);
        }
        if !self.maintainer.is_empty() {
            field('m', &self.maintainer);
        }
        if self.build_time != 0 {
            field('t', &self.build_time.to_string());
        }
        if !self.commit.is_empty() {
            field('c', &self.commit);
        }
        if self.provider_priority != 0 {
            field('k', &self.provider_priority.to_string());
        }
        for (key, values) in [('D', &self.depends), ('p', &self.provides), ('i', &self.install_if)] {
            if !values.is_empty() {
                field(key, &values.join(" "));
            }
        }
        out.push('\n');
        out
    }
}

struct Member {
    compressed_len: usize,
    decompressed: Vec<u8>,
}

fn gzip_member<'bytes>(bytes: &'bytes [u8], label: &str) -> Result<(Member, &'bytes [u8])> {
    let mut decoder = flate2::bufread::GzDecoder::new(bytes);
    let mut decompressed = Vec::new();
    (&mut decoder)
        .take(MAX_CONTROL_BYTES + 1)
        .read_to_end(&mut decompressed)
        .map_err(|error| Error::archive(format!("{label}: not an APK gzip stream: {error}")))?;
    if decompressed.len() as u64 > MAX_CONTROL_BYTES {
        return Err(Error::archive(format!("{label}: APK control member exceeds {MAX_CONTROL_BYTES} bytes")));
    }
    let rest = decoder.into_inner();
    let compressed_len = bytes.len() - rest.len();
    Ok((Member { compressed_len, decompressed }, rest))
}

fn tar_names_and_pkginfo(tar: &[u8], label: &str) -> Result<(Vec<String>, Option<String>)> {
    let mut archive = tar::Archive::new(tar);
    let mut names = Vec::new();
    let mut pkginfo = None;
    let entries = archive
        .entries()
        .map_err(|error| Error::archive(format!("{label}: unreadable APK control tar: {error}")))?;
    for entry in entries {
        let mut entry = entry.map_err(|error| Error::archive(format!("{label}: unreadable APK control tar: {error}")))?;
        let name = entry
            .path()
            .map_err(|error| Error::archive(format!("{label}: unreadable APK member name: {error}")))?
            .to_string_lossy()
            .into_owned();
        if name == PKGINFO {
            let mut text = String::new();
            entry
                .read_to_string(&mut text)
                .map_err(|error| Error::archive(format!("{label}: .PKGINFO is not UTF-8: {error}")))?;
            pkginfo = Some(text);
        }
        names.push(name);
    }
    Ok((names, pkginfo))
}

fn is_signature(tar: &[u8], label: &str) -> Result<bool> {
    let (names, _) = tar_names_and_pkginfo(tar, label)?;
    Ok(!names.is_empty() && names.iter().all(|name| name.starts_with(SIGNATURE_PREFIX)))
}

fn pkginfo(tar: &[u8], label: &str) -> Result<String> {
    let (_, pkginfo) = tar_names_and_pkginfo(tar, label)?;
    pkginfo.ok_or_else(|| Error::archive(format!("{label}: APK control member has no .PKGINFO")))
}

#[cfg(test)]
mod tests {
    use super::*;

    const BUSYBOX_BINSH: &[u8] = include_bytes!("../../tests/fixtures/alpine/busybox-binsh-1.37.0-r32.apk");
    const PYTHON3_PYC: &[u8] = include_bytes!("../../tests/fixtures/alpine/python3-pyc-3.14.10-r2.apk");
    const UPSTREAM_INDEX: &str = include_str!("../../tests/fixtures/alpine/APKINDEX-v3.24-main-x86_64.txt");

    #[test]
    fn records_match_the_upstream_alpine_index_byte_for_byte() {
        let mut rendered = String::new();
        for (bytes, label) in [(BUSYBOX_BINSH, "busybox-binsh"), (PYTHON3_PYC, "python3-pyc")] {
            rendered.push_str(&IndexRecord::from_package(bytes, Arch::X86_64, label).unwrap().render());
        }
        assert_eq!(rendered, UPSTREAM_INDEX);
    }

    #[test]
    fn noarch_packages_take_the_index_architecture() {
        let record = IndexRecord::from_package(BUSYBOX_BINSH, Arch::Aarch64, "busybox-binsh").unwrap();
        assert!(record.render().contains("\nA:aarch64\n"));
    }

    #[test]
    fn a_truncated_package_is_rejected() {
        let error = IndexRecord::from_package(&BUSYBOX_BINSH[..900], Arch::X86_64, "busybox-binsh").unwrap_err();
        assert!(error.to_string().contains("busybox-binsh"), "{error}");
    }
}
