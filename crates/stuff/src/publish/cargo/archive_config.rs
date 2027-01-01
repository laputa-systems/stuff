//! Typed configuration for the legacy Cargo archive state directory.
//!
//! Loading does not validate URLs: the Python reader accepts them and validates
//! the index URL when it is used. Call `check_url_security` before any fetch.

use std::fs;
use std::io::Write;
use std::path::Path;

use deser_value::{Map, Value};

use super::crate_file;
use super::{Rejection, RejectionKind, Store, input};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct UpstreamConfig {
    pub index_url: String,
}

impl Default for UpstreamConfig {
    fn default() -> Self {
        Self { index_url: "https://index.crates.io/".into() }
    }
}

// Python accepts signed integers (including zero) without imposing positivity
// at load time. Keep them signed so a config update does not change them.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LimitsConfig {
    pub max_compressed: i128,
    pub max_expanded: i128,
    pub max_entries: i128,
    pub max_ratio: i128,
    pub concurrent_requests: i128,
    pub fetch_bytes: i128,
    pub fetch_timeout_secs: i128,
    pub request_timeout_secs: i128,
    pub redirects: i128,
    pub serve_connections: i128,
    pub serve_writes: i128,
    pub upload_timeout_secs: i128,
}

impl Default for LimitsConfig {
    fn default() -> Self {
        let scan = crate_file::Limits::default();
        Self {
            max_compressed: scan.max_compressed.into(),
            max_expanded: scan.max_expanded.into(),
            max_entries: scan.max_entries as i128,
            max_ratio: scan.max_ratio.into(),
            concurrent_requests: 4,
            fetch_bytes: 10 * 1024 * 1024 * 1024,
            fetch_timeout_secs: 3600,
            request_timeout_secs: 300,
            redirects: 5,
            serve_connections: 64,
            serve_writes: 4,
            upload_timeout_secs: 300,
        }
    }
}

