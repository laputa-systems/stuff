use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::Duration;
use stuff_store::{write_file_durable, Site};
use tempfile::TempDir;

struct TestServer {
    child: Child,
    base_url: String,
    _tmp: TempDir,
}

impl TestServer {
    fn boot(site_dir: &Path, tmp: TempDir) -> Self {
        Self::boot_with(site_dir, tmp, &[])
    }

    fn boot_with(site_dir: &Path, tmp: TempDir, extra: &[&str]) -> Self {
        let bin = env!("CARGO_BIN_EXE_stuff-server");
        let mut command = Command::new(bin);
        command
            .arg("--bind")
            .arg("127.0.0.1:0")
            .arg("--route")
            .arg(format!("/={}", site_dir.display()));
        for arg in extra {
            command.arg(arg);
        }
        let mut child = command
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .expect("spawn stuff-server");
        let stdout = child.stdout.take().expect("server stdout");
        let mut reader = BufReader::new(stdout);
        let mut line = String::new();
        reader.read_line(&mut line).expect("server banner");
        let addr = line
            .trim()
            .strip_prefix("listening on ")
            .expect("banner format")
            .to_string();
        drop(reader);
        Self {
            child,
            base_url: format!("http://{addr}"),
            _tmp: tmp,
        }
    }
}

