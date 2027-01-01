//! Locked Cargo client verification after the caller has validated the archive and pins.

use std::fs;
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use deser_value::{Kind, Value};
use stuff_url::Url;

use super::{Rejection, RejectionKind, Store, input, integrity};
use super::wirejson::json_string;

const DENIED_PROXY: &str = "http://127.0.0.1:1";

fn operation(message: impl Into<String>) -> Rejection {
    Rejection::new(RejectionKind::Operation, message)
}

/// Verify a project against already-validated `lock_content` and a sparse mirror.
/// `project_source` is a workspace directory or its Cargo.toml. No pins are read here.
pub fn verify(store: &Store, lock_content: &str, mirror_url: &str, project_source: &Path) -> Result<(), Rejection> {
    let cargo = std::env::var_os("CARGO").unwrap_or_else(|| "cargo".into());
    verify_using(store, lock_content, mirror_url, project_source, &cargo)
}

fn verify_using(store: &Store, lock_content: &str, mirror_url: &str, project_source: &Path, cargo: &std::ffi::OsStr) -> Result<(), Rejection> {
    let mirror = Url::parse(mirror_url).map_err(|error| input(format!("invalid mirror URL: {error}")))?;
    if !matches!(mirror.scheme(), "http" | "https") || !mirror.username().is_empty()
        || mirror.password().is_some() || mirror.query().is_some() || mirror.fragment().is_some()
        || !mirror.path().ends_with('/') || mirror_url.chars().any(char::is_control)
    {
        return Err(input("validate: mirror must be a credential-free HTTP(S) sparse URL ending in /"));
    }
    let source = std::path::absolute(project_source)
        .map_err(|error| input(format!("validate: invalid project path: {error}")))?;
    no_symlinks(&source)?;
    let metadata = fs::metadata(&source).map_err(|error| input(format!("validate: project not found {}: {error}", source.display())))?;
    let source_dir = if metadata.is_dir() {
        source.as_path()
    } else if metadata.is_file() && source.file_name().is_some_and(|name| name == "Cargo.toml") {
        source.parent().ok_or_else(|| input("validate: manifest has no parent"))?
    } else {
        return Err(input("validate: project must be a directory or Cargo.toml"));
    };
    let manifest = source_dir.join("Cargo.toml");
    let lock = source_dir.join("Cargo.lock");
    for path in [&manifest, &lock] {
        no_symlinks(path)?;
        if !fs::metadata(path).is_ok_and(|metadata| metadata.is_file()) {
            return Err(input(format!("validate: required file not found: {}", path.display())));
        }
    }
    let original = fs::read(&lock).map_err(|error| operation(format!("could not read {}: {error}", lock.display())))?;
    if original != lock_content.as_bytes() {
        return Err(integrity("validate: project Cargo.lock differs from imported pins lock_content"));
    }
    let state = fs::canonicalize(store.state_dir()).map_err(|error| operation(format!("could not access state: {error}")))?;
    let source_dir = fs::canonicalize(source_dir).map_err(|error| operation(format!("could not access project: {error}")))?;
    if state.starts_with(&source_dir) {
        return Err(input("validate: state directory must be outside the project"));
    }
    // Cargo discovers configuration from its working directory, not the manifest.
    // Run at the filesystem root so no project or state ancestors are consulted.
    let working_dir = state.ancestors().last().ok_or_else(|| input("validate: state has no filesystem root"))?;
    for name in ["config", "config.toml"] {
        if working_dir.join(".cargo").join(name).exists() {
            return Err(input("validate: filesystem root has Cargo configuration"));
        }
    }
    let mut scratch = Scratch::create(&state)?;
    let result = (|| {
        // Stop Cargo's implicit workspace search at this private boundary.
        fs::write(scratch.0.join("Cargo.toml"), "[workspace]\nexclude = [\"proj\"]\n")
            .map_err(|error| operation(format!("could not write workspace boundary: {error}")))?;
        let project = scratch.0.join("proj");
        copy_project(&source_dir, &project, &project)?;
        if fs::read(project.join("Cargo.lock")).map_err(|error| operation(format!("could not read copied lock: {error}")))? != original {
            return Err(integrity("validate: copied Cargo.lock differs from imported pins lock_content"));
        }
        let home = scratch.0.join("home");
        let cargo_home = scratch.0.join("cargo-home");
        fs::create_dir(&home).and_then(|_| fs::create_dir(&cargo_home))
            .map_err(|error| operation(format!("could not create isolated Cargo home: {error}")))?;
        let config = format!("[source.crates-io]\nreplace-with = \"mycrates-mirror\"\n\n[source.mycrates-mirror]\nregistry = {}\n", json_string(&format!("sparse+{}", mirror.as_str())));
        fs::write(cargo_home.join("config.toml"), config).map_err(|error| operation(format!("could not write Cargo config: {error}")))?;
        for (label, args) in [
            ("cargo metadata --locked", &["metadata", "--locked", "--format-version", "1"][..]),
            ("cargo fetch --locked", &["fetch", "--locked"][..]),
        ] {
            let mut command = Command::new(cargo);
            command.env_clear();
            for name in ["PATH", "RUSTUP_HOME", "RUSTUP_TOOLCHAIN", "SYSTEMROOT"] {
                if let Some(value) = std::env::var_os(name) { command.env(name, value); }
            }
            // rustup's proxies find their toolchains through HOME, which is replaced below.
            if std::env::var_os("RUSTUP_HOME").is_none() && let Some(home) = std::env::home_dir() {
                command.env("RUSTUP_HOME", home.join(".rustup"));
            }
            command.env("HOME", &home).env("CARGO_HOME", &cargo_home)
                .env("TMPDIR", &scratch.0).env("CARGO_TARGET_DIR", scratch.0.join("target"))
                .env("CARGO_TERM_COLOR", "never").env("CARGO_HTTP_PROXY", DENIED_PROXY)
                .env("HTTP_PROXY", DENIED_PROXY).env("HTTPS_PROXY", DENIED_PROXY)
                .env("ALL_PROXY", DENIED_PROXY).env("http_proxy", DENIED_PROXY)
                .env("https_proxy", DENIED_PROXY).env("all_proxy", DENIED_PROXY)
                .env("NO_PROXY", "127.0.0.1,localhost,::1").env("no_proxy", "127.0.0.1,localhost,::1")
                .env("GIT_CONFIG_NOSYSTEM", "1").env("GIT_TERMINAL_PROMPT", "0")
                .env("CARGO_NET_GIT_FETCH_WITH_CLI", "true").env("GIT_ALLOW_PROTOCOL", "http:https")
                .env("GIT_SSH_COMMAND", "false").env("GIT_PROXY_COMMAND", "false")
                .env("RUSTUP_AUTO_INSTALL", "0")
                .current_dir(working_dir).args(args).arg("--manifest-path").arg(project.join("Cargo.toml"))
                .stdin(Stdio::null());
            let output = command.output().map_err(|error| operation(format!("failed to run {label}: {error}")))?;
            if !output.status.success() {
                return Err(Rejection::new(RejectionKind::Network, format!("{label} failed: {}", String::from_utf8_lossy(&output.stderr))));
            }
        }
        if fs::read(project.join("Cargo.lock")).map_err(|error| operation(format!("could not read verified lock: {error}")))? != original {
            return Err(integrity("Cargo.lock modified during verification"));
        }
        Ok(())
    })();
    let cleanup = fs::remove_dir_all(&scratch.0)
        .map_err(|error| operation(format!("could not remove validation scratch {}: {error}", scratch.0.display())));
    if cleanup.is_ok() { scratch.1 = false; }
    match (result, cleanup) {
        (Ok(()), result) => result,
        (Err(error), Ok(())) => Err(error),
        (Err(error), Err(cleanup)) => Err(Rejection { kind: error.kind, detail: format!("{}; {}", error.detail, cleanup.detail) }),
    }
}

