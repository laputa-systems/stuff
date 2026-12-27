#![forbid(unsafe_code)]

use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use stuff::publish::PublishError;
use stuff::publish::coordinator::Coordinator;
use stuff::publish::{Environment, Registry};

fn recorder() -> (Arc<Mutex<Vec<Duration>>>, impl Fn(Duration) + Send + Sync + 'static) {
    let slept = Arc::new(Mutex::new(Vec::new()));
    let recorded = Arc::clone(&slept);
    (slept, move |duration| recorded.lock().unwrap().push(duration))
}

fn read_request(stream: &mut TcpStream) -> String {
    let mut reader = BufReader::new(stream.try_clone().unwrap());
    let mut line = String::new();
    reader.read_line(&mut line).unwrap();
    let path = line.split_whitespace().nth(1).unwrap().to_string();
    let mut length = 0;
    loop {
        line.clear();
        reader.read_line(&mut line).unwrap();
        if line == "\r\n" {
            break;
        }
        if let Some((name, value)) = line.split_once(':')
            && name.eq_ignore_ascii_case("content-length")
        {
            length = value.trim().parse().unwrap();
        }
    }
    let mut body = vec![0; length];
    reader.read_exact(&mut body).unwrap();
    path
}

fn reply(stream: &mut TcpStream, status: u16, retry_after: Option<&str>, body: &str) {
    let retry = retry_after.map(|value| format!("retry-after: {value}\r\n")).unwrap_or_default();
    write!(stream, "HTTP/1.1 {status} Service Unavailable\r\ncontent-type: application/json\r\n{retry}content-length: {}\r\nconnection: close\r\n\r\n{body}", body.len()).unwrap();
}

fn coordinator(endpoint: String, window: Duration, sleeper: impl Fn(Duration) + Send + Sync + 'static) -> Coordinator {
    let env = Environment::from_pairs([
        ("STUFF_COORDINATOR_URL", endpoint),
        ("STUFF_COORDINATOR_TOKEN", "service".to_string()),
        ("STUFF_S3_ACCESS_KEY_ID", "service".to_string()),
        ("STUFF_S3_SECRET_ACCESS_KEY", "secret".to_string()),
    ]);
    Coordinator::configured(&env, Registry::Cargo)
        .expect("publishing service configuration")
        .expect("configured coordinator")
        .with_retry_window(window)
        .with_sleeper(sleeper)
}