impl Drop for TestServer {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

struct Response {
    status: u16,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

fn read_response(stream: TcpStream) -> Response {
    stream
        .set_read_timeout(Some(std::time::Duration::from_secs(10)))
        .unwrap();
    let mut reader = BufReader::new(stream);
    let mut status_line = String::new();
    reader.read_line(&mut status_line).unwrap();
    let status: u16 = status_line
        .split_whitespace()
        .nth(1)
        .unwrap()
        .parse()
        .unwrap();
    let mut headers = HashMap::new();
    loop {
        let mut line = String::new();
        reader.read_line(&mut line).unwrap();
        let line = line.trim().to_string();
        if line.is_empty() {
            break;
        }
        let (k, v) = line.split_once(':').unwrap();
        headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
    }
    let mut body = Vec::new();
    reader.read_to_end(&mut body).unwrap();
    Response {
        status,
        headers,
        body,
    }
}

fn request(server: &TestServer, raw: &str) -> Response {
    let addr = server.base_url.trim_start_matches("http://");
    let mut stream = TcpStream::connect(addr).expect("connect");
    stream.write_all(raw.as_bytes()).unwrap();
    read_response(stream)
}

fn get(server: &TestServer, path: &str, extra: &[&str]) -> Response {
    let mut raw = format!("GET {path} HTTP/1.1\r\nHost: x\r\nConnection: close\r\n");
    for h in extra {
        raw.push_str(h);
        raw.push_str("\r\n");
    }
    raw.push_str("\r\n");
    request(server, &raw)
}

fn fixture_site() -> (TempDir, PathBuf, String) {
    let tmp = TempDir::new().unwrap();
    let site_dir = tmp.path().join("site");
    let site = Site::new(site_dir.clone());
    site.ensure_layout().unwrap();
    let staged = site.stage().unwrap();
    let sp = staged.path().to_path_buf();
    write_file_durable(&sp.join("registry/config.json"), br#"{"dl":"http://x/{crate}"}"#).unwrap();
    let blob = vec![7u8; 4096];
    let blob_path = site_dir.join("blobs/abcd1234.crate");
    write_file_durable(&blob_path, &blob).unwrap();
    fs::create_dir_all(sp.join("nested")).unwrap();
    write_file_durable(&sp.join("nested/pkg"), b"scoped").unwrap();
    let staged_path = staged.into_path();
    let act = site
        .activate(staged_path, "gen9", &|_: &Path| Ok(true))
        .unwrap();
    assert!(!act.is_noop);
    (tmp, site_dir, "gen9".to_string())
}

#[test]
fn a_download_resumed_after_a_new_generation_starts_again() {
    let (tmp, site_dir, _) = fixture_site();
    let server = TestServer::boot(&site_dir, tmp);
    let path = "/current/registry/config.json";
    let first = get(&server, path, &["Range: bytes=0-9"]);
    let if_range = format!("If-Range: {}", first.headers["etag"]);
    let resumed = get(&server, path, &["Range: bytes=10-", &if_range]);
    assert_eq!(resumed.status, 206);
    assert_eq!([first.body, resumed.body].concat(), br#"{"dl":"http://x/{crate}"}"#);

    let site = Site::new(site_dir);
    let staged = site.stage().unwrap();
    let new = br#"{"dl":"https://y/{crate}/{version}"}"#;
    write_file_durable(&staged.path().join("registry/config.json"), new).unwrap();
    site.activate(staged.into_path(), "gen10", &|_: &Path| Ok(true)).unwrap();

    let resumed = get(&server, path, &["Range: bytes=10-", &if_range]);
    assert_eq!((resumed.status, resumed.body.as_slice()), (200, new.as_slice()), "the rest of another file was sent");
}

#[test]
fn static_read_semantics() {
    let (tmp, site_dir, gen_id) = fixture_site();
    let server = TestServer::boot(&site_dir, tmp);

    let r = get(&server, "/current/registry/config.json", &[]);
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["content-type"], "application/json");
    assert_eq!(r.headers["cache-control"], "public, max-age=60, stale-if-error=0");
    assert_eq!(r.headers["accept-ranges"], "bytes");
    assert!(r.headers.contains_key("etag"));
    assert_eq!(r.body, br#"{"dl":"http://x/{crate}"}"#);

    let r = get(&server, &format!("/generations/{gen_id}/registry/config.json"), &[]);
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["cache-control"], "public, max-age=31536000, immutable");

    let r = get(&server, "/blobs/abcd1234.crate", &[]);
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["content-type"], "application/x-tar");
    assert_eq!(r.body.len(), 4096);

    let r = get(&server, "/current/nested%2fpkg", &[]);
    assert_eq!(r.status, 200);
    assert_eq!(r.body, b"scoped");

    let etag = get(&server, "/current/registry/config.json", &[]).headers["etag"].clone();
    let r = get(
        &server,
        "/current/registry/config.json",
        &[&format!("If-None-Match: {etag}")],
    );
    assert_eq!(r.status, 304);
    assert!(r.body.is_empty());

    let r = get(
        &server,
        "/current/registry/config.json",
        &[r#"If-Match: "nope""#],
    );
    assert_eq!(r.status, 412);

    let r = get(&server, "/current/registry/config.json", &["Range: bytes=0-3"]);
    assert_eq!(r.status, 206);
    assert_eq!(r.headers["content-range"], "bytes 0-3/25");
    assert_eq!(r.body, b"{\"dl");

    let r = get(&server, "/current/registry/config.json", &["Range: bytes=999-"]);
    assert_eq!(r.status, 416);

    let r = get(&server, "/nope", &[]);
    assert_eq!(r.status, 404);
    let r = get(&server, "/current/../../etc", &[]);
    assert_eq!(r.status, 404);
    let r = get(&server, "/current/%2e%2e/x", &[]);
    assert_eq!(r.status, 404);

    fs::write(site_dir.join(".publish.lock"), b"").unwrap();
    fs::create_dir_all(site_dir.join(".staging.1")).unwrap();
    fs::write(site_dir.join(".staging.1/index.html"), b"in flight").unwrap();
    for path in ["/.publish.lock", "/.staging.1/index.html", "/unknown/file"] {
        let r = get(&server, path, &[]);
        assert_eq!(r.status, 404, "{path}: {}", r.status);
        assert_ne!(r.body, b"in flight", "{path}");
    }

    let raw = "HEAD /current/registry/config.json HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n";
    let r = request(&server, raw);
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["content-length"], "25");
    assert!(r.body.is_empty());

    let raw = "POST /current/registry/config.json HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    let r = request(&server, raw);
    assert_eq!(r.status, 405);

    std::os::unix::fs::symlink(
        "registry/config.json",
        site_dir.join("generations").join(&gen_id).join("sneaky"),
    )
    .unwrap();
    let r = get(&server, &format!("/generations/{gen_id}/sneaky"), &[]);
    assert_eq!(r.status, 404);
}

#[test]
fn malformed_request_gets_400() {
    let (tmp, site_dir, _) = fixture_site();
    let server = TestServer::boot(&site_dir, tmp);
    let r = request(&server, "NOT A REQUEST\r\n\r\n");
    assert_eq!(r.status, 400);
    assert_eq!(r.body, b"malformed request");
}

#[test]
fn max_connections_refuses_extra_sockets() {
    let (tmp, site_dir, _) = fixture_site();
    let server = TestServer::boot_with(&site_dir, tmp, &["--max-connections", "1"]);
    let addr = server.base_url.trim_start_matches("http://");
    let idle = TcpStream::connect(addr).unwrap();
    std::thread::sleep(Duration::from_millis(100));
    let r = read_response(TcpStream::connect(addr).unwrap());
    assert_eq!(r.status, 503);
    assert_eq!(r.body, b"too many concurrent requests");
    drop(idle);
}

#[test]
fn overlong_header_line_without_newline_is_rejected_early() {
    let (tmp, site_dir, _) = fixture_site();
    let server = TestServer::boot(&site_dir, tmp);
    let addr = server.base_url.trim_start_matches("http://");
    let mut stream = TcpStream::connect(addr).expect("connect");
    stream
        .set_read_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    stream
        .set_write_timeout(Some(Duration::from_secs(5)))
        .unwrap();
    let mut raw = b"GET / HTTP/1.1\r\nHost: x\r\nX-Probe: ".to_vec();
    raw.extend(std::iter::repeat_n(b'a', 8195 - b"X-Probe: ".len()));
    stream.write_all(&raw).unwrap();

    let mut reader = BufReader::new(stream);
    let mut status_line = String::new();
    reader.read_line(&mut status_line).unwrap();
    assert!(
        status_line.starts_with("HTTP/1.1 400"),
        "expected an early 400, got {status_line:?}"
    );
}

#[test]
fn large_body_survives_a_slow_reader() {
    let (tmp, site_dir, _) = fixture_site();
    let body = vec![9u8; 16 << 20];
    fs::write(site_dir.join("blobs/large.crate"), &body).unwrap();
    let server = TestServer::boot(&site_dir, tmp);
    let addr = server.base_url.trim_start_matches("http://");
    let mut stream = TcpStream::connect(addr).expect("connect");
    stream
        .set_read_timeout(Some(std::time::Duration::from_secs(20)))
        .unwrap();
    stream
        .write_all(b"GET /blobs/large.crate HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n")
        .unwrap();
    std::thread::sleep(std::time::Duration::from_millis(500));
    let mut raw = Vec::new();
    stream.read_to_end(&mut raw).unwrap();
    let header_end = raw.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
    assert_eq!(raw.len() - header_end, body.len());
}

#[test]
fn validator_changes_for_same_size_same_second_generations() {
    let (tmp, site_dir, _) = fixture_site();
    let site = Site::new(site_dir.clone());
    let timestamp = std::time::UNIX_EPOCH + Duration::from_secs(1_800_000_000);
    for (id, body) in [("v1", br#"{ "value":1 }"#), ("v2", br#"{ "value":2 }"#)] {
        let staged = site.stage().unwrap();
        let path = staged.path().join("catalog.json");
        fs::write(&path, body).unwrap();
        fs::File::options().write(true).open(&path).unwrap()
            .set_times(fs::FileTimes::new().set_modified(timestamp)).unwrap();
        site.activate(staged.into_path(), id, &|_: &Path| Ok(true)).unwrap();
    }
    fs::remove_file(site_dir.join("current")).unwrap();
    std::os::unix::fs::symlink("generations/v1", site_dir.join("current")).unwrap();
    let server = TestServer::boot(&site_dir, tmp);
    let first = get(&server, "/current/catalog.json", &[]);
    assert_eq!(first.status, 200);
    let conditional = format!("If-None-Match: {}", first.headers["etag"]);
    assert_eq!(get(&server, "/current/catalog.json", &[&conditional]).status, 304);
    fs::remove_file(site_dir.join("current")).unwrap();
    std::os::unix::fs::symlink("generations/v2", site_dir.join("current")).unwrap();
    let second = get(&server, "/current/catalog.json", &[&conditional]);
    assert_eq!(second.status, 200);
    assert_eq!(second.body, br#"{ "value":2 }"#);
    assert_ne!(first.headers["etag"], second.headers["etag"]);
    let conditional = format!("If-None-Match: {}", second.headers["etag"]);
    assert_eq!(get(&server, "/current/catalog.json", &[&conditional]).status, 304);
}
