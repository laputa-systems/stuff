//! Versioned lockfile imports and the shared on-disk pins model.

use std::path::{Path, PathBuf};

use deser_value::{Kind, Map, Seq, Value};

use super::{Store, fs, input, message_of, operation, pretty, read_dir, store_error, write_file_durable};
use super::super::{Rejection, integrity, mirror, names, semver::Version};
use crate::publish::PublishError;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pin {
    pub name: String,
    pub version: String,
    pub checksum: String,
    pub source: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Pins {
    pub project: Option<String>,
    pub lock_path: Option<String>,
    pub lock_content: Option<String>,
    pub unsupported: Vec<String>,
    pub registry: Vec<Pin>,
}

impl Pins {
    pub fn from_value(value: &Value) -> Result<Self, Rejection> {
        let map = value.as_map().ok_or_else(|| input("not an object"))?;
        let optional = |key: &str| -> Result<Option<String>, Rejection> {
            match map.get(key) {
                None => Ok(None),
                Some(value) if matches!(value.kind(), Kind::Null) => Ok(None),
                Some(value) => value.as_str().map(|s| Some(s.to_string()))
                    .ok_or_else(|| input("a field has the wrong type")),
            }
        };
        let mut registry = Vec::new();
        if let Some(value) = map.get("registry") {
            let entries = value.as_seq().ok_or_else(|| input("bad registry pin list"))?;
            for entry in entries {
                let fields = entry.as_map().ok_or_else(|| input("bad registry pin"))?;
                let field = |key: &str| -> Result<String, Rejection> {
                    fields.get(key).and_then(|v| v.as_str()).map(str::to_string)
                        .ok_or_else(|| input(format!("bad registry pin ({key})")))
                };
                registry.push(Pin { name: field("name")?, version: field("version")?,
                    checksum: field("checksum")?, source: field("source")? });
            }
        }
        let mut unsupported = Vec::new();
        if let Some(value) = map.get("unsupported") {
            for item in value.as_seq().ok_or_else(|| input("unsupported must be an array"))? {
                unsupported.push(item.as_str().ok_or_else(|| input("unsupported source must be a string"))?.to_string());
            }
        }
        Ok(Self { project: optional("project")?, lock_path: optional("lock_path")?,
            lock_content: optional("lock_content")?, registry, unsupported })
    }

    pub fn to_value(&self) -> Value {
        let mut map = Map::new();
        for (key, value) in [("project", &self.project), ("lock_path", &self.lock_path),
            ("lock_content", &self.lock_content)] {
            if let Some(value) = value { map.insert(key, value.clone()); }
        }
        let registry: Vec<Value> = self.registry.iter().map(|pin| {
            let mut fields = Map::new();
            fields.insert("name", pin.name.clone());
            fields.insert("version", pin.version.clone());
            fields.insert("checksum", pin.checksum.clone());
            fields.insert("source", pin.source.clone());
            Value::from(Kind::Map(fields))
        }).collect();
        map.insert("registry", Kind::Seq(Seq::from(registry)));
        let unsupported: Vec<Value> = self.unsupported.iter().map(|s| Value::from(s.clone())).collect();
        map.insert("unsupported", Kind::Seq(Seq::from(unsupported)));
        Value::from(Kind::Map(map))
    }
}

/// Read a pins file. Path-derived components must be validated before using the result.
pub fn read_pins(path: &Path) -> Result<Pins, Rejection> {
    let text = fs::read_to_string(path).map_err(|e| input(format!("failed to read {}: {e}", path.display())))?;
    let value: Value = deser_json::from_str(&text).map_err(|e| input(format!("failed to parse {}: {e}", path.display())))?;
    Pins::from_value(&value).map_err(|e| input(format!("failed to parse {}: {}", path.display(), message_of(&e))))
}

/// Atomically replace a pins file. The caller must hold the store lock for mutations.
pub fn write_pins(path: &Path, pins: &Pins) -> Result<(), Rejection> {
    write_file_durable(path, pretty(&pins.to_value()).as_bytes()).map_err(store_error)
}

fn component(value: &str) -> bool {
    !value.is_empty() && value != "." && value != ".."
        && !value.chars().any(|c| c == '/' || c == '\\' || c == '\0')
}

fn validate_pin(pin: &Pin) -> Result<(), Rejection> {
    names::validate_crate_name(&pin.name)?;
    Version::parse(&pin.version)?;
    if !component(&pin.checksum) { return Err(input("invalid pin checksum")); }
    Ok(())
}

fn pin_files(store: &Store) -> Result<Vec<PathBuf>, Rejection> {
    let dir = store.pins_dir();
    if !dir.exists() { return Ok(Vec::new()); }
    let mut files: Vec<_> = read_dir(&dir)?.into_iter().map(|entry| entry.path())
        .filter(|path| path.extension().is_some_and(|ext| ext == "json")).collect();
    files.sort();
    Ok(files)
}

/// Import one Cargo.lock while holding the store's exclusive mutation lock.
/// The returned report includes the final newline, as printed by the reference CLI.
pub fn import_lock(store: &Store, path: &Path, project: Option<&str>) -> Result<String, Rejection> {
    let text = fs::read_to_string(path).map_err(|e| input(format!("could not read {}: {e}", path.display())))?;
    let (registry, unsupported) = mirror::parse_lockfile_pins(&text).map_err(|e| match e {
        PublishError::Integrity(message) => integrity(message),
        PublishError::Usage(message) => input(message),
        other => operation(other.to_string()),
    })?;
    let derived = path.parent().and_then(Path::file_name).and_then(|s| s.to_str()).unwrap_or("");
    let project = project.filter(|s| !s.is_empty()).unwrap_or(derived);
    let project = if project.is_empty() || project == ".." { "default" } else { project };
    if !component(project) { return Err(input(format!("invalid project name '{project}'"))); }
    for pin in &registry { validate_pin(pin)?; }
    let pins = Pins { project: Some(project.to_string()), lock_path: Some(path.to_string_lossy().into_owned()),
        lock_content: Some(text), registry, unsupported };
    store.with_lock(|| {
        store.assert_current_format()?;
        write_pins(&store.pins_dir().join(format!("{project}.json")), &pins)
    })?;
    let mut report = format!("imported {} registry packages for project '{project}'\n", pins.registry.len());
    if !pins.unsupported.is_empty() {
        report.push_str(&format!("warning: {} unsupported non-crates.io sources:\n", pins.unsupported.len()));
        for item in &pins.unsupported { report.push_str(&format!("  {item}\n")); }
    }
    Ok(report)
}

/// List missing pin artifacts, sorted and deduplicated like the reference planner.
pub fn plan(store: &Store) -> Result<Vec<mirror::LockedCrate>, Rejection> {
    store.assert_current_format()?;
    let mut needed = Vec::new();
    for path in pin_files(store)? {
        for pin in read_pins(&path)?.registry {
            validate_pin(&pin)?;
            let record = store.upstream_dir().join(names::lower_name(&pin.name)).join(format!("{}.json", pin.version));
            if !record.exists() || !store.blob_path(&pin.checksum).exists() {
                let item = mirror::LockedCrate { name: pin.name, version: pin.version, checksum: pin.checksum };
                if !needed.contains(&item) { needed.push(item); }
            }
        }
    }
    needed.sort_by(|a, b| (&a.name, &a.version).cmp(&(&b.name, &b.version)));
    Ok(needed)
}

/// Diagnose unsupported sources and missing blobs without modifying the state.
pub fn doctor(store: &Store) -> Result<String, Rejection> {
    if !store.state_dir().exists() {
        return Ok(format!("doctor: state directory does not exist at {}\n", store.state_dir().display()));
    }
    store.assert_current_format()?;
    let mut report = String::new();
    let mut issues = 0;
    for path in pin_files(store)? {
        let pins = read_pins(&path)?;
        let project = pins.project.as_deref().filter(|s| !s.is_empty()).map(str::to_string)
            .unwrap_or_else(|| path.display().to_string());
        if !pins.unsupported.is_empty() {
            report.push_str(&format!("project '{project}' has {} unsupported sources:\n", pins.unsupported.len()));
            for item in &pins.unsupported {
                report.push_str(&format!("  [unsupported] {item}\n"));
                issues += 1;
            }
        }
        for pin in &pins.registry {
            validate_pin(pin)?;
            if !store.blob_path(&pin.checksum).exists() {
                report.push_str(&format!("  [missing blob] {} {} ({})\n", pin.name, pin.version, pin.checksum));
                issues += 1;
            }
        }
    }
    if issues == 0 { report.push_str("doctor: system healthy, no missing artifacts or unsupported sources detected\n"); }
    else { report.push_str(&format!("doctor: detected {issues} issues\n")); }
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::super::RejectionKind;

    const SOURCE: &str = "registry+https://github.com/rust-lang/crates.io-index";

    fn lock() -> String {
        format!("version = 4\n\
[[package]]\nname = \"zeta\"\nversion = \"1.0.0\"\nsource = \"{SOURCE}\"\nchecksum = \"abc\"\n\
[[package]]\nname = \"alpha\"\nversion = \"2.0.0\"\nsource = \"registry+https://index.crates.io/\"\nchecksum = \"def\"\n\
[[package]]\nname = \"fork\"\nversion = \"1.0.0\"\nsource = \"git+https://example.invalid/fork\"\n\
[[package]]\nname = \"local\"\nversion = \"1.0.0\"\n")
    }

    #[test]
    fn import_shared_plan_doctor_and_atomic_replace() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::new(dir.path().join("state"));
        let path = dir.path().join("Cargo.lock");
        fs::write(&path, lock()).unwrap();
        let expected = "imported 2 registry packages for project 'one'\nwarning: 1 unsupported non-crates.io sources:\n  git: fork 1.0.0\n";
        assert_eq!(import_lock(&store, &path, Some("one")).unwrap(), expected);
        import_lock(&store, &path, Some("two")).unwrap();
        let pins = read_pins(&store.pins_dir().join("one.json")).unwrap();
        assert_eq!(pins.lock_content.as_deref(), Some(lock().as_str()));
        assert_eq!(pins.registry[0].source, SOURCE);
        assert_eq!(pins.registry[1].source, "registry+https://index.crates.io/");
        assert_eq!(Pins::from_value(&pins.to_value()).unwrap(), pins);
        let items = plan(&store).unwrap();
        assert_eq!(items.iter().map(|p| p.name.as_str()).collect::<Vec<_>>(), ["alpha", "zeta"]);
        assert_eq!(doctor(&store).unwrap(), "project 'one' has 1 unsupported sources:\n  [unsupported] git: fork 1.0.0\n  [missing blob] zeta 1.0.0 (abc)\n  [missing blob] alpha 2.0.0 (def)\nproject 'two' has 1 unsupported sources:\n  [unsupported] git: fork 1.0.0\n  [missing blob] zeta 1.0.0 (abc)\n  [missing blob] alpha 2.0.0 (def)\ndoctor: detected 6 issues\n");
        fs::create_dir_all(store.upstream_dir().join("alpha")).unwrap();
        fs::write(store.upstream_dir().join("alpha/2.0.0.json"), "{}").unwrap();
        fs::write(store.blob_path("def"), b"fixture").unwrap();
        assert_eq!(plan(&store).unwrap().len(), 1);
        fs::write(&path, "version = 3\n").unwrap();
        import_lock(&store, &path, Some("one")).unwrap();
        assert!(read_pins(&store.pins_dir().join("one.json")).unwrap().registry.is_empty());
        assert!(store.pins_dir().read_dir().unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".tmp")));
    }

    #[test]
    fn corruption_and_unsafe_components_fail_closed() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::new(dir.path().join("state"));
        let path = dir.path().join("Cargo.lock");
        fs::write(&path, lock()).unwrap();
        assert!(import_lock(&store, &path, Some("../escape")).is_err());
        import_lock(&store, &path, Some("project")).unwrap();
        let pins_path = store.pins_dir().join("project.json");
        for text in ["not json", r#"{"registry": 1}"#, r#"{"unsupported": [7]}"#,
            r#"{"registry":[{"name":"../x","version":"1.0.0","checksum":"abc","source":"s"}]}"#,
            r#"{"registry":[{"name":"safe","version":"1.0.0","checksum":"../../x","source":"s"}]}"#] {
            fs::write(&pins_path, text).unwrap();
            assert!(plan(&store).is_err(), "{text}");
            assert!(doctor(&store).is_err(), "{text}");
        }
        fs::write(&pins_path, "{}").unwrap();
        fs::write(store.pins_dir().join("old.toml"), "").unwrap();
        assert_eq!(plan(&store).unwrap_err().kind, RejectionKind::Input);
        assert_eq!(doctor(&store).unwrap_err().kind, RejectionKind::Input);
        assert_eq!(import_lock(&store, &path, Some("project")).unwrap_err().kind, RejectionKind::Input);
        assert_eq!(fs::read_to_string(pins_path).unwrap(), "{}");
    }

    #[test]
    fn lock_types_and_missing_checksums_fail_for_both_callers() {
        for field in ["source = 3", "checksum = false", "source = false\nchecksum = \"x\""] {
            let text = format!("[[package]]\nname = \"demo\"\nversion = \"1.0.0\"\n{field}\n");
            assert!(mirror::parse_lockfile(&text).is_err(), "{field}");
            assert!(mirror::parse_lockfile_pins(&text).is_err(), "{field}");
        }
        let text = format!("[[package]]\nname = \"demo\"\nversion = \"1.0.0\"\nsource = \"{SOURCE}\"\n");
        assert!(matches!(mirror::parse_lockfile(&text), Err(PublishError::Integrity(_))));
        assert!(mirror::parse_lockfile("version = 2\n").is_err());
    }

    #[test]
    fn pins_wire_format_matches_reference_pretty_json() {
        let pins = Pins {
            project: Some("demo".into()), lock_path: None, lock_content: Some("line\n".into()),
            registry: vec![Pin { name: "demo".into(), version: "1.0.0".into(),
                checksum: "abc".into(), source: SOURCE.into() }],
            unsupported: vec!["git: test 2.0.0".into()],
        };
        assert_eq!(pretty(&pins.to_value()), concat!(
            "{\n  \"project\": \"demo\",\n  \"lock_content\": \"line\\n\",\n",
            "  \"registry\": [\n    {\n      \"name\": \"demo\",\n",
            "      \"version\": \"1.0.0\",\n      \"checksum\": \"abc\",\n",
            "      \"source\": \"registry+https://github.com/rust-lang/crates.io-index\"\n",
            "    }\n  ],\n  \"unsupported\": [\n    \"git: test 2.0.0\"\n  ]\n}"
        ));
    }

    #[test]
    fn absent_state_and_healthy_state() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::new(dir.path().join("missing"));
        assert_eq!(doctor(&store).unwrap(), format!("doctor: state directory does not exist at {}\n", store.state_dir().display()));
        assert!(plan(&store).unwrap().is_empty());
        store.ensure_dirs().unwrap();
        assert_eq!(doctor(&store).unwrap(), "doctor: system healthy, no missing artifacts or unsupported sources detected\n");
    }
}
