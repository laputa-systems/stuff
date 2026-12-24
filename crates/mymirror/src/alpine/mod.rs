//! A signed Alpine package repository published inside the mirror generation.
//!
//! `alpine.toml` pins every package by repository, architecture, name, version, source URL and
//! SHA-256. The builder fetches each package, derives its `APKINDEX` record from the package
//! bytes, and signs one v2 index per repository and architecture with the stuff index key, so
//! apk installs from `<base>/alpine/<branch>/<repository>` with signature verification on.

mod index;
mod key;
mod record;

use std::io::Write as _;
use std::path::{Path, PathBuf};

use deser_value::Value;
use rustc_hash::{FxHashMap, FxHashSet};

use crate::acquire::{self, Acquire, sha256_hex};
use crate::error::{Error, Result};
use crate::json::{seq, string_map};

pub use key::{GeneratedKey, IndexSigner, PublicKey, generate_signing_key};

pub const SCHEMA_VERSION: u64 = 1;
pub const RENDERER_VERSION: u64 = 1;
/// The generation directory that holds the repository tree and the public key.
pub const ROOT: &str = "alpine";
const INDEX_FILE: &str = "APKINDEX.tar.gz";

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Repository {
    Main,
    Community,
}

impl Repository {
    pub const ALL: [Repository; 2] = [Repository::Main, Repository::Community];

    pub fn as_str(self) -> &'static str {
        match self {
            Repository::Main => "main",
            Repository::Community => "community",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|repository| repository.as_str() == value)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Arch {
    X86_64,
    Aarch64,
}

impl Arch {
    pub const ALL: [Arch; 2] = [Arch::X86_64, Arch::Aarch64];

    pub fn as_str(self) -> &'static str {
        match self {
            Arch::X86_64 => "x86_64",
            Arch::Aarch64 => "aarch64",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|arch| arch.as_str() == value)
    }
}

/// An Alpine release branch such as `v3.24`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Branch(String);

