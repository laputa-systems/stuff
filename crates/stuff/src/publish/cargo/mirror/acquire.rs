//! Local archive maintenance. This module is not used by production publication.

use std::collections::VecDeque;
use std::io::Read;
use std::net::ToSocketAddrs;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use h12tiny_client_sync::{Client, http};
use mynpm::acquire::resolve_public_host;
use sha2::{Digest, Sha256};

use super::{LockedCrate, download_url, parse_dl_template, parse_index_record};
use super::super::{Rejection, RejectionKind, Store, archive_config::{self, Config}, crate_file,
    input, integrity, limit, model::CRATES_IO_SOURCE, names, semver::Version, store::pins::{self, Pin, Pins}};
use crate::publish::PublishError;

fn from_publish(error: PublishError) -> Rejection {
    match error {
        PublishError::Usage(s) | PublishError::Config(s) => input(s),
        PublishError::Integrity(s) => integrity(s),
        PublishError::Transport(s) => network(s),
        PublishError::Conflict(s) => Rejection::new(RejectionKind::Conflict, s),
        other => Rejection::new(RejectionKind::Operation, other.to_string()),
    }
}
fn network(message: impl Into<String>) -> Rejection { Rejection::new(RejectionKind::Network, message) }

// Never widen the publisher's native archive limits, even if the legacy config does.
fn scan_limits(config: &Config) -> Result<crate_file::Limits, Rejection> {
    let mut limits = config.limits.scan_limits()?;
    let native = crate_file::Limits::default();
    limits.max_compressed = limits.max_compressed.min(native.max_compressed);
    limits.max_expanded = limits.max_expanded.min(native.max_expanded);
    limits.max_entries = limits.max_entries.min(native.max_entries);
    limits.max_ratio = limits.max_ratio.min(native.max_ratio);
    Ok(limits)
}

/// A single HTTP GET that never follows redirects.
///
/// Implementations enforce `max_bytes` while reading, give each network wait no
/// more than the time left before the earlier deadline, authenticate HTTPS, and
/// refuse non-public HTTPS hosts and non-loopback HTTP hosts.
trait Transport: Sync {
    fn get(&self, url: &str, max_bytes: u64, request_deadline: Instant,
        fetch_deadline: Option<Instant>) -> Result<Response, Rejection>;
}

struct Response {
    status: u16,
    location: Option<String>,
    body: Vec<u8>,
}

struct HttpTransport;

impl Transport for HttpTransport {
    fn get(&self, raw: &str, max_bytes: u64, request_deadline: Instant,
        fetch_deadline: Option<Instant>) -> Result<Response, Rejection> {
        let url = stuff_url::Url::parse(raw).map_err(|_| input("invalid upstream URL"))?;
        let host = url.host_str().unwrap_or("").trim_start_matches('[').trim_end_matches(']');
        // A later lookup can still answer differently. TLS authenticates an HTTPS host
        // either way, and plain HTTP is limited to names of this machine.
        match url.scheme() {
            "https" => {
                resolve_public_host(host).map_err(|e| match e {
                    mynpm::error::Error::Network(detail) => network(detail),
                    other => input(other.to_string()),
                })?;
            }
            "http" => require_loopback(host)?,
            _ => return Err(input(format!("unsupported upstream URL scheme: {raw}"))),
        }
        let remaining = || {
            let now = Instant::now();
            if fetch_deadline.is_some_and(|d| now >= d) { return Err(limit("fetch_timeout_secs exceeded")); }
            if now >= request_deadline { return Err(limit("request_timeout_secs exceeded")); }
            Ok(fetch_deadline.map_or(request_deadline, |d| d.min(request_deadline)) - now)
        };
        // Report an expired deadline as such, whatever the socket called it.
        let failed = |error: &dyn std::fmt::Display| match remaining() {
            Err(expired) => expired,
            Ok(_) => network(format!("failed to fetch {url}: {error}")),
        };
        let client = Client::builder().connect_timeout(remaining()?).map_err(|e| failed(&e))?.build();
        let request = http::Request::get(url.as_str())
            .header("user-agent", concat!("stuff/", env!("CARGO_PKG_VERSION")))
            .body(Vec::new()).map_err(|e| input(format!("invalid upstream request for {url}: {e}")))?;
        let mut response = client.request_with_timeout(request, Some(remaining()?)).map_err(|e| failed(&e))?;
        let status = response.status().as_u16();
        let location = response.headers().get(http::header::LOCATION).and_then(|v| v.to_str().ok()).map(str::to_string);
        let mut body = Vec::new();
        if !(200..300).contains(&status) { return Ok(Response { status, location, body }); }
        let reader = response.body_mut();
        let mut chunk = [0u8; 65536];
        loop {
            reader.set_read_timeout(Some(remaining()?)).map_err(|e| failed(&e))?;
            let count = reader.read(&mut chunk).map_err(|e| failed(&e))?;
            if count == 0 { return Ok(Response { status, location, body }); }
            if (body.len() + count) as u64 > max_bytes { return Err(limit("response exceeds size limit")); }
            body.extend_from_slice(&chunk[..count]);
        }
    }
}

