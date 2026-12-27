#![forbid(unsafe_code)]

use std::io::Read as _;
use std::sync::mpsc::{self, Sender};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use deser_value::Value;
use h12tiny_client_sync::{http, Client};

use crate::publish::cargo::stop;
use crate::publish::interrupt::Hold;
use crate::publish::{Environment, PublishError, Registry};
use crate::publish::service::PublishingService;
use crate::publish::r2::sigv4;

/// Another writer's lease is renewed while it publishes and expires five minutes after it stops,
/// so `begin` polls a held lease within the retry window instead of failing the publish.
const LEASE_HELD_POLL: Duration = Duration::from_secs(30);
const LEASE_LIFE: Duration = Duration::from_secs(300);
const RENEW_EVERY: Duration = Duration::from_secs(60);
/// How long a stopped publish waits for the coordinator to take its lease back.
const RELEASE_WAIT: Duration = Duration::from_secs(5);
const SIGNAL_POLL: Duration = Duration::from_millis(50);
/// Everything is uploaded when a generation is activated, so a coordinator that is away for a moment, as it is
/// while it restarts, must not end the publish. The lease is renewed meanwhile.
const ACTIVATION_RETRIES: [Duration; 5] =
    [Duration::from_secs(1), Duration::from_secs(4), Duration::from_secs(10), Duration::from_secs(20), Duration::from_secs(25)];

fn conflict_reason(body: &[u8]) -> Option<String> {
    let value: Value = deser_json::from_slice(body).ok()?;
    let reason = value.as_map()?.get("error")?.kind().as_str()?;
    (!reason.is_empty() && reason.len() <= 200 && reason.bytes().all(|b| b.is_ascii_graphic() || b == b' '))
        .then(|| reason.to_string())
}

#[derive(Clone)]
pub struct Coordinator {
    endpoint: String,
    token: String,
    registry: Registry,
    retry_window: Duration,
    renew_every: Duration,
    sleeper: Arc<dyn Fn(Duration) + Send + Sync>,
}

impl std::fmt::Debug for Coordinator {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Coordinator").field("endpoint", &self.endpoint).field("registry", &self.registry).finish_non_exhaustive()
    }
}

pub struct Lease {
    coordinator: Coordinator,
    pub token: String,
    pub revision: u64,
    stop: Option<Sender<()>>,
    thread: Option<JoinHandle<()>>,
    renewal_failed: Arc<AtomicBool>,
    watch: Option<(Sender<()>, JoinHandle<()>)>,
}

impl Coordinator {
    pub fn configured(env: &Environment, registry: Registry) -> Result<Option<Self>, PublishError> {
        Ok(PublishingService::configured(env)?.map(|service| Self {
            endpoint: service.endpoint,
            token: service.coordinator_token,
            registry,
            retry_window: Duration::from_secs(15 * 60),
            renew_every: RENEW_EVERY,
            sleeper: Arc::new(thread::sleep),
        }))
    }

    pub fn with_retry_window(mut self, window: Duration) -> Self {
        self.retry_window = window;
        self
    }

    pub fn with_renewal_every(mut self, interval: Duration) -> Self {
        self.renew_every = interval;
        self
    }

    pub fn with_sleeper<F>(mut self, sleeper: F) -> Self
    where
        F: Fn(Duration) + Send + Sync + 'static,
    {
        self.sleeper = Arc::new(sleeper);
        self
    }