impl Branch {
    pub fn parse(value: &str) -> Result<Self> {
        let valid = value
            .strip_prefix('v')
            .and_then(|rest| rest.split_once('.'))
            .is_some_and(|(major, minor)| {
                [major, minor]
                    .iter()
                    .all(|part| !part.is_empty() && part.len() <= 3 && part.bytes().all(|byte| byte.is_ascii_digit()))
            });
        if !valid {
            return Err(Error::manifest(format!("alpine branch '{value}' must look like v3.24")));
        }
        Ok(Branch(value.to_string()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// One pinned package in one repository and architecture.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Package {
    pub repository: Repository,
    pub arch: Arch,
    pub name: String,
    pub version: String,
    pub url: String,
    pub sha256: String,
}

impl Package {
    pub fn file_name(&self) -> String {
        format!("{}-{}.apk", self.name, self.version)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AlpineManifest {
    pub branch: Branch,
    /// The public key file, relative to the manifest; its file name is the key name.
    pub key: String,
    pub packages: Vec<Package>,
}

impl AlpineManifest {
    pub fn parse(text: &str) -> Result<Self> {
        let value: Value =
            deser_toml::from_str(text).map_err(|error| Error::manifest(format!("alpine: not valid TOML: {error}")))?;
        let document = value.as_map().ok_or_else(|| Error::manifest("alpine: must be a table"))?;
        reject_unknown(document, &["schema_version", "branch", "key", "package"], "alpine")?;
        let schema = document.get("schema_version").and_then(|value| value.kind().as_u64());
        if schema != Some(SCHEMA_VERSION) {
            return Err(Error::manifest(format!("alpine: schema_version must be {SCHEMA_VERSION}")));
        }
        let branch = Branch::parse(&string(document, "branch", "alpine")?)?;
        let key = string(document, "key", "alpine")?;
        let key_name = key.rsplit('/').next().unwrap_or_default();
        if key.starts_with('/') || key.split('/').any(|part| part.is_empty() || part == "..") || key_name.is_empty() {
            return Err(Error::manifest(format!("alpine: key '{key}' must be a relative path inside the manifest directory")));
        }
        let raw = match document.get("package") {
            None => &deser_value::Seq::new(),
            Some(value) => value.as_seq().ok_or_else(|| Error::manifest("alpine: package must be an array of tables"))?,
        };
        let mut packages = Vec::with_capacity(raw.len());
        for (index, entry) in raw.iter().enumerate() {
            let label = format!("alpine package #{}", index + 1);
            let entry = entry.as_map().ok_or_else(|| Error::manifest(format!("{label} must be a table")))?;
            packages.push(parse_package(entry, &label)?);
        }
        let mut seen = FxHashSet::default();
        for package in &packages {
            if !seen.insert((package.arch, package.name.as_str(), package.version.as_str())) {
                return Err(Error::manifest(format!(
                    "alpine: {} {}={} is listed twice",
                    package.arch.as_str(),
                    package.name,
                    package.version
                )));
            }
        }
        Ok(AlpineManifest { branch, key, packages })
    }

    pub fn key_name(&self) -> &str {
        self.key.rsplit('/').next().expect("validated as a non-empty path")
    }

    pub fn key_path(&self) -> String {
        format!("{ROOT}/keys/{}", self.key_name())
    }

    pub fn index_path(&self, repository: Repository, arch: Arch) -> String {
        format!("{}/{INDEX_FILE}", self.directory(repository, arch))
    }

    pub fn package_path(&self, package: &Package) -> String {
        format!("{}/{}", self.directory(package.repository, package.arch), package.file_name())
    }

    /// Every file the repository adds to a generation, so an unchanged publication can be
    /// confirmed against the remote listing without rebuilding.
    pub fn files(&self) -> Vec<String> {
        let mut files = vec![self.key_path()];
        for repository in Repository::ALL {
            for arch in Arch::ALL {
                files.push(self.index_path(repository, arch));
            }
        }
        files.extend(self.packages.iter().map(|package| self.package_path(package)));
        files
    }

    /// Drop-guard rows: `alpine/<branch>/<repository>/<arch>/<name>` with every served version.
    pub fn package_rows(&self) -> Vec<(String, Vec<String>)> {
        let mut rows = FxHashMap::<String, Vec<String>>::default();
        for package in &self.packages {
            rows.entry(format!("{}/{}", self.directory(package.repository, package.arch), package.name))
                .or_default()
                .push(package.version.clone());
        }
        let mut rows: Vec<_> = rows.into_iter().collect();
        rows.sort_unstable_by(|left, right| left.0.cmp(&right.0));
        rows
    }

    /// The canonical input to the generation id: everything that decides the published bytes.
    pub fn identity(&self, public_key: &PublicKey) -> Value {
        let packages = self
            .packages
            .iter()
            .map(|package| {
                string_map(vec![
                    ("arch", Value::from(package.arch.as_str().to_string())),
                    ("name", Value::from(package.name.clone())),
                    ("repository", Value::from(package.repository.as_str().to_string())),
                    ("sha256", Value::from(package.sha256.clone())),
                    ("url", Value::from(package.url.clone())),
                    ("version", Value::from(package.version.clone())),
                ])
            })
            .collect();
        string_map(vec![
            ("branch", Value::from(self.branch.as_str().to_string())),
            ("key", Value::from(public_key.pem().to_string())),
            ("packages", seq(packages)),
            ("renderer", Value::from(RENDERER_VERSION)),
        ])
    }

    fn directory(&self, repository: Repository, arch: Arch) -> String {
        format!("{ROOT}/{}/{}/{}", self.branch.as_str(), repository.as_str(), arch.as_str())
    }
}

/// One file of the built repository, staged under its generation-relative path.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BuiltFile {
    pub path: String,
    pub sha256: String,
    pub bytes: u64,
    pub staged: PathBuf,
}

#[derive(Debug, Clone, PartialEq)]
pub struct BuiltRepository {
    pub files: Vec<BuiltFile>,
    /// The `alpine` section of the generation's `catalog.json`.
    pub catalog: Value,
    /// Drop-guard rows: `alpine/<branch>/<repository>/<arch>/<name>` with every served version.
    pub packages: Vec<(String, Vec<String>)>,
}

pub fn build_repository(
    manifest: &AlpineManifest,
    signer: &IndexSigner,
    acquire: &dyn Acquire,
    cache_dir: Option<&Path>,
    staging_dir: &Path,
) -> Result<BuiltRepository> {
    if signer.public_key().name() != manifest.key_name() {
        return Err(Error::manifest(format!(
            "alpine: key file {} must be named {} after its key",
            manifest.key,
            signer.public_key().name()
        )));
    }
    let mut files = vec![stage(staging_dir, &manifest.key_path(), signer.public_key().pem().as_bytes())?];
    let mut records = FxHashMap::default();
    let mut package_values = FxHashMap::<(Repository, Arch), Vec<Value>>::default();
    for package in &manifest.packages {
        let path = manifest.package_path(package);
        let bytes = acquire::fetch_verified(acquire, cache_dir, &package.url, &package.sha256)?;
        let record = record::IndexRecord::from_package(&bytes, package.arch, &path)?;
        if record.name() != package.name || record.version() != package.version {
            return Err(Error::integrity(format!(
                "{path}: package declares {}={}",
                record.name(),
                record.version()
            )));
        }
        records
            .entry((package.repository, package.arch))
            .or_insert_with(Vec::new)
            .push(record);
        package_values.entry((package.repository, package.arch)).or_default().push(string_map(vec![
            ("bytes", Value::from(bytes.len() as u64)),
            ("file", Value::from(path.clone())),
            ("name", Value::from(package.name.clone())),
            ("sha256", Value::from(package.sha256.clone())),
            ("upstream", Value::from(package.url.clone())),
            ("version", Value::from(package.version.clone())),
        ]));
        files.push(stage(staging_dir, &path, &bytes)?);
    }
    let mut repositories = Vec::new();
    for repository in Repository::ALL {
        for arch in Arch::ALL {
            let mut entries = records.remove(&(repository, arch)).unwrap_or_default();
            entries.sort_by(|left, right| (left.name(), left.version()).cmp(&(right.name(), right.version())));
            let description = format!("stuff {} {}", manifest.branch.as_str(), repository.as_str());
            let index = index::signed_index(&description, &entries, signer)?;
            let path = manifest.index_path(repository, arch);
            let built = stage(staging_dir, &path, &index)?;
            repositories.push(string_map(vec![
                ("arch", Value::from(arch.as_str().to_string())),
                (
                    "index",
                    string_map(vec![
                        ("bytes", Value::from(built.bytes)),
                        ("file", Value::from(path)),
                        ("sha256", Value::from(built.sha256.clone())),
                    ]),
                ),
                ("packages", seq(package_values.remove(&(repository, arch)).unwrap_or_default())),
                ("repository", Value::from(repository.as_str().to_string())),
            ]));
            files.push(built);
        }
    }
    let key = &files[0];
    let catalog = string_map(vec![
        ("branch", Value::from(manifest.branch.as_str().to_string())),
        (
            "key",
            string_map(vec![
                ("file", Value::from(key.path.clone())),
                ("name", Value::from(signer.public_key().name().to_string())),
                ("sha256", Value::from(key.sha256.clone())),
            ]),
        ),
        ("renderer", Value::from(RENDERER_VERSION)),
        ("repositories", seq(repositories)),
    ]);
    Ok(BuiltRepository { files, catalog, packages: manifest.package_rows() })
}

fn stage(staging_dir: &Path, relative: &str, bytes: &[u8]) -> Result<BuiltFile> {
    let staged = staging_dir.join(relative);
    if let Some(parent) = staged.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::File::create(&staged)?.write_all(bytes)?;
    Ok(BuiltFile {
        path: relative.to_string(),
        sha256: sha256_hex(bytes),
        bytes: bytes.len() as u64,
        staged,
    })
}

fn parse_package(entry: &deser_value::Map, label: &str) -> Result<Package> {
    reject_unknown(entry, &["repository", "arch", "name", "version", "url", "sha256"], label)?;
    let repository = string(entry, "repository", label)?;
    let repository = Repository::parse(&repository)
        .ok_or_else(|| Error::manifest(format!("{label}: repository '{repository}' must be main or community")))?;
    let arch = string(entry, "arch", label)?;
    let arch = Arch::parse(&arch).ok_or_else(|| Error::manifest(format!("{label}: arch '{arch}' must be x86_64 or aarch64")))?;
    let name = string(entry, "name", label)?;
    let name_valid = name.bytes().next().is_some_and(|byte| byte.is_ascii_alphanumeric())
        && name.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"+-._".contains(&byte));
    if !name_valid {
        return Err(Error::manifest(format!("{label}: name '{name}' is not an Alpine package name")));
    }
    let version = string(entry, "version", label)?;
    let version_valid = version.bytes().next().is_some_and(|byte| byte.is_ascii_digit())
        && version.bytes().all(|byte| byte.is_ascii_alphanumeric() || b"+-._~".contains(&byte));
    if !version_valid {
        return Err(Error::manifest(format!("{label}: version '{version}' is not an Alpine package version")));
    }
    let url = string(entry, "url", label)?;
    if !url.starts_with("https://") || url.contains(char::is_whitespace) {
        return Err(Error::manifest(format!("{label}: url must be an https URL")));
    }
    let sha256 = string(entry, "sha256", label)?;
    if sha256.len() != 64 || !sha256.bytes().all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f')) {
        return Err(Error::manifest(format!("{label}: sha256 must be 64 lowercase hexadecimal characters")));
    }
    Ok(Package { repository, arch, name, version, url, sha256 })
}

fn reject_unknown(map: &deser_value::Map, allowed: &[&str], label: &str) -> Result<()> {
    for index in 0..map.len() {
        let Some((key, _)) = map.get_index(index) else { continue };
        let key = key.as_str().unwrap_or_default();
        if !allowed.contains(&key) {
            return Err(Error::manifest(format!("{label}: unknown key '{key}'")));
        }
    }
    Ok(())
}

fn string(map: &deser_value::Map, key: &str, label: &str) -> Result<String> {
    map.get(key)
        .and_then(|value| value.as_str())
        .map(str::to_string)
        .ok_or_else(|| Error::manifest(format!("{label}: {key} must be a string")))
}
