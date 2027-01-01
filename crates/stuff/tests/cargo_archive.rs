#![forbid(unsafe_code)]

//! Archives a project's crates with the built `stuff` and resolves the project from the result with Cargo.

mod support;

use std::fs;
use std::io::{BufRead, BufReader, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;

use sha2::{Digest, Sha256};
use support::lower_hex;

fn crate_archive(name: &str, version: &str) -> Vec<u8> {
    let manifest = format!("[package]\nname = \"{name}\"\nversion = \"{version}\"\nedition = \"2021\"\n");
    let mut builder = tar::Builder::new(flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default()));
    for (path, text) in [("Cargo.toml", manifest.as_str()), ("src/lib.rs", "pub fn two() -> u32 { 2 }\n")] {
        let mut header = tar::Header::new_gnu();
        header.set_size(text.len() as u64);
        header.set_mode(0o644);
        header.set_cksum();
        builder
            .append_data(&mut header, format!("{name}-{version}/{path}"), text.as_bytes())
            .expect("append to the crate archive");
    }
    builder.into_inner().expect("finish the tar").finish().expect("finish the gzip stream")
}

/// Serves the upstream index and download under `/upstream/`, and the built site everywhere else.
struct Server {
    url: String,
    checksum: String,
    requests: Arc<Mutex<Vec<String>>>,
    address: SocketAddr,
    stop: Arc<AtomicBool>,
    accepting: Option<JoinHandle<()>>,
}

impl Drop for Server {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        // Wakes the accept loop so it sees the flag.
        let _ = TcpStream::connect(self.address);
        let served = self.accepting.take().expect("the accept loop").join();
        if !std::thread::panicking() {
            served.expect("serve every request");
        }
    }
}

impl Server {
    fn start(site: PathBuf) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind the test server");
        let address = listener.local_addr().expect("server address");
        let url = format!("http://{address}");
        let archive = crate_archive("mirrordep", "1.0.0");
        let checksum = lower_hex(Sha256::digest(&archive));
        let requests = Arc::new(Mutex::new(Vec::new()));
        let (log, base) = (requests.clone(), url.clone());
        let line = format!(
            "{{\"name\":\"mirrordep\",\"vers\":\"1.0.0\",\"deps\":[],\"cksum\":\"{checksum}\",\"features\":{{}},\"yanked\":false}}\n"
        );
        let stop = Arc::new(AtomicBool::new(false));
        let stopping = stop.clone();
        let accepting = std::thread::spawn(move || std::thread::scope(|scope| {
            for stream in listener.incoming() {
                if stopping.load(Ordering::SeqCst) { break; }
                let stream = stream.expect("accept a connection");
                let (log, site, base, line, archive) = (&log, &site, &base, &line, &archive);
                scope.spawn(move || {
                    let Some(path) = request_path(&stream) else { return };
                    log.lock().unwrap().push(path.clone());
                    let body = match path.as_str() {
                        "/upstream/config.json" => {
                            Some(format!("{{\"dl\":\"{base}/upstream/dl/{{crate}}/{{version}}\"}}").into_bytes())
                        }
                        "/upstream/mi/rr/mirrordep" => Some(line.clone().into_bytes()),
                        "/upstream/dl/mirrordep/1.0.0" => Some(archive.clone()),
                        _ => fs::read(site.join(path.trim_start_matches('/'))).ok(),
                    };
                    respond(stream, body);
                });
            }
        }));
        Server { url, checksum, requests, address, stop, accepting: Some(accepting) }
    }

    fn upstream_requests(&self) -> usize {
        self.requests.lock().unwrap().iter().filter(|path| path.starts_with("/upstream/")).count()
    }
}

/// The requested path, or nothing when the client hangs up without a request.
fn request_path(stream: &TcpStream) -> Option<String> {
    let mut lines = BufReader::new(stream).lines();
    let request = lines.next()?.ok()?;
    for line in lines {
        if line.expect("read a header").is_empty() { break; }
    }
    Some(request.split(' ').nth(1).expect("a request path").to_string())
}

fn respond(mut stream: TcpStream, body: Option<Vec<u8>>) {
    let status = if body.is_some() { "200 OK" } else { "404 Not Found" };
    let body = body.unwrap_or_default();
    let head = format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
    // A client that already has its answer may hang up first.
    let _ = stream.write_all(head.as_bytes()).and_then(|()| stream.write_all(&body));
}

struct Archive {
    state: PathBuf,
}

impl Archive {
    fn run(&self, args: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_stuff"))
            .args(["archive", "cargo"])
            .args(args)
            .arg("--state-dir")
            .arg(&self.state)
            .output()
            .expect("run stuff archive cargo")
    }

