use std::path::Path;

use mymirror::manifest::Manifest;

#[test]
fn the_manifest_pins_the_node_archives_that_setup_dev_installs() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let lock = std::fs::read_to_string(root.join("fleet/policy/tools-lock.toml")).unwrap();
    let node = lock.split("[tools.node]\n").nth(1).unwrap();
    let version = node.lines().find_map(|line| line.strip_prefix("version = \"")?.strip_suffix('"')).unwrap();
    let manifest = Manifest::parse(&std::fs::read_to_string(root.join("mirror/manifest.toml")).unwrap()).unwrap();

    for arch in ["x64", "arm64"] {
        let id = format!("node-v{version}-linux-{arch}");
        let artifact = manifest.artifacts.iter().find(|artifact| artifact.id == id);
        let url = artifact.unwrap_or_else(|| panic!("mirror/manifest.toml has no {id}")).url.as_str();
        assert_eq!(url, format!("https://nodejs.org/dist/v{version}/{id}.tar.xz"));
    }
}
