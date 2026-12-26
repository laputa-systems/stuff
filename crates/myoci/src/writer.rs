#![forbid(unsafe_code)]

use crate::body::{PacedBody, Pace};
use crate::error::{Error, Result};
use crate::mirror::acquire::MIRROR_TEMP_PREFIX;
use crate::state::State;
use stuff_oci::{
    parse_write_request, plan_error, plan_upload_cancel, plan_upload_complete, plan_upload_patch,
    plan_upload_status, Digest, Error as OciError, ErrorCode, Method, ParsedWrite, SessionToken,
    WriteMethod, DEFAULT_SESSION_TTL_SECS,
};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const MAX_UPLOAD_BYTES: u64 = 20 * 1024 * 1024 * 1024;
pub const DEFAULT_MAX_CONNECTIONS: usize = 16;
const HEAD_DEADLINE: Duration = Duration::from_secs(30);
/// A session token expires this long after its upload starts, so an upload idle
/// for longer has no token that could resume it.
const SESSION_IDLE_LIMIT: Duration = Duration::from_secs(DEFAULT_SESSION_TTL_SECS);
const UPLOAD_PACE: Pace = Pace::with_idle(Duration::from_secs(60));
const SWEEP_INTERVAL: Duration = Duration::from_secs(10 * 60);

#[derive(Debug, Clone)]
pub enum WriterSink {
    Local,
    R2 { bucket: String, deploy_dir: std::path::PathBuf },
}

#[derive(Debug, Clone)]
pub struct WriterOptions {
    pub bind: String,
    pub state: State,
    pub secret: Vec<u8>,
    pub max_connections: usize,
    pub sink: WriterSink,
    pub public_origin: String,
}

pub fn run(options: WriterOptions) -> Result<()> {
    options.state.init()?;
    std::fs::create_dir_all(options.state.uploads_dir())?;
    let listener = TcpListener::bind(&options.bind)
        .map_err(|error| Error::Operation(format!("could not bind {}: {error}", options.bind)))?;
    listener
        .set_nonblocking(true)
        .map_err(|error| Error::Operation(format!("could not configure listener: {error}")))?;
    println!(
        "listening on {}",
        listener
            .local_addr()
            .map_err(|error| Error::Operation(format!("could not read listener address: {error}")))?
    );
    let _ = std::io::stdout().flush();
    let active = Arc::new(AtomicUsize::new(0));
    let mut next_sweep = Instant::now();
    loop {
        if Instant::now() >= next_sweep {
            next_sweep = Instant::now() + SWEEP_INTERVAL;
            match remove_idle_uploads(&options.state, SESSION_IDLE_LIMIT) {
                Ok(0) => {}
                Ok(removed) => eprintln!("myoci writer: removed {removed} idle upload sessions"),
                Err(error) => eprintln!("myoci writer: could not remove idle upload sessions: {error}"),
            }
        }
        match listener.accept() {
            Ok((stream, _)) => {
                if stream.set_nonblocking(false).is_err() {
                    continue;
                }
                let Some(guard) = try_admit(&active, options.max_connections) else {
                    let _ = stream.shutdown(std::net::Shutdown::Both);
                    continue;
                };
                let options = options.clone();
                std::thread::spawn(move || {
                    let _guard = guard;
                    handle_connection(stream, &options);
                });
            }
            Err(ref error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(5));
            }
            Err(error) => {
                eprintln!("myoci writer: accept failed: {error}");
                std::thread::sleep(Duration::from_millis(100));
            }
        }
    }
}

struct ActiveGuard(Arc<AtomicUsize>);

impl Drop for ActiveGuard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

fn try_admit(active: &Arc<AtomicUsize>, limit: usize) -> Option<ActiveGuard> {
    loop {
        let current = active.load(Ordering::SeqCst);
        if current >= limit {
            return None;
        }
        if active
            .compare_exchange(current, current + 1, Ordering::SeqCst, Ordering::SeqCst)
            .is_ok()
        {
            return Some(ActiveGuard(active.clone()));
        }
    }
}