impl LimitsConfig {
    /// Convert scan limits without wrapping or silently relaxing a bound.
    pub fn scan_limits(&self) -> Result<crate_file::Limits, Rejection> {
        let invalid = || input("scan limit is outside the supported range");
        Ok(crate_file::Limits {
            max_compressed: self.max_compressed.try_into().map_err(|_| invalid())?,
            max_expanded: self.max_expanded.try_into().map_err(|_| invalid())?,
            max_entries: self.max_entries.try_into().map_err(|_| invalid())?,
            max_ratio: self.max_ratio.try_into().map_err(|_| invalid())?,
            ..crate_file::Limits::default()
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Config {
    pub version: i128,
    pub public_base_url: String,
    pub upstream: UpstreamConfig,
    pub limits: LimitsConfig,
    pub auth_required: bool,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            version: 1,
            public_base_url: "http://localhost:8080".into(),
            upstream: UpstreamConfig::default(),
            limits: LimitsConfig::default(),
            auth_required: false,
        }
    }
}

impl Config {
    pub fn load(path: &Path) -> Result<Self, Rejection> {
        let text = fs::read_to_string(path).map_err(|error| {
            if error.kind() == std::io::ErrorKind::NotFound {
                input(format!("{} does not exist; run `stuff archive cargo init` for this state directory first", path.display()))
            } else {
                input(format!("{}: {error}", path.display()))
            }
        })?;
        let value: Value = deser_json::from_str(&text)
            .map_err(|error| input(format!("{}: {error}", path.display())))?;
        let map = object(&value, "config", &["version", "public_base_url", "upstream", "limits", "auth_required"])?;
        let mut config = Self::default();
        if let Some(v) = map.get("version") { config.version = integer(v, "config.version")?; }
        if let Some(v) = map.get("public_base_url") { config.public_base_url = string(v, "config.public_base_url")?; }
        if let Some(v) = map.get("auth_required") {
            config.auth_required = v.as_bool().ok_or_else(|| input("config.auth_required has the wrong type"))?;
        }
        if let Some(v) = map.get("upstream") {
            let upstream = object(v, "config.upstream", &["index_url"])?;
            if let Some(v) = upstream.get("index_url") { config.upstream.index_url = string(v, "config.upstream.index_url")?; }
        }
        if let Some(v) = map.get("limits") {
            const KEYS: &[&str] = &["max_compressed", "max_expanded", "max_entries", "max_ratio", "concurrent_requests", "fetch_bytes", "fetch_timeout_secs", "request_timeout_secs", "redirects", "serve_connections", "serve_writes", "upload_timeout_secs"];
            let limits = object(v, "config.limits", KEYS)?;
            macro_rules! field {
                ($name:ident) => {
                    if let Some(v) = limits.get(stringify!($name)) {
                        config.limits.$name = integer(v, concat!("config.limits.", stringify!($name)))?;
                    }
                };
            }
            field!(max_compressed); field!(max_expanded); field!(max_entries); field!(max_ratio);
            field!(concurrent_requests); field!(fetch_bytes); field!(fetch_timeout_secs); field!(request_timeout_secs);
            field!(redirects); field!(serve_connections); field!(serve_writes); field!(upload_timeout_secs);
        }
        if config.version != 1 { return Err(input(format!("unsupported config version {}", config.version))); }
        Ok(config)
    }

    fn bytes(&self) -> Vec<u8> {
        let l = &self.limits;
        format!(concat!(
            "{{\n  \"version\": {},\n  \"public_base_url\": {},\n  \"upstream\": {{\n    \"index_url\": {}\n  }},\n",
            "  \"limits\": {{\n    \"max_compressed\": {},\n    \"max_expanded\": {},\n    \"max_entries\": {},\n    \"max_ratio\": {},\n",
            "    \"concurrent_requests\": {},\n    \"fetch_bytes\": {},\n    \"fetch_timeout_secs\": {},\n    \"request_timeout_secs\": {},\n",
            "    \"redirects\": {},\n    \"serve_connections\": {},\n    \"serve_writes\": {},\n    \"upload_timeout_secs\": {}\n  }},\n  \"auth_required\": {}\n}}"
        ), self.version, python_string(&self.public_base_url), python_string(&self.upstream.index_url),
        l.max_compressed, l.max_expanded, l.max_entries, l.max_ratio, l.concurrent_requests,
        l.fetch_bytes, l.fetch_timeout_secs, l.request_timeout_secs, l.redirects,
        l.serve_connections, l.serve_writes, l.upload_timeout_secs, self.auth_required).into_bytes()
    }
}

fn object<'a>(value: &'a Value, context: &str, keys: &[&str]) -> Result<&'a Map, Rejection> {
    let map = value.as_map().ok_or_else(|| input(format!("{context} must be an object")))?;
    let unknown = map.iter().filter_map(|(key, _)| key.as_str()).filter(|key| !keys.contains(key)).min();
    if let Some(key) = unknown { return Err(input(format!("{context} has unknown field {key}"))); }
    Ok(map)
}

fn integer(value: &Value, context: &str) -> Result<i128, Rejection> {
    value.as_i128().ok_or_else(|| input(format!("{context} has the wrong type or is outside the supported integer range")))
}

fn string(value: &Value, context: &str) -> Result<String, Rejection> {
    value.as_str().map(str::to_owned).ok_or_else(|| input(format!("{context} has the wrong type")))
}