fn no_symlinks(path: &Path) -> Result<(), Rejection> {
    let mut current = PathBuf::new();
    for component in path.components() {
        current.push(component);
        let metadata = fs::symlink_metadata(&current).map_err(|error| input(format!("validate: cannot inspect {}: {error}", current.display())))?;
        if metadata.file_type().is_symlink() {
            return Err(input(format!("validate: refusing symlink: {}", current.display())));
        }
    }
    Ok(())
}

fn copy_project(source: &Path, dest: &Path, root: &Path) -> Result<(), Rejection> {
    fs::create_dir(dest).map_err(|error| operation(format!("could not create {}: {error}", dest.display())))?;
    let entries = fs::read_dir(source).map_err(|error| operation(format!("could not read {}: {error}", source.display())))?;
    for entry in entries {
        let entry = entry.map_err(|error| operation(format!("could not read project entry: {error}")))?;
        let name = entry.file_name();
        if ["target", ".git", ".work"].iter().any(|skip| name == *skip) { continue; }
        let path = entry.path();
        let kind = entry.file_type().map_err(|error| operation(format!("could not inspect {}: {error}", path.display())))?;
        if kind.is_symlink() { return Err(input(format!("validate: refusing to copy symlink: {}", path.display()))); }
        if name == ".cargo" && kind.is_dir() && (path.join("config").exists() || path.join("config.toml").exists()) {
            return Err(input(format!("validate: refusing project Cargo configuration: {}", path.display())));
        }
        let target = dest.join(&name);
        if kind.is_dir() {
            copy_project(&path, &target, root)?;
        } else if kind.is_file() {
            fs::copy(&path, &target).map_err(|error| operation(format!("could not copy {}: {error}", path.display())))?;
            if name == "Cargo.toml" { check_manifest(&target, root)?; }
        } else {
            return Err(input(format!("validate: refusing special file: {}", path.display())));
        }
    }
    Ok(())
}

