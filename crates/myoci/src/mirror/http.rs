#![forbid(unsafe_code)]

use crate::error::{Error, Result};
use h12tiny_client_sync::{http, Client, ResponseBody};
use std::io::{Read, Write};
use std::time::Duration;
use stuff_store::retry::{announce_and_sleep, is_transient_status, with_retries, Failure};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(120);
const MAX_REDIRECTS: usize = 6;
const MAX_INLINE_BODY: u64 = 16 * 1024 * 1024;

#[derive(Debug)]
pub struct HttpResponse {
    pub status: u16,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

impl HttpResponse {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.as_str())
    }
}

struct RawResponse {
    status: u16,
    headers: Vec<(String, String)>,
    body: ResponseBody,
}

pub struct RegistryHttp {
    client: Client,
}

impl RegistryHttp {
    pub fn new() -> Self {
        Self {
            client: Client::builder().connect_timeout(CONNECT_TIMEOUT).expect("non-zero connect timeout").build(),
        }
    }

    pub fn get_json(
        &self,
        url: &str,
        accept: &str,
        token: Option<&str>,
        max_body: u64,
    ) -> Result<HttpResponse> {
        let limit = max_body.min(MAX_INLINE_BODY);
        // The answer of a server that stays busy goes to the caller, which knows what was asked for.
        let answered = with_retries(
            || {
                let raw = self.open(url, accept, token, 0).map_err(without_answer)?;
                let mut body = Vec::new();
                drain(raw.body, limit, url, &mut body).map_err(without_answer)?;
                let response = HttpResponse { status: raw.status, headers: raw.headers, body };
                if is_transient_status(response.status) {
                    let error = status_error(url, response.status);
                    let retry_after = response.header("retry-after").map(str::to_string);
                    let status = response.status;
                    return Err(Failure::of_status((error, Some(response)), status, retry_after.as_deref()));
                }
                Ok(response)
            },
            |(error, _), delay| announce_and_sleep(error, delay),
        );
        match answered {
            Ok(response) | Err((_, Some(response))) => Ok(response),
            Err((error, None)) => Err(error),
        }
    }

    pub fn get_authed(
        &self,
        url: &str,
        accept: &str,
        repository: &str,
        max_body: u64,
    ) -> Result<HttpResponse> {
        let first = self.get_json(url, accept, None, max_body)?;
        if first.status != 401 {
            return Ok(first);
        }
        let Some(challenge) = first.header("www-authenticate").map(str::to_string) else {
            return Ok(first);
        };
        let Some(bearer) = parse_bearer_challenge(&challenge) else {
            return Ok(first);
        };
        let scope = bearer.scope.unwrap_or_else(|| format!("repository:{repository}:pull"));
        let mut token_url = stuff_url::Url::parse(&bearer.realm)
            .map_err(|error| Error::Network(format!("invalid realm in www-authenticate: {error}")))?;
        let query = format!(
            "service={}&scope={}",
            percent_encode(bearer.service.as_deref().unwrap_or("")),
            percent_encode(&scope)
        );
        let token_url_text = token_endpoint_url(token_url.as_str(), &query);
        token_url = stuff_url::Url::parse(&token_url_text)
            .map_err(|error| Error::Network(format!("invalid token URL: {error}")))?;
        let response = self.get_json(token_url.as_str(), "application/json", None, 1 << 20)?;
        if response.status != 200 {
            return Err(Error::Network(format!(
                "token endpoint returned HTTP {}",
                response.status
            )));
        }
        let value: deser_value::Value = deser_json::from_slice(&response.body)
            .map_err(|error| Error::Network(format!("token endpoint returned invalid JSON: {error}")))?;
        let token = value
            .as_map()
            .and_then(|map| {
                map.get("token")
                    .or_else(|| map.get("access_token"))
                    .and_then(|value| value.as_str())
            })
            .map(str::to_string)
            .ok_or_else(|| Error::Network("token endpoint response has no token".to_string()))?;
        self.get_json(url, accept, Some(&token), max_body)
    }

    pub fn get_to_file(
        &self,
        url: &str,
        max_bytes: u64,
        repository: &str,
        target: &std::path::Path,
    ) -> Result<u64> {
        with_retries(|| self.get_to_file_once(url, max_bytes, repository, target), announce_and_sleep)
    }

