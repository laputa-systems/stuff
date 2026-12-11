#![forbid(unsafe_code)]

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use super::config::Config;
use super::coordinator::Coordinator;
use super::paths::Paths;
use super::r2::client::{R2Client, RawRequest};
use super::{Environment, Registry};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Operation {
    Cargo,
    PypiWheel,
    PypiMirror,
    RegistryRead,
}

impl Operation {
    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "registry-read" => Some(Self::RegistryRead),
            "publish-cargo" => Some(Self::Cargo),
            "publish-pypi-wheel" => Some(Self::PypiWheel),
            "publish-pypi-mirror" => Some(Self::PypiMirror),
            _ => None,
        }
    }
    fn name(self) -> &'static str {
        match self {
            Self::RegistryRead => "registry-read",
            Self::Cargo => "publish-cargo",
            Self::PypiWheel => "publish-pypi-wheel",
            Self::PypiMirror => "publish-pypi-mirror",
        }
    }
    fn registry(self) -> Registry {
        match self {
            Self::RegistryRead | Self::Cargo => Registry::Cargo,
            Self::PypiWheel | Self::PypiMirror => Registry::Pypi,
        }
    }
}

#[derive(Debug)]
struct Check {
    name: &'static str,
    status: &'static str,
    target: String,
    hint: &'static str,
}

#[derive(Debug)]
pub struct Report {
    operation: Operation,
    bucket: Option<String>,
    origin: Option<String>,
    checks: Vec<Check>,
    complete: bool,
}

impl Report {
    pub fn ready(&self) -> bool {
        self.complete && self.checks.iter().all(|check| check.status == "pass")
    }

    fn add(&mut self, name: &'static str, status: &'static str, target: impl Into<String>, hint: &'static str) {
        self.checks.push(Check { name, status, target: target.into(), hint });
    }

    pub fn json(&self) -> String {
        let bucket = self.bucket.as_deref().map(quote).unwrap_or_else(|| "null".into());
        let origin = self.origin.as_deref().map(quote).unwrap_or_else(|| "null".into());
        let checks = self.checks.iter().map(|check| {
            format!(
                "{{\"name\":{},\"status\":{},\"target\":{},\"hint\":{}}}",
                quote(check.name), quote(check.status), quote(&check.target), quote(check.hint),
            )
        }).collect::<Vec<_>>().join(",");
        let observed_at = SystemTime::now().duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_secs().to_string())
            .unwrap_or_else(|_| "null".into());
        let authenticated = self.complete && ["config", "coordinator", "gateway"].iter().all(|name| {
            self.checks.iter().any(|check| check.name == *name && check.status == "pass")
        });
        let (registry, evidence, passed) = if self.operation == Operation::RegistryRead {
            ("all", "public_read", self.ready())
        } else {
            (self.operation.registry().as_str(), "authenticated_read", authenticated)
        };
        format!(
            concat!(
                "{{\"operation\":{},\"target\":{{\"registry\":{},\"bucket\":{},\"origin\":{}}},",
                "\"ready\":{},\"observed_at\":{},\"checks\":[{}],",
                "\"evidence\":{{{}:\"{}\",\"planning\":\"unverified\",",
                "\"write\":\"unverified\",\"roundtrip\":\"unverified\"}}}}"
            ),
            quote(self.operation.name()), quote(registry), bucket, origin, self.ready(),
            observed_at, checks, quote(evidence), if passed { "pass" } else { "fail" },
        )
    }

    pub fn human(&self) -> String {
        let state = if self.ready() { "prerequisite checks passed" } else { "prerequisite checks failed" };
        let mut text = format!("{}: {state}\n", self.operation.name());
        for check in &self.checks {
            text.push_str(&format!("  {} {} ({}): {}\n", check.status, check.name, check.target, check.hint));
        }
        text.push_str("  planning: unverified\n  write: unverified\n  roundtrip: unverified\n");
        text
    }
}

fn quote(value: &str) -> String {
    format!("\"{}\"", super::output::escape(value))
}

fn tool_version(program: &str, environment: &Environment) -> Option<String> {
    tool_version_with_timeout(program, environment, 10)
}

