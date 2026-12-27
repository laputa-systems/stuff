#![forbid(unsafe_code)]

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::publish::PublishError;

const LEFTOVER_AGE: Duration = Duration::from_secs(24 * 60 * 60);

pub struct Staging {
    path: PathBuf,
}

impl Staging {
    pub fn create(cache: &Path, label: &str) -> Result<Self, PublishError> {
        static COUNTER: AtomicU64 = AtomicU64::new(1);
        std::fs::create_dir_all(cache).map_err(|error| {
            PublishError::Config(format!("could not create {}: {error}", cache.display()))
        })?;
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_nanos())
            .unwrap_or(0);
        remove_leftovers(cache, label, nanos);
        for _ in 0..100 {
            let counter = COUNTER.fetch_add(1, Ordering::SeqCst);
            let path = cache.join(format!(
                "{label}-{}-{nanos}-{counter}",
                std::process::id()
            ));
            match std::fs::create_dir(&path) {
                Ok(()) => return Ok(Staging { path }),
                Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
                Err(error) => {
                    return Err(PublishError::Config(format!(
                        "could not create {}: {error}",
                        path.display()
                    )));
                }
            }
        }
        Err(PublishError::Config(format!(
            "could not create a staging directory under {}",
            cache.display()
        )))
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn join(&self, name: &str) -> PathBuf {
        self.path.join(name)
    }
}

/// Removes what stopped publishes left behind: one that Ctrl-C ends never drops its [`Staging`], and
/// each can hold a whole site. The age keeps a run apart whose process this one can't see, such as one
/// in a container that shares the cache. A failure here must not stop the publish.
fn remove_leftovers(cache: &Path, label: &str, now: u128) {
    let Ok(entries) = std::fs::read_dir(cache) else { return };
    for entry in entries.flatten() {
        if leftover(&entry.file_name().to_string_lossy(), label, now) && entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }
}

fn leftover(name: &str, label: &str, now: u128) -> bool {
    let Some(numbers) = name.strip_prefix(label).and_then(|rest| rest.strip_prefix('-')) else { return false };
    let [pid, created, counter] = numbers.split('-').collect::<Vec<_>>()[..] else { return false };
    let (Ok(pid), Ok(created), Ok(_)) = (pid.parse::<i32>(), created.parse::<u128>(), counter.parse::<u64>()) else {
        return false;
    };
    let ended = rustix::process::Pid::from_raw(pid)
        .is_some_and(|pid| rustix::process::test_kill_process(pid) == Err(rustix::io::Errno::SRCH));
    ended && now.saturating_sub(created) > LEFTOVER_AGE.as_nanos()
}

impl Drop for Staging {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

/// Removes local generation directories that are not the one `current`
/// points to. The immutable generations already published to the bucket are
/// untouched; this bounds the publisher's local cache.
pub(crate) fn prune_stale_generations(site: &Path) -> Result<(), PublishError> {
    let current = std::fs::read_link(site.join("current")).map_err(|error| {
        PublishError::Integrity(format!("could not read the site current link: {error}"))
    })?;
    let target = current.to_string_lossy();
    let generation = target.strip_prefix("generations/").unwrap_or(&target).to_string();
    let directory = site.join("generations");
    let entries = std::fs::read_dir(&directory).map_err(|error| {
        PublishError::Config(format!("could not read {}: {error}", directory.display()))
    })?;
    for entry in entries {
        let entry = entry.map_err(|error| {
            PublishError::Config(format!("could not read {}: {error}", directory.display()))
        })?;
        if entry.file_name().to_string_lossy() == generation {
            continue;
        }
        if entry
            .file_type()
            .map_err(|error| {
                PublishError::Config(format!("could not inspect {}: {error}", entry.path().display()))
            })?
            .is_dir()
        {
            std::fs::remove_dir_all(entry.path()).map_err(|error| {
                PublishError::Config(format!("could not remove {}: {error}", entry.path().display()))
            })?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn staging_directories_are_unique_and_removed() {
        let work = tempfile::tempdir().unwrap();
        let first = Staging::create(work.path(), "site").unwrap();
        let second = Staging::create(work.path(), "site").unwrap();
        assert_ne!(first.path(), second.path());
        let path = first.path().to_path_buf();
        drop(first);
        assert!(!path.exists());
    }

    #[test]
    fn what_a_stopped_publish_left_is_removed_a_day_later() {
        let work = tempfile::tempdir().unwrap();
        let mut ended = std::process::Command::new("true").spawn().unwrap();
        let gone = ended.id();
        ended.wait().unwrap();
        let own = std::process::id();
        let now = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let old = now - 2 * LEFTOVER_AGE.as_nanos();
        let stopped = format!("site-{gone}-{old}-1");
        let kept = [
            format!("site-{gone}-{now}-1"),
            format!("site-{own}-{old}-1"),
            format!("site-catalog-{gone}-{old}-1"),
            "site".to_string(),
            "site-1-2".to_string(),
        ];
        for name in kept.iter().chain([&stopped]) {
            std::fs::create_dir(work.path().join(name)).unwrap();
            std::fs::write(work.path().join(name).join("file"), "x").unwrap();
        }
        let _staging = Staging::create(work.path(), "site").unwrap();
        assert!(!work.path().join(&stopped).exists());
        for name in &kept {
            assert!(work.path().join(name).join("file").exists(), "{name}");
        }
    }
}