    fn request(&self, operation: &str, body: Option<&str>) -> Result<Value, PublishError> {
        let url = format!("{}/_publication/{}/{}", self.endpoint, self.registry.as_str(), operation);
        let payload = body.unwrap_or("").as_bytes().to_vec();
        let mut waited = Duration::ZERO;
        let wait = |delay: Duration, waited: &mut Duration, why: &str| {
            if waited.is_zero() && !matches!(operation, "renew" | "abort") {
                eprintln!("stuff: {why}; waiting up to {} minutes", self.retry_window.as_secs().div_ceil(60));
            }
            (self.sleeper)(delay);
            *waited += delay;
        };
        let mut retries = if matches!(operation, "activate" | "rollback") { &ACTIVATION_RETRIES[..] } else { &[] }.iter();
        let mut try_again = |error: &str| {
            let Some(delay) = retries.next() else { return false };
            if delay == &ACTIVATION_RETRIES[0] {
                eprintln!("stuff: coordinator {operation}: {error}; trying again for a minute");
            }
            (self.sleeper)(*delay);
            true
        };
        loop {
            let request = http::Request::builder()
                .method(if body.is_some() { "POST" } else { "GET" })
                .uri(&url)
                .header("authorization", format!("Bearer {}", self.token))
                .header("content-type", "application/json")
                .body(payload.clone())
                .map_err(|e| PublishError::Config(format!("coordinator request: {e}")))?;
            let client = Client::builder().connect_timeout(Duration::from_secs(10)).expect("non-zero connect timeout").build();
            let mut response = match client.request_with_timeout(request, Some(Duration::from_secs(30))) {
                Ok(response) => response,
                Err(error) if try_again(&error.to_string()) => continue,
                Err(error) => return Err(PublishError::Transport(format!("coordinator {operation}: {error}"))),
            };
            let status = response.status().as_u16();
            let retry_after = response.headers().get("retry-after")
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.trim().parse::<u64>().ok())
                .map(Duration::from_secs);
            let mut bytes = Vec::new();
            match response.body_mut().take(65_537).read_to_end(&mut bytes) {
                Ok(_) => {}
                Err(error) if try_again(&error.to_string()) => continue,
                Err(error) => return Err(PublishError::Transport(format!("coordinator {operation}: {error}"))),
            }
            if status == 503
                && let Some(delay) = retry_after
                && waited < self.retry_window
            {
                let delay = delay.min(Duration::from_secs(60)).max(Duration::from_secs(1)).min(self.retry_window - waited);
                wait(delay, &mut waited, &format!("the coordinator takes no {} publish right now", self.registry.as_str()));
                continue;
            }
            if bytes.len() > 65_536 { return Err(PublishError::Integrity("coordinator response exceeds 64 KiB".into())); }
            if status == 409 {
                let reason = conflict_reason(&bytes);
                if operation == "begin" && reason.as_deref() == Some("lease held") && waited < self.retry_window {
                    let delay = LEASE_HELD_POLL.min(self.retry_window - waited);
                    let why = format!(
                        "another writer holds {}, or one was stopped in the last {} minutes",
                        self.registry.as_str(),
                        LEASE_LIFE.as_secs() / 60
                    );
                    wait(delay, &mut waited, &why);
                    continue;
                }
                let reason = reason.unwrap_or_else(|| "conflicts with current publication state".into());
                return Err(PublishError::Conflict(format!("coordinator {operation}: {reason}")));
            }
            if status >= 500 && try_again(&format!("HTTP {status}")) { continue; }
            if !(200..300).contains(&status) { return Err(PublishError::Transport(format!("coordinator {operation}: HTTP {status}"))); }
            return deser_json::from_slice(&bytes).map_err(|e| PublishError::Integrity(format!("coordinator {operation}: {e}")));
        }
    }

    pub fn current(&self) -> Result<(u64, Option<String>), PublishError> {
        let value = self.request("current", None)?;
        let map = value.as_map().ok_or_else(|| PublishError::Integrity("invalid coordinator current".into()))?;
        let revision = map.get("revision").and_then(|v| v.kind().as_u64()).ok_or_else(|| PublishError::Integrity("invalid coordinator revision".into()))?;
        let generation = map.get("generation").and_then(|v| v.kind().as_str()).map(str::to_string);
        Ok((revision, generation))
    }

    pub fn begin(&self) -> Result<Lease, PublishError> {
        let value = self.request("begin", Some("{}"))?;
        let map = value.as_map().ok_or_else(|| PublishError::Integrity("invalid coordinator lease".into()))?;
        let token = map.get("token").and_then(|v| v.kind().as_str()).ok_or_else(|| PublishError::Integrity("missing lease token".into()))?.to_string();
        let revision = map.get("revision").and_then(|v| v.kind().as_u64()).ok_or_else(|| PublishError::Integrity("missing lease revision".into()))?;
        let coordinator = self.clone();
        let renewal = self.clone();
        let renewal_token = token.clone();
        if !token.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_') || token.is_empty() || token.len() > 128 {
            return Err(PublishError::Integrity("invalid lease token".into()));
        }
        let renewal_failed = Arc::new(AtomicBool::new(false));
        let failure = Arc::clone(&renewal_failed);
        let (stop, rx) = mpsc::channel();
        let thread = thread::spawn(move || {
            let retry = renewal.renew_every / 12;
            let life = renewal.renew_every * (LEASE_LIFE.as_secs() / RENEW_EVERY.as_secs()) as u32;
            let mut next = renewal.renew_every;
            let mut renewed = Instant::now();
            while matches!(rx.recv_timeout(next), Err(mpsc::RecvTimeoutError::Timeout)) {
                let asked = Instant::now();
                match renewal.request("renew", Some(&format!("{{\"token\":\"{renewal_token}\"}}"))) {
                    Ok(_) => (renewed, next) = (asked, renewal.renew_every),
                    // The lease outlives a lost connection for as long as the coordinator keeps it.
                    Err(PublishError::Transport(_)) if renewed.elapsed() < life => next = retry,
                    Err(_) => {
                        failure.store(true, Ordering::Release);
                        break;
                    }
                }
            }
        });
        // Without the handler a signal ends the publish as it always did, and only the lease stays behind.
        let watch = Hold::new().ok().map(|hold| self.release_on_signal(hold, token.clone()));
        Ok(Lease { coordinator, token, revision, stop: Some(stop), thread: Some(thread), renewal_failed, watch })
    }

    fn abort(&self, token: &str) {
        let _ = self.request("abort", Some(&format!("{{\"token\":\"{token}\"}}")));
    }

    /// Gives the lease back when a signal stops the publish, so that the next one doesn't wait until it
    /// expires. The process then ends by that signal. A second Ctrl-C ends it at once.
    fn release_on_signal(&self, hold: Hold, token: String) -> (Sender<()>, JoinHandle<()>) {
        let coordinator = self.clone();
        let (end, ended) = mpsc::channel();
        let watch = thread::spawn(move || {
            while matches!(ended.recv_timeout(SIGNAL_POLL), Err(mpsc::RecvTimeoutError::Timeout)) {
                let Some(signal) = hold.received().filter(|_| !stop::ends_itself()) else { continue };
                let (sent, released) = mpsc::channel();
                thread::spawn(move || {
                    coordinator.abort(&token);
                    let _ = sent.send(());
                });
                let _ = released.recv_timeout(RELEASE_WAIT);
                let _ = signal_hook::low_level::emulate_default_handler(signal);
                std::process::exit(1);
            }
        });
        (end, watch)
    }
}