// Test-only, per-thread diagnostics: never retain subprocess output or environment.
#[cfg(test)]
#[derive(Debug, PartialEq, Eq)]
enum ProbeFailure {
    Spawn { errno: Option<i32> },
    Timeout,
    Interrupted,
    Exit { status: i32 },
}

#[cfg(test)]
thread_local! {
    static PROBE_FAILURE: std::cell::RefCell<Option<ProbeFailure>> = const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
fn record_probe_failure(result: &Result<mypypi::process_policy::Captured, mypypi::process_policy::RunError>) {
    use mypypi::process_policy::RunError;
    let failure = match result {
        Ok(output) if output.success() => None,
        Ok(output) => Some(ProbeFailure::Exit { status: output.status_code }),
        Err(RunError::Spawn(message)) => {
            // io::Error's display suffix is the only OS error information retained by RunError.
            // Parse digits only; never expose the message, which could contain a path.
            let errno = message.rsplit_once("(os error ")
                .and_then(|(_, suffix)| suffix.strip_suffix(')'))
                .filter(|digits| !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()))
                .and_then(|digits| digits.parse().ok());
            Some(ProbeFailure::Spawn { errno })
        }
        Err(RunError::Timeout { .. }) => Some(ProbeFailure::Timeout),
        Err(RunError::Interrupted) => Some(ProbeFailure::Interrupted),
    };
    PROBE_FAILURE.with(|slot| *slot.borrow_mut() = failure);
}

fn tool_version_with_timeout(program: &str, environment: &Environment, timeout_secs: u64) -> Option<String> {
    let command = vec![program.to_string(), "--version".to_string()];
    let source = environment.variables().map(|(key, value)| (key.to_string(), value.to_string())).collect();
    let mut variables = mypypi::process_policy::uv_environment(Some(&source));
    for name in ["HOME", "CARGO_HOME", "RUSTUP_HOME", "RUSTUP_TOOLCHAIN"] {
        if let Some(value) = environment.get(name) {
            variables.insert(name.to_string(), value.to_string());
        }
    }
    variables.insert("RUSTUP_AUTO_INSTALL".to_string(), "0".to_string());
    let result = mypypi::process_policy::run_capture(&command, None, &variables, None, timeout_secs);
    #[cfg(test)]
    record_probe_failure(&result);
    let result = result.ok()?;
    result.success().then_some(result.stdout)
}

fn uv_version_matches(output: &str) -> bool {
    output.split_whitespace().nth(1) == Some(mypypi::build::UV_VERSION)
}