#[test]
fn begin_retries_a_frozen_response_honoring_retry_after() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (sleeps, sleeper) = recorder();
    let server = thread::spawn(move || {
        for index in 0..3 {
            let (mut socket, _) = listener.accept().unwrap();
            let path = read_request(&mut socket);
            if index < 2 {
                assert_eq!(path, "/_publication/cargo/begin");
            } else {
                assert_eq!(path, "/_publication/cargo/abort");
            }
            if index == 0 {
                reply(&mut socket, 503, Some("2"), r#"{"error":"frozen"}"#);
            } else {
                reply(&mut socket, 200, None, r#"{"token":"lease-1","revision":7,"expires":100}"#);
            }
        }
    });
    let coordinator = coordinator(endpoint, Duration::from_secs(15 * 60), sleeper);
    let lease = coordinator.begin().expect("retried begin");
    assert_eq!(lease.token, "lease-1");
    assert_eq!(lease.revision, 7);
    assert_eq!(*sleeps.lock().unwrap(), vec![Duration::from_secs(2)]);
    drop(lease);
    server.join().unwrap();
}

#[test]
fn frozen_retries_stop_after_the_total_window() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (sleeps, sleeper) = recorder();
    let server = thread::spawn(move || {
        for _ in 0..3 {
            let (mut socket, _) = listener.accept().unwrap();
            assert_eq!(read_request(&mut socket), "/_publication/cargo/begin");
            reply(&mut socket, 503, Some("60"), r#"{"error":"frozen"}"#);
        }
    });
    let coordinator = coordinator(endpoint, Duration::from_secs(120), sleeper);
    let error = coordinator.begin().err().expect("frozen retries exhaust the window");
    assert!(matches!(&error, PublishError::Transport(_)), "{error}");
    assert_eq!(*sleeps.lock().unwrap(), vec![Duration::from_secs(60), Duration::from_secs(60)]);
    server.join().unwrap();
}

#[test]
fn retry_after_is_capped_at_sixty_seconds() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (sleeps, sleeper) = recorder();
    let server = thread::spawn(move || {
        for _ in 0..2 {
            let (mut socket, _) = listener.accept().unwrap();
            assert_eq!(read_request(&mut socket), "/_publication/cargo/begin");
            reply(&mut socket, 503, Some("600"), r#"{"error":"frozen"}"#);
        }
    });
    let coordinator = coordinator(endpoint, Duration::from_secs(60), sleeper);
    let error = coordinator.begin().err().expect("oversized retry-after is capped");
    assert!(matches!(&error, PublishError::Transport(_)), "{error}");
    assert_eq!(*sleeps.lock().unwrap(), vec![Duration::from_secs(60)]);
    server.join().unwrap();
}

#[test]
fn other_statuses_fail_without_retrying() {
    for (status, expected) in [(500, false), (409, true)] {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        let (sleeps, sleeper) = recorder();
        let server = thread::spawn(move || {
            let (mut socket, _) = listener.accept().unwrap();
            assert_eq!(read_request(&mut socket), "/_publication/cargo/begin");
            reply(&mut socket, status, Some("1"), r#"{"error":"unavailable"}"#);
        });
        let coordinator = coordinator(endpoint, Duration::from_secs(15 * 60), sleeper);
        let error = coordinator.begin().err().expect("non-503 status fails");
        assert_eq!(matches!(&error, PublishError::Conflict(_)), expected, "{error}");
        assert_eq!(error.to_string().contains("unavailable"), expected, "{error}");
        assert!(sleeps.lock().unwrap().is_empty(), "status {status} must not sleep");
        server.join().unwrap();
    }
}

#[test]
fn begin_waits_out_another_writers_lease_within_the_window() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (sleeps, sleeper) = recorder();
    let server = thread::spawn(move || {
        for index in 0..4 {
            let (mut socket, _) = listener.accept().unwrap();
            let path = read_request(&mut socket);
            if index < 3 {
                assert_eq!(path, "/_publication/cargo/begin");
            } else {
                assert_eq!(path, "/_publication/cargo/abort");
            }
            if index < 2 {
                reply(&mut socket, 409, None, r#"{"error":"lease held"}"#);
            } else {
                reply(&mut socket, 200, None, r#"{"token":"lease-2","revision":3,"expires":100}"#);
            }
        }
    });
    let coordinator = coordinator(endpoint, Duration::from_secs(15 * 60), sleeper);
    let lease = coordinator.begin().expect("begin after the other lease ends");
    assert_eq!(lease.token, "lease-2");
    assert_eq!(*sleeps.lock().unwrap(), vec![Duration::from_secs(30), Duration::from_secs(30)]);
    drop(lease);
    server.join().unwrap();
}

#[test]
fn a_lease_held_past_the_window_fails_naming_the_conflict() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (sleeps, sleeper) = recorder();
    let server = thread::spawn(move || {
        for _ in 0..3 {
            let (mut socket, _) = listener.accept().unwrap();
            assert_eq!(read_request(&mut socket), "/_publication/cargo/begin");
            reply(&mut socket, 409, None, r#"{"error":"lease held"}"#);
        }
    });
    let coordinator = coordinator(endpoint, Duration::from_secs(45), sleeper);
    let error = coordinator.begin().err().expect("held lease exhausts the window");
    assert!(matches!(&error, PublishError::Conflict(_)), "{error}");
    assert!(error.to_string().contains("lease held"), "{error}");
    assert_eq!(*sleeps.lock().unwrap(), vec![Duration::from_secs(30), Duration::from_secs(15)]);
    server.join().unwrap();
}

#[test]
fn a_lost_connection_during_a_publish_keeps_the_lease() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (_, sleeper) = recorder();
    let (renewed, renewal) = std::sync::mpsc::channel();
    let server = thread::spawn(move || {
        let mut paths = Vec::new();
        loop {
            let (mut socket, _) = listener.accept().unwrap();
            let path = read_request(&mut socket).rsplit('/').next().unwrap().to_string();
            paths.push(path.clone());
            match (path.as_str(), paths.len()) {
                // The connection ends without an answer.
                ("renew", 2 | 3) => continue,
                ("renew", 4) => renewed.send(()).unwrap(),
                _ => {}
            }
            reply(&mut socket, 200, None, r#"{"token":"lease-1","revision":7,"expires":100}"#);
            if path == "abort" {
                return paths;
            }
        }
    });
    let coordinator =
        coordinator(endpoint, Duration::from_secs(60), sleeper).with_renewal_every(Duration::from_secs(1));
    let lease = coordinator.begin().unwrap();
    renewal.recv_timeout(Duration::from_secs(20)).expect("the lease was renewed after the connection came back");
    lease.activate("activate", "generation-1", b"manifest").expect("the publish goes on");
    drop(lease);
    let paths = server.join().unwrap();
    assert_eq!(paths[..4], ["begin", "renew", "renew", "renew"], "{paths:?}");
}

/// Answers `activate` as told, one entry a request, and everything else with a lease.
fn activate_against(answers: Vec<Option<u16>>) -> (Result<(), PublishError>, Vec<Duration>, usize) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (sleeps, sleeper) = recorder();
    let server = thread::spawn(move || {
        let mut asked = 0;
        loop {
            let (mut socket, _) = listener.accept().unwrap();
            let path = read_request(&mut socket);
            let answer = if path.ends_with("/activate") {
                asked += 1;
                answers.get(asked - 1).copied().unwrap_or(Some(200))
            } else {
                Some(200)
            };
            if let Some(status) = answer {
                reply(&mut socket, status, None, r#"{"token":"lease-1","revision":7,"expires":100}"#);
            }
            if path.ends_with("/abort") {
                return asked;
            }
        }
    });
    let lease = coordinator(endpoint, Duration::from_secs(60), sleeper).begin().unwrap();
    let result = lease.activate("activate", "generation-1", b"manifest");
    drop(lease);
    let sleeps = sleeps.lock().unwrap().clone();
    (result, sleeps, server.join().unwrap())
}

#[test]
fn an_activation_outlasts_a_coordinator_that_restarts() {
    let (result, sleeps, asked) = activate_against(vec![None, None, Some(502), Some(500)]);
    result.expect("the coordinator came back");
    assert_eq!((sleeps.len(), asked), (4, 5));

    let (result, sleeps, asked) = activate_against(vec![None; 20]);
    assert!(matches!(result, Err(PublishError::Transport(_))));
    assert_eq!((sleeps.iter().sum(), asked), (Duration::from_secs(60), 6));
}

#[test]
fn an_activation_that_the_coordinator_refuses_is_not_tried_again() {
    for status in [401, 409] {
        let (result, sleeps, asked) = activate_against(vec![Some(status)]);
        assert!(result.is_err(), "{status}");
        assert_eq!((sleeps.len(), asked), (0, 1), "{status}");
    }
}

#[test]
fn a_lease_that_the_coordinator_gave_up_stops_the_publish_at_once() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (_, sleeper) = recorder();
    let (refused, refusal) = std::sync::mpsc::channel();
    let server = thread::spawn(move || {
        for path in ["begin", "renew", "abort"] {
            let (mut socket, _) = listener.accept().unwrap();
            assert!(read_request(&mut socket).ends_with(path));
            if path == "renew" {
                reply(&mut socket, 409, None, r#"{"error":"lease expired"}"#);
                refused.send(()).unwrap();
            } else {
                reply(&mut socket, 200, None, r#"{"token":"lease-1","revision":7,"expires":100}"#);
            }
        }
    });
    let coordinator =
        coordinator(endpoint, Duration::from_secs(60), sleeper).with_renewal_every(Duration::from_millis(100));
    let lease = coordinator.begin().unwrap();
    refusal.recv_timeout(Duration::from_secs(20)).unwrap();
    thread::sleep(Duration::from_millis(200));
    let error = lease.activate("activate", "generation-1", b"manifest").unwrap_err();
    assert!(matches!(&error, PublishError::Conflict(_)), "{error}");
    drop(lease);
    server.join().unwrap();
}

fn start_publish(work: &std::path::Path, endpoint: &str) -> std::process::Child {
    let config = work.join("config");
    std::fs::create_dir_all(&config).unwrap();
    std::fs::write(
        config.join("config.json"),
        r#"{"cargo":{"bucket":"stuff-mycrates","public_base_url":"https://crates.example"}}"#,
    )
    .unwrap();
    let lockfile = work.join("Cargo.lock");
    std::fs::write(&lockfile, "version = 4\n").unwrap();
    std::process::Command::new(env!("CARGO_BIN_EXE_stuff"))
        .args(["publish", "cargo", "--lockfile"])
        .arg(&lockfile)
        .env_clear()
        .env("HOME", work)
        .env("STUFF_CONFIG_HOME", &config)
        .env("STUFF_CACHE_HOME", work.join("cache"))
        .env("STUFF_STATE_HOME", work.join("state"))
        .env("STUFF_COORDINATOR_URL", endpoint)
        .env("STUFF_COORDINATOR_TOKEN", "service")
        .env("STUFF_S3_ACCESS_KEY_ID", "service")
        .env("STUFF_S3_SECRET_ACCESS_KEY", "secret")
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .unwrap()
}

/// Starts a real publish and returns the first line it writes to standard error, then ends it.
fn first_line_of_a_publish(work: &std::path::Path, endpoint: &str) -> String {
    let mut child = start_publish(work, endpoint);
    let (sent, line) = std::sync::mpsc::channel();
    let mut stderr = BufReader::new(child.stderr.take().unwrap());
    thread::spawn(move || {
        let mut text = String::new();
        let _ = stderr.read_line(&mut text);
        let _ = sent.send(text);
    });
    let line = line.recv_timeout(Duration::from_secs(10));
    child.kill().unwrap();
    child.wait().unwrap();
    line.expect("the publish waits without a word")
}

#[test]
fn a_publish_says_what_it_waits_for() {
    let work = tempfile::tempdir().unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    thread::spawn(move || {
        while let Ok((mut socket, _)) = listener.accept() {
            read_request(&mut socket);
            reply(&mut socket, 409, None, r#"{"error":"lease held"}"#);
        }
    });
    assert_eq!(
        first_line_of_a_publish(work.path(), &endpoint),
        "stuff: another writer holds cargo, or one was stopped in the last 5 minutes; waiting up to 15 minutes\n"
    );

    let lock = work.path().join("state/cargo/publish.lock");
    let _held = stuff_store::FileLock::acquire(&lock, Duration::from_secs(5)).unwrap();
    assert_eq!(
        first_line_of_a_publish(work.path(), &endpoint),
        format!("stuff: another publish on this machine holds {}; waiting up to 20 minutes\n", lock.display())
    );
}

/// Stops a publish that holds the lease and waits for an answer. Returns the operations that the
/// coordinator got, and how long the publish went on after the last signal.
fn stop_publish(signals: &[rustix::process::Signal], answers_abort: bool) -> (Vec<String>, Duration) {
    use std::os::unix::process::ExitStatusExt;
    let work = tempfile::tempdir().unwrap();
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    let (seen, operations) = std::sync::mpsc::channel();
    thread::spawn(move || {
        let mut unanswered = Vec::new();
        while let Ok((mut socket, _)) = listener.accept() {
            let path = read_request(&mut socket);
            let operation = path.rsplit('/').next().unwrap().to_string();
            match operation.as_str() {
                "begin" => reply(&mut socket, 200, None, r#"{"token":"lease-1","revision":7,"expires":100}"#),
                "abort" if answers_abort => reply(&mut socket, 200, None, "{}"),
                _ => unanswered.push(socket),
            }
            let _ = seen.send(operation);
        }
    });
    let mut child = start_publish(work.path(), &endpoint);
    let next = || operations.recv_timeout(Duration::from_secs(20)).expect("the publish asks for more");
    let mut got = vec![next(), next()];
    let pid = rustix::process::Pid::from_child(&child);
    let mut sent = std::time::Instant::now();
    for (index, signal) in signals.iter().enumerate() {
        if index > 0 {
            got.push(next());
        }
        sent = std::time::Instant::now();
        rustix::process::kill_process(pid, *signal).unwrap();
    }
    let status = child.wait().unwrap();
    let took = sent.elapsed();
    assert_eq!(status.signal(), Some(signals[0].as_raw()), "{status:?}");
    got.extend(operations.try_iter());
    (got, took)
}

#[test]
fn a_stopped_publish_gives_its_lease_back() {
    use rustix::process::Signal;
    for signal in [Signal::INT, Signal::TERM, Signal::HUP] {
        let (operations, _) = stop_publish(&[signal], true);
        assert_eq!(operations.first().map(String::as_str), Some("begin"));
        assert_eq!(operations.last().map(String::as_str), Some("abort"), "the lease stays held after {signal:?}: {operations:?}");
    }
    // A coordinator that doesn't answer must not keep the terminal.
    let (_, took) = stop_publish(&[Signal::INT], false);
    assert!(took < Duration::from_secs(10), "{took:?}");
    let (_, took) = stop_publish(&[Signal::INT, Signal::INT], false);
    assert!(took < Duration::from_secs(2), "a second Ctrl-C waited {took:?}");
}

/// Another publish can hold the registry for a quarter of an hour, so a mistake must not wait for it.
#[test]
fn a_mistake_in_the_arguments_shows_before_the_publish_asks_for_the_lease() {
    let work = tempfile::tempdir().unwrap();
    let write = |name: &str, text: &str| {
        let path = work.path().join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(path, text).unwrap();
    };
    write("bad.yaml", "hello: [\n");
    write("bad.tgz", "not an archive");
    write("workspace/Cargo.toml", "[package]\nname = \"real\"\nversion = \"0.1.0\"\nedition = \"2024\"\n");
    write("workspace/src/lib.rs", "");
    write("empty/README", "");
    let git = std::process::Command::new("git").args(["init", "-q"]).current_dir(work.path().join("workspace")).status().unwrap();
    assert!(git.success());
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let endpoint = format!("http://{}", listener.local_addr().unwrap());
    for (arguments, reason) in [
        ("cargo -p nope --manifest-path workspace/Cargo.toml", "has no crate nope"),
        ("cargo -p real --manifest-path workspace/Cargo.toml", "commit these files before publishing"),
        ("npm --lockfile nope.yaml --project demo", "could not read"),
        ("npm --lockfile bad.yaml --project demo", "not valid YAML"),
        ("npm --tarball bad.tgz", "bad.tgz: "),
        ("oci --layout empty --repository demo", "empty is not an OCI image layout"),
        ("oci --image demo=registry.example/demo:1", "oras 1.3.6 is required"),
        ("oci --inventory nope.toml --lock nope.lock", "nope.toml"),
    ] {
        let output = std::process::Command::new(env!("CARGO_BIN_EXE_stuff"))
            .arg("publish")
            .args(arguments.split(' '))
            .current_dir(work.path())
            .env("ORAS", work.path().join("no-oras"))
            .env("STUFF_CONFIG_HOME", work.path().join("config"))
            .env("STUFF_CACHE_HOME", work.path().join("cache"))
            .env("STUFF_STATE_HOME", work.path().join("state"))
            .env("STUFF_COORDINATOR_URL", &endpoint)
            .env("STUFF_COORDINATOR_TOKEN", "service")
            .env("STUFF_S3_ACCESS_KEY_ID", "service")
            .env("STUFF_S3_SECRET_ACCESS_KEY", "secret")
            .stdin(std::process::Stdio::null())
            .output()
            .unwrap();
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert!(!output.status.success() && stderr.contains(reason), "{arguments}: {stderr}");
        assert!(listener.accept().is_err(), "publish {arguments} asked the coordinator first: {stderr}");
    }
}