// json.dumps defaults to ensure_ascii=True and spells backspace/form-feed specially.
fn python_string(text: &str) -> String {
    let mut out = String::from("\"");
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""), '\\' => out.push_str("\\\\"),
            '\u{8}' => out.push_str("\\b"), '\u{c}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"), '\r' => out.push_str("\\r"), '\t' => out.push_str("\\t"),
            c if c < ' ' || c >= '\u{7f}' => {
                for unit in c.encode_utf16(&mut [0; 2]).iter() { out.push_str(&format!("\\u{unit:04x}")); }
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// Validate an upstream or public URL before use. Empty userinfo is forbidden too.
pub fn check_url_security(raw: &str) -> Result<(), Rejection> {
    let invalid = || input(format!("invalid URL (HTTPS required unless loopback): {raw}"));
    let url = stuff_url::Url::parse(raw).map_err(|_| invalid())?;
    if url.host_str().is_none() { return Err(invalid()); }
    // Url normalizes empty credentials away, but urllib rejects even `https://@host`.
    let clean: String = raw.trim_start_matches(|c: char| c <= ' ').chars().filter(|c| !matches!(c, '\t' | '\r' | '\n')).collect();
    let authority = clean.split_once("://")
        .map(|(_, tail)| tail.split(['/', '?', '#']).next().unwrap_or(""))
        .filter(|a| !a.is_empty())
        .ok_or_else(invalid)?;
    if authority.contains('@') || !url.username().is_empty() || url.password().is_some() {
        return Err(input(format!("credentials in URL forbidden: {raw}")));
    }
    if url.scheme() == "https" { return Ok(()); }
    // Compare the raw hostname, not the URL parser's normalized IP spelling.
    let host = authority.split(':').next().unwrap_or("");
    let loopback = host.eq_ignore_ascii_case("localhost") || host == "127.0.0.1"
        || (authority.starts_with("[::1]") && (authority.len() == 5 || authority.as_bytes().get(5) == Some(&b':')));
    if url.scheme() == "http" && loopback { return Ok(()); }
    Err(input(format!("insecure URL forbidden (HTTPS required unless loopback): {raw}")))
}

fn operation(error: impl std::fmt::Display) -> Rejection {
    Rejection::new(RejectionKind::Operation, error.to_string())
}

/// Create archive and site directories, leaving any existing config untouched.
pub fn init(store: &Store, site: &Path) -> Result<(), Rejection> {
    store.with_lock(|| {
        fs::create_dir_all(site).map_err(operation)?;
        let path = store.state_dir().join("config.json");
        match fs::symlink_metadata(&path) {
            Ok(_) => Ok(()),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                write_initial_config(&path)
            }
            Err(error) => Err(operation(error)),
        }
    })
}

// The hard link is an atomic create-if-absent, including against older writers
// that do not take the store lock. Never replace a config created after the check.
fn write_initial_config(path: &Path) -> Result<(), Rejection> {
    let tmp = stuff_store::tmp_sibling(path).map_err(operation)?;
    stuff_store::create_durable(&tmp, |file| file.write_all(&Config::default().bytes())).map_err(operation)?;
    let result = fs::hard_link(&tmp, path);
    let cleanup = fs::remove_file(&tmp);
    match result {
        Ok(()) => {
            cleanup.map_err(operation)?;
            stuff_store::sync_dir(path.parent().expect("config has a parent")).map_err(operation)
        }
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => cleanup.map_err(operation),
        Err(error) => {
            let _ = cleanup;
            Err(operation(error))
        }
    }
}