fn require_loopback(host: &str) -> Result<(), Rejection> {
    let mut addresses = (host, 80).to_socket_addrs()
        .map_err(|e| network(format!("could not resolve upstream host {host}: {e}")))?.peekable();
    if addresses.peek().is_none() || addresses.any(|a| !a.ip().is_loopback()) {
        return Err(input(format!("plain HTTP upstream {host} is not loopback")));
    }
    Ok(())
}

struct ClientConfig<'a> {
    transport: &'a dyn Transport,
    timeout: Duration,
    redirects: usize,
    metadata_bytes: u64,
    local_origin: bool,
}

impl<'a> ClientConfig<'a> {
    fn new(config: &Config, transport: &'a dyn Transport) -> Result<Self, Rejection> {
        archive_config::check_url_security(&config.upstream.index_url)?;
        let index = stuff_url::Url::parse(&config.upstream.index_url).map_err(|_| input("invalid index URL"))?;
        let secs = u64::try_from(config.limits.request_timeout_secs).map_err(|_| input("invalid request_timeout_secs"))?;
        if secs == 0 { return Err(limit("request_timeout_secs exceeded")); }
        let redirects = usize::try_from(config.limits.redirects).map_err(|_| input("invalid redirects limit"))?.min(super::REDIRECTS);
        let compressed = scan_limits(config)?.max_compressed;
        Ok(Self { transport, timeout: Duration::from_secs(secs.min(600)), redirects,
            metadata_bytes: compressed.saturating_add(10 * 1024 * 1024).min(mynpm::limits::METADATA_BYTES),
            local_origin: index.scheme() == "http" })
    }

    fn get(&self, raw: &str, max_bytes: u64, deadline: Option<Instant>) -> Result<Vec<u8>, Rejection> {
        archive_config::check_url_security(raw)?;
        let mut url = stuff_url::Url::parse(raw).map_err(|_| input("invalid upstream URL"))?;
        let mut previous_https = false;
        for redirect in 0..=self.redirects {
            archive_config::check_url_security(url.as_str())?;
            if url.scheme() == "http" && (!self.local_origin || previous_https) {
                return Err(input("public upstream redirect to loopback forbidden"));
            }
            let now = Instant::now();
            if deadline.is_some_and(|d| now >= d) { return Err(limit("fetch_timeout_secs exceeded")); }
            let end = now.checked_add(self.timeout).ok_or_else(|| input("request timeout out of range"))?;
            let response = self.transport.get(url.as_str(), max_bytes, end, deadline)?;
            if Instant::now() >= end { return Err(limit("request_timeout_secs exceeded")); }
            if deadline.is_some_and(|d| Instant::now() >= d) { return Err(limit("fetch_timeout_secs exceeded")); }
            if response.body.len() as u128 > max_bytes as u128 { return Err(limit("response exceeds size limit")); }
            if (300..400).contains(&response.status) {
                let location = response.location.as_deref().filter(|v| !v.is_empty())
                    .ok_or_else(|| network("redirect without Location"))?;
                if redirect == self.redirects { return Err(network("too many redirects")); }
                if location.contains("://") { archive_config::check_url_security(location)?; }
                if location.starts_with("//") && location.split('/').nth(2).is_some_and(|a| a.contains('@')) {
                    return Err(input("credentials in redirect forbidden"));
                }
                previous_https |= url.scheme() == "https";
                url = url.join(location).map_err(|_| input("invalid upstream redirect"))?;
                continue;
            }
            if !(200..300).contains(&response.status) {
                return Err(network(format!("upstream returned HTTP {} for {url}", response.status)));
            }
            return Ok(response.body);
        }
        Err(network("too many redirects"))
    }

