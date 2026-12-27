//! Builds a state from the images of a generation that are still whole, for a registry that lost its store.

use std::fs;
use std::path::{Path, PathBuf};

use rustc_hash::{FxHashMap, FxHashSet};
use stuff_oci::{Digest, Image, RepositoryView, parse_image};
use stuff_store::{HashAlg, stream_file_hash};

use crate::error::{Error, Result};
use crate::mirror::ownership::render_ownership;
use crate::mirror::provenance::{Provenance, read_provenance, write_provenance};
use crate::publish::read_views;
use crate::state::State;

/// Where copies of what the generation served may still be. All of them name a file by its digest.
pub struct Held {
    pub manifests: Vec<PathBuf>,
    pub blobs: Vec<PathBuf>,
    /// The blobs that the registry's blob store lists, with their sizes.
    pub stored: FxHashMap<Digest, u64>,
}

/// `repository:tag`, or `repository@digest` for a manifest that no tag and no index names.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Served {
    pub name: String,
    /// Whether the mirror brought it from another registry.
    pub mirrored: bool,
}

pub struct Rebuilt {
    pub state: State,
    pub restored: Vec<Served>,
    pub missing: Vec<Served>,
}

/// Fills an empty state at `root` with the images of `generation_dir` that are whole: the manifest, its
/// config and layers, and for an index each of its manifests. A signature or another manifest that names a
/// subject comes back only with that subject.
pub fn rebuild(root: PathBuf, generation_dir: &Path, held: &Held) -> Result<Rebuilt> {
    let mut blobs = Blobs { held, found: FxHashMap::default() };
    let provenance = read_provenance(generation_dir)?;
    let mirrored = provenance.as_ref().map(mirrored_names).unwrap_or_default();
    let (mut restored, mut missing) = (Vec::new(), Vec::new());
    let mut kept = Vec::new();
    for (_, mut view) in read_views(&generation_dir.join("repositories"))? {
        let manifests = read_manifests(&view, &held.manifests);
        let whole = whole_manifests(&view, &manifests, &mut blobs);
        let mut comes_back = Vec::new();
        for name in served_names(&view, &manifests) {
            let served = Served { mirrored: mirrored.contains(&name.text), name: name.text };
            if whole.contains(&name.digest) {
                comes_back.push(name.digest);
                restored.push(served);
            } else {
                missing.push(served);
            }
        }
        // What is left of an index that lacks one of its images stays away with it.
        let comes_back = with_children(comes_back, &manifests);
        view.manifests.retain(|digest, _| comes_back.contains(digest));
        view.tags.retain(|_, descriptor| comes_back.contains(&descriptor.digest));
        if !view.manifests.is_empty() {
            kept.push((view, manifests));
        }
    }

    let mut listed = FxHashSet::default();
    for (view, manifests) in &kept {
        for digest in view.manifests.keys() {
            listed.extend(own_blobs(&manifests[digest].1).into_iter().map(|(digest, _)| digest));
        }
    }
    let remote = listed.iter().filter_map(|digest| Some((digest.clone(), *held.stored.get(digest)?))).collect();
    let state = State::new(root).with_remote_blobs(remote);
    state.init()?;
    for digest in &listed {
        if let Some(Some(source)) = blobs.found.get(digest) {
            let target = state.blob_path(digest);
            if fs::hard_link(source, &target).is_err() {
                state.store_blob(source, digest)?;
            }
        }
    }
    state.write_blobs(&listed)?;
    for (view, manifests) in &kept {
        for digest in view.manifests.keys() {
            state.store_manifest(digest, &manifests[digest].0)?;
        }
        state.write_repository(view)?;
        state.rebuild_referrers(view)?;
    }
    if let Some(mut provenance) = provenance {
        narrow(&mut provenance, &kept.iter().map(|(view, _)| (view.name.as_str(), view)).collect());
        write_provenance(state.root(), &provenance)?;
        let ownership = render_ownership(&provenance.ownership_map()?);
        stuff_store::write_file_durable(&state.mirror_json_path(), ownership.as_bytes())?;
    }
    Ok(Rebuilt { state, restored, missing })
}

type Manifests = FxHashMap<Digest, (Vec<u8>, Image)>;

/// The manifests of which a copy with the right digest is left.
fn read_manifests(view: &RepositoryView, held: &[PathBuf]) -> Manifests {
    let mut found = Manifests::default();
    for digest in view.manifests.keys() {
        let bytes = held
            .iter()
            .filter_map(|directory| fs::read(directory.join(digest.hex())).ok())
            .find(|bytes| Digest::from_bytes(bytes) == *digest);
        if let Some(bytes) = bytes
            && let Ok(image) = parse_image(&bytes)
        {
            found.insert(digest.clone(), (bytes, image));
        }
    }
    found
}