/// Validate the URL, then load and atomically update the config under the store lock.
pub fn set_public_base_url(store: &Store, url: &str) -> Result<(), Rejection> {
    check_url_security(url)?;
    store.with_lock(|| {
        let path = store.state_dir().join("config.json");
        let mut config = Config::load(&path)?;
        config.public_base_url = url.to_owned();
        stuff_store::write_file_durable(&path, &config.bytes()).map_err(operation)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Barrier};
    use std::thread;
    use tempfile::tempdir;

    #[test]
    fn init_and_set_match_golden_and_do_not_clobber() {
        let tmp = tempdir().unwrap();
        let store = Store::new(tmp.path().join("state"));
        let site = tmp.path().join("site");
        init(&store, &site).unwrap();
        for name in ["blobs", "native", "upstream", "pins", "uploads"] {
            assert!(store.state_dir().join(name).is_dir());
        }
        assert!(site.is_dir());
        let path = store.state_dir().join("config.json");
        assert_eq!(Config::load(&path).unwrap(), Config::default());
        set_public_base_url(&store, "https://crates.example.test").unwrap();
        assert_eq!(fs::read(&path).unwrap(), include_bytes!("../../../tests/fixtures/cargo-golden/adopt-publish/config.json"));
        let original = fs::read(&path).unwrap();
        init(&store, &site).unwrap();
        assert_eq!(fs::read(&path).unwrap(), original);
        fs::write(&path, b"invalid but kept").unwrap();
        init(&store, &site).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"invalid but kept");
        // A non-locking writer may create the file between the metadata check
        // and creation; the create-if-absent helper must still not replace it.
        write_initial_config(&path).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"invalid but kept");
    }

    #[test]
    fn partial_config_defaults_and_explicit_settings_survive_update() {
        let tmp = tempdir().unwrap();
        let store = Store::new(tmp.path().join("state"));
        init(&store, &tmp.path().join("site")).unwrap();
        let path = store.state_dir().join("config.json");
        fs::write(&path, r#"{"upstream":{"index_url":"https://example.test/\u00e9/\ud83d\ude00"},"limits":{"max_entries":0,"max_ratio":-3,"fetch_bytes":99,"redirects":0},"auth_required":true}"#).unwrap();
        let mut expected = Config::load(&path).unwrap();
        assert_eq!(expected.limits.max_entries, 0);
        assert_eq!(expected.limits.max_ratio, -3);
        assert!(expected.limits.scan_limits().is_err());
        expected.public_base_url = "https://other.example/".into();
        set_public_base_url(&store, &expected.public_base_url).unwrap();
        assert_eq!(Config::load(&path).unwrap(), expected);
        let bytes = fs::read_to_string(&path).unwrap();
        assert!(bytes.contains(r#""index_url": "https://example.test/\u00e9/\ud83d\ude00""#));
        assert!(!bytes.ends_with('\n'));
        let defaults = LimitsConfig::default().scan_limits().unwrap();
        assert_eq!(defaults, crate_file::Limits::default());
    }

    #[test]
    fn strings_use_python_json_ascii_escaping() {
        assert_eq!(python_string("\"\\\u{8}\u{c}\n\r\t\u{1f}\u{7f}é😀"),
            r#""\"\\\b\f\n\r\t\u001f\u007f\u00e9\ud83d\ude00""#);
    }

    #[test]
    fn rejects_bad_types_unknown_fields_and_missing_config() {
        let tmp = tempdir().unwrap();
        let path = tmp.path().join("config.json");
        let missing = Config::load(&path).unwrap_err();
        assert_eq!(missing.kind, RejectionKind::Input);
        assert!(missing.detail.contains("archive cargo init"));
        for text in [
            "[]", "null", "not json", r#"{"version":2}"#, r#"{"version":true}"#,
            r#"{"version":1.0}"#, r#"{"public_base_url":4}"#, r#"{"auth_required":1}"#,
            r#"{"upstream":[]}"#, r#"{"upstream":{"extra":1}}"#,
            r#"{"limits":null}"#, r#"{"limits":{"redirects":true}}"#,
            r#"{"limits":{"max_ratio":"big"}}"#, r#"{"limits":{"extra":1}}"#,
            r#"{"unknown":0}"#,
        ] {
            fs::write(&path, text).unwrap();
            assert_eq!(Config::load(&path).unwrap_err().kind, RejectionKind::Input, "{text}");
        }
        fs::write(&path, r#"{"z":1,"a":2}"#).unwrap();
        assert!(Config::load(&path).unwrap_err().detail.contains("unknown field a"));
    }

    #[test]
    fn native_parser_bounds_reject_updates_without_changing_the_original() {
        let tmp = tempdir().unwrap();
        let store = Store::new(tmp.path().join("state"));
        init(&store, &tmp.path().join("site")).unwrap();
        let path = store.state_dir().join("config.json");
        // Python's json.loads accepts duplicate keys and integers outside i128.
        // The native parser deliberately rejects these rather than rewriting them.
        for text in [
            r#"{"auth_required":false,"auth_required":true}"#,
            r#"{"limits":{"redirects":1,"redirects":2}}"#,
            r#"{"limits":{"fetch_bytes":340282366920938463463374607431768211456}}"#,
            r#"{"limits":{"fetch_bytes":-170141183460469231731687303715884105729}}"#,
        ] {
            fs::write(&path, text).unwrap();
            assert_eq!(Config::load(&path).unwrap_err().kind, RejectionKind::Input, "{text}");
            assert_eq!(set_public_base_url(&store, "https://valid.example").unwrap_err().kind, RejectionKind::Input);
            assert_eq!(fs::read(&path).unwrap(), text.as_bytes());
        }
        // Signed and >i64 legacy settings within the supported range round-trip.
        let supported = r#"{"limits":{"max_ratio":-1,"fetch_bytes":18446744073709551615},"auth_required":true}"#;
        fs::write(&path, supported).unwrap();
        let original = Config::load(&path).unwrap();
        set_public_base_url(&store, "https://valid.example").unwrap();
        let updated = Config::load(&path).unwrap();
        assert_eq!(updated.limits, original.limits);
        assert_eq!(updated.auth_required, original.auth_required);
    }

    #[test]
    fn url_policy_and_failed_update_leave_config_untouched() {
        let tmp = tempdir().unwrap();
        let store = Store::new(tmp.path().join("state"));
        assert!(set_public_base_url(&store, "https://example.test").is_err());
        init(&store, &tmp.path().join("site")).unwrap();
        for url in ["https://example.com/", "HTTP://LOCALHOST:80", "http://127.0.0.1:8080", "http://[::1]:1"] {
            assert!(check_url_security(url).is_ok(), "{url}");
            set_public_base_url(&store, url).unwrap();
        }
        let path = store.state_dir().join("config.json");
        let before = fs::read(&path).unwrap();
        for url in ["http://example.com/", "https://user@example.com/", "https://@example.com", "https://:pass@example.com", "ftp://x", "example.com", "https://example.com:65536", "http://127.1", "http://[::2]", "https://é.example/", r"https:\\@example.com", r"https:\\example.com"] {
            assert!(set_public_base_url(&store, url).is_err(), "{url}");
            assert_eq!(fs::read(&path).unwrap(), before);
        }
    }

    #[test]
    fn init_and_updates_serialize_on_store_lock() {
        let tmp = tempdir().unwrap();
        let store = Store::new(tmp.path().join("state"));
        let site = tmp.path().join("site");
        init(&store, &site).unwrap();
        let path = store.state_dir().join("config.json");
        fs::write(&path, r#"{"limits":{"fetch_bytes":17},"auth_required":true}"#).unwrap();
        let barrier = Arc::new(Barrier::new(9));
        let mut threads = Vec::new();
        for n in 0..8 {
            let (store, barrier) = (store.clone(), barrier.clone());
            threads.push(thread::spawn(move || {
                barrier.wait();
                set_public_base_url(&store, &format!("https://host{n}.example/")).unwrap();
            }));
        }
        barrier.wait();
        for thread in threads { thread.join().unwrap(); }
        let config = Config::load(&path).unwrap();
        assert!(config.public_base_url.starts_with("https://host"));
        assert_eq!(config.limits.fetch_bytes, 17);
        assert!(config.auth_required);
        assert!(fs::read_dir(store.state_dir()).unwrap().all(|e| !e.unwrap().file_name().to_string_lossy().starts_with(".tmp.")));
    }

    #[test]
    fn io_failures_are_operations_and_init_does_not_replace_a_symlink() {
        let tmp = tempdir().unwrap();
        let store = Store::new(tmp.path().join("state"));
        let blocker = tmp.path().join("file");
        fs::write(&blocker, "x").unwrap();
        assert_eq!(init(&store, &blocker.join("site")).unwrap_err().kind, RejectionKind::Operation);
        let path = store.state_dir().join("config.json");
        #[cfg(unix)] {
            std::os::unix::fs::symlink("missing", &path).unwrap();
            init(&store, &tmp.path().join("site")).unwrap();
            assert!(fs::symlink_metadata(&path).unwrap().file_type().is_symlink());
            assert!(!store.state_dir().join("missing").exists());
        }
    }
}