fn handle_connection(mut stream: TcpStream, options: &WriterOptions) {
    let _ = stream.set_write_timeout(Some(Duration::from_secs(120)));
    let Some(head) = crate::serve::read_request(&mut stream, HEAD_DEADLINE) else {
        return;
    };
    let crate::serve::RequestHead { method, target, headers, body } = head;
    let parsed = parse_write_request(Method::parse(&method), &target);
    let request = match parsed {
        ParsedWrite::Request(request) => request,
        ParsedWrite::NotFound => {
            crate::serve::send_plan(&mut stream, &plan_error(&OciError::name_unknown("unknown path")), None);
            return;
        }
        ParsedWrite::Unsupported => {
            crate::serve::send_plan(&mut stream, &plan_error(&OciError::unsupported("unsupported")), None);
            return;
        }
        ParsedWrite::Invalid(error) => {
            crate::serve::send_plan(&mut stream, &plan_error(&error), None);
            return;
        }
    };
    let session = match request.session.as_deref() {
        Some(session) => session,
        None => {
            crate::serve::send_plan(
                &mut stream,
                &plan_error(&OciError::new(ErrorCode::Denied, "missing upload session")),
                None,
            );
            return;
        }
    };
    let token = match SessionToken::verify(session, &options.secret, now(), request.repository.as_str()) {
        Ok(token) => token,
        Err(error) => {
            crate::serve::send_plan(&mut stream, &plan_error(&error), None);
            return;
        }
    };
    let upload_id = match &request.method {
        WriteMethod::UploadStatus { upload_id }
        | WriteMethod::UploadPatch { upload_id }
        | WriteMethod::UploadPut { upload_id, .. }
        | WriteMethod::UploadCancel { upload_id } => upload_id.clone(),
        _ => {
            crate::serve::send_plan(
                &mut stream,
                &plan_error(&OciError::new(ErrorCode::BlobUploadUnknown, "not an upload")),
                None,
            );
            return;
        }
    };
    if token.upload_id != upload_id {
        crate::serve::send_plan(
            &mut stream,
            &plan_error(&OciError::new(ErrorCode::Denied, "session does not match the upload")),
            None,
        );
        return;
    }
    let temp = options.state.uploads_dir().join(&upload_id);
    let _session_lock = match lock_upload(&options.state, &upload_id) {
        Ok(lock) => lock,
        Err(error) => {
            let code = if error.kind() == std::io::ErrorKind::WouldBlock { ErrorCode::Conflict } else { ErrorCode::BlobUploadInvalid };
            crate::serve::send_plan(&mut stream, &plan_error(&OciError::new(code, "upload session is busy or unavailable")), None);
            return;
        }
    };
    match request.method {
        WriteMethod::UploadStatus { .. } => {
            let length = std::fs::metadata(&temp).map(|meta| meta.len()).unwrap_or(0);
            crate::serve::send_plan(&mut stream, &plan_upload_status(&upload_id, length), None);
        }
        WriteMethod::UploadPatch { .. } => match append_body(&mut stream, UPLOAD_PACE, &headers, &body, &temp) {
            Ok(length) => {
                crate::serve::send_plan(&mut stream, &plan_upload_patch(&target, &upload_id, length), None);
            }
            Err(error) => {
                crate::serve::send_plan(&mut stream, &plan_error(&error), None);
            }
        },
        WriteMethod::UploadPut { digest, .. } => match append_body(&mut stream, UPLOAD_PACE, &headers, &body, &temp) {
            Ok(_) => match verify_and_store(&options.state, &temp, &digest, &options.sink) {
                Ok(()) => {
                    let _ = std::fs::remove_file(&temp);
                    let location = if options.public_origin.is_empty() {
                        format!("/v2/{}/blobs/{}", request.repository.as_str(), digest.as_str())
                    } else {
                        format!(
                            "{}/v2/{}/blobs/{}",
                            options.public_origin.trim_end_matches('/'),
                            request.repository.as_str(),
                            digest.as_str()
                        )
                    };
                    crate::serve::send_plan(&mut stream, &plan_upload_complete(&location, &digest), None);
                }
                Err(error) => {
                    let _ = std::fs::remove_file(&temp);
                    crate::serve::send_plan(&mut stream, &plan_error(&error), None);
                }
            },
            Err(error) => {
                crate::serve::send_plan(&mut stream, &plan_error(&error), None);
            }
        },
        WriteMethod::UploadCancel { .. } => {
            let _ = std::fs::remove_file(&temp);
            crate::serve::send_plan(&mut stream, &plan_upload_cancel(), None);
        }
        _ => {}
    }
}

fn lock_path(state: &State, upload_id: &str) -> PathBuf {
    state.uploads_dir().join(format!(".lock-{upload_id}"))
}

