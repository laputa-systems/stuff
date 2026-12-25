#![forbid(unsafe_code)]

/// The oldest macOS release, as (major, minor), that acquired and built macOS packages may require.
pub const MACOS_DEPLOYMENT_TARGET: (u64, u64) = (27, 0);

/// A host platform in the fleet platform floor, the only platforms the registries acquire packages for.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Host {
    LinuxX86_64Musl,
    LinuxAarch64Musl,
    DarwinAarch64,
}

impl Host {
    pub const FLOOR: [Host; 3] = [Host::LinuxX86_64Musl, Host::LinuxAarch64Musl, Host::DarwinAarch64];

    pub fn os(self) -> &'static str {
        match self {
            Host::LinuxX86_64Musl | Host::LinuxAarch64Musl => "linux",
            Host::DarwinAarch64 => "darwin",
        }
    }

    pub fn arch(self) -> &'static str {
        match self {
            Host::LinuxX86_64Musl => "x86_64",
            Host::LinuxAarch64Musl | Host::DarwinAarch64 => "aarch64",
        }
    }

    pub fn abi(self) -> Option<&'static str> {
        match self {
            Host::LinuxX86_64Musl | Host::LinuxAarch64Musl => Some("musl"),
            Host::DarwinAarch64 => None,
        }
    }

    /// The OCI `os/architecture[/variant]` spellings that select this host in an image index.
    pub fn oci_platforms(self) -> &'static [&'static str] {
        match self {
            Host::LinuxX86_64Musl => &["linux/amd64"],
            Host::LinuxAarch64Musl => &["linux/arm64", "linux/arm64/v8"],
            Host::DarwinAarch64 => &["darwin/arm64"],
        }
    }

    pub fn from_oci_platform(platform: &str) -> Option<Host> {
        Host::FLOOR.into_iter().find(|host| host.oci_platforms().contains(&platform))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use deser_value::Value;

    const POLICY: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../fleet/policy/platforms.toml");

    fn strings(value: Option<&Value>, field: &str) -> Vec<String> {
        let seq = value.and_then(|value| value.as_seq()).unwrap_or_else(|| panic!("{field} must be an array"));
        seq.iter()
            .map(|item| item.as_str().unwrap_or_else(|| panic!("{field} must hold strings")).to_string())
            .collect()
    }

    fn policy() -> Value {
        let text = std::fs::read_to_string(POLICY).unwrap_or_else(|error| panic!("{POLICY}: {error}"));
        deser_toml::from_str(&text).unwrap_or_else(|error| panic!("{POLICY}: {error}"))
    }

    #[test]
    fn the_floor_names_exactly_the_policy_hosts() {
        let policy = policy();
        let hosts = policy.as_map().and_then(|root| root.get("host")).and_then(|hosts| hosts.as_seq()).expect("[[host]] tables");
        let mut matched = Vec::new();
        for entry in hosts.iter() {
            let entry = entry.as_map().expect("a [[host]] table");
            let arch = strings(entry.get("arch"), "host.arch");
            let os = strings(entry.get("os"), "host.os");
            let abi = strings(entry.get("abi"), "host.abi");
            let found: Vec<Host> = Host::FLOOR
                .into_iter()
                .filter(|host| {
                    arch.iter().any(|name| name == host.arch())
                        && os.iter().any(|name| name == host.os())
                        && abi.iter().map(String::as_str).eq(host.abi())
                })
                .collect();
            assert_eq!(found.len(), 1, "policy host {arch:?} {os:?} {abi:?} matches {found:?}");
            matched.push(found[0]);
        }
        matched.sort();
        let mut floor = Host::FLOOR.to_vec();
        floor.sort();
        assert_eq!(matched, floor);
    }

    #[test]
    fn the_macos_deployment_target_is_the_policy_value() {
        let policy = policy();
        let recorded = policy.as_map().and_then(|root| root.get("macos_deployment_target")).and_then(|value| value.as_str());
        let (major, minor) = MACOS_DEPLOYMENT_TARGET;
        assert_eq!(recorded, Some(format!("{major}.{minor}").as_str()));
    }

    #[test]
    fn the_floor_oci_platforms_are_the_policy_platform_pairs() {
        let policy = policy();
        let mut pairs = strings(policy.as_map().and_then(|root| root.get("platform_pairs")), "platform_pairs");
        pairs.sort();
        let mut ours: Vec<String> = Host::FLOOR.iter().flat_map(|host| host.oci_platforms()).map(|platform| platform.to_string()).collect();
        ours.sort();
        assert_eq!(ours, pairs);
    }

    #[test]
    fn excluded_oci_platforms_are_outside_the_floor() {
        assert_eq!(Host::from_oci_platform("linux/amd64"), Some(Host::LinuxX86_64Musl));
        assert_eq!(Host::from_oci_platform("linux/arm64/v8"), Some(Host::LinuxAarch64Musl));
        assert_eq!(Host::from_oci_platform("darwin/arm64"), Some(Host::DarwinAarch64));
        for platform in ["windows/amd64", "darwin/amd64", "linux/386", "linux/arm/v7", "linux/amd64/v3", "linux/riscv64", "linux/s390x"] {
            assert_eq!(Host::from_oci_platform(platform), None, "{platform}");
        }
    }
}
