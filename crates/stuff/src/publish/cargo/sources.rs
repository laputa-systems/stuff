//! Renaming the loopback sources a packaged crate names.
//!
//! `stuff publish cargo` verifies a crate against a loopback copy of the registry being published
//! to, which also serves the crates.io patches for crates released earlier in the same run.
//! `cargo package` writes that server's ephemeral index URLs into the packaged manifest's
//! `registry-index` and the packaged lock's `source`, so the loopback server names the public
//! sources instead before it stores the archive.

use std::io::{Read, Write};

use flate2::{Compression, GzBuilder};

use super::{Rejection, integrity};

/// A `key = "from"` line of the packaged `file` that is to read `key = "to"`.
#[derive(Clone, Copy, Debug)]
pub struct SourceRename<'a> {
    pub file: &'a str,
    pub key: &'a str,
    pub from: &'a str,
    pub to: &'a str,
}

/// Return `archive` with every line a rename names rewritten, or `None` when no line matches
/// and the archive is kept byte for byte. A file a rename names that still mentions its `from`
/// source outside such a line is rejected rather than stored naming the loopback server.
///
/// The rewritten archive keeps every entry, its order and its header, and is compressed with
/// fixed settings, so the same upload always yields the same bytes.
pub fn rename(archive: &[u8], renames: &[SourceRename<'_>]) -> Result<Option<Vec<u8>>, Rejection> {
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
        let file_renames: Vec<&SourceRename<'_>> = renames
            .iter()
            .filter(|rename| rename.file.as_bytes() == path.as_slice())
            .collect();
        if !file_renames.is_empty()
            && let Some(rewritten) = rewrite_lines(&data, &file_renames)?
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

fn rewrite_lines(data: &[u8], renames: &[&SourceRename<'_>]) -> Result<Option<Vec<u8>>, Rejection> {
    let Ok(text) = std::str::from_utf8(data) else {
        return Ok(None);
    };
    let lines: Vec<(String, String)> = renames
        .iter()
        .map(|rename| {
            (
                format!("{} = \"{}\"", rename.key, rename.from),
                format!("{} = \"{}\"", rename.key, rename.to),
            )
        })
        .collect();
    let mut changed = false;
    let mut rewritten = String::with_capacity(text.len());
    for line in text.split_inclusive('\n') {
        let content = line.trim_end_matches('\n');
        match lines.iter().find(|(from, _)| content == from) {
            Some((_, to)) => {
                changed = true;
                rewritten.push_str(to);
                rewritten.push_str(&line[content.len()..]);
            }
            None => rewritten.push_str(line),
        }
    }
    if let Some(rename) = renames.iter().find(|rename| rewritten.contains(rename.from)) {
        return Err(integrity(format!(
            "{} names {} outside a {} line",
            rename.file, rename.from, rename.key
        )));
    }
    Ok(changed.then(|| rewritten.into_bytes()))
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
    const MANIFEST: &str = "a-1.0.0/Cargo.toml";
    const PATCH: &str = "sparse+http://127.0.0.1:4242/crates-io-patch/index/";
    const REGISTRY: &str = "sparse+http://127.0.0.1:4242/registry/index/";
    const PUBLIC: &str = "sparse+https://crates.example.test/current/registry/";
    const OTHER: &str = "sparse+https://other.example.test/index/";
    use super::super::model::CRATES_IO_SOURCE as CRATES_IO;

    const RENAMES: [SourceRename<'static>; 3] = [
        SourceRename { file: LOCK, key: "source", from: PATCH, to: CRATES_IO },
        SourceRename { file: LOCK, key: "source", from: REGISTRY, to: PUBLIC },
        SourceRename { file: MANIFEST, key: "registry-index", from: REGISTRY, to: PUBLIC },
    ];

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

    fn lock(patched: &str, registry: &str) -> String {
        format!(
            "version = 4\n\n[[package]]\nname = \"b\"\nversion = \"1.0.0\"\nsource = \"{patched}\"\nchecksum = \"00\"\n\n[[package]]\nname = \"c\"\nversion = \"1.0.0\"\nsource = \"{registry}\"\nchecksum = \"01\"\n\n[[package]]\nname = \"d\"\nversion = \"1.0.0\"\nsource = \"{OTHER}\"\n"
        )
    }

    fn manifest(registry: &str) -> String {
        format!(
            "[package]\nname = \"a\"\nversion = \"1.0.0\"\n\n[dependencies.c]\nversion = \"1.0.0\"\nregistry-index = \"{registry}\"\n\n[dependencies.d]\nversion = \"1.0.0\"\nregistry-index = \"{OTHER}\"\n"
        )
    }

    #[test]
    fn only_lines_naming_a_loopback_source_are_renamed_and_the_rest_is_kept() {
        let long = format!("a-1.0.0/{}/lib.rs", "nested".repeat(20));
        let archive = pack(&[
            (MANIFEST, &manifest(REGISTRY)),
            (LOCK, &lock(PATCH, REGISTRY)),
            (&long, &format!("// {REGISTRY}\n")),
        ]);
        let rewritten = rename(&archive, &RENAMES)
            .unwrap()
            .expect("the manifest and lock name the loopback sources");
        assert_eq!(
            unpack(&rewritten),
            vec![
                (MANIFEST.to_string(), manifest(PUBLIC), 1_153_704_088),
                (LOCK.to_string(), lock(CRATES_IO, PUBLIC), 1_153_704_088),
                (long.clone(), format!("// {REGISTRY}\n"), 1_153_704_088),
            ]
        );
        assert_eq!(
            rename(&archive, &RENAMES).unwrap(),
            Some(rewritten),
            "repacking must be deterministic"
        );
    }

    #[test]
    fn an_archive_without_a_loopback_source_is_left_alone() {
        let archive = pack(&[(MANIFEST, &manifest(PUBLIC)), (LOCK, &lock(CRATES_IO, PUBLIC))]);
        assert_eq!(rename(&archive, &RENAMES).unwrap(), None);
        let elsewhere = pack(&[("a-1.0.0/src/Cargo.lock", &lock(PATCH, REGISTRY))]);
        assert_eq!(rename(&elsewhere, &RENAMES).unwrap(), None);
    }

    #[test]
    fn a_loopback_source_left_outside_a_renamed_line_rejects_the_upload() {
        let inline = format!(
            "[package]\nname = \"a\"\nversion = \"1.0.0\"\n\n[dependencies]\nc = {{ version = \"1.0.0\", registry-index = \"{REGISTRY}\" }}\n"
        );
        let archive = pack(&[(MANIFEST, &inline), (LOCK, &lock(CRATES_IO, PUBLIC))]);
        let rejection = rename(&archive, &RENAMES).unwrap_err();
        assert!(rejection.detail.contains(REGISTRY), "{}", rejection.detail);
    }
}
