use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use graviola::signing::rsa::{KeySize, SigningKey};

use crate::acquire::sha256_hex;
use crate::error::{Error, Result};

const PUBLIC_LABEL: &str = "PUBLIC KEY";
const PRIVATE_LABEL: &str = "PRIVATE KEY";
const NAME_PREFIX: &str = "stuff-";
const NAME_SUFFIX: &str = ".rsa.pub";
const DER_BUFFER: usize = 8192;

/// The public half of the index signing key, as apk reads it from `/etc/apk/keys`.
///
/// Its file name is derived from the key itself, so a renamed or replaced key file never
/// matches the signature name the index carries.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PublicKey {
    name: String,
    pem: String,
}

impl PublicKey {
    pub fn parse(pem: &str) -> Result<Self> {
        let der = pem_decode(pem, PUBLIC_LABEL)
            .ok_or_else(|| Error::manifest("Alpine public key must be a PEM SubjectPublicKeyInfo"))?;
        let canonical = pem_encode(PUBLIC_LABEL, &der);
        if canonical != pem {
            return Err(Error::manifest(
                "Alpine public key must be the canonical PEM encoding (64-column base64, one trailing newline)",
            ));
        }
        Ok(PublicKey { name: key_name(&der), pem: canonical })
    }

    /// The file name apk looks up when it verifies a `.SIGN.RSA256.<name>` signature.
    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn pem(&self) -> &str {
        &self.pem
    }
}

/// The private index signing key, checked against the public key consumers install.
pub struct IndexSigner {
    key: SigningKey,
    public: PublicKey,
}

impl std::fmt::Debug for IndexSigner {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.debug_struct("IndexSigner").field("public", &self.public.name).finish_non_exhaustive()
    }
}

impl IndexSigner {
    pub fn new(private_pem: &str, public: PublicKey) -> Result<Self> {
        let der = pem_decode(private_pem, PRIVATE_LABEL)
            .ok_or_else(|| Error::manifest("Alpine signing key must be a PEM PKCS#8 RSA private key"))?;
        let key = SigningKey::from_pkcs8_der(&der)
            .map_err(|error| Error::manifest(format!("Alpine signing key is not a usable RSA key: {error:?}")))?;
        let derived = PublicKey::parse(&public_pem(&key)?)?;
        if derived != public {
            return Err(Error::manifest(format!(
                "Alpine signing key does not match the public key {}; its public half is {}",
                public.name(),
                derived.name()
            )));
        }
        Ok(IndexSigner { key, public })
    }

    pub fn public_key(&self) -> &PublicKey {
        &self.public
    }

    /// RSASSA-PKCS1-v1_5 with SHA-256, the `.SIGN.RSA256.` scheme apk verifies.
    pub(crate) fn sign(&self, message: &[u8]) -> Result<Vec<u8>> {
        let mut signature = vec![0u8; self.key.modulus_len_bytes()];
        let written = self
            .key
            .sign_pkcs1_sha256(&mut signature, message)
            .map_err(|error| Error::operation(format!("cannot sign the Alpine index: {error:?}")))?
            .len();
        signature.truncate(written);
        Ok(signature)
    }
}

/// A freshly generated signing key: the PKCS#8 private PEM and its public key.
pub struct GeneratedKey {
    pub private_pem: String,
    pub public: PublicKey,
}

impl std::fmt::Debug for GeneratedKey {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.debug_struct("GeneratedKey").field("public", &self.public.name).finish_non_exhaustive()
    }
}

pub fn generate_signing_key() -> Result<GeneratedKey> {
    let key = SigningKey::generate(KeySize::Rsa4096)
        .map_err(|error| Error::operation(format!("cannot generate an RSA key: {error:?}")))?;
    let mut buffer = vec![0u8; DER_BUFFER];
    let der = key
        .to_pkcs8_der(&mut buffer)
        .map_err(|error| Error::operation(format!("cannot encode the RSA key: {error:?}")))?;
    let private_pem = pem_encode(PRIVATE_LABEL, der);
    buffer.fill(0);
    let public = PublicKey::parse(&public_pem(&key)?)?;
    Ok(GeneratedKey { private_pem, public })
}