    fn index_record(&self, index: &str, item: &LockedCrate, deadline: Option<Instant>) -> Result<super::UpstreamRecord, Rejection> {
        let shard = names::shard_for_name(&names::lower_name(&item.name)).ok_or_else(|| input("invalid crate name"))?;
        let body = self.get(&format!("{}/{shard}", index.trim_end_matches('/')), self.metadata_bytes, deadline)?;
        parse_index_record(body, &shard, item).map_err(from_publish)
    }
}

/// Add a crate to default pins; network I/O happens without the store lock.
pub fn add(store: &Store, config: &Config, target: &str) -> Result<String, Rejection> {
    add_with_transport(store, config, target, &HttpTransport)
}

fn add_with_transport(store: &Store, config: &Config, target: &str, transport: &dyn Transport) -> Result<String, Rejection> {
    let (name, version) = target.split_once('@').ok_or_else(|| input("expected <name>@<version> format"))?;
    names::validate_crate_name(name)?;
    let version = Version::parse(version)?.to_string();
    let path = store.state_dir().join("pins").join("default.json");
    let read = || if path.exists() { pins::read_pins(&path) } else { Ok(Pins::default()) };
    let contains = |pins: &Pins| pins.registry.iter().any(|p| p.name == name && p.version == version);
    let already = || format!("already pinned {name}@{version}\n");
    if store.with_lock(|| { store.assert_current_format()?; Ok(contains(&read()?)) })? { return Ok(already()); }
    let client = ClientConfig::new(config, transport)?;
    let item = LockedCrate { name: name.to_string(), version: version.clone(), checksum: String::new() };
    let record = client.index_record(&config.upstream.index_url, &item, None)?;
    store.with_lock(|| {
        store.assert_current_format()?;
        let mut pins = read()?;
        if contains(&pins) { return Ok(already()); }
        pins.registry.push(Pin { name: name.to_string(), version: version.clone(), checksum: record.checksum, source: CRATES_IO_SOURCE.to_string() });
        pins::write_pins(&path, &pins)?;
        Ok(format!("added {name}@{version}\n"))
    })
}

struct State {
    queue: VecDeque<LockedCrate>,
    error: Option<Rejection>,
    bytes: u64,
    count: usize,
}

/// Fetch missing pinned artifacts, verifying index, bytes and archive before storing them.
pub fn fetch(store: &Store, config: &Config) -> Result<String, Rejection> {
    fetch_with_transport(store, config, &HttpTransport)
}

