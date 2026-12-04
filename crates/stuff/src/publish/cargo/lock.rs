//! Rewriting the source of `Cargo.lock` entries inside a packaged crate.
//!
//! `stuff publish cargo` verifies a crate against the crates released earlier in the same run by
//! patching crates.io with its loopback registry, so `cargo package` writes that registry's
//! ephemeral URL into the packaged lock. The loopback server maps those entries back to the source
//! the packaged manifest declares before it stores the archive.

use std::io::{Read, Write};

use flate2::{Compression, GzBuilder};

use super::{Rejection, integrity};

/// Return `archive` with every packaged `Cargo.lock` entry whose source is `from` naming `to`
/// instead, or `None` when no entry names `from` and the archive is kept byte for byte.
///
/// The rewritten archive keeps every entry, its order and its header, and is compressed with
/// fixed settings, so the same upload always yields the same bytes.
pub fn rewrite_lock_source(
    archive: &[u8],
    lock_path: &str,
    from: &str,
    to: &str,
) -> Result<Option<Vec<u8>>, Rejection> {
    let decoder = flate2::read::GzDecoder::new(archive);
    let mut tar = tar::Archive::new(decoder);
    let mut entries = Vec::new();
    let mut changed = false;
    for entry in tar.entries().map_err(read_error)? {
        let mut entry = entry.map_err(read_error)?;
        let path = entry.path_bytes().to_vec();
        let header = entry.header().clone();
        let mut data = Vec::new();
        entry.read_to_end(&mut data).map_err(read_error)?;
        if path == lock_path.as_bytes()
            && let Some(rewritten) = rewrite_lock_text(&data, from, to)
        {
            data = rewritten;
            changed = true;
        }
        entries.push((path, header, data));
    }
    if !changed {
        return Ok(None);
    }

    let mut builder = tar::Builder::new(Vec::new());
    for (path, mut header, data) in entries {
        let path = String::from_utf8(path).map_err(|_| integrity("archive path is not UTF-8"))?;
        header.set_size(data.len() as u64);
        builder
            .append_data(&mut header, &path, data.as_slice())
            .map_err(write_error)?;
    }
    let tar = builder.into_inner().map_err(write_error)?;
    let mut encoder = GzBuilder::new().write(Vec::new(), Compression::best());
    encoder.write_all(&tar).map_err(write_error)?;
    encoder.finish().map(Some).map_err(write_error)
}

fn rewrite_lock_text(data: &[u8], from: &str, to: &str) -> Option<Vec<u8>> {
    let text = std::str::from_utf8(data).ok()?;
    let needle = format!("source = \"{from}\"");
    let replacement = format!("source = \"{to}\"");
    let mut changed = false;
    let rewritten: String = text
        .split_inclusive('\n')
        .map(|line| {
            if line.trim_end_matches('\n') == needle {
                changed = true;
                line.replacen(&needle, &replacement, 1)
            } else {
                line.to_string()
            }
        })
        .collect();
    changed.then(|| rewritten.into_bytes())
}

fn read_error(error: std::io::Error) -> Rejection {
    integrity(format!("could not read the packaged crate: {error}"))
}

fn write_error(error: std::io::Error) -> Rejection {
    Rejection::new(
        super::RejectionKind::Operation,
        format!("could not repack the crate: {error}"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const LOCK: &str = "a-1.0.0/Cargo.lock";
    const LOOPBACK: &str = "sparse+http://127.0.0.1:4242/released/index/";
    use super::super::model::CRATES_IO_SOURCE as CRATES_IO;

    fn pack(files: &[(&str, &str)]) -> Vec<u8> {
        let mut builder = tar::Builder::new(Vec::new());
        for (path, text) in files {
            let mut header = tar::Header::new_gnu();
            header.set_mode(0o644);
            header.set_mtime(1_153_704_088);
            header.set_size(text.len() as u64);
            builder.append_data(&mut header, path, text.as_bytes()).unwrap();
        }
        let mut encoder = GzBuilder::new().write(Vec::new(), Compression::best());
        encoder.write_all(&builder.into_inner().unwrap()).unwrap();
        encoder.finish().unwrap()
    }

    fn unpack(archive: &[u8]) -> Vec<(String, String, u64)> {
        let mut tar = tar::Archive::new(flate2::read::GzDecoder::new(archive));
        tar.entries()
            .unwrap()
            .map(|entry| {
                let mut entry = entry.unwrap();
                let path = entry.path().unwrap().display().to_string();
                let mtime = entry.header().mtime().unwrap();
                let mut text = String::new();
                entry.read_to_string(&mut text).unwrap();
                (path, text, mtime)
            })
            .collect()
    }

    fn lock(source: &str) -> String {
        format!(
            "version = 4\n\n[[package]]\nname = \"b\"\nversion = \"1.0.0\"\nsource = \"{source}\"\nchecksum = \"00\"\n\n[[package]]\nname = \"c\"\nversion = \"1.0.0\"\nsource = \"sparse+http://127.0.0.1:4242/index/\"\n"
        )
    }

    #[test]
    fn only_lock_entries_from_the_patched_source_are_renamed_and_the_rest_is_kept() {
        let long = format!("a-1.0.0/{}/lib.rs", "nested".repeat(20));
        let archive = pack(&[
            ("a-1.0.0/Cargo.toml", "[package]\n"),
            (LOCK, &lock(LOOPBACK)),
            (&long, &format!("// {LOOPBACK}\n")),
        ]);
        let rewritten = rewrite_lock_source(&archive, LOCK, LOOPBACK, CRATES_IO)
            .unwrap()
            .expect("the lock names the loopback source");
        assert_eq!(
            unpack(&rewritten),
            vec![
                ("a-1.0.0/Cargo.toml".to_string(), "[package]\n".to_string(), 1_153_704_088),
                (LOCK.to_string(), lock(CRATES_IO), 1_153_704_088),
                (long.clone(), format!("// {LOOPBACK}\n"), 1_153_704_088),
            ]
        );
        assert_eq!(
            rewrite_lock_source(&archive, LOCK, LOOPBACK, CRATES_IO).unwrap(),
            Some(rewritten),
            "repacking must be deterministic"
        );
    }

    #[test]
    fn an_archive_without_the_patched_source_is_left_alone() {
        let archive = pack(&[("a-1.0.0/Cargo.toml", "[package]\n"), (LOCK, &lock(CRATES_IO))]);
        assert_eq!(rewrite_lock_source(&archive, LOCK, LOOPBACK, CRATES_IO).unwrap(), None);
        let elsewhere = pack(&[("a-1.0.0/src/Cargo.lock", &lock(LOOPBACK))]);
        assert_eq!(rewrite_lock_source(&elsewhere, LOCK, LOOPBACK, CRATES_IO).unwrap(), None);
    }
}