    fn succeeds(&self, args: &[&str]) -> String {
        let output = self.run(args);
        let text = String::from_utf8_lossy(&output.stdout).into_owned();
        assert!(output.status.success(), "{args:?}: {text}{}", String::from_utf8_lossy(&output.stderr));
        text
    }

    fn fails(&self, code: i32, args: &[&str]) -> String {
        let output = self.run(args);
        let text = String::from_utf8_lossy(&output.stderr).into_owned();
        assert_eq!(output.status.code(), Some(code), "{args:?}: {text}");
        assert!(output.stdout.is_empty(), "{args:?} reported a result: {}", String::from_utf8_lossy(&output.stdout));
        text
    }
}

fn write_project(root: &Path, checksum: &str) -> PathBuf {
    fs::create_dir_all(root.join("src")).expect("create the project");
    fs::write(
        root.join("Cargo.toml"),
        "[package]\nname = \"consumer\"\nversion = \"0.0.1\"\nedition = \"2021\"\n\n[dependencies]\nmirrordep = \"1\"\n",
    )
    .expect("write the manifest");
    fs::write(root.join("src/lib.rs"), "pub use mirrordep::two;\n").expect("write the library");
    let lock = root.join("Cargo.lock");
    fs::write(
        &lock,
        format!(
            "# This file is automatically @generated by Cargo.\n# It is not intended for manual editing.\nversion = 4\n\n[[package]]\nname = \"consumer\"\nversion = \"0.0.1\"\ndependencies = [\n \"mirrordep\",\n]\n\n[[package]]\nname = \"mirrordep\"\nversion = \"1.0.0\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\nchecksum = \"{checksum}\"\n"
        ),
    )
    .expect("write the lockfile");
    lock
}

#[test]
fn a_project_resolves_offline_from_the_archive_built_for_its_lockfile() {
    let base = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../.work/tmp");
    fs::create_dir_all(&base).expect("create .work/tmp");
    let scratch = tempfile::Builder::new().prefix("stuff-cargo-archive.").tempdir_in(&base).expect("scratch directory");
    let work = fs::canonicalize(scratch.path()).expect("resolve the scratch directory");
    let site = work.join("site");
    let site_dir = site.display().to_string();
    let server = Server::start(site.clone());
    let archive = Archive { state: work.join("state") };
    let project = work.join("project");
    let lock = write_project(&project, &server.checksum).display().to_string();
    let project_dir = project.display().to_string();

    assert!(archive.fails(2, &["fetch"]).contains("archive cargo init"), "the refusal names the missing step");
    archive.succeeds(&["init", "--site-dir", &site_dir]);
    archive.succeeds(&["config", "set-public-base-url", &server.url]);
    let config = archive.state.join("config.json");
    let text = fs::read_to_string(&config).expect("read the config");
    assert!(text.contains("https://index.crates.io/"), "{text}");
    fs::write(&config, text.replace("https://index.crates.io/", &format!("{}/upstream/", server.url)))
        .expect("point the config at the test index");

    let imported = archive.succeeds(&["import-lock", &lock, "--project", "consumer"]);
    assert!(imported.contains("imported 1 registry packages for project 'consumer'"), "{imported}");
    assert!(archive.succeeds(&["plan"]).contains("mirrordep@1.0.0"));
    assert!(archive.succeeds(&["doctor"]).contains("[missing blob] mirrordep 1.0.0"));
    assert!(archive.succeeds(&["fetch"]).starts_with("fetched 1 packages"));
    let asked = server.upstream_requests();
    assert_eq!(asked, 3, "the index configuration, the index file and the archive");
    assert!(archive.succeeds(&["fetch"]).starts_with("fetched 0 packages"));
    assert_eq!(server.upstream_requests(), asked, "a complete archive asked upstream again");
    archive.succeeds(&["verify"]);
    assert!(archive.succeeds(&["build-site", "--site-dir", &site_dir]).contains("(noop: false)"));

    let validate = ["validate", "--project", "consumer", "--project-dir", &project_dir];
    assert_eq!(archive.succeeds(&validate), "project 'consumer': 1 registry packages verified (partial: false)\n");
    assert_eq!(server.upstream_requests(), asked, "Cargo resolved from upstream instead of the archive");
    let blob = format!("/blobs/{}.crate", server.checksum);
    assert!(server.requests.lock().unwrap().contains(&blob), "Cargo did not download the archived crate");

    let stored = archive.state.join("blobs").join(format!("{}.crate", server.checksum));
    fs::remove_file(&stored).expect("remove the stored archive");
    fs::write(&stored, "other bytes").expect("replace the stored archive");
    for command in [&["verify"][..], &validate[..]] {
        archive.fails(3, command);
    }
}
