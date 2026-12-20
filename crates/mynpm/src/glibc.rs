#![forbid(unsafe_code)]

//! The npm mirror's glibc allowlist: the one exception to the fleet platform floor. Its data is
//! the `[[npm_glibc]]` table of `fleet/policy/platforms.toml`, embedded at build time.

use crate::config::{LinuxTarget, Target};
use crate::error::{Error, Result};
use rustc_hash::FxHashSet;

const POLICY: &str = include_str!("../../../fleet/policy/platforms.toml");

/// The only glibc targets an entry may name.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GlibcTarget {
    LinuxX64,
    LinuxArm64,
}

impl GlibcTarget {
    fn from_id(id: &str) -> Option<GlibcTarget> {
        match id {
            "linux-x64-gnu" => Some(GlibcTarget::LinuxX64),
            "linux-arm64-gnu" => Some(GlibcTarget::LinuxArm64),
            _ => None,
        }
    }

    pub fn id(self) -> &'static str {
        match self {
            GlibcTarget::LinuxX64 => "linux-x64-gnu",
            GlibcTarget::LinuxArm64 => "linux-arm64-gnu",
        }
    }

    /// npm's `cpu` spelling.
    pub fn cpu(self) -> &'static str {
        match self {
            GlibcTarget::LinuxX64 => "x64",
            GlibcTarget::LinuxArm64 => "arm64",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub packages: Vec<String>,
    pub targets: Vec<GlibcTarget>,
    pub consumers: Vec<String>,
    pub reason: String,
    pub reassess: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct GlibcAllowlist {
    entries: Vec<Entry>,
}

fn text(map: &deser_value::Map, field: &str, label: &str) -> Result<String> {
    match map.get(field).and_then(|value| value.as_str()) {
        Some(value) if !value.trim().is_empty() && value.trim() == value => Ok(value.to_string()),
        _ => Err(Error::Input(format!("{label} needs a non-empty {field} without surrounding whitespace"))),
    }
}

fn list(map: &deser_value::Map, field: &str, label: &str) -> Result<Vec<String>> {
    let seq = map
        .get(field)
        .and_then(|value| value.as_seq())
        .filter(|seq| !seq.is_empty())
        .ok_or_else(|| Error::Input(format!("{label} needs a non-empty {field} list")))?;
    let mut out = Vec::with_capacity(seq.len());
    for item in seq.iter() {
        match item.as_str() {
            Some(value) if !value.is_empty() && value.trim() == value && !out.iter().any(|seen| seen == value) => {
                out.push(value.to_string());
            }
            _ => {
                return Err(Error::Input(format!(
                    "{label}.{field} must hold distinct non-empty strings without surrounding whitespace"
                )));
            }
        }
    }
    Ok(out)
}

fn exact_package_name(name: &str) -> bool {
    !name.contains(['*', '?', '[', ']', ' '])
}

impl GlibcAllowlist {
    /// Reads the `[[npm_glibc]]` entries of a platform policy document.
    pub fn parse(policy: &str) -> Result<GlibcAllowlist> {
        let root: deser_value::Value = deser_toml::from_str(policy)
            .map_err(|error| Error::Input(format!("platform policy is not valid TOML: {error}")))?;
        let tables = match root.as_map().and_then(|root| root.get("npm_glibc")) {
            None => return Ok(GlibcAllowlist::default()),
            Some(value) => value
                .as_seq()
                .ok_or_else(|| Error::Input("npm_glibc must be an array of tables".to_string()))?,
        };
        let mut entries: Vec<Entry> = Vec::with_capacity(tables.len());
        let mut named = FxHashSet::default();
        for (index, table) in tables.iter().enumerate() {
            let label = format!("npm_glibc[{index}]");
            let map = table.as_map().ok_or_else(|| Error::Input(format!("{label} must be a table")))?;
            for i in 0..map.len() {
                if let Some((key, _)) = map.get_index(i)
                    && let Some(key) = key.as_str()
                    && !["packages", "targets", "consumers", "reason", "reassess"].contains(&key)
                {
                    return Err(Error::Input(format!("{label} has unknown field {key}")));
                }
            }
            let targets = list(map, "targets", &label)?
                .into_iter()
                .map(|id| {
                    GlibcTarget::from_id(&id).ok_or_else(|| {
                        Error::Input(format!(
                            "{label}.targets names {id}; only linux-x64-gnu and linux-arm64-gnu are allowed"
                        ))
                    })
                })
                .collect::<Result<Vec<_>>>()?;
            let entry = Entry {
                packages: list(map, "packages", &label)?,
                targets,
                consumers: list(map, "consumers", &label)?,
                reason: text(map, "reason", &label)?,
                reassess: text(map, "reassess", &label)?,
            };
            for package in &entry.packages {
                if !exact_package_name(package) {
                    return Err(Error::Input(format!("{label}.packages must name exact packages, not {package}")));
                }
                if !named.insert(package.clone()) {
                    return Err(Error::Input(format!("{label}.packages repeats {package}")));
                }
            }
            entries.push(entry);
        }
        Ok(GlibcAllowlist { entries })
    }

    /// The allowlist the fleet policy declares.
    pub fn fleet() -> Result<GlibcAllowlist> {
        GlibcAllowlist::parse(POLICY)
    }

    pub fn entries(&self) -> &[Entry] {
        &self.entries
    }

    /// The glibc targets `package` is acquired for in addition to the floor: those its entry
    /// names, on a cpu the configured Linux floor targets also serve, taking their Node version.
    pub fn targets_for(&self, package: &str, floor: &[Target]) -> Vec<Target> {
        let mut out = Vec::new();
        let Some(entry) = self.entries.iter().find(|entry| entry.packages.iter().any(|name| name == package)) else {
            return out;
        };
        for glibc in &entry.targets {
            let served = floor.iter().find(|target| matches!(target, Target::Linux(linux) if linux.cpu == glibc.cpu()));
            if let Some(served) = served {
                out.push(Target::Linux(LinuxTarget {
                    id: glibc.id().to_string(),
                    cpu: glibc.cpu().to_string(),
                    libc: "glibc".to_string(),
                    node: served.node().to_string(),
                }));
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ENTRY: &str = r#"
[[npm_glibc]]
packages = ["native-linux-x64-gnu"]
targets = ["linux-x64-gnu"]
consumers = ["joshuarli/stats"]
reason = "CI loads it on a glibc runner."
reassess = "Remove when the job runs in the musl image."
"#;

    fn without(field: &str) -> String {
        ENTRY.lines().filter(|line| !line.starts_with(field)).collect::<Vec<_>>().join("\n")
    }

    #[test]
    fn the_fleet_policy_parses_and_every_entry_is_reasoned() {
        let allowlist = GlibcAllowlist::fleet().unwrap();
        assert!(!allowlist.entries().is_empty());
        for entry in allowlist.entries() {
            assert!(!entry.reason.is_empty() && !entry.reassess.is_empty() && !entry.consumers.is_empty());
        }
    }

    #[test]
    fn an_entry_without_a_reason_or_reassess_condition_is_refused() {
        for field in ["reason", "reassess", "consumers", "packages", "targets"] {
            let error = GlibcAllowlist::parse(&without(field)).unwrap_err().to_string();
            assert!(error.contains(field), "{field}: {error}");
        }
        let blank = ENTRY.replace("CI loads it on a glibc runner.", "  ");
        assert!(GlibcAllowlist::parse(&blank).is_err());
    }

    #[test]
    fn an_entry_names_exact_packages_on_the_two_glibc_targets_only() {
        for (from, to, needle) in [
            ("native-linux-x64-gnu", "native-*", "exact"),
            ("linux-x64-gnu\"]", "mac-x64\"]", "only linux-x64-gnu"),
            ("linux-x64-gnu\"]", "linux-x64-musl\"]", "only linux-x64-gnu"),
        ] {
            let error = GlibcAllowlist::parse(&ENTRY.replace(from, to)).unwrap_err().to_string();
            assert!(error.contains(needle), "{error}");
        }
        assert!(GlibcAllowlist::parse(&format!("{ENTRY}{ENTRY}")).is_err());
        assert!(GlibcAllowlist::parse(&format!("{ENTRY}\nextra = 1")).is_err());
    }

    #[test]
    fn a_policy_without_the_table_allows_nothing() {
        assert_eq!(GlibcAllowlist::parse("version = 1\n").unwrap(), GlibcAllowlist::default());
    }

    #[test]
    fn targets_follow_the_listed_package_and_the_configured_linux_cpus() {
        let allowlist = GlibcAllowlist::parse(ENTRY).unwrap();
        let floor = Target::floor("26.12.0");
        let ids = |package| -> Vec<String> {
            allowlist.targets_for(package, &floor).iter().map(|target| target.id().to_string()).collect()
        };
        assert_eq!(ids("native-linux-x64-gnu"), ["linux-x64-gnu"]);
        assert!(ids("other-linux-x64-gnu").is_empty());
        let darwin_only: Vec<Target> = floor.into_iter().filter(|target| target.os() == "darwin").collect();
        assert!(allowlist.targets_for("native-linux-x64-gnu", &darwin_only).is_empty());
    }
}