pub fn run(operation: Operation, environment: &Environment) -> Report {
    if operation == Operation::RegistryRead {
        return registry_read(environment);
    }
    let registry = operation.registry();
    let paths = Paths::from_environment(environment);
    let mut report = Report { operation, bucket: None, origin: None, checks: Vec::new(), complete: false };
    let config = Config::load(&paths.config_file());
    match &config {
        Ok(config) => {
            report.bucket = Some(match registry { Registry::Cargo => config.cargo.bucket.clone(), _ => config.pypi.bucket.clone() });
            report.add("config", "pass", paths.config_file().display().to_string(), "publishing configuration loaded");
        }
        Err(_) => report.add("config", "fail", paths.config_file().display().to_string(), "repair the publishing configuration"),
    }
    let platform_ok = match (&config, operation) {
        (_, Operation::Cargo | Operation::RegistryRead) => tool_version("cargo", environment).is_some(),
        (Ok(config), _) => super::pypi::project_settings(&config.pypi.public_base_url).is_ok(),
        (Err(_), _) => false,
    };
    if mypypi::process_policy::preflight_interrupted() { return report; }
    let platform_hint = if platform_ok {
        "host prerequisite check succeeded"
    } else {
        match operation {
            Operation::Cargo | Operation::RegistryRead => "install a working cargo executable",
            _ => "use a supported PyPI validation host and configuration",
        }
    };
    report.add("platform", if platform_ok { "pass" } else { "fail" }, operation.name(), platform_hint);
    if matches!(operation, Operation::PypiMirror) {
        let python = environment.get("PYTHON").unwrap_or("python3");
        let source = environment.variables().map(|(key, value)| (key.to_string(), value.to_string())).collect();
        let variables = mypypi::process_policy::uv_environment(Some(&source));
        let ok = config.as_ref().ok().and_then(|config| {
            let settings = super::pypi::project_settings(&config.pypi.public_base_url).ok()?;
            mypypi::validate::verify_python_identity(python, &variables, &settings.python_version).ok()
        }).is_some();
        report.add("python", if ok { "pass" } else { "fail" }, "python", if ok { "configured CPython version is available" } else { "install the configured CPython version used by mypypi" });
        if mypypi::process_policy::preflight_interrupted() { return report; }
        let uv = tool_version("uv", environment);
        let uv_ok = uv.as_deref().is_some_and(uv_version_matches);
        report.add("uv", if uv_ok { "pass" } else { "fail" }, "uv", if uv_ok { "pinned uv version is available" } else { "install the uv version pinned by mypypi" });
        if mypypi::process_policy::preflight_interrupted() { return report; }
        let sandbox = mypypi::sandbox::require_working_boundary().is_ok();
        report.add("sandbox", if sandbox { "pass" } else { "fail" }, "native validation", if sandbox { "native execution boundary is available" } else { "enable the mypypi execution boundary on this host" });
        if mypypi::process_policy::preflight_interrupted() { return report; }
        let repair = config.as_ref().ok().and_then(|config| {
            let settings = super::pypi::project_settings(&config.pypi.public_base_url).ok()?;
            let platform = mypypi::validate::local_platform()?;
            let target = settings.targets().into_iter().find(|target| target.platform == platform)?;
            let source = environment.variables().map(|(key, value)| (key.to_string(), value.to_string())).collect();
            let variables = mypypi::process_policy::uv_environment(Some(&source));
            mypypi::platforms::verify_repair_tool(&target, &variables).ok()
        }).is_some();
        report.add("repair", if repair { "pass" } else { "fail" }, "native wheel repair", if repair { "native repair tool is available" } else { "provision the mypypi repair tool and its prerequisites" });
    }
    if mypypi::process_policy::preflight_interrupted() { return report; }
    if let Some(bucket) = &report.bucket
        && let Ok(credentials) = super::r2::credentials::resolve(environment, bucket)
    {
        report.origin = safe_origin(&credentials.endpoint);
    }
    match Coordinator::configured(environment, registry) {
        Ok(Some(coordinator)) => {
            let (status, hint) = match coordinator.with_retry_window(Duration::ZERO).current() {
                Ok(_) => ("pass", "authenticated coordinator read succeeded"),
                Err(super::PublishError::Transport(detail)) if detail.ends_with("HTTP 401") || detail.ends_with("HTTP 403") => ("fail", "coordinator denied access; check its token"),
                Err(super::PublishError::Integrity(_)) => ("fail", "coordinator returned invalid state; inspect the service"),
                Err(_) => ("fail", "coordinator is unreachable or unavailable; check the service"),
            };
            report.add("coordinator", status, registry.as_str(), hint);
        }
        Ok(None) => report.add("coordinator", "skipped", registry.as_str(), "configure the publishing service to verify the coordinator"),
        Err(_) => report.add("coordinator", "fail", registry.as_str(), "repair publishing service credentials"),
    }
    if mypypi::process_policy::preflight_interrupted() { return report; }
    if let Some(bucket) = report.bucket.clone() {
        let (status, hint) = match super::r2::credentials::resolve(environment, &bucket) {
            Err(_) => ("fail", "publishing credentials are missing or invalid; configure the publishing service"),
            Ok(credentials) => {
                let client = R2Client::new(credentials).with_attempts(1);
                match client.request_bounded(RawRequest { method: "GET", bucket: &bucket, key: "", query: vec![("list-type", "2".into()), ("max-keys", "1".into())], body: &[], content_type: None, extra_headers: Vec::new() }, 65_536) {
                    Ok(response) if matches!(response.status, 401 | 403) => ("fail", "gateway denied bucket access; check service credentials and permissions"),
                    Ok(response) if !(200..300).contains(&response.status) => ("fail", "gateway rejected bucket listing; check the bucket and service"),
                    Ok(response) if super::r2::xml::parse_list_objects_v2(&response.body).is_err() => ("fail", "gateway returned an invalid listing; inspect the service"),
                    Ok(_) => ("pass", "authenticated bucket listing succeeded"),
                    Err(super::PublishError::Integrity(_)) => ("fail", "gateway response exceeded its limit; inspect the service"),
                    Err(_) => ("fail", "gateway is unreachable or unavailable; check the service"),
                }
            }
        };
        report.add("gateway", status, bucket, hint);
    } else {
        report.add("gateway", "skipped", registry.as_str(), "repair publishing configuration before checking the bucket");
    }
    report.complete = true;
    report
}