impl Lease {
    pub fn activate(&self, operation: &str, generation: &str, manifest: &[u8]) -> Result<(), PublishError> {
        if self.renewal_failed.load(Ordering::Acquire) {
            return Err(PublishError::Conflict("coordinator lease renewal failed".into()));
        }
        crate::publish::r2::promote::validate_generation(generation)?;
        let hash = sigv4::sha256_hex(manifest);
        let identity = sigv4::sha256_hex(format!("{}:{operation}:{generation}:{hash}:{}", self.coordinator.registry.as_str(), self.revision).as_bytes());
        let body = format!("{{\"token\":\"{}\",\"key\":\"{}\",\"generation\":\"{}\",\"manifest\":\"{}\",\"expectedRevision\":{}}}", self.token, identity, generation, hash, self.revision);
        self.coordinator.request(operation, Some(&body)).map(|_| ())
    }
}

impl Drop for Lease {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() { let _ = stop.send(()); }
        if let Some(thread) = self.thread.take() { let _ = thread.join(); }
        self.coordinator.abort(&self.token);
        if let Some((end, watch)) = self.watch.take() {
            let _ = end.send(());
            let _ = watch.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;

    #[test]
    fn lost_activation_response_replays_the_same_receipt_key() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        let server = thread::spawn(move || {
            let mut activation = None;
            for index in 0..4 {
                let (mut socket, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(socket.try_clone().unwrap());
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                let path = line.split_whitespace().nth(1).unwrap().to_string();
                let mut length = 0;
                loop {
                    line.clear();
                    reader.read_line(&mut line).unwrap();
                    if line == "\r\n" { break; }
                    if let Some((name, value)) = line.split_once(':')
                        && name.eq_ignore_ascii_case("content-length")
                    {
                        length = value.trim().parse().unwrap();
                    }
                }
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                if index == 1 {
                    assert!(path.ends_with("/activate"));
                    activation = Some(body);
                    continue;
                }
                if index == 2 {
                    assert_eq!(activation.as_ref(), Some(&body));
                    assert!(path.ends_with("/activate"));
                }
                let reply = if index == 0 { r#"{"token":"lease-1","revision":7,"expires":100}"# } else { r#"{"ok":true}"# };
                write!(socket, "HTTP/1.1 200 OK\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{}", reply.len(), reply).unwrap();
            }
        });
        let coordinator = Coordinator { endpoint, token: "service".into(), registry: Registry::Cargo, retry_window: Duration::from_secs(15 * 60), renew_every: RENEW_EVERY, sleeper: Arc::new(|_| {}) };
        let lease = coordinator.begin().unwrap();
        assert_eq!(lease.revision, 7);
        lease.activate("activate", "generation-1", b"manifest").unwrap();
        drop(lease);
        server.join().unwrap();
    }
}