    fn get_to_file_once(
        &self,
        url: &str,
        max_bytes: u64,
        repository: &str,
        target: &std::path::Path,
    ) -> std::result::Result<u64, Failure<Error>> {
        let first = self.open(url, "application/octet-stream", None, 0)?;
        let raw = if first.status == 401 {
            drop(first.body);
            let Some(challenge) = first.headers
                .iter()
                .find(|(name, _)| name.eq_ignore_ascii_case("www-authenticate"))
                .map(|(_, value)| value.clone())
            else {
                return Err(Failure::Permanent(Error::Network(format!("registry requires credentials for {url}"))));
            };
            let Some(bearer) = parse_bearer_challenge(&challenge) else {
                return Err(Failure::Permanent(Error::Network(format!("registry requires credentials for {url}"))));
            };
            let scope = bearer.scope.unwrap_or_else(|| format!("repository:{repository}:pull"));
            let query = format!(
                "service={}&scope={}",
                percent_encode(bearer.service.as_deref().unwrap_or("")),
                percent_encode(&scope)
            );
            let token_url = token_endpoint_url(&bearer.realm, &query);
            let response = self.get_json(&token_url, "application/json", None, 1 << 20).map_err(Failure::Permanent)?;
            if response.status != 200 {
                return Err(Failure::Permanent(Error::Network(format!(
                    "token endpoint returned HTTP {}",
                    response.status
                ))));
            }
            let value: deser_value::Value = deser_json::from_slice(&response.body)
                .map_err(|error| {
                    Failure::Permanent(Error::Network(format!("token endpoint returned invalid JSON: {error}")))
                })?;
            let token = value
                .as_map()
                .and_then(|map| {
                    map.get("token")
                        .or_else(|| map.get("access_token"))
                        .and_then(|value| value.as_str())
                })
                .map(str::to_string)
                .ok_or_else(|| {
                    Failure::Permanent(Error::Network("token endpoint response has no token".to_string()))
                })?;
            self.open(url, "application/octet-stream", Some(&token), 0)?
        } else {
            first
        };
        if raw.status == 404 {
            return Err(Failure::Permanent(Error::Input(format!("{url} was not found"))));
        }
        if raw.status != 200 {
            let retry_after =
                raw.headers.iter().find(|(name, _)| name == "retry-after").map(|(_, value)| value.as_str());
            return Err(Failure::of_status(status_error(url, raw.status), raw.status, retry_after));
        }
        let could_not = |action: &str, error: std::io::Error| {
            Failure::Permanent(Error::Operation(format!("could not {action} {}: {error}", target.display())))
        };
        let mut reader = raw.body;
        let _ = reader.set_read_timeout(Some(REQUEST_TIMEOUT));
        let mut file = std::fs::File::create(target).map_err(|error| could_not("create", error))?;
        let mut buffer = vec![0u8; 256 * 1024];
        let mut written = 0u64;
        loop {
            let read = reader.read(&mut buffer).map_err(|error| {
                Failure::Transient(Error::Network(format!("could not read {url}: {error}")))
            })?;
            if read == 0 {
                return Ok(written);
            }
            written += read as u64;
            if written > max_bytes {
                let _ = std::fs::remove_file(target);
                return Err(Failure::Permanent(Error::Limit(format!(
                    "response from {url} exceeds the {max_bytes}-byte limit"
                ))));
            }
            file.write_all(&buffer[..read]).map_err(|error| could_not("write", error))?;
        }
    }

    fn open(
        &self,
        url: &str,
        accept: &str,
        token: Option<&str>,
        depth: usize,
    ) -> std::result::Result<RawResponse, Failure<Error>> {
        let refused = |message: String| Failure::Permanent(Error::Network(message));
        let raw = self.request_raw(url, accept, token)?;
        if matches!(raw.status, 301 | 302 | 303 | 307 | 308) {
            let location = raw
                .headers
                .iter()
                .find(|(name, _)| name.eq_ignore_ascii_case("location"))
                .map(|(_, value)| value.clone());
            let Some(location) = location else {
                return Ok(raw);
            };
            drop(raw.body);
            if depth >= MAX_REDIRECTS {
                return Err(refused(format!("too many redirects for {url}")));
            }
            let base =
                stuff_url::Url::parse(url).map_err(|error| refused(format!("invalid URL {url}: {error}")))?;
            let joined =
                base.join(&location).map_err(|error| refused(format!("invalid redirect {location}: {error}")))?;
            check_redirect_target(&joined).map_err(Failure::Permanent)?;
            return self.open(joined.as_str(), accept, None, depth + 1);
        }
        Ok(raw)
    }