fn lock_upload(state: &State, upload_id: &str) -> std::io::Result<std::fs::File> {
    // Keep the lock inode stable so concurrent requests cannot lock different files for one session.
    let file = std::fs::OpenOptions::new().create(true).truncate(false).read(true).write(true).open(lock_path(state, upload_id))?;
    file.try_lock().map_err(|error| match error {
        std::fs::TryLockError::WouldBlock => std::io::Error::from(std::io::ErrorKind::WouldBlock),
        std::fs::TryLockError::Error(error) => error,
    })?;
    Ok(file)
}

fn upload_session(name: &str) -> Option<&str> {
    if let Some(stage) = name.strip_prefix(".r2-") {
        return stage.split_once('-').map(|(_, session)| session);
    }
    let session = name.strip_prefix(".lock-").unwrap_or(name);
    (!session.starts_with(MIRROR_TEMP_PREFIX)).then_some(session)
}

fn is_idle(path: &Path, limit: Duration) -> std::io::Result<bool> {
    match std::fs::symlink_metadata(path) {
        Ok(metadata) => Ok(metadata.modified()?.elapsed().is_ok_and(|age| age > limit)),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(true),
        Err(error) => Err(error),
    }
}

fn remove_idle_uploads(state: &State, limit: Duration) -> std::io::Result<usize> {
    let mut uploads = Vec::new();
    for entry in std::fs::read_dir(state.uploads_dir())? {
        let entry = entry?;
        if let Some(session) = entry.file_name().to_str().and_then(upload_session) {
            uploads.push((session.to_owned(), entry.path()));
        }
    }
    uploads.sort_by(|a, b| a.0.cmp(&b.0));
    let mut removed = 0;
    for group in uploads.chunk_by(|a, b| a.0 == b.0) {
        let session = &group[0].0;
        let idle = || -> std::io::Result<bool> {
            for (_, path) in group {
                if !is_idle(path, limit)? {
                    return Ok(false);
                }
            }
            Ok(true)
        };
        if !idle()? {
            continue;
        }
        let Ok(_lock) = lock_upload(state, session) else {
            continue;
        };
        if !idle()? {
            continue;
        }
        for path in group.iter().map(|(_, path)| path).chain([&lock_path(state, session)]) {
            let gone = if path.is_dir() { std::fs::remove_dir_all(path) } else { std::fs::remove_file(path) };
            match gone {
                Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(error),
                _ => {}
            }
        }
        removed += 1;
    }
    Ok(removed)
}

fn append_body(
    stream: &mut TcpStream,
    pace: Pace,
    headers: &[(String, String)],
    pending: &[u8],
    temp: &Path,
) -> std::result::Result<u64, OciError> {
    let header = |name: &str| {
        headers
            .iter()
            .find(|(key, _)| key.eq_ignore_ascii_case(name))
            .map(|(_, value)| value.as_str())
    };
    let chunked = header("transfer-encoding")
        .map(|value| value.to_ascii_lowercase().contains("chunked"))
        .unwrap_or(false);
    let existing = std::fs::metadata(temp).map(|meta| meta.len()).unwrap_or(0);
    if let Some(range) = header("content-range") {
        let start = range
            .trim()
            .strip_prefix("bytes")
            .unwrap_or(range.trim())
            .trim()
            .split('/')
            .next()
            .and_then(|value| value.split_once('-'))
            .and_then(|(start, _)| start.trim().parse::<u64>().ok());
        if start != Some(existing) {
            return Err(OciError::new(
                ErrorCode::RangeInvalid,
                "chunk does not continue the upload",
            ));
        }
    }
    if chunked {
        let limit = MAX_UPLOAD_BYTES.saturating_sub(existing);
        return append_chunked(PacedBody::new(stream, pace, limit), pending, temp);
    }
    let length: u64 = header("content-length")
        .and_then(|value| value.parse().ok())
        .ok_or_else(|| OciError::new(ErrorCode::SizeInvalid, "content-length is required"))?;
    if existing.saturating_add(length) > MAX_UPLOAD_BYTES {
        return Err(OciError::new(
            ErrorCode::SizeInvalid,
            "upload exceeds the 20 GiB limit",
        ));
    }
    if let Some(parent) = temp.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(temp)
        .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, format!("could not open upload: {error}")))?;
    let mut remaining = length;
    let copied = pending.len().min(length as usize);
    if copied > 0 {
        file.write_all(&pending[..copied])
            .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, format!("write upload: {error}")))?;
        remaining -= copied as u64;
    }
    let mut stream = PacedBody::new(stream, pace, remaining);
    let mut buffer = [0u8; 1 << 20];
    while remaining > 0 {
        let want = remaining.min(buffer.len() as u64) as usize;
        let read = stream
            .read(&mut buffer[..want])
            .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, format!("read upload: {error}")))?;
        if read == 0 {
            return Err(OciError::new(
                ErrorCode::BlobUploadInvalid,
                "upload body ended early",
            ));
        }
        file.write_all(&buffer[..read])
            .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, format!("write upload: {error}")))?;
        remaining -= read as u64;
    }
    file.sync_all()
        .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, format!("sync upload: {error}")))?;
    Ok(existing + length)
}