fn check_manifest(path: &Path, root: &Path) -> Result<(), Rejection> {
    let text = fs::read_to_string(path).map_err(|error| operation(format!("could not read {}: {error}", path.display())))?;
    let value: Value = deser_toml::from_str(&text).map_err(|error| input(format!("invalid manifest {}: {error}", path.display())))?;
    check_manifest_values(&value, path.parent().unwrap_or(root), root)
}

fn check_manifest_values(value: &Value, base: &Path, root: &Path) -> Result<(), Rejection> {
    match value.kind() {
        Kind::Map(map) => for (key, value) in map.iter() {
            let key = key.as_str().unwrap_or_default();
            if ["path", "workspace", "build", "readme", "license-file", "members", "default-members", "exclude"].contains(&key) {
                check_paths(value, base, root)?;
            }
            check_manifest_values(value, base, root)?;
        },
        Kind::Seq(seq) => for value in seq.iter() { check_manifest_values(value, base, root)?; },
        _ => {}
    }
    Ok(())
}

fn check_paths(value: &Value, base: &Path, root: &Path) -> Result<(), Rejection> {
    if let Some(path) = value.as_str() {
        // A glob can match zero components, so lexical depth is not a safe
        // bound for a later `..` (for example, `**/../outside`).
        if path.contains(['*', '?', '[']) && Path::new(path).components().any(|part| part == Component::ParentDir) {
            return Err(input(format!("validate: manifest glob may escape project: {path}")));
        }
        let mut current = base.to_path_buf();
        for component in Path::new(path).components() {
            match component {
                Component::CurDir => {},
                Component::Normal(part) => current.push(part),
                Component::ParentDir if current != root => { current.pop(); },
                _ => return Err(input(format!("validate: manifest path escapes project: {path}"))),
            }
        }
    } else if let Some(seq) = value.as_seq() {
        for value in seq.iter() { check_paths(value, base, root)?; }
    }
    Ok(())
}