fn fetch_with_transport(store: &Store, config: &Config, transport: &dyn Transport) -> Result<String, Rejection> {
    let items = store.with_lock(|| pins::plan(store))?;
    if items.is_empty() { return Ok("fetched 0 packages (0 bytes)\n".into()); }
    let client = ClientConfig::new(config, transport)?;
    let limits = scan_limits(config)?;
    let budget = u64::try_from(config.limits.fetch_bytes).map_err(|_| input("invalid fetch_bytes"))?;
    let seconds = u64::try_from(config.limits.fetch_timeout_secs).map_err(|_| input("invalid fetch_timeout_secs"))?;
    let workers = usize::try_from(config.limits.concurrent_requests.max(1)).unwrap_or(usize::MAX).min(items.len());
    let config_url = format!("{}/config.json", config.upstream.index_url.trim_end_matches('/'));
    let template = parse_dl_template(client.get(&config_url, client.metadata_bytes, None)?).map_err(from_publish)?;
    let deadline = Instant::now().checked_add(Duration::from_secs(seconds)).ok_or_else(|| input("fetch timeout out of range"))?;
    let state = Mutex::new(State { queue: items.into(), error: None, bytes: 0, count: 0 });
    std::thread::scope(|scope| {
        for _ in 0..workers {
            scope.spawn(|| loop {
                let item = {
                    let mut state = state.lock().unwrap();
                    if state.error.is_some() { return; }
                    match state.queue.pop_front() { Some(item) => item, None => return }
                };
                let result = (|| {
                    if Instant::now() >= deadline { return Err(limit("fetch_timeout_secs exceeded")); }
                    let mut record = client.index_record(&config.upstream.index_url, &item, Some(deadline))?;
                    if record.checksum != item.checksum { return Err(integrity(format!("trust chain violation for {} {}: pin checksum {} != index cksum {}", item.name, item.version, item.checksum, record.checksum))); }
                    let url = download_url(&template, &item).map_err(from_publish)?;
                    let archive = client.get(&url, limits.max_compressed, Some(deadline))?;
                    let actual = crate::publish::lower_hex(Sha256::digest(&archive));
                    if actual != item.checksum { return Err(integrity(format!("download checksum mismatch for {} {}: expected {}, got {actual}", item.name, item.version, item.checksum))); }
                    crate_file::scan(&archive, &item.name, &item.version, &limits)?;
                    {
                        let mut state = state.lock().unwrap();
                        let size = archive.len() as u64;
                        if size > budget.saturating_sub(state.bytes) { return Err(limit("fetch byte budget exceeded")); }
                        state.bytes += size;
                    }
                    record.acquired_at = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs());
                    store.with_lock(|| {
                        if Instant::now() >= deadline { return Err(limit("fetch_timeout_secs exceeded")); }
                        if store.ingest_blob(archive.as_slice())? != item.checksum { return Err(integrity("ingested checksum mismatch")); }
                        store.put_upstream_record(&record).map(drop)
                    })?;
                    Ok(())
                })();
                let mut state = state.lock().unwrap();
                match result { Ok(()) => state.count += 1, Err(error) => if state.error.is_none() { state.error = Some(error); } }
            });
        }
    });
    let state = state.into_inner().unwrap();
    if let Some(error) = state.error { return Err(error); }
    Ok(format!("fetched {} packages ({} bytes)\n", state.count, state.bytes))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::io::Write;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::thread;

    struct Fixture {
        replies: Mutex<HashMap<String, (u16, String, Vec<u8>)>>,
        active: AtomicUsize,
        peak: AtomicUsize,
        delay: AtomicBool,
    }
    impl Fixture {
        fn new() -> Self {
            let fixture = Self { replies: Mutex::new(HashMap::new()), active: AtomicUsize::new(0),
                peak: AtomicUsize::new(0), delay: AtomicBool::new(false) };
            fixture.reply("/config.json", 200, "", br#"{"dl":"http://127.0.0.1/dl/{crate}/{version}"}"#.to_vec());
            fixture
        }
        fn reply(&self, path: &str, status: u16, location: &str, body: Vec<u8>) {
            self.replies.lock().unwrap().insert(path.into(), (status, location.into(), body));
        }
        fn add(&self, name: &str, archive: Vec<u8>) -> String {
            let checksum = crate::publish::lower_hex(Sha256::digest(&archive));
            let line = format!("{{\"name\":\"{name}\",\"vers\":\"1.0.0\",\"deps\":[],\"cksum\":\"{checksum}\",\"features\":{{}},\"yanked\":false}}\n");
            let shard = names::shard_for_name(name).unwrap();
            self.reply(&format!("/{shard}"), 200, "", line.into_bytes());
            self.reply(&format!("/dl/{name}/1.0.0"), 200, "", archive);
            checksum
        }
        fn config(&self) -> Config {
            let mut config = Config::default(); config.upstream.index_url = "http://127.0.0.1/".into(); config
        }
    }
    impl Transport for Fixture {
        fn get(&self, raw: &str, max_bytes: u64, request_deadline: Instant, fetch_deadline: Option<Instant>) -> Result<Response, Rejection> {
            let url = stuff_url::Url::parse(raw).unwrap();
            let download = url.path().starts_with("/dl/");
            if download {
                let now = self.active.fetch_add(1, Ordering::SeqCst) + 1;
                self.peak.fetch_max(now, Ordering::SeqCst);
                while self.delay.load(Ordering::SeqCst) {
                    if Instant::now() >= request_deadline || fetch_deadline.is_some_and(|d| Instant::now() >= d) {
                        self.active.fetch_sub(1, Ordering::SeqCst);
                        return Err(limit("deadline exceeded"));
                    }
                    thread::sleep(Duration::from_millis(5));
                }
                thread::sleep(Duration::from_millis(30));
                self.active.fetch_sub(1, Ordering::SeqCst);
            }
            if Instant::now() >= request_deadline || fetch_deadline.is_some_and(|d| Instant::now() >= d) { return Err(limit("deadline exceeded")); }
            let (status, location, body) = self.replies.lock().unwrap().get(url.path()).cloned().unwrap_or((404, String::new(), vec![]));
            if body.len() as u64 > max_bytes { return Err(limit("response exceeds size limit")); }
            Ok(Response { status, location: Some(location), body })
        }
    }
    fn archive(name: &str) -> Vec<u8> {
        let manifest = format!("[package]\nname = \"{name}\"\nversion = \"1.0.0\"\n");
        let mut tar = tar::Builder::new(Vec::new());
        let mut header = tar::Header::new_gnu();
        header.set_size(manifest.len() as u64); header.set_mode(0o644); header.set_cksum();
        tar.append_data(&mut header, format!("{name}-1.0.0/Cargo.toml"), manifest.as_bytes()).unwrap();
        let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        encoder.write_all(&tar.into_inner().unwrap()).unwrap(); encoder.finish().unwrap()
    }
    fn pin(store: &Store, name: &str, checksum: &str) {
        store.with_lock(|| {
            let path = store.state_dir().join("pins").join("project.json");
            let mut pins = if path.exists() { pins::read_pins(&path)? } else { Pins::default() };
            pins.registry.push(Pin { name: name.into(), version: "1.0.0".into(), checksum: checksum.into(), source: CRATES_IO_SOURCE.into() });
            pins::write_pins(&path, &pins)
        }).unwrap();
    }
    #[test]
    fn add_fetch_and_duplicate_are_compatible() {
        let fixture = Fixture::new(); let bytes = archive("alpha"); let checksum = fixture.add("alpha", bytes.clone());
        let dir = tempfile::tempdir().unwrap(); let store = Store::new(dir.path()); let config = fixture.config();
        assert_eq!(add_with_transport(&store, &config, "alpha@1.0.0", &fixture).unwrap(), "added alpha@1.0.0\n");
        assert_eq!(add(&store, &config, "alpha@1.0.0").unwrap(), "already pinned alpha@1.0.0\n");
        assert_eq!(pins::plan(&store).unwrap()[0].checksum, checksum);
        assert_eq!(fetch_with_transport(&store, &config, &fixture).unwrap(), format!("fetched 1 packages ({} bytes)\n", bytes.len()));
        assert_eq!(fetch(&store, &config).unwrap(), "fetched 0 packages (0 bytes)\n");
        store.verify().unwrap();
        let record = store.load_upstream_records().unwrap().pop().unwrap();
        assert_eq!(record.checksum, checksum); assert!(record.acquired_at > 0); assert!(record.raw_index_line.contains(&checksum));
        assert!(add_with_transport(&store, &config, "alpha", &fixture).is_err());
        assert!(add_with_transport(&store, &config, "alpha@9.9.9", &fixture).is_err());
    }
    #[test]
    fn trust_and_limits_fail_without_blob_or_record() {
        let fixture = Fixture::new(); let bytes = archive("alpha"); let checksum = fixture.add("alpha", bytes.clone());
        let dir = tempfile::tempdir().unwrap(); let store = Store::new(dir.path()); let config = fixture.config();
        pin(&store, "alpha", &"0".repeat(64));
        assert_eq!(fetch_with_transport(&store, &config, &fixture).unwrap_err().kind, RejectionKind::Integrity);
        std::fs::remove_file(store.state_dir().join("pins").join("project.json")).unwrap(); pin(&store, "alpha", &checksum);
        fixture.reply("/dl/alpha/1.0.0", 200, "", b"substituted".to_vec());
        assert!(fetch_with_transport(&store, &config, &fixture).unwrap_err().detail.contains("download checksum mismatch"));
        fixture.reply("/dl/alpha/1.0.0", 200, "", bytes);
        let mut restricted = config.clone(); restricted.limits.fetch_bytes = 10;
        assert_eq!(fetch_with_transport(&store, &restricted, &fixture).unwrap_err().kind, RejectionKind::Limit);
        restricted = config.clone(); restricted.limits.fetch_timeout_secs = 0;
        assert!(fetch_with_transport(&store, &restricted, &fixture).unwrap_err().detail.contains("fetch_timeout_secs"));
        restricted = config.clone(); restricted.limits.max_compressed = 10;
        assert_eq!(fetch_with_transport(&store, &restricted, &fixture).unwrap_err().kind, RejectionKind::Limit);
        assert!(!store.blob_path(&checksum).exists()); assert!(store.load_upstream_records().unwrap().is_empty());
        let bad = fixture.add("wrong", archive("other"));
        std::fs::remove_file(store.state_dir().join("pins").join("project.json")).unwrap(); pin(&store, "wrong", &bad);
        assert_eq!(fetch_with_transport(&store, &config, &fixture).unwrap_err().kind, RejectionKind::Integrity);
        assert!(!store.blob_path(&bad).exists());
    }
    #[test]
    fn concurrent_downloads_are_bounded_and_do_not_hold_store_lock() {
        let fixture = Fixture::new(); let dir = tempfile::tempdir().unwrap(); let store = Store::new(dir.path());
        for i in 0..6 { let name = format!("crate{i}"); let checksum = fixture.add(&name, archive(&name)); pin(&store, &name, &checksum); }
        let mut config = fixture.config(); config.limits.concurrent_requests = 3; fixture.delay.store(true, Ordering::SeqCst);
        thread::scope(|scope| {
            let handle = scope.spawn(|| fetch_with_transport(&store, &config, &fixture));
            let deadline = Instant::now() + Duration::from_secs(5);
            while fixture.active.load(Ordering::SeqCst) < 3 && Instant::now() < deadline { thread::sleep(Duration::from_millis(5)); }
            assert_eq!(fixture.active.load(Ordering::SeqCst), 3); store.with_lock(|| Ok(())).unwrap();
            fixture.delay.store(false, Ordering::SeqCst);
            assert!(handle.join().unwrap().unwrap().starts_with("fetched 6 packages"));
        });
        assert_eq!(fixture.peak.load(Ordering::SeqCst), 3); store.verify().unwrap();
    }
    /// Serves one connection; dropping it waits for the server to finish.
    struct Served { url: String, address: std::net::SocketAddr, thread: Option<thread::JoinHandle<()>> }
    impl Drop for Served {
        fn drop(&mut self) {
            // Releases `accept` when the client never connected.
            let _ = std::net::TcpStream::connect(self.address);
            let served = self.thread.take().unwrap().join();
            if !thread::panicking() { served.unwrap(); }
        }
    }
    fn serve(respond: impl FnOnce(&mut std::net::TcpStream) + Send + 'static) -> Served {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let thread = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = Vec::new(); let mut byte = [0];
            while !request.ends_with(b"\r\n\r\n") && stream.read(&mut byte).unwrap() == 1 { request.push(byte[0]); }
            respond(&mut stream);
        });
        Served { url: format!("http://{address}/crate"), address, thread: Some(thread) }
    }
    fn send(text: &'static str) -> impl FnOnce(&mut std::net::TcpStream) + Send + 'static {
        move |stream| stream.write_all(text.as_bytes()).unwrap()
    }
    #[test]
    fn http_transport_bounds_size_and_leaves_redirects_to_the_caller() {
        let end = Instant::now() + Duration::from_secs(20);
        let get = |url: &str, max| HttpTransport.get(url, max, end, None);
        let five = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nhello";
        assert_eq!(get(&serve(send(five)).url, 5).unwrap().body, b"hello");
        assert_eq!(get(&serve(send(five)).url, 4).err().unwrap().kind, RejectionKind::Limit);
        let unframed = "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\nhello";
        assert_eq!(get(&serve(send(unframed)).url, 4).err().unwrap().kind, RejectionKind::Limit);
        let moved = get(&serve(send("HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 0\r\n\r\n")).url, 5).unwrap();
        assert_eq!((moved.status, moved.location.as_deref()), (302, Some("/next")));
        let cut = "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nhello";
        assert_eq!(get(&serve(send(cut)).url, 9).err().unwrap().kind, RejectionKind::Network);
    }
    #[test]
    fn http_transport_stops_a_trickling_body_and_silent_headers_at_the_deadline() {
        let trickle = || serve(|stream| {
            stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 100000\r\n\r\n").unwrap();
            while stream.write_all(b"x").is_ok() { thread::sleep(Duration::from_millis(20)); }
        });
        let silent = || serve(|stream| { let _ = stream.read(&mut [0]); });
        let started = Instant::now(); let late = started + Duration::from_secs(60);
        for served in [trickle(), silent()] {
            let soon = Instant::now() + Duration::from_millis(300);
            assert!(HttpTransport.get(&served.url, 200_000, soon, Some(late)).err().unwrap().detail.contains("request_timeout_secs"));
        }
        for served in [trickle(), silent()] {
            let soon = Instant::now() + Duration::from_millis(300);
            assert!(HttpTransport.get(&served.url, 200_000, late, Some(soon)).err().unwrap().detail.contains("fetch_timeout_secs"));
        }
        assert!(started.elapsed() < Duration::from_secs(30));
    }
    #[test]
    fn http_transport_refuses_private_https_and_remote_http_hosts() {
        let end = Instant::now() + Duration::from_secs(20);
        for url in ["https://127.0.0.1/x", "https://[::1]/x", "https://10.0.0.1/x", "http://192.0.2.1/x", "file:///etc/passwd"] {
            let error = HttpTransport.get(url, 10, end, None).err().unwrap();
            assert_eq!(error.kind, RejectionKind::Input, "{url}: {}", error.detail);
        }
    }
    #[test]
    fn untrusted_redirects_and_urls_are_rejected() {
        let fixture = Fixture::new(); let config = fixture.config(); let client = ClientConfig::new(&config, &fixture).unwrap();
        for target in ["http://example.com/insecure", "ftp://example.com/x", "https://user@example.com/x", "//user@127.0.0.1/x"] {
            fixture.reply("/redirect", 302, target, vec![]);
            assert_eq!(client.get("http://127.0.0.1/redirect", 1000, None).unwrap_err().kind, RejectionKind::Input, "{target}");
        }
        fixture.reply("/redirect", 302, "http://127.0.0.1/config.json", vec![]);
        assert!(client.get("http://127.0.0.1/redirect", 1000, None).is_ok());
        fixture.reply("/redirect", 302, "http://127.0.0.1/redirect", vec![]);
        assert_eq!(client.get("http://127.0.0.1/redirect", 1000, None).unwrap_err().kind, RejectionKind::Network);
        let mut external = config.clone(); external.upstream.index_url = "http://example.com".into();
        assert!(ClientConfig::new(&external, &fixture).is_err());
        let mut public = ClientConfig::new(&config, &fixture).unwrap(); public.local_origin = false;
        assert!(public.get("http://127.0.0.1/", 100, None).is_err());
    }
}