    fn request_raw(
        &self,
        url: &str,
        accept: &str,
        token: Option<&str>,
    ) -> std::result::Result<RawResponse, Failure<Error>> {
        let mut builder = http::Request::builder()
            .method(http::Method::GET)
            .uri(url.to_string())
            .header("user-agent", concat!("myoci/", env!("CARGO_PKG_VERSION")))
            .header("accept", accept)
            .header("accept-encoding", "identity");
        if let Some(token) = token {
            builder = builder.header("authorization", format!("Bearer {token}"));
        }
        let request = builder
            .body(Vec::new())
            .map_err(|error| Failure::Permanent(Error::Network(format!("request for {url}: {error}"))))?;
        let response = self
            .client
            .request_with_timeout(request, Some(REQUEST_TIMEOUT))
            .map_err(|error| Failure::Transient(Error::Network(format!("could not reach {url}: {error}"))))?;
        let status = response.status().as_u16();
        let headers: Vec<(String, String)> = response
            .headers()
            .iter()
            .map(|(name, value)| {
                (
                    name.as_str().to_ascii_lowercase(),
                    value.to_str().unwrap_or("").to_string(),
                )
            })
            .collect();
        Ok(RawResponse {
            status,
            headers,
            body: response.into_body(),
        })
    }
}

/// A failure of `get_json` that has no answer to hand to the caller.
fn without_answer(failure: Failure<Error>) -> Failure<(Error, Option<HttpResponse>)> {
    match failure {
        Failure::Transient(error) => Failure::Transient((error, None)),
        Failure::Busy(error, asked) => Failure::Busy((error, None), asked),
        Failure::Permanent(error) => Failure::Permanent((error, None)),
    }
}

fn status_error(url: &str, status: u16) -> Error {
    Error::Network(format!("{url} returned HTTP {status}"))
}

fn drain(
    mut body: ResponseBody,
    max_body: u64,
    url: &str,
    out: &mut Vec<u8>,
) -> std::result::Result<(), Failure<Error>> {
    let _ = body.set_read_timeout(Some(REQUEST_TIMEOUT));
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let read = body
            .read(&mut buffer)
            .map_err(|error| Failure::Transient(Error::Network(format!("could not read {url}: {error}"))))?;
        if read == 0 {
            return Ok(());
        }
        if (out.len() + read) as u64 > max_body {
            return Err(Failure::Permanent(Error::Limit(format!(
                "response from {url} exceeds the {max_body}-byte limit"
            ))));
        }
        out.extend_from_slice(&buffer[..read]);
    }
}

fn token_endpoint_url(realm: &str, query: &str) -> String {
    let base = realm.trim_end_matches(['?', '&']);
    let separator = if base.contains('?') { '&' } else { '?' };
    format!("{base}{separator}{query}")
}

fn check_redirect_target(target: &stuff_url::Url) -> Result<()> {
    match target.scheme() {
        "https" => {}
        "http" => {
            let host = target.host_str().unwrap_or("");
            if !is_loopback(host) {
                return Err(Error::Network(format!(
                    "refusing to follow a plain-HTTP redirect to {target}"
                )));
            }
        }
        scheme => {
            return Err(Error::Network(format!(
                "refusing to follow a redirect with scheme {scheme:?}"
            )));
        }
    }
    if let Some(host) = target.host_str() {
        let bare = host.trim_start_matches('[').trim_end_matches(']');
        if is_loopback(bare) {
            return Ok(());
        }
        if let Ok(address) = bare.parse::<std::net::IpAddr>()
            && is_private_address(&address)
        {
            return Err(Error::Network(format!(
                "refusing to follow a redirect to a private address {address}"
            )));
        }
    }
    Ok(())
}

fn is_private_address(address: &std::net::IpAddr) -> bool {
    match address {
        std::net::IpAddr::V4(ipv4) => {
            ipv4.is_loopback() || ipv4.is_private() || ipv4.is_link_local() || ipv4.is_unspecified()
        }
        std::net::IpAddr::V6(ipv6) => {
            if let Some(mapped) = ipv6.to_ipv4_mapped() {
                return is_private_address(&std::net::IpAddr::V4(mapped));
            }
            let segments = ipv6.segments();
            ipv6.is_loopback()
                || ipv6.is_unspecified()
                || (segments[0] & 0xfe00) == 0xfc00
                || (segments[0] & 0xffc0) == 0xfe80
        }
    }
}

pub fn is_loopback(host: &str) -> bool {
    fn ip_is_loopback(text: &str) -> bool {
        matches!(text.parse::<std::net::IpAddr>(), Ok(address) if address.is_loopback())
    }
    if let Some(rest) = host.strip_prefix('[') {
        return match rest.find(']') {
            Some(end) => ip_is_loopback(&rest[..end]),
            None => false,
        };
    }
    if host.matches(':').count() == 1 {
        let host_only = host.split(':').next().unwrap_or(host);
        if host_only.eq_ignore_ascii_case("localhost") {
            return true;
        }
        return ip_is_loopback(host_only);
    }
    host.eq_ignore_ascii_case("localhost") || ip_is_loopback(host)
}

