use h12tiny_client_sync::{http, Client};
use std::io::Read;
use std::net::{IpAddr, ToSocketAddrs};
use std::path::Path;
use std::time::Duration;

use crate::error::{Error, Result};

const USER_AGENT: &str = "mymirror/0.1.0";
const MAX_REDIRECTS: u32 = 5;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(30);
const READ_TIMEOUT: Duration = Duration::from_secs(600);
const MAX_BYTES: u64 = 2 * 1024 * 1024 * 1024;
const ATTEMPTS: u32 = 4;
const FIRST_RETRY_DELAY: Duration = Duration::from_secs(2);

enum Failure {
    Transient(Error),
    Permanent(Error),
}

/// Run `attempt` until it succeeds, fails permanently, or `ATTEMPTS` transient failures occur,
/// doubling the pause between attempts.
fn with_retries<T>(mut attempt: impl FnMut() -> std::result::Result<T, Failure>, pause: impl Fn(Duration)) -> Result<T> {
    let mut delay = FIRST_RETRY_DELAY;
    for remaining in (0..ATTEMPTS).rev() {
        match attempt() {
            Ok(value) => return Ok(value),
            Err(Failure::Permanent(error)) => return Err(error),
            Err(Failure::Transient(error)) if remaining == 0 => return Err(error),
            Err(Failure::Transient(_)) => {
                pause(delay);
                delay *= 2;
            }
        }
    }
    unreachable!("ATTEMPTS is non-zero")
}

fn transient_status(status: u16) -> bool {
    matches!(status, 408 | 429) || status >= 500
}

pub trait Acquire {
    fn fetch(&self, url: &str) -> Result<Vec<u8>>;
}

pub struct HttpsAcquire {
    client: Client,
}

impl HttpsAcquire {
    pub fn new() -> Self {
        Self {
            client: Client::builder().connect_timeout(CONNECT_TIMEOUT).expect("non-zero connect timeout").build(),
        }
    }
}

impl Default for HttpsAcquire {
    fn default() -> Self {
        Self::new()
    }
}

impl Acquire for HttpsAcquire {
    fn fetch(&self, url: &str) -> Result<Vec<u8>> {
        with_retries(|| self.fetch_once(url), std::thread::sleep)
    }
}

impl HttpsAcquire {
    fn fetch_once(&self, url: &str) -> std::result::Result<Vec<u8>, Failure> {
        let mut current = url.to_string();
        for _ in 0..=MAX_REDIRECTS {
            current = validate_url(&current).map_err(Failure::Permanent)?;
            let request = http::Request::builder()
                .method(http::Method::GET)
                .uri(current.as_str())
                .header("user-agent", USER_AGENT)
                .body(Vec::new())
                .map_err(|error| Failure::Permanent(Error::transport(format!("{current}: {error}"))))?;
            let mut response = self
                .client
                .request_with_timeout(request, Some(READ_TIMEOUT))
                .map_err(|error| Failure::Transient(Error::transport(format!("{current}: {error}"))))?;
            let status = response.status().as_u16();
            if matches!(status, 301 | 302 | 303 | 307 | 308) {
                let location = response
                    .headers()
                    .get(http::header::LOCATION)
                    .and_then(|value| value.to_str().ok())
                    .map(str::to_string)
                    .ok_or_else(|| Failure::Permanent(Error::transport(format!("{current}: redirect without Location"))))?;
                current = join_location(&current, &location).map_err(Failure::Permanent)?;
                continue;
            }
            if status != 200 {
                let error = Error::transport(format!("{current}: HTTP {status}"));
                return Err(if transient_status(status) { Failure::Transient(error) } else { Failure::Permanent(error) });
            }
            let mut body = Vec::new();
            {
                let reader = response.body_mut();
                let _ = reader.set_read_timeout(Some(READ_TIMEOUT));
                let mut chunk = [0u8; 65536];
                loop {
                    let read = reader
                        .read(&mut chunk)
                        .map_err(|error| Failure::Transient(Error::transport(format!("{current}: {error}"))))?;
                    if read == 0 {
                        break;
                    }
                    body.extend_from_slice(&chunk[..read]);
                    if body.len() as u64 > MAX_BYTES {
                        return Err(Failure::Permanent(Error::transport(format!(
                            "{current}: response exceeds {MAX_BYTES} bytes"
                        ))));
                    }
                }
            }
            return Ok(body);
        }
        Err(Failure::Permanent(Error::transport(format!("{url}: too many redirects"))))
    }
}

fn validate_url(url: &str) -> Result<String> {
    let rest = url
        .strip_prefix("https://")
        .ok_or_else(|| Error::transport(format!("{url}: only https urls may be fetched")))?;
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    if host.is_empty() || host.contains('@') {
        return Err(Error::transport(format!("{url}: invalid host")));
    }
    let bare = host.split(':').next().unwrap_or("");
    if bare.parse::<IpAddr>().is_ok() {
        return Err(Error::transport(format!("{url}: refusing to fetch an IP literal host")));
    }
    let mut addrs: Vec<IpAddr> = (bare, 443)
        .to_socket_addrs()
        .map_err(|error| Error::transport(format!("could not resolve {bare}: {error}")))?
        .map(|socket| socket.ip())
        .collect();
    addrs.sort();
    addrs.dedup();
    if addrs.is_empty() {
        return Err(Error::transport(format!("could not resolve {bare}")));
    }
    if addrs.iter().any(is_restricted_address) {
        return Err(Error::transport(format!("{bare} resolved to a non-public address")));
    }
    Ok(url.to_string())
}