fn whole_manifests(view: &RepositoryView, manifests: &Manifests, blobs: &mut Blobs) -> FxHashSet<Digest> {
    let mut whole: FxHashSet<Digest> = manifests
        .iter()
        .filter(|(_, (_, image))| own_blobs(image).iter().all(|(digest, size)| blobs.has(digest, *size)))
        .map(|(digest, _)| digest.clone())
        .collect();
    loop {
        let broken: Vec<Digest> = whole
            .iter()
            .filter(|digest| {
                let image = &manifests[*digest].1;
                children(image).iter().any(|child| !whole.contains(child))
                    || image.subject().is_some_and(|subject| {
                        view.is_manifest(&subject.digest) && !whole.contains(&subject.digest)
                    })
            })
            .cloned()
            .collect();
        if broken.is_empty() {
            return whole;
        }
        for digest in broken {
            whole.remove(&digest);
        }
    }
}

/// The config and layers that the registry stores itself.
fn own_blobs(image: &Image) -> Vec<(Digest, u64)> {
    match image {
        Image::Manifest(manifest) => std::iter::once(&manifest.config)
            .chain(&manifest.layers)
            .filter(|blob| blob.urls.is_empty())
            .map(|blob| (blob.digest.clone(), blob.size))
            .collect(),
        Image::Index(_) => Vec::new(),
    }
}

fn children(image: &Image) -> Vec<Digest> {
    match image {
        Image::Index(index) => index.manifests.iter().map(|child| child.digest.clone()).collect(),
        Image::Manifest(_) => Vec::new(),
    }
}

fn with_children(mut digests: Vec<Digest>, manifests: &Manifests) -> FxHashSet<Digest> {
    let mut all = FxHashSet::default();
    while let Some(digest) = digests.pop() {
        if all.insert(digest.clone()) {
            digests.extend(children(&manifests[&digest].1));
        }
    }
    all
}

struct Blobs<'a> {
    held: &'a Held,
    /// The whole local copy of each blob, if there is one.
    found: FxHashMap<Digest, Option<PathBuf>>,
}

impl Blobs<'_> {
    fn has(&mut self, digest: &Digest, size: u64) -> bool {
        let local = self.found.entry(digest.clone()).or_insert_with(|| {
            self.held.blobs.iter().map(|directory| directory.join(digest.hex())).find(|path| {
                fs::symlink_metadata(path).is_ok_and(|meta| meta.is_file() && meta.len() == size)
                    && stream_file_hash(path, HashAlg::Sha256).is_ok_and(|actual| actual == digest.hex())
            })
        });
        local.is_some() || self.held.stored.get(digest) == Some(&size)
    }
}

struct Name {
    text: String,
    digest: Digest,
}

fn served_names(view: &RepositoryView, manifests: &Manifests) -> Vec<Name> {
    let repository = view.name.as_str();
    let mut named: FxHashSet<Digest> = view.tags.values().map(|descriptor| descriptor.digest.clone()).collect();
    named.extend(manifests.values().flat_map(|(_, image)| children(image)));
    let tags = view.tags.iter().map(|(tag, descriptor)| Name {
        text: format!("{repository}:{}", tag.as_str()),
        digest: descriptor.digest.clone(),
    });
    let untagged = view.manifests.keys().filter(|digest| !named.contains(*digest)).map(|digest| Name {
        text: format!("{repository}@{digest}"),
        digest: digest.clone(),
    });
    tags.chain(untagged).collect()
}

fn mirrored_names(provenance: &Provenance) -> FxHashSet<String> {
    let tags = provenance.ownership.iter().map(|record| format!("{}:{}", record.destination, record.alias));
    let digests = provenance.entries.iter().flat_map(|entry| {
        let referrers = entry.referrers.iter().map(|referrer| &referrer.digest);
        std::iter::once(&entry.root).chain(referrers).map(|digest| format!("{}@{digest}", entry.destination))
    });
    tags.chain(digests).collect()
}

/// Drops what the record of the mirror says about images that don't come back.
fn narrow(provenance: &mut Provenance, kept: &FxHashMap<&str, &RepositoryView>) {
    let holds = |destination: &str, digest: &str| {
        let digest = Digest::parse(digest);
        digest.is_ok_and(|digest| kept.get(destination).is_some_and(|view| view.is_manifest(&digest)))
    };
    provenance.entries.retain(|entry| holds(&entry.destination, &entry.root));
    for entry in &mut provenance.entries {
        let destination = &entry.destination;
        entry.referrers.retain(|referrer| holds(destination, &referrer.digest));
    }
    provenance.ownership.retain(|record| {
        kept.get(record.destination.as_str())
            .is_some_and(|view| view.tags.keys().any(|tag| tag.as_str() == record.alias))
    });
}

/// The tags of a state as `repository:tag`, or none where there is no state.
pub fn state_tags(state: &State) -> Result<Vec<String>> {
    match fs::exists(state.repositories_dir()) {
        Ok(false) => return Ok(Vec::new()),
        Ok(true) => {}
        Err(error) => return Err(Error::Operation(format!("could not read {}: {error}", state.root().display()))),
    }
    let views = read_views(&state.repositories_dir())?;
    Ok(views
        .iter()
        .flat_map(|(name, view)| view.tags.keys().map(move |tag| format!("{}:{}", name.as_str(), tag.as_str())))
        .collect())
}
