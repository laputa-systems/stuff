use std::io::Write as _;

use crate::alpine::IndexSigner;
use crate::alpine::record::IndexRecord;
use crate::error::{Error, Result};

const BLOCK: usize = 512;
const MAX_DESCRIPTION: usize = 160;

/// Renders a signed v2 `APKINDEX.tar.gz`: a gzip member holding the `.SIGN.RSA256.<key>` tar
/// entry, then a gzip member holding the `DESCRIPTION` and `APKINDEX` tar. The signature covers
/// the compressed bytes of the second member, and the signature tar has no end-of-archive
/// blocks because apk reads both members as one continuous tar stream.
pub(crate) fn signed_index(description: &str, records: &[IndexRecord], signer: &IndexSigner) -> Result<Vec<u8>> {
    if description.len() > MAX_DESCRIPTION {
        return Err(Error::operation(format!("APKINDEX description exceeds {MAX_DESCRIPTION} bytes")));
    }
    let mut text = String::new();
    for record in records {
        text.push_str(&record.render());
    }
    let mut index_tar = Vec::new();
    append_entry(&mut index_tar, "DESCRIPTION", description.as_bytes())?;
    append_entry(&mut index_tar, "APKINDEX", text.as_bytes())?;
    index_tar.extend_from_slice(&[0u8; 2 * BLOCK]);
    let index = gzip(&index_tar)?;
    let signature = signer.sign(&index)?;
    let mut signature_tar = Vec::new();
    append_entry(
        &mut signature_tar,
        &format!(".SIGN.RSA256.{}", signer.public_key().name()),
        &signature,
    )?;
    let mut out = gzip(&signature_tar)?;
    out.extend_from_slice(&index);
    Ok(out)
}

fn append_entry(out: &mut Vec<u8>, name: &str, data: &[u8]) -> Result<()> {
    let mut header = tar::Header::new_ustar();
    header
        .set_path(name)
        .map_err(|error| Error::operation(format!("invalid APKINDEX member {name}: {error}")))?;
    header.set_size(data.len() as u64);
    header.set_mode(0o644);
    header.set_uid(0);
    header.set_gid(0);
    header.set_mtime(0);
    header.set_entry_type(tar::EntryType::file());
    header.set_cksum();
    out.extend_from_slice(header.as_bytes());
    out.extend_from_slice(data);
    out.resize(out.len().next_multiple_of(BLOCK), 0);
    Ok(())
}

fn gzip(bytes: &[u8]) -> Result<Vec<u8>> {
    let mut encoder = flate2::GzBuilder::new()
        .mtime(0)
        .operating_system(3)
        .write(Vec::new(), flate2::Compression::best());
    encoder.write_all(bytes)?;
    Ok(encoder.finish()?)
}
