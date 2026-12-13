use std::collections::HashMap;
use std::io::Read;
use std::path::Path;
use std::sync::OnceLock;

use mymirror::alpine::{AlpineManifest, GeneratedKey, IndexSigner, generate_signing_key};
use mymirror::manifest::Manifest;
use mymirror::{Acquire, AlpineBuild, Error, assemble, build, sha256_hex};

const BUSYBOX_BINSH: &[u8] = include_bytes!("fixtures/alpine/busybox-binsh-1.37.0-r32.apk");
const PYTHON3_PYC: &[u8] = include_bytes!("fixtures/alpine/python3-pyc-3.14.10-r2.apk");
const UPSTREAM_INDEX: &str = include_str!("fixtures/alpine/APKINDEX-v3.24-main-x86_64.txt");
const CDN: &str = "https://dl-cdn.alpinelinux.org/alpine/v3.24/main";

struct FakeAcquire(HashMap<String, Vec<u8>>);

impl Acquire for FakeAcquire {
    fn fetch(&self, url: &str) -> Result<Vec<u8>, Error> {
        self.0.get(url).cloned().ok_or_else(|| Error::Transport(format!("no fake response for {url}")))
    }
}

fn key() -> &'static GeneratedKey {
    static KEY: OnceLock<GeneratedKey> = OnceLock::new();
    KEY.get_or_init(|| generate_signing_key().unwrap())
}

fn signer() -> IndexSigner {
    IndexSigner::new(&key().private_pem, key().public.clone()).unwrap()
}

fn sources() -> FakeAcquire {
    FakeAcquire(HashMap::from([
        (format!("{CDN}/x86_64/busybox-binsh-1.37.0-r32.apk"), BUSYBOX_BINSH.to_vec()),
        (format!("{CDN}/x86_64/python3-pyc-3.14.10-r2.apk"), PYTHON3_PYC.to_vec()),
        (format!("{CDN}/aarch64/busybox-binsh-1.37.0-r32.apk"), BUSYBOX_BINSH.to_vec()),
    ]))
}

fn alpine_manifest(entries: &[(&str, &str, &[u8])]) -> AlpineManifest {
    let mut text = format!(
        "schema_version = 1\nbranch = \"v3.24\"\nkey = \"keys/{}\"\n",
        key().public.name()
    );
    for (arch, file, bytes) in entries {
        let (name, version) = split_file(file);
        text.push_str(&format!(
            "\n[[package]]\nrepository = \"main\"\narch = \"{arch}\"\nname = \"{name}\"\nversion = \"{version}\"\nurl = \"{CDN}/{arch}/{file}\"\nsha256 = \"{}\"\n",
            sha256_hex(bytes)
        ));
    }
    AlpineManifest::parse(&text).unwrap()
}

fn split_file(file: &str) -> (&str, &str) {
    let stem = file.strip_suffix(".apk").unwrap();
    let release = stem.rfind('-').unwrap();
    let version = stem[..release].rfind('-').unwrap();
    (&stem[..version], &stem[version + 1..])
}

fn artifacts() -> Manifest {
    Manifest::parse(&format!(
        "schema_version = 1\nalpine = \"alpine.toml\"\n\n[[artifact]]\nid = \"tool\"\nversion = \"1\"\nurl = \"https://example.test/tool\"\nsha256 = \"{}\"\nverbatim = true\n",
        sha256_hex(b"tool")
    ))
    .unwrap()
}

fn all_sources() -> FakeAcquire {
    let mut acquire = sources();
    acquire.0.insert("https://example.test/tool".to_string(), b"tool".to_vec());
    acquire
}

fn fixture_manifest() -> AlpineManifest {
    alpine_manifest(&[
        ("x86_64", "python3-pyc-3.14.10-r2.apk", PYTHON3_PYC),
        ("x86_64", "busybox-binsh-1.37.0-r32.apk", BUSYBOX_BINSH),
        ("aarch64", "busybox-binsh-1.37.0-r32.apk", BUSYBOX_BINSH),
    ])
}

fn gzip_members(mut bytes: &[u8]) -> Vec<(Vec<u8>, Vec<u8>)> {
    let mut members = Vec::new();
    while !bytes.is_empty() {
        let mut decoder = flate2::bufread::GzDecoder::new(bytes);
        let mut out = Vec::new();
        decoder.read_to_end(&mut out).unwrap();
        let rest = decoder.into_inner();
        members.push((bytes[..bytes.len() - rest.len()].to_vec(), out));
        bytes = rest;
    }
    members
}