struct Scratch(PathBuf, bool);
impl Scratch {
    fn create(state: &Path) -> Result<Self, Rejection> {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let nanos = SystemTime::now().duration_since(UNIX_EPOCH).unwrap_or_default().as_nanos();
        for _ in 0..100 {
            let path = state.join(format!(".validate_tmp_{}_{}_{}", std::process::id(), nanos, NEXT.fetch_add(1, Ordering::Relaxed)));
            let mut builder = fs::DirBuilder::new();
            #[cfg(unix)]
            { use std::os::unix::fs::DirBuilderExt; builder.mode(0o700); }
            match builder.create(&path) {
                Ok(()) => return Ok(Self(path, true)),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(error) => return Err(operation(format!("could not create validation scratch: {error}"))),
            }
        }
        Err(operation("could not allocate validation scratch"))
    }
}
impl Drop for Scratch {
    fn drop(&mut self) { if self.1 { let _ = fs::remove_dir_all(&self.0); } }
}

#[cfg(test)]
mod tests {
    use super::*;

    const LOCK: &str = "# This file is automatically @generated by Cargo.\n# It is not intended for manual editing.\nversion = 4\n\n[[package]]\nname = \"probe\"\nversion = \"0.1.0\"\n";
    const MANIFEST: &str = "[package]\nname = \"probe\"\nversion = \"0.1.0\"\nedition = \"2021\"\n";
    const MIRROR: &str = "http://127.0.0.1:1/index/";

    struct Fixture {
        _tmp: tempfile::TempDir,
        project: PathBuf,
        store: Store,
    }
    impl Fixture {
        fn new() -> Self {
            let tmp = tempfile::tempdir().unwrap();
            let project = tmp.path().join("project");
            let state = tmp.path().join("state");
            fs::create_dir(&project).unwrap();
            fs::create_dir(&state).unwrap();
            fs::create_dir(project.join("src")).unwrap();
            fs::write(project.join("src/lib.rs"), "pub fn f() {}\n").unwrap();
            fs::write(project.join("Cargo.toml"), MANIFEST).unwrap();
            fs::write(project.join("Cargo.lock"), LOCK).unwrap();
            Self { _tmp: tmp, project, store: Store::new(state) }
        }
        fn verify(&self) -> Result<(), Rejection> { verify(&self.store, LOCK, MIRROR, &self.project) }
        fn clean(&self) { assert_eq!(fs::read_dir(self.store.state_dir()).unwrap().count(), 0); }
    }

    #[test]
    fn real_cargo_verifies_no_dependency_project_and_preserves_lock() {
        let f = Fixture::new();
        f.verify().unwrap();
        verify(&f.store, LOCK, MIRROR, &f.project.join("Cargo.toml")).unwrap();
        assert_eq!(fs::read_to_string(f.project.join("Cargo.lock")).unwrap(), LOCK);
        f.clean();
    }

    #[test]
    fn real_cargo_verifies_a_workspace_with_a_local_member() {
        let f = Fixture::new();
        let member = f.project.join("member");
        fs::create_dir(&member).unwrap();
        fs::rename(f.project.join("src"), member.join("src")).unwrap();
        fs::write(member.join("Cargo.toml"), MANIFEST).unwrap();
        fs::write(f.project.join("Cargo.toml"), "[workspace]\nmembers = [\"member\"]\nresolver = \"2\"\n").unwrap();
        f.verify().unwrap();
        f.clean();
    }

    #[test]
    fn changed_lock_and_missing_manifest_are_rejected() {
        let f = Fixture::new();
        fs::write(f.project.join("Cargo.lock"), format!("{LOCK}# drift\n")).unwrap();
        assert_eq!(f.verify().unwrap_err().kind, RejectionKind::Integrity);
        fs::write(f.project.join("Cargo.lock"), LOCK).unwrap();
        fs::remove_file(f.project.join("Cargo.toml")).unwrap();
        assert_eq!(f.verify().unwrap_err().kind, RejectionKind::Input);
        f.clean();
    }

    #[cfg(unix)]
    #[test]
    fn symlinks_special_files_and_copy_failures_are_rejected_and_cleaned() {
        use std::os::unix::fs::symlink;
        use std::os::unix::net::UnixListener;
        let f = Fixture::new();
        symlink(f.store.state_dir(), f.project.join("escape")).unwrap();
        assert!(f.verify().unwrap_err().detail.contains("symlink"));
        fs::remove_file(f.project.join("escape")).unwrap();
        let _socket = UnixListener::bind(f.project.join("socket")).unwrap();
        assert!(f.verify().unwrap_err().detail.contains("special file"));
        f.clean();
    }