fn public_pem(key: &SigningKey) -> Result<String> {
    let mut buffer = vec![0u8; DER_BUFFER];
    let der = key
        .public_key()
        .to_spki_der(&mut buffer)
        .map_err(|error| Error::operation(format!("cannot encode the RSA public key: {error:?}")))?;
    Ok(pem_encode(PUBLIC_LABEL, der))
}

fn key_name(spki_der: &[u8]) -> String {
    format!("{NAME_PREFIX}{}{NAME_SUFFIX}", &sha256_hex(spki_der)[..8])
}

fn pem_encode(label: &str, der: &[u8]) -> String {
    let body = STANDARD.encode(der);
    let mut out = format!("-----BEGIN {label}-----\n");
    for line in body.as_bytes().chunks(64) {
        out.push_str(std::str::from_utf8(line).expect("base64 is ASCII"));
        out.push('\n');
    }
    out.push_str(&format!("-----END {label}-----\n"));
    out
}

fn pem_decode(pem: &str, label: &str) -> Option<Vec<u8>> {
    let body = pem
        .trim()
        .strip_prefix(&format!("-----BEGIN {label}-----"))?
        .strip_suffix(&format!("-----END {label}-----"))?;
    let joined: String = body.split_whitespace().collect();
    STANDARD.decode(joined).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_generated_key_signs_what_its_public_half_verifies() {
        let generated = generate_signing_key().unwrap();
        assert!(generated.public.name().starts_with(NAME_PREFIX));
        assert!(generated.public.name().ends_with(NAME_SUFFIX));
        let signer = IndexSigner::new(&generated.private_pem, generated.public.clone()).unwrap();
        let signature = signer.sign(b"index bytes").unwrap();
        assert_eq!(signature.len(), 512);
        let der = pem_decode(generated.public.pem(), PUBLIC_LABEL).unwrap();
        let verifying = graviola::signing::rsa::VerifyingKey::from_pkcs1_der(spki_rsa_public_key(&der)).unwrap();
        verifying.verify_pkcs1_sha256(&signature, b"index bytes").unwrap();
        assert!(verifying.verify_pkcs1_sha256(&signature, b"other bytes").is_err());
    }

    fn der_element(bytes: &[u8]) -> (&[u8], &[u8]) {
        let (length, header) = match bytes[1] {
            short @ 0..=0x7f => (short as usize, 2),
            long => {
                let width = (long & 0x7f) as usize;
                let length = bytes[2..2 + width].iter().fold(0usize, |total, byte| total << 8 | *byte as usize);
                (length, 2 + width)
            }
        };
        (&bytes[header..header + length], &bytes[header + length..])
    }

    fn spki_rsa_public_key(spki: &[u8]) -> &[u8] {
        let (body, _) = der_element(spki);
        let (_algorithm, rest) = der_element(body);
        let (bit_string, _) = der_element(rest);
        &bit_string[1..]
    }

    #[test]
    fn a_signer_refuses_a_public_key_from_another_key_pair() {
        let first = generate_signing_key().unwrap();
        let second = generate_signing_key().unwrap();
        let error = IndexSigner::new(&first.private_pem, second.public.clone()).err().unwrap();
        assert!(error.to_string().contains("does not match"), "{error}");
    }

    #[test]
    fn public_keys_must_be_canonical_pem() {
        let generated = generate_signing_key().unwrap();
        let pem = generated.public.pem();
        assert_eq!(PublicKey::parse(pem).unwrap(), generated.public);
        assert!(PublicKey::parse(&pem.replace('\n', "\r\n")).is_err());
        assert!(PublicKey::parse(&generated.private_pem).is_err());
    }
}