impl Default for RegistryHttp {
    fn default() -> Self {
        Self::new()
    }
}

pub fn registry_base(registry: &str, repository: &str) -> String {
    let scheme = if is_loopback(registry) { "http" } else { "https" };
    let host = if registry == "docker.io" {
        "registry-1.docker.io"
    } else {
        registry
    };
    format!("{scheme}://{host}/v2/{repository}")
}

pub const MANIFEST_ACCEPT: &str = concat!(
    "application/vnd.oci.image.index.v1+json,",
    "application/vnd.oci.image.manifest.v1+json,",
    "application/vnd.docker.distribution.manifest.list.v2+json,",
    "application/vnd.docker.distribution.manifest.v2+json"
);

struct BearerChallenge {
    realm: String,
    service: Option<String>,
    scope: Option<String>,
}

fn parse_bearer_challenge(challenge: &str) -> Option<BearerChallenge> {
    let rest = challenge.strip_prefix("Bearer ")?;
    let mut realm = None;
    let mut service = None;
    let mut scope = None;
    for part in split_challenge_params(rest) {
        let (name, value) = part.split_once('=')?;
        let value = value.trim().trim_matches('"').to_string();
        match name.trim() {
            "realm" => realm = Some(value),
            "service" => service = Some(value),
            "scope" => scope = Some(value),
            _ => {}
        }
    }
    Some(BearerChallenge {
        realm: realm?,
        service,
        scope,
    })
}

fn split_challenge_params(rest: &str) -> Vec<String> {
    let mut parts = Vec::new();
    let mut current = String::new();
    let mut in_quotes = false;
    for ch in rest.chars() {
        match ch {
            '"' => {
                in_quotes = !in_quotes;
                current.push(ch);
            }
            ',' if !in_quotes => {
                parts.push(current.trim().to_string());
                current.clear();
            }
            _ => current.push(ch),
        }
    }
    if !current.trim().is_empty() {
        parts.push(current.trim().to_string());
    }
    parts
}

fn percent_encode(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for byte in value.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_endpoint_url_handles_realms_with_and_without_queries() {
        assert_eq!(
            token_endpoint_url("https://registry.example.com/token", "service=x&scope=y"),
            "https://registry.example.com/token?service=x&scope=y"
        );
        assert_eq!(
            token_endpoint_url("https://registry.example.com/token?tenant=a&", "service=x&scope=y"),
            "https://registry.example.com/token?tenant=a&service=x&scope=y"
        );
        assert_eq!(
            token_endpoint_url("https://registry.example.com/token?tenant=a", "service=x&scope=y"),
            "https://registry.example.com/token?tenant=a&service=x&scope=y"
        );
        assert_eq!(
            token_endpoint_url("https://registry.example.com/token?", "service=x&scope=y"),
            "https://registry.example.com/token?service=x&scope=y"
        );
    }

    #[test]
    fn redirects_are_bounded_by_scheme_and_address() {
        let parse = |text: &str| stuff_url::Url::parse(text).unwrap();
        assert!(check_redirect_target(&parse("https://cdn.example.com/layer")).is_ok());
        assert!(check_redirect_target(&parse("http://127.0.0.1:8080/blob")).is_ok());
        assert!(check_redirect_target(&parse("http://[::1]/blob")).is_ok());
        assert!(check_redirect_target(&parse("http://10.1.2.3/blob")).is_err());
        assert!(check_redirect_target(&parse("http://169.254.169.254/latest")).is_err());
        assert!(check_redirect_target(&parse("https://192.168.0.1/")).is_err());
        assert!(check_redirect_target(&parse("https://10.0.0.5/")).is_err());
        assert!(check_redirect_target(&parse("https://[fd00::1]/")).is_err());
        assert!(check_redirect_target(&parse("file:///etc/passwd")).is_err());
        assert!(check_redirect_target(&parse("gopher://127.0.0.1/")).is_err());
        assert!(check_redirect_target(&parse("https://docker.io/library/alpine")).is_ok());
    }
}

#[cfg(test)]
mod host_tests {
    use super::*;

    #[test]
    fn loopback_detection_handles_hosts_ports_and_v6() {
        assert!(is_loopback("127.0.0.1"));
        assert!(is_loopback("127.0.0.2:8080"));
        assert!(is_loopback("localhost"));
        assert!(is_loopback("localhost:8080"));
        assert!(is_loopback("[::1]"));
        assert!(is_loopback("[::1]:8080"));
        assert!(is_loopback("::1"));
        assert!(!is_loopback("10.0.0.1"));
        assert!(!is_loopback("192.168.1.1:8080"));
        assert!(!is_loopback("registry-1.docker.io"));
        assert!(!is_loopback("docker.io"));
    }
}