    #[test]
    fn rejects_escaping_manifests_configuration_and_unsafe_urls() {
        let f = Fixture::new();
        fs::write(f.project.join("Cargo.toml"), format!("{MANIFEST}\n[dependencies]\noutside = {{ path = \"../../outside\" }}\n")).unwrap();
        assert!(f.verify().unwrap_err().detail.contains("escapes project"));
        fs::write(f.project.join("Cargo.toml"), format!("{MANIFEST}workspace = \"../..\"\n")).unwrap();
        assert!(f.verify().unwrap_err().detail.contains("escapes project"));
        fs::write(f.project.join("Cargo.toml"), "[workspace]\nmembers = [\"**/../outside\"]\n").unwrap();
        assert!(f.verify().unwrap_err().detail.contains("glob may escape"));
        fs::write(f.project.join("Cargo.toml"), MANIFEST).unwrap();
        fs::create_dir(f.project.join(".cargo")).unwrap();
        fs::write(f.project.join(".cargo/config.toml"), "[net]\noffline = true\n").unwrap();
        assert!(f.verify().unwrap_err().detail.contains("configuration"));
        for url in ["http://user:secret@localhost/index/", "file:///tmp/index/", "http://localhost/index/\n", "http://localhost/index/?x=y"] {
            assert_eq!(verify(&f.store, LOCK, url, &f.project).unwrap_err().kind, RejectionKind::Input);
        }
        f.clean();
    }

    #[test]
    fn copy_io_error_is_an_operation_rejection() {
        let f = Fixture::new();
        let destination = f._tmp.path().join("failed-copy");
        let error = copy_project(&f._tmp.path().join("missing"), &destination, &destination).unwrap_err();
        assert_eq!(error.kind, RejectionKind::Operation);
        f.clean();
    }

    #[test]
    fn cargo_failure_is_network_rejection_and_cleans_scratch() {
        let f = Fixture::new();
        fs::write(f.project.join("Cargo.toml"), format!("{MANIFEST}\n[dependencies]\nmissing = \"1\"\n")).unwrap();
        assert_eq!(f.verify().unwrap_err().kind, RejectionKind::Network);
        f.clean();
    }

    #[cfg(unix)]
    #[test]
    fn mirror_url_is_encoded_in_the_cargo_configuration() {
        use std::os::unix::fs::PermissionsExt;
        let f = Fixture::new();
        let fake = f._tmp.path().join("cargo-config-check");
        fs::write(&fake, "#!/bin/sh\ngrep -F 'sparse+http://127.0.0.1:1/a%22b/' \"$CARGO_HOME/config.toml\" >/dev/null\n").unwrap();
        fs::set_permissions(&fake, fs::Permissions::from_mode(0o700)).unwrap();
        verify_using(&f.store, LOCK, "http://127.0.0.1:1/a\"b/", &f.project, fake.as_os_str()).unwrap();
        f.clean();
    }

    #[cfg(unix)]
    #[test]
    fn configured_cargo_cannot_change_lock_or_receive_ambient_credentials() {
        use std::os::unix::fs::PermissionsExt;
        let f = Fixture::new();
        let fake = f._tmp.path().join("cargo-fake");
        fs::write(&fake, "#!/bin/sh\n[ -z \"${CARGO_REGISTRY_TOKEN-}\" ] || exit 9\n[ \"$CARGO_HTTP_PROXY\" = http://127.0.0.1:1 ] || exit 8\nfor arg do manifest=$arg; done\nprintf '\\n# changed\\n' >> \"$(dirname \"$manifest\")/Cargo.lock\"\n").unwrap();
        fs::set_permissions(&fake, fs::Permissions::from_mode(0o700)).unwrap();
        assert_eq!(verify_using(&f.store, LOCK, MIRROR, &f.project, fake.as_os_str()).unwrap_err().kind, RejectionKind::Integrity);
        assert_eq!(fs::read_to_string(f.project.join("Cargo.lock")).unwrap(), LOCK);
        f.clean();
    }
}
