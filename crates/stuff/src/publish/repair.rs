#![forbid(unsafe_code)]

use std::path::Path;

use sha2::{Digest, Sha512};

use crate::publish::config::Config;
use crate::publish::coordinator::Coordinator;
use crate::publish::paths::Paths;
use crate::publish::r2::client::{Precondition, RawRequest};
use crate::publish::r2::sync::MANIFEST_DIRECTORY;
use crate::publish::r2::{credentials, manifest, multipart, put, R2Client};
use crate::publish::snapshot;
use crate::publish::transaction::{acquire_lock, TransactionOptions};
use crate::publish::{lower_hex, Environment, Options, PublishError, Registry};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NpmRepair {
    /// The key in the shared store: `tarballs/<sha512>.tgz`.
    pub object: String,
    /// The path of an undamaged copy of the tarball.
    pub original: String,
    pub options: Options,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RepairStatus {
    Repaired,
    Unchanged,
}

impl RepairStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            RepairStatus::Repaired => "repaired",
            RepairStatus::Unchanged => "unchanged",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepairOutcome {
    pub object: String,
    pub status: RepairStatus,
    pub dry_run: bool,
    pub uploaded_bytes: u64,
    /// Generations whose manifest records the damaged bytes. Activation compares each object with
    /// the manifest, so a rollback to them is refused once the object is whole.
    pub recorded_damaged: Vec<String>,
}

struct Stored {
    etag: String,
    whole: bool,
}

/// The digest in the name of a shared npm tarball.
pub fn tarball_digest(object: &str) -> Option<&str> {
    let digest = object.strip_prefix("tarballs/")?.strip_suffix(".tgz")?;
    (digest.len() == 128 && digest.bytes().all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f')))
        .then_some(digest)
}

/// Replaces a shared npm tarball that does not hash to its name with an undamaged copy.
///
/// The name proves the bytes, so nothing else can be written. The write names the damaged version it
/// replaces, and a whole object is never written.
pub fn npm(request: &NpmRepair, environment: &Environment) -> Result<RepairOutcome, PublishError> {
    let NpmRepair { object, original, options } = request;
    let digest = tarball_digest(object).ok_or_else(|| {
        PublishError::Usage(format!("'{object}' is not a shared npm tarball: expected tarballs/<sha512>.tgz"))
    })?;
    let bytes = read_original(original, object, digest)?;

    let paths = Paths::from_environment(environment);
    let config = Config::load(&paths.config_file())?;
    let bucket = snapshot::metadata_bucket(Registry::Npm, &config);
    let mut credentials = credentials::resolve(environment, &bucket)?;
    let coordinator = Coordinator::configured(environment, Registry::Npm)?;
    let state_dir = paths.publish_state_dir(Registry::Npm);
    std::fs::create_dir_all(&state_dir).map_err(|error| {
        PublishError::Config(format!("could not create {}: {error}", state_dir.display()))
    })?;
    let _lock = acquire_lock(&state_dir, TransactionOptions::default().lock_wait)?;
    let lease = if options.dry_run { None } else { coordinator.as_ref().map(Coordinator::begin).transpose()? };
    if let Some(lease) = &lease {
        credentials.session_token = Some(lease.token.clone());
    }
    let client = R2Client::new(credentials);

    let stored = read_stored(&client, &bucket, object, digest)?.ok_or_else(|| {
        PublishError::Usage(format!("the store has no {object}; publish the package instead"))
    })?;
    let mut outcome = RepairOutcome {
        object: object.clone(),
        status: RepairStatus::Unchanged,
        dry_run: options.dry_run,
        uploaded_bytes: 0,
        recorded_damaged: Vec::new(),
    };
    if stored.whole {
        return Ok(outcome);
    }
    outcome.status = RepairStatus::Repaired;
    outcome.uploaded_bytes = bytes.len() as u64;
    outcome.recorded_damaged = recorded_damaged(&client, &bucket, object, &bytes)?;
    if options.dry_run {
        return Ok(outcome);
    }

    let refused = match client.put_object(
        &bucket,
        object,
        &bytes,
        put::content_type(object),
        Precondition::IfMatch(stored.etag),
    ) {
        Ok(_) => false,
        // Also what a retry meets when the store kept the first write and its answer was lost.
        Err(PublishError::Conflict(_)) => true,
        Err(error) => return Err(error),
    };
    if read_stored(&client, &bucket, object, digest)?.is_some_and(|stored| stored.whole) {
        return Ok(outcome);
    }
    Err(if refused {
        PublishError::Conflict(format!(
            "the store refused to replace {object} and still holds damaged bytes; docs/PUBLISHING.md says which publishing service allows a repair"
        ))
    } else {
        PublishError::Integrity(format!("{object} does not hash to its name after the repair"))
    })
}

fn read_original(original: &str, object: &str, digest: &str) -> Result<Vec<u8>, PublishError> {
    let path = Path::new(original);
    let unreadable =
        |error: std::io::Error| PublishError::Config(format!("could not read {original}: {error}"));
    let size = std::fs::metadata(path).map_err(unreadable)?.len();
    if size > multipart::DEFAULT_SINGLE_PUT_MAX {
        return Err(PublishError::Usage(format!(
            "{original} has {size} bytes; an object above {} is stored in parts, which a repair cannot replace",
            multipart::DEFAULT_SINGLE_PUT_MAX
        )));
    }
    let bytes = std::fs::read(path).map_err(unreadable)?;
    let actual = lower_hex(Sha512::digest(&bytes));
    if actual != digest {
        return Err(PublishError::Integrity(format!(
            "{original} is not the original of {object}: its SHA-512 is {actual}"
        )));
    }
    Ok(bytes)
}

/// The stored object as it is now, or none when the store has no such object.
fn read_stored(
    client: &R2Client,
    bucket: &str,
    object: &str,
    digest: &str,
) -> Result<Option<Stored>, PublishError> {
    let response = client.request(RawRequest {
        method: "GET",
        bucket,
        key: object,
        query: Vec::new(),
        body: &[],
        content_type: None,
        extra_headers: Vec::new(),
    })?;
    if response.status == 404 {
        return Ok(None);
    }
    client.check_status(&response, &format!("GET {bucket}/{object}"))?;
    let etag = response.header("etag").unwrap_or_default().to_string();
    if etag.is_empty() {
        return Err(PublishError::Integrity(format!("GET {bucket}/{object}: response has no ETag")));
    }
    Ok(Some(Stored { etag, whole: lower_hex(Sha512::digest(&response.body)) == digest }))
}

fn recorded_damaged(
    client: &R2Client,
    bucket: &str,
    object: &str,
    original: &[u8],
) -> Result<Vec<String>, PublishError> {
    let etag = multipart::md5_hex(original);
    let mut generations = Vec::new();
    for listed in client.list_objects_v2(bucket)? {
        let Some(generation) =
            listed.key.strip_prefix(MANIFEST_DIRECTORY).and_then(|name| name.strip_suffix(".json"))
        else {
            continue;
        };
        let body = client.get_object(bucket, &listed.key)?;
        let recorded = manifest::parse(&String::from_utf8_lossy(&body))?;
        if recorded
            .objects
            .iter()
            .any(|entry| entry.key == object && (entry.size != original.len() as u64 || entry.etag != etag))
        {
            generations.push(generation.to_string());
        }
    }
    generations.sort();
    Ok(generations)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_sha512_tarball_key_names_an_object() {
        let digest = "0f".repeat(64);
        assert_eq!(tarball_digest(&format!("tarballs/{digest}.tgz")), Some(digest.as_str()));
        for bad in [
            digest.clone(),
            format!("{digest}.tgz"),
            format!("tarballs/{digest}"),
            format!("tarballs/{}.tgz", digest.to_uppercase()),
            format!("tarballs/{}.tgz", &digest[1..]),
            format!("tarballs/../{digest}.tgz"),
            format!("generations/g/tarballs/{digest}.tgz"),
        ] {
            assert_eq!(tarball_digest(&bad), None, "{bad}");
        }
    }
}