fn tar_members(tar: &[u8]) -> Vec<(String, Vec<u8>)> {
    let mut archive = tar::Archive::new(tar);
    archive
        .entries()
        .unwrap()
        .map(|entry| {
            let mut entry = entry.unwrap();
            let name = entry.path().unwrap().to_string_lossy().into_owned();
            let mut data = Vec::new();
            entry.read_to_end(&mut data).unwrap();
            (name, data)
        })
        .collect()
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

fn verifying_key() -> graviola::signing::rsa::VerifyingKey {
    use base64::Engine as _;
    let body: String = key().public.pem().lines().filter(|line| !line.starts_with("-----")).collect();
    let spki = base64::engine::general_purpose::STANDARD.decode(body).unwrap();
    let (sequence, _) = der_element(&spki);
    let (_algorithm, rest) = der_element(sequence);
    let (bit_string, _) = der_element(rest);
    graviola::signing::rsa::VerifyingKey::from_pkcs1_der(&bit_string[1..]).unwrap()
}

fn build_into(root: &Path) -> mymirror::BuiltMirror {
    let manifest = fixture_manifest();
    let signer = signer();
    build(
        &artifacts(),
        Some(AlpineBuild { manifest: &manifest, signer: &signer }),
        "https://mirror.example.test",
        &all_sources(),
        None,
        &root.join("staging"),
    )
    .unwrap()
}

#[test]
fn each_index_is_signed_by_the_stuff_key_over_its_compressed_records() {
    let root = tempfile::tempdir().unwrap();
    let built = build_into(root.path());
    assemble(&root.path().join("site"), &built).unwrap();
    let generation = root.path().join("site/generations").join(&built.generation);
    let index = std::fs::read(generation.join("alpine/v3.24/main/x86_64/APKINDEX.tar.gz")).unwrap();
    let members = gzip_members(&index);
    assert_eq!(members.len(), 2, "a signature member then the index member");
    assert!(
        members[0].1.len() % 512 == 0 && !members[0].1.ends_with(&[0u8; 1024]),
        "the signature tar must not end the archive"
    );
    let signature = tar_members(&members[0].1);
    assert_eq!(signature.len(), 1);
    assert_eq!(signature[0].0, format!(".SIGN.RSA256.{}", key().public.name()));
    verifying_key().verify_pkcs1_sha256(&signature[0].1, &members[1].0).unwrap();
    let index_files = tar_members(&members[1].1);
    assert_eq!(index_files[0], ("DESCRIPTION".to_string(), b"stuff v3.24 main".to_vec()));
    assert_eq!(index_files[1].0, "APKINDEX");
    assert_eq!(String::from_utf8(index_files[1].1.clone()).unwrap(), UPSTREAM_INDEX);
}

#[test]
fn the_generation_serves_every_index_the_packages_and_the_public_key() {
    let root = tempfile::tempdir().unwrap();
    let built = build_into(root.path());
    assemble(&root.path().join("site"), &built).unwrap();
    let generation = root.path().join("site/generations").join(&built.generation);
    for repository in ["main", "community"] {
        for arch in ["x86_64", "aarch64"] {
            let index = std::fs::read(generation.join(format!("alpine/v3.24/{repository}/{arch}/APKINDEX.tar.gz"))).unwrap();
            assert_eq!(gzip_members(&index).len(), 2, "{repository}/{arch} has a signed index even when empty");
        }
    }
    let aarch64 = gzip_members(&std::fs::read(generation.join("alpine/v3.24/main/aarch64/APKINDEX.tar.gz")).unwrap());
    let records = String::from_utf8(tar_members(&aarch64[1].1)[1].1.clone()).unwrap();
    assert!(records.contains("P:busybox-binsh\nV:1.37.0-r32\nA:aarch64\n"), "{records}");
    assert_eq!(
        std::fs::read(generation.join("alpine/v3.24/main/x86_64/busybox-binsh-1.37.0-r32.apk")).unwrap(),
        BUSYBOX_BINSH
    );
    assert_eq!(
        std::fs::read_to_string(generation.join(format!("alpine/keys/{}", key().public.name()))).unwrap(),
        key().public.pem()
    );
    let sums = std::fs::read_to_string(generation.join("SHA256SUMS")).unwrap();
    assert!(sums.contains(&format!(
        "{}  alpine/v3.24/main/x86_64/python3-pyc-3.14.10-r2.apk\n",
        sha256_hex(PYTHON3_PYC)
    )));
    let catalog: deser_value::Value = deser_json::from_str(&built.catalog).unwrap();
    let packages = catalog.as_map().unwrap().get("packages").unwrap().as_seq().unwrap();
    let names: Vec<&str> = packages
        .iter()
        .map(|package| package.as_map().unwrap().get("name").unwrap().as_str().unwrap())
        .collect();
    assert!(names.contains(&"alpine/v3.24/main/x86_64/busybox-binsh"), "{names:?}");
    assert!(names.contains(&"alpine/v3.24/main/aarch64/busybox-binsh"), "{names:?}");
    assert!(names.contains(&"tool"), "{names:?}");
}

#[test]
fn the_builder_mirror_catalog_with_alpine_parses_in_stuff_catalog() {
    let root = tempfile::tempdir().unwrap();
    let built = build_into(root.path());
    let catalog = stuff_catalog::parse_catalog_json(&built.catalog).unwrap();
    assert_eq!(catalog.registry, stuff_catalog::Registry::Mirror);
    assert!(catalog.packages.iter().any(|package| package.name == "alpine/v3.24/main/x86_64/busybox-binsh"));
    let unknown_alpine_key = built.catalog.replace("\"branch\": \"v3.24\"", "\"branch\": \"v3.24\", \"unknown\": true");
    assert!(stuff_catalog::parse_catalog_json(&unknown_alpine_key).is_err());
}

#[test]
fn rebuilding_the_same_inputs_reproduces_the_generation_byte_for_byte() {
    let first = tempfile::tempdir().unwrap();
    let second = tempfile::tempdir().unwrap();
    let left = build_into(first.path());
    let right = build_into(second.path());
    assert_eq!(left.generation, right.generation);
    assert_eq!(left.catalog, right.catalog);
    assert_eq!(left.sums, right.sums);
    let manifest = fixture_manifest();
    assert_ne!(
        left.generation,
        mymirror::generation_id(&artifacts(), None, "https://mirror.example.test").unwrap(),
        "the repository is part of the generation identity"
    );
    let fewer = alpine_manifest(&[("x86_64", "busybox-binsh-1.37.0-r32.apk", BUSYBOX_BINSH)]);
    assert_ne!(
        mymirror::generation_id(&artifacts(), Some((&manifest, &key().public)), "https://mirror.example.test").unwrap(),
        mymirror::generation_id(&artifacts(), Some((&fewer, &key().public)), "https://mirror.example.test").unwrap()
    );
}

#[test]
fn a_package_whose_bytes_declare_another_name_is_rejected() {
    let root = tempfile::tempdir().unwrap();
    let mut acquire = sources();
    acquire.0.insert(format!("{CDN}/x86_64/busybox-binsh-1.37.0-r31.apk"), BUSYBOX_BINSH.to_vec());
    let manifest = alpine_manifest(&[("x86_64", "busybox-binsh-1.37.0-r31.apk", BUSYBOX_BINSH)]);
    let signer = signer();
    let error = mymirror::alpine::build_repository(&manifest, &signer, &acquire, None, root.path()).unwrap_err();
    assert!(error.to_string().contains("declares busybox-binsh=1.37.0-r32"), "{error}");
}

#[test]
fn a_key_file_must_carry_its_key_name() {
    let root = tempfile::tempdir().unwrap();
    let text = "schema_version = 1\nbranch = \"v3.24\"\nkey = \"keys/renamed.rsa.pub\"\n";
    let manifest = AlpineManifest::parse(text).unwrap();
    let error = mymirror::alpine::build_repository(&manifest, &signer(), &sources(), None, root.path()).unwrap_err();
    assert!(error.to_string().contains(key().public.name()), "{error}");
}

#[test]
fn the_manifest_rejects_unknown_repositories_and_duplicates() {
    let base = format!("schema_version = 1\nbranch = \"v3.24\"\nkey = \"keys/{}\"\n", key().public.name());
    let package = |repository: &str| {
        format!(
            "\n[[package]]\nrepository = \"{repository}\"\narch = \"x86_64\"\nname = \"make\"\nversion = \"4.4.1-r4\"\nurl = \"{CDN}/x86_64/make-4.4.1-r4.apk\"\nsha256 = \"{}\"\n",
            "0".repeat(64)
        )
    };
    assert!(AlpineManifest::parse(&format!("{base}{}", package("testing"))).is_err());
    let error = AlpineManifest::parse(&format!("{base}{}{}", package("main"), package("community"))).unwrap_err();
    assert!(error.to_string().contains("listed twice"), "{error}");
    assert!(AlpineManifest::parse(&base.replace("v3.24", "edge")).is_err());
    assert!(AlpineManifest::parse(&base.replace("keys/", "../")).is_err());
}
