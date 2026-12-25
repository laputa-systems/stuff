#![forbid(unsafe_code)]
#![cfg(target_os = "linux")]

use std::io::{BufRead as _, BufReader, Read as _, Write as _};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::thread::JoinHandle;

use stuff::publish::r2::parallel::REQUEST_CONCURRENCY;
use stuff::publish::r2::put::{PutAction, UploadOptions};
use stuff::publish::r2::sync::{Payload, PlanEntry, SitePlan, execute_with_concurrency};
use stuff::publish::r2::{Credentials, R2Client};

const MIB: u64 = 1024 * 1024;

fn receive_object(stream: TcpStream, received: &AtomicU64) {
    let mut reader = BufReader::new(stream);
    let mut length = 0;
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).expect("request head") == 0 {
            return;
        }
        if let Some(value) = line.to_ascii_lowercase().strip_prefix("content-length:") {
            length = value.trim().parse().expect("content length");
        }
        if line == "\r\n" {
            break;
        }
    }
    let copied = std::io::copy(&mut reader.by_ref().take(length), &mut std::io::sink()).expect("request body");
    received.fetch_add(copied, Ordering::Relaxed);
    let response = "HTTP/1.1 200 OK\r\netag: \"discarded-1\"\r\ncontent-length: 0\r\nconnection: close\r\n\r\n";
    reader.get_mut().write_all(response.as_bytes()).expect("response");
}

struct DiscardingStore {
    address: SocketAddr,
    received: Arc<AtomicU64>,
    stopping: Arc<AtomicBool>,
    accepting: Option<JoinHandle<()>>,
}

impl DiscardingStore {
    fn start() -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").expect("listener");
        let address = listener.local_addr().expect("address");
        let received = Arc::new(AtomicU64::new(0));
        let stopping = Arc::new(AtomicBool::new(false));
        let (total, stop) = (Arc::clone(&received), Arc::clone(&stopping));
        let accepting = std::thread::spawn(move || {
            std::thread::scope(|scope| {
                for stream in listener.incoming() {
                    if stop.load(Ordering::Acquire) {
                        return;
                    }
                    scope.spawn(|| receive_object(stream.expect("connection"), &total));
                }
            });
        });
        DiscardingStore { address, received, stopping, accepting: Some(accepting) }
    }
}

impl Drop for DiscardingStore {
    fn drop(&mut self) {
        self.stopping.store(true, Ordering::Release);
        let _ = TcpStream::connect(self.address);
        if let Some(accepting) = self.accepting.take() {
            let _ = accepting.join();
        }
    }
}

fn status_bytes(field: &str) -> u64 {
    let status = std::fs::read_to_string("/proc/self/status").expect("process status");
    let line = status.lines().find_map(|line| line.strip_prefix(field)).expect("status field");
    line.trim_start_matches(':').trim().trim_end_matches("kB").trim().parse::<u64>().expect("kilobytes") * 1024
}

fn peak_growth(objects: u64, object_size: u64, options: &UploadOptions) -> u64 {
    let site = tempfile::tempdir().expect("site");
    let entries = (0..objects)
        .map(|index| {
            let key = format!("layer-{index}");
            std::fs::File::create(site.path().join(&key)).and_then(|file| file.set_len(object_size)).expect("sparse object");
            PlanEntry { key: key.clone(), size: object_size, action: PutAction::Put, payload: Payload::File(PathBuf::from(key)) }
        })
        .collect();
    let plan = SitePlan { generation: String::new(), entries, aliases: Vec::new() };
    let store = DiscardingStore::start();
    let client = R2Client::new(Credentials {
        endpoint: format!("http://{}", store.address),
        access_key_id: "access".to_string(),
        secret_access_key: "secret".to_string(),
        region: "auto".to_string(),
        session_token: None,
    });
    let before = status_bytes("VmRSS");

    let report = execute_with_concurrency(&client, site.path(), "bucket", &plan, options, REQUEST_CONCURRENCY).expect("upload");

    assert_eq!(report.uploaded_bytes, objects * object_size);
    assert_eq!(store.received.load(Ordering::Relaxed), objects * object_size);
    status_bytes("VmHWM").saturating_sub(before)
}

#[test]
fn concurrent_uploads_hold_no_more_than_the_byte_limit() {
    // glibc keeps freed blocks of up to 32 MiB in each thread's arena, so smaller objects would measure the allocator.
    let options = UploadOptions { bytes_in_flight: 80 * MIB, ..UploadOptions::default() };
    let growth = peak_growth(8, 40 * MIB, &options);
    assert!(growth <= options.bytes_in_flight + 32 * MIB, "peak memory grew by {growth} bytes");
}

#[test]
#[ignore = "uploads 3.2 GB; run alone with --release"]
fn sixteen_large_layers_stay_within_the_default_byte_limit() {
    let options = UploadOptions::default();
    let growth = peak_growth(16, 200_000_000, &options);
    println!("peak growth: {growth} bytes, limit: {} bytes", options.bytes_in_flight);
    assert!(growth <= options.bytes_in_flight + 32 * MIB, "peak memory grew by {growth} bytes");
}