fn append_chunked(
    stream: impl Read,
    pending: &[u8],
    temp: &Path,
) -> std::result::Result<u64, OciError> {
    let fail = |detail: String| OciError::new(ErrorCode::BlobUploadInvalid, detail);
    if let Some(parent) = temp.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let existing = std::fs::metadata(temp).map(|meta| meta.len()).unwrap_or(0);
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(temp)
        .map_err(|error| fail(format!("could not open upload: {error}")))?;
    let mut reader = BodyReader::new(stream, pending);
    let mut total = existing;
    loop {
        let line = reader.read_line()?;
        let line = line.strip_suffix(b"\r\n").unwrap_or(&line);
        let size_text = line.split(|byte| *byte == b';').next().unwrap_or(line);
        let size_text = std::str::from_utf8(size_text).map_err(|_| fail("invalid chunk size".to_string()))?;
        let size = usize::from_str_radix(size_text.trim(), 16)
            .map_err(|_| fail("invalid chunk size".to_string()))?;
        if size == 0 {
            loop {
                let trailer = reader.read_line()?;
                if trailer == b"\r\n" || trailer == b"\n" {
                    break;
                }
            }
            break;
        }
        total = total.saturating_add(size as u64);
        if total > MAX_UPLOAD_BYTES {
            return Err(fail("upload exceeds the 20 GiB limit".to_string()));
        }
        let mut remaining = size;
        let mut buffer = [0u8; 1 << 16];
        while remaining > 0 {
            let want = remaining.min(buffer.len());
            reader.read_exact(&mut buffer[..want])?;
            file.write_all(&buffer[..want])
                .map_err(|error| fail(format!("write upload: {error}")))?;
            remaining -= want;
        }
        let mut ending = [0u8; 2];
        reader.read_exact(&mut ending)?;
        if ending != *b"\r\n" {
            return Err(fail("invalid chunk terminator".to_string()));
        }
    }
    file.sync_all()
        .map_err(|error| fail(format!("sync upload: {error}")))?;
    Ok(total)
}

struct BodyReader<R> {
    stream: R,
    buffer: Vec<u8>,
    position: usize,
}

impl<R: Read> BodyReader<R> {
    fn new(stream: R, pending: &[u8]) -> Self {
        Self { stream, buffer: pending.to_vec(), position: 0 }
    }

    fn fill(&mut self) -> std::result::Result<(), OciError> {
        self.buffer.clear();
        self.position = 0;
        let mut chunk = [0u8; 1 << 16];
        let read = self
            .stream
            .read(&mut chunk)
            .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, format!("read upload: {error}")))?;
        if read == 0 {
            return Err(OciError::new(
                ErrorCode::BlobUploadInvalid,
                "upload body ended early",
            ));
        }
        self.buffer.extend_from_slice(&chunk[..read]);
        Ok(())
    }

    fn read_exact(&mut self, out: &mut [u8]) -> std::result::Result<(), OciError> {
        let mut written = 0;
        while written < out.len() {
            if self.position == self.buffer.len() {
                self.fill()?;
            }
            let take = (out.len() - written).min(self.buffer.len() - self.position);
            out[written..written + take]
                .copy_from_slice(&self.buffer[self.position..self.position + take]);
            self.position += take;
            written += take;
        }
        Ok(())
    }

    fn read_line(&mut self) -> std::result::Result<Vec<u8>, OciError> {
        let mut line = Vec::new();
        loop {
            if self.position == self.buffer.len() {
                self.fill()?;
            }
            let byte = self.buffer[self.position];
            self.position += 1;
            line.push(byte);
            if byte == b'\n' {
                return Ok(line);
            }
            if line.len() > 4096 {
                return Err(OciError::new(
                    ErrorCode::BlobUploadInvalid,
                    "chunk line is too long",
                ));
            }
        }
    }
}