fn join_location(base: &str, location: &str) -> Result<String> {
    if location.starts_with("https://") {
        return Ok(location.to_string());
    }
    if location.starts_with('/') {
        let scheme_and_host_end = base
            .find("://")
            .and_then(|index| base[index + 3..].find('/').map(|slash| index + 3 + slash))
            .unwrap_or(base.len());
        return Ok(format!("{}{location}", &base[..scheme_and_host_end]));
    }
    Err(Error::transport(format!("{base}: unsupported relative redirect '{location}'")))
}

fn is_restricted_address(ip: &IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let n = u32::from(*v4);
            const SUBNETS: &[(u32, u32)] = &[
                (0x00000000, 8),
                (0x0A000000, 8),
                (0x64400000, 10),
                (0x7F000000, 8),
                (0xA9FE0000, 16),
                (0xAC100000, 12),
                (0xC0000000, 24),
                (0xC0000200, 24),
                (0xC0586300, 24),
                (0xC0A80000, 16),
                (0xC6120000, 15),
                (0xCB007100, 24),
                (0xE0000000, 4),
                (0xF0000000, 4),
            ];
            SUBNETS.iter().any(|(base, prefix)| {
                let mask = if *prefix == 0 { 0 } else { u32::MAX << (32 - prefix) };
                (n & mask) == (base & mask)
            })
        }
        IpAddr::V6(v6) => {
            if v6.to_ipv4_mapped().is_some() {
                return true;
            }
            let n = u128::from(*v6);
            const SUBNETS: &[(u128, u32)] = &[
                (0x00000000000000000000000000000000, 128),
                (0x00000000000000000000000000000001, 128),
                (0x0064FF9B000000000000000000000000, 96),
                (0xFC000000000000000000000000000000, 7),
                (0xFE800000000000000000000000000000, 10),
                (0xFF000000000000000000000000000000, 8),
            ];
            SUBNETS.iter().any(|(base, prefix)| {
                let mask = if *prefix == 0 { 0 } else { u128::MAX << (128 - prefix) };
                (n & mask) == (base & mask)
            })
        }
    }
}

/// Fetches `url`, verifying the bytes against `expected_sha256`, reusing
/// and refreshing a content-addressed cache in `cache_dir`.
pub fn fetch_verified(
    acquire: &dyn Acquire,
    cache_dir: Option<&Path>,
    url: &str,
    expected_sha256: &str,
) -> Result<Vec<u8>> {
    let cached = cache_dir.map(|dir| dir.join(expected_sha256));
    if let Some(path) = &cached
        && let Ok(bytes) = std::fs::read(path)
        && sha256_hex(&bytes) == expected_sha256
    {
        return Ok(bytes);
    }
    let bytes = acquire.fetch(url)?;
    let actual = sha256_hex(&bytes);
    if actual != expected_sha256 {
        return Err(Error::integrity(format!(
            "{url}: sha256 mismatch (expected {expected_sha256}, got {actual})"
        )));
    }
    if let Some(path) = &cached {
        store_cached(path, &bytes)?;
    }
    Ok(bytes)
}

fn store_cached(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = path
        .parent()
        .ok_or_else(|| Error::operation("cache path has no parent"))?;
    std::fs::create_dir_all(parent)?;
    let temporary = parent.join(format!(
        ".tmp-{}-{}",
        std::process::id(),
        path.file_name().unwrap_or_default().to_string_lossy()
    ));
    std::fs::write(&temporary, bytes)?;
    std::fs::rename(&temporary, path)?;
    Ok(())
}

pub(crate) fn lower_hex(bytes: impl AsRef<[u8]>) -> String {
    use std::fmt::Write as _;
    let bytes = bytes.as_ref();
    let mut out = String::with_capacity(bytes.len() * 2);
    for byte in bytes {
        write!(out, "{byte:02x}").expect("writing to a string cannot fail");
    }
    out
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    use sha2::{Digest, Sha256};
    lower_hex(Sha256::digest(bytes))
}


#[cfg(test)]
mod tests {
    use super::{with_retries, Failure, ATTEMPTS};
    use crate::error::Error;
    use std::cell::{Cell, RefCell};

    #[test]
    fn transient_failures_are_retried_with_doubling_pauses_until_success() {
        let calls = Cell::new(0);
        let pauses = RefCell::new(Vec::new());
        let result = with_retries(
            || {
                calls.set(calls.get() + 1);
                if calls.get() < 3 { Err(Failure::Transient(Error::transport("reset"))) } else { Ok(7) }
            },
            |delay| pauses.borrow_mut().push(delay.as_secs()),
        );
        assert_eq!(result.unwrap(), 7);
        assert_eq!(*pauses.borrow(), [2, 4]);
    }

    #[test]
    fn a_permanent_failure_is_not_retried_and_transient_ones_give_up() {
        let calls = Cell::new(0);
        let permanent = with_retries::<()>(
            || {
                calls.set(calls.get() + 1);
                Err(Failure::Permanent(Error::transport("HTTP 404")))
            },
            |_| {},
        );
        assert!(permanent.unwrap_err().to_string().contains("HTTP 404"));
        assert_eq!(calls.get(), 1);
        calls.set(0);
        let exhausted = with_retries::<()>(
            || {
                calls.set(calls.get() + 1);
                Err(Failure::Transient(Error::transport("reset")))
            },
            |_| {},
        );
        assert!(exhausted.is_err());
        assert_eq!(calls.get(), ATTEMPTS);
    }

    use super::is_restricted_address;
    use std::net::IpAddr;

    #[test]
    fn loopback_and_unspecified_addresses_are_restricted() {
        for text in ["127.0.0.1", "::1", "0.0.0.0", "::"] {
            let ip: IpAddr = text.parse().unwrap();
            assert!(is_restricted_address(&ip), "{text}");
        }
    }
}