fn safe_origin(endpoint: &str) -> Option<String> {
    let uri: h12tiny_client_sync::http::Uri = endpoint.parse().ok()?;
    let scheme = uri.scheme_str()?;
    let authority = uri.authority()?.as_str();
    if !matches!(scheme, "https" | "http") || authority.contains('@') { return None; }
    Some(format!("{scheme}://{authority}"))
}

fn registry_read(environment: &Environment) -> Report {
    use stuff_catalog::{DEFAULT_CARGO_ORIGIN, DEFAULT_NPM_ORIGIN, DEFAULT_PYPI_ORIGIN, DEFAULT_OCI_ORIGIN};
    let mut report = Report { operation: Operation::RegistryRead, bucket: None, origin: None, checks: Vec::new(), complete: false };
    for (name, variable, default, expected) in [
        ("cargo", "STUFF_CARGO_BASE", DEFAULT_CARGO_ORIGIN, stuff_catalog::Registry::Cargo),
        ("npm", "STUFF_NPM_BASE", DEFAULT_NPM_ORIGIN, stuff_catalog::Registry::Npm),
        ("pypi", "STUFF_PYPI_BASE", DEFAULT_PYPI_ORIGIN, stuff_catalog::Registry::Pypi),
        ("oci", "STUFF_OCI_BASE", DEFAULT_OCI_ORIGIN, stuff_catalog::Registry::Oci),
    ] {
        if mypypi::process_policy::preflight_interrupted() { return report; }
        let origin = environment.get(variable).unwrap_or(default);
        let target = safe_origin(origin).unwrap_or_else(|| "invalid origin".to_string());
        let ok = safe_origin(origin).is_some()
            && crate::source::fetch_catalog(origin).is_ok_and(|catalog| catalog.registry == expected);
        report.add(name, if ok { "pass" } else { "fail" }, target, if ok { "remote catalog identity verified" } else { "check configured remote catalog availability and identity" });
    }
    report.complete = true;
    report
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use std::thread::{self, JoinHandle};

    struct TestServer {
        stop: Arc<AtomicBool>,
        thread: Option<JoinHandle<()>>,
    }

    impl Drop for TestServer {
        fn drop(&mut self) {
            self.stop.store(true, Ordering::Release);
            if let Some(thread) = self.thread.take() {
                let result = thread.join();
                if !thread::panicking() {
                    result.unwrap();
                }
            }
        }
    }

    #[test]
    fn incomplete_report_cannot_claim_readiness_or_authenticated_reads() {
        let mut report = Report {
            operation: Operation::PypiWheel,
            bucket: None,
            origin: None,
            checks: Vec::new(),
            complete: false,
        };
        assert!(!report.ready());
        assert!(report.json().contains("\"authenticated_read\":\"fail\""));
        report.add("config", "pass", "config", "loaded");
        report.add("coordinator", "pass", "coordinator", "read");
        assert!(!report.ready());
        assert!(report.json().contains("\"authenticated_read\":\"fail\""));
        report.complete = true;
        assert!(report.json().contains("\"authenticated_read\":\"fail\""));
        report.add("gateway", "pass", "gateway", "read");
        assert!(report.ready());
        assert!(report.json().contains("\"authenticated_read\":\"pass\""));
    }

    #[test]
    fn tool_probe_checks_the_pinned_uv_and_does_not_pass_credentials() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let tool = dir.path().join("uv");
        std::fs::write(&tool, format!("#!/bin/sh\n[ -z \"$STUFF_COORDINATOR_TOKEN\" ] || exit 1\n[ \"$RUSTUP_AUTO_INSTALL\" = 0 ] || exit 1\nprintf 'uv {}\\n'\n", mypypi::build::UV_VERSION)).unwrap();
        std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o700)).unwrap();
        let env = Environment::from_pairs([("PATH", "/usr/bin:/bin"), ("STUFF_COORDINATOR_TOKEN", "private")]);
        let output = tool_version(tool.to_str().unwrap(), &env).unwrap_or_else(|| {
            PROBE_FAILURE.with(|slot| panic!("tool probe failed: {:?}", *slot.borrow()))
        });
        assert!(uv_version_matches(&output));
        assert!(!uv_version_matches("uv 0.0.0"));
        assert!(tool_version(dir.path().join("missing").to_str().unwrap(), &env).is_none());
        PROBE_FAILURE.with(|slot| assert_eq!(*slot.borrow(), Some(ProbeFailure::Spawn { errno: Some(2) })));

        std::fs::write(&tool, "#!/bin/sh\n[ -z \"$STUFF_COORDINATOR_TOKEN\" ] || exit 1\n[ \"$RUSTUP_AUTO_INSTALL\" = 0 ] || exit 1\nexit 42\n").unwrap();
        assert!(tool_version(tool.to_str().unwrap(), &env).is_none());
        PROBE_FAILURE.with(|slot| assert_eq!(*slot.borrow(), Some(ProbeFailure::Exit { status: 42 })));
    }

    #[test]
    #[cfg_attr(all(target_os = "linux", not(target_env = "musl")), ignore = "only musl Linux is a supported pypi publish host")]
    fn mirror_preflight_requires_configured_cpython_but_wheel_does_not() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let python = dir.path().join("python");
        let expected = super::super::pypi::project_settings("https://pypi.example.test").unwrap().python_version;
        let release = expected.release();
        for (identity, status) in [
            (format!("cpython {} {}", release[0], release[1]), "pass"),
            (format!("pypy {} {}", release[0], release[1]), "fail"),
            (format!("cpython {} {}", release[0], release[1] + 1), "fail"),
        ] {
            std::fs::write(&python, format!("#!/bin/sh\nif [ \"$1\" = --version ]; then echo Python; else echo '{identity}'; fi\n")).unwrap();
            std::fs::set_permissions(&python, std::fs::Permissions::from_mode(0o700)).unwrap();
            let env = Environment::from_pairs([
                ("STUFF_CONFIG_HOME", dir.path().to_str().unwrap()),
                ("PYTHON", python.to_str().unwrap()),
                ("PATH", "/usr/bin:/bin"),
            ]);
            let report = run(Operation::PypiMirror, &env);
            assert!(report.checks.iter().any(|check| check.name == "python" && check.status == status), "{identity}");
            let wheel = run(Operation::PypiWheel, &env);
            assert!(!wheel.checks.iter().any(|check| check.name == "python"));
        }
    }

    #[test]
    fn stalled_tool_probe_fails_at_its_deadline() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let tool = dir.path().join("stalled");
        std::fs::write(&tool, "#!/bin/sh\nexec sleep 30\n").unwrap();
        std::fs::set_permissions(&tool, std::fs::Permissions::from_mode(0o700)).unwrap();
        let env = Environment::from_pairs([("PATH", "/usr/bin:/bin")]);
        assert!(tool_version_with_timeout(tool.to_str().unwrap(), &env, 1).is_none());
    }

    #[test]
    fn authenticated_reads_do_not_claim_publication_evidence() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        listener.set_nonblocking(true).unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let signal = Arc::clone(&stop);
        let thread = thread::spawn(move || {
            for index in 0..2 {
                let (mut socket, _) = loop {
                    if signal.load(Ordering::Acquire) { return; }
                    match listener.accept() {
                        Ok(connection) => break connection,
                        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => thread::sleep(Duration::from_millis(10)),
                        Err(error) => panic!("listener: {error}"),
                    }
                };
                socket.set_nonblocking(false).unwrap();
                socket.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut request = String::new();
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" || line.is_empty() { break; }
                    request.push_str(&line);
                }
                let lower = request.to_ascii_lowercase();
                let body = if index == 0 {
                    assert!(request.starts_with("GET /_publication/pypi/current "));
                    assert!(lower.contains("authorization: bearer coordinator-secret"));
                    r#"{"revision":1,"generation":"gen-1"}"#
                } else {
                    assert!(request.starts_with("GET /_s3/stuff-mypypi?"));
                    assert!(lower.contains("authorization: aws4-hmac-sha256"));
                    "<ListBucketResult><IsTruncated>false</IsTruncated></ListBucketResult>"
                };
                write!(socket, "HTTP/1.1 200 OK\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}", body.len(), body).unwrap();
            }
        });
        let server = TestServer { stop, thread: Some(thread) };
        let dir = tempfile::tempdir().unwrap();
        let env = Environment::from_pairs([
            ("STUFF_CONFIG_HOME", dir.path().to_str().unwrap()),
            ("STUFF_COORDINATOR_URL", endpoint.as_str()),
            ("STUFF_COORDINATOR_TOKEN", "coordinator-secret"),
            ("STUFF_S3_ACCESS_KEY_ID", "access"),
            ("STUFF_S3_SECRET_ACCESS_KEY", "gateway-secret"),
        ]);
        let report = run(Operation::PypiWheel, &env);
        drop(server);
        let json = report.json();
        assert!(!json.contains("coordinator-secret"));
        assert!(!json.contains("gateway-secret"));
        assert!(json.contains("\"authenticated_read\":\"pass\""));
        assert!(json.contains("\"planning\":\"unverified\""));
        assert!(json.contains("\"write\":\"unverified\""));
    }
    #[test]
    fn unauthorized_reads_fail_without_exposing_credentials() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        let stop = Arc::new(AtomicBool::new(false));
        let signal = Arc::clone(&stop);
        let thread = thread::spawn(move || {
            for _ in 0..2 {
                let (mut socket, _) = loop {
                    if signal.load(Ordering::Acquire) { return; }
                    match listener.accept() {
                        Ok(connection) => break connection,
                        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => thread::sleep(Duration::from_millis(10)),
                        Err(error) => panic!("listener: {error}"),
                    }
                };
                socket.set_nonblocking(false).unwrap();
                socket.set_read_timeout(Some(Duration::from_secs(1))).unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" || line.is_empty() { break; }
                }
                socket.write_all(b"HTTP/1.1 403 Forbidden\r\ncontent-length: 0\r\nconnection: close\r\n\r\n").unwrap();
            }
        });
        let server = TestServer { stop, thread: Some(thread) };
        let dir = tempfile::tempdir().unwrap();
        let env = Environment::from_pairs([
            ("STUFF_CONFIG_HOME", dir.path().to_str().unwrap()),
            ("STUFF_COORDINATOR_URL", endpoint.as_str()),
            ("STUFF_COORDINATOR_TOKEN", "coordinator-secret"),
            ("STUFF_S3_ACCESS_KEY_ID", "access"),
            ("STUFF_S3_SECRET_ACCESS_KEY", "gateway-secret"),
        ]);
        let report = run(Operation::PypiWheel, &env);
        drop(server);
        assert!(!report.ready());
        assert!(report.checks.iter().any(|check| check.name == "coordinator" && check.status == "fail" && check.hint.contains("denied")));
        assert!(report.checks.iter().any(|check| check.name == "gateway" && check.status == "fail" && check.hint.contains("denied")));
        let json = report.json();
        assert!(!json.contains("coordinator-secret"));
        assert!(!json.contains("gateway-secret"));
    }

    #[test]
    fn missing_credentials_fail_without_claiming_write_or_roundtrip() {
        let dir = tempfile::tempdir().unwrap();
        let env = Environment::from_pairs([("STUFF_CONFIG_HOME", dir.path().to_str().unwrap())]);
        let report = run(Operation::PypiWheel, &env);
        assert!(!report.ready());
        let json = report.json();
        let value: deser_value::Value = deser_json::from_str(&json).unwrap();
        let root = value.as_map().unwrap();
        assert_eq!(root.get("operation").unwrap().kind().as_str(), Some("publish-pypi-wheel"));
        let evidence = root.get("evidence").unwrap().as_map().unwrap();
        assert_eq!(evidence.get("planning").unwrap().kind().as_str(), Some("unverified"));
        assert_eq!(evidence.get("authenticated_read").unwrap().kind().as_str(), Some("fail"));
        assert_eq!(evidence.get("write").unwrap().kind().as_str(), Some("unverified"));
        assert_eq!(evidence.get("roundtrip").unwrap().kind().as_str(), Some("unverified"));
    }
}
