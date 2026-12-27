#![forbid(unsafe_code)]

use std::os::unix::fs::PermissionsExt as _;
use std::path::Path;
use std::process::{Command, Output};

fn import_with_oras(version: &str) -> Output {
    let work = tempfile::tempdir().unwrap();
    let layout = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/fixtures/oci/layout");
    let oras = work.path().join("oras");
    // `oras cp --to-oci-layout REFERENCE DIR:TAG`
    let script = format!(
        "#!/bin/sh\nif [ \"$1\" = version ]; then echo 'Version:        {version}'; exit; fi\nfor last; do :; done\ncp -R '{}'/. \"${{last%:*}}\"\n",
        layout.display()
    );
    std::fs::write(&oras, script).unwrap();
    std::fs::set_permissions(&oras, std::fs::Permissions::from_mode(0o755)).unwrap();
    Command::new(env!("CARGO_BIN_EXE_myoci"))
        .args(["import", "--from", "registry.example/app:stable", "--repository", "example/app", "--state-dir"])
        .arg(work.path().join("state"))
        .env("ORAS", &oras)
        .output()
        .unwrap()
}

#[test]
fn the_pinned_oras_is_accepted_from_any_packager() {
    for version in ["1.3.6", "1.3.6+packager"] {
        let output = import_with_oras(version);
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(output.status.success(), "{version}: {stderr}");
        assert!(String::from_utf8_lossy(&output.stdout).contains("as example/app:stable"), "{version}");
    }
}

#[test]
fn another_oras_is_refused_with_a_command_that_installs_the_pinned_one() {
    for version in ["1.3.60", "1.4.0", "1.4.0+packager"] {
        let output = import_with_oras(version);
        assert!(!output.status.success(), "{version}");
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(stderr.contains(&format!("found {version}")), "{stderr}");
        assert!(stderr.contains("go install oras.land/oras/cmd/oras@v1.3.6"), "{stderr}");
    }
}