fn verify_and_store(
    state: &State,
    temp: &Path,
    digest: &Digest,
    sink: &WriterSink,
) -> std::result::Result<(), OciError> {
    let hash = stuff_store::stream_file_hash(temp, stuff_store::HashAlg::Sha256)
        .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, error.to_string()))?;
    if hash != digest.hex() {
        return Err(OciError::digest_invalid(format!(
            "uploaded blob hashes to sha256:{hash}"
        )));
    }
    match sink {
        WriterSink::Local => state
            .store_blob(temp, digest)
            .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, error.to_string())),
        WriterSink::R2 { bucket, deploy_dir } => upload_r2(state, temp, digest, bucket, deploy_dir),
    }
}

fn upload_r2(
    state: &State,
    temp: &Path,
    digest: &Digest,
    bucket: &str,
    deploy_dir: &Path,
) -> std::result::Result<(), OciError> {
    let size = std::fs::metadata(temp)
        .map_err(|error| OciError::new(ErrorCode::BlobUploadInvalid, error.to_string()))?
        .len();
    let key = format!("sha256/{}", digest.hex());
    let single_max = std::env::var("R2_SINGLE_PUT_MAX")
        .ok()
        .and_then(|value| value.parse::<u64>().ok())
        .unwrap_or(300 * 1024 * 1024);
    let fail = |detail: String| OciError::new(ErrorCode::BlobUploadInvalid, detail);
    if size > single_max {
        let status = std::process::Command::new("python3")
            .arg(deploy_dir.join("r2-multipart.py"))
            .arg(temp)
            .arg(bucket)
            .arg(&key)
            .arg("application/octet-stream")
            .status()
            .map_err(|error| fail(format!("could not run r2-multipart.py: {error}")))?;
        if !status.success() {
            return Err(fail("R2 multipart upload failed".to_string()));
        }
        return Ok(());
    }
    let session = temp.file_name().and_then(|name| name.to_str())
        .ok_or_else(|| fail("invalid upload session filename".to_string()))?;
    let stage = state.uploads_dir().join(format!(".r2-{}-{session}", digest.hex()));
    let _ = std::fs::remove_dir_all(&stage);
    let _stage_cleanup = StageCleanup(stage.clone());
    std::fs::create_dir_all(stage.join("sha256"))
        .map_err(|error| fail(format!("could not create R2 staging: {error}")))?;
    let staged = stage.join(&key);
    std::fs::copy(temp, &staged).map_err(|error| fail(format!("could not stage blob: {error}")))?;
    let keys = stage.join("keys");
    std::fs::write(&keys, format!("{key}\n")).map_err(|error| fail(format!("could not write keys: {error}")))?;
    let status = std::process::Command::new("python3")
        .arg(deploy_dir.join("r2-put.py"))
        .arg(&stage)
        .arg(bucket)
        .arg(&keys)
        .status()
        .map_err(|error| fail(format!("could not run r2-put.py: {error}")))?;
    if !status.success() {
        return Err(fail("R2 blob upload failed".to_string()));
    }
    Ok(())
}

struct StageCleanup(std::path::PathBuf);

impl Drop for StageCleanup {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs())
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::body::tests::{QUICK, receive, trickle};

    #[test]
    fn an_upload_that_trickles_in_is_cut_off_with_either_framing() {
        let directory = tempfile::tempdir().unwrap();
        for (name, value, pending) in [("content-length", "1000000", ""), ("transfer-encoding", "chunked", "fffff\r\n")] {
            let headers = [(name.to_owned(), value.to_owned())];
            let temp = directory.path().join(name);
            let (outcome, elapsed) = receive(trickle(1, Duration::from_millis(20)), |stream| {
                append_body(stream, QUICK, &headers, pending.as_bytes(), &temp)
            });
            let error = outcome.unwrap_err();
            assert!(error.message.contains("too slowly"), "{name}: {error}");
            assert!(elapsed < Duration::from_secs(5), "{name}: {elapsed:?}");
        }
    }

    #[test]
    fn upload_sessions_exclude_concurrent_mutation_and_release_on_disconnect() {
        let directory = tempfile::tempdir().unwrap();
        let state = State::new(directory.path().to_path_buf());
        std::fs::create_dir_all(state.uploads_dir()).unwrap();
        let first = lock_upload(&state, "first").unwrap();
        assert_eq!(lock_upload(&state, "first").unwrap_err().kind(), std::io::ErrorKind::WouldBlock);
        let other = lock_upload(&state, "other").unwrap();
        drop(first);
        let reopened = lock_upload(&state, "first").unwrap();
        assert_eq!(lock_upload(&state, "other").unwrap_err().kind(), std::io::ErrorKind::WouldBlock);
        drop((other, reopened));
        assert!(lock_upload(&state, "other").is_ok());
    }

    #[test]
    fn idle_sessions_are_removed_while_active_ones_are_kept() {
        let directory = tempfile::tempdir().unwrap();
        let state = State::new(directory.path().to_path_buf());
        let uploads = state.uploads_dir();
        std::fs::create_dir_all(&uploads).unwrap();
        let limit = Duration::from_secs(3600);
        let age = |name: &str, seconds: u64| {
            let file = std::fs::File::open(uploads.join(name)).unwrap();
            file.set_modified(SystemTime::now() - Duration::from_secs(seconds)).unwrap();
        };
        let stage = format!(".r2-{}-abandoned", "a".repeat(64));
        std::fs::create_dir_all(uploads.join(&stage).join("sha256")).unwrap();
        for session in ["abandoned", "resumed", "locked", "mirror-abc-1.tmp"] {
            std::fs::write(uploads.join(session), b"partial").unwrap();
        }
        for session in ["abandoned", "resumed", "finished"] {
            drop(lock_upload(&state, session).unwrap());
        }
        let _busy = lock_upload(&state, "locked").unwrap();
        for old in ["abandoned", ".lock-abandoned", &stage, ".lock-resumed", ".lock-finished", "locked", ".lock-locked", "mirror-abc-1.tmp"] {
            age(old, 3700);
        }
        age("resumed", 3500);

        assert_eq!(remove_idle_uploads(&state, limit).unwrap(), 2);

        let mut kept: Vec<String> = std::fs::read_dir(&uploads).unwrap().map(|entry| entry.unwrap().file_name().into_string().unwrap()).collect();
        kept.sort();
        assert_eq!(kept, [".lock-locked", ".lock-resumed", "locked", "mirror-abc-1.tmp", "resumed"]);
    }

    #[test]
    fn a_request_head_that_trickles_in_is_closed_at_the_deadline() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let mut client = TcpStream::connect(listener.local_addr().unwrap()).unwrap();
        let (mut server, _) = listener.accept().unwrap();
        let (stop, stopped) = std::sync::mpsc::channel::<()>();
        let sender = std::thread::spawn(move || {
            for byte in b"GET / HTTP/1.1\r\nx-slow: ".iter().chain(std::iter::repeat(&b'a')) {
                let paused = stopped.recv_timeout(Duration::from_millis(20));
                if paused != Err(std::sync::mpsc::RecvTimeoutError::Timeout) || client.write_all(&[*byte]).is_err() {
                    return;
                }
            }
        });
        let started = Instant::now();

        let head = crate::serve::read_request(&mut server, Duration::from_millis(300));

        let elapsed = started.elapsed();
        drop(stop);
        sender.join().unwrap();
        assert!(head.is_none());
        assert!(elapsed >= Duration::from_millis(250) && elapsed < Duration::from_secs(5), "{elapsed:?}");
    }

    #[test]
    fn admission_guard_releases_its_slot_during_unwind() {
        let active = Arc::new(AtomicUsize::new(0));
        let guard = try_admit(&active, 1).unwrap();
        assert_eq!(active.load(Ordering::SeqCst), 1);
        let panicked = std::panic::catch_unwind(move || {
            let _guard = guard;
            panic!("injected connection failure");
        });
        assert!(panicked.is_err());
        assert_eq!(active.load(Ordering::SeqCst), 0);
        assert!(try_admit(&active, 1).is_some());
    }

    #[test]
    fn r2_staging_is_removed_when_blob_copy_fails() {
        let directory = tempfile::tempdir().unwrap();
        let state = State::new(directory.path().to_path_buf());
        std::fs::create_dir_all(state.uploads_dir()).unwrap();
        let temp = state.uploads_dir().join("session");
        std::fs::write(&temp, b"blob").unwrap();
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&temp, std::fs::Permissions::from_mode(0o000)).unwrap();
        let digest = Digest::parse(&format!("sha256:{}", "a".repeat(64))).unwrap();

        let error = upload_r2(&state, &temp, &digest, "bucket", Path::new("deploy")).unwrap_err();

        assert!(error.to_string().contains("could not stage blob"), "{error}");
        let stage = state.uploads_dir().join(format!(".r2-{}-session", digest.hex()));
        assert!(!stage.exists(), "staging was left at {}", stage.display());
    }
}
