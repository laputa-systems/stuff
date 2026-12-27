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
/// config and layers, and for an index each of its images. An index that is lost leaves its other images,
/// which clients can still pull by digest. A signature, or another manifest that names a subject, comes back
/// only with that subject.
pub fn rebuild(root: PathBuf, generation_dir: &Path, held: &Held) -> Result<Rebuilt> {
    let mut blobs = Blobs { held, found: FxHashMap::default() };
    let provenance = read_provenance(generation_dir)?;
    // The mirror's record names its tags, but not each image of an index. Its repositories hold little else.
    let records = provenance.as_ref().map(|provenance| provenance.ownership.as_slice()).unwrap_or_default();
    let is_mirrored = |view: &RepositoryView, name: &Name| {
        let mut records = records.iter().filter(|record| record.destination == view.name.as_str());
        match name.text.rsplit_once(':').filter(|_| !name.text.contains('@')) {
            Some((_, tag)) => records.any(|record| record.alias == tag),
            None => records.next().is_some(),
        }
    };
    let (mut restored, mut missing) = (Vec::new(), Vec::new());
    let mut kept = Vec::new();
    for (_, mut view) in read_views(&generation_dir.join("repositories"))? {
        let manifests = read_manifests(&view, &held.manifests);
        let whole = whole_manifests(&view, &manifests, &mut blobs);
        for name in served_names(&view, &manifests, &whole) {
            let served = Served { mirrored: is_mirrored(&view, &name), name: name.text };
            if whole.contains(&name.digest) { &mut restored } else { &mut missing }.push(served);
        }
        view.manifests.retain(|digest, _| whole.contains(digest));
        view.tags.retain(|_, descriptor| whole.contains(&descriptor.digest));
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

/// The tags, and the manifests that no tag and no index speaks for. An index that comes back speaks for its
/// images. One that is lost does so only for the images that are lost with it.
fn served_names(view: &RepositoryView, manifests: &Manifests, whole: &FxHashSet<Digest>) -> Vec<Name> {
    let repository = view.name.as_str();
    let tagged: FxHashSet<&Digest> = view.tags.values().map(|descriptor| &descriptor.digest).collect();
    let children_of = |comes_back: bool| -> FxHashSet<Digest> {
        let indexes = manifests.iter().filter(|(digest, _)| !comes_back || whole.contains(*digest));
        indexes.flat_map(|(_, (_, image))| children(image)).collect()
    };
    let (of_any, of_whole) = (children_of(false), children_of(true));
    let tags = view.tags.iter().map(|(tag, descriptor)| Name {
        text: format!("{repository}:{}", tag.as_str()),
        digest: descriptor.digest.clone(),
    });
    let untagged = view
        .manifests
        .keys()
        .filter(|digest| {
            let named = if whole.contains(*digest) { &of_whole } else { &of_any };
            !tagged.contains(digest) && !named.contains(*digest)
        })
        .map(|digest| Name { text: format!("{repository}@{digest}"), digest: digest.clone() });
    tags.chain(untagged).collect()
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

#[cfg(test)]
mod tests {
    use super::*;
    use stuff_oci::{Descriptor, RepositoryName, Tag};

    struct Fixture {
        state: State,
        view: RepositoryView,
        blobs: FxHashSet<Digest>,
    }

    impl Fixture {
        fn blob(&mut self, text: &str) -> String {
            let digest = Digest::from_bytes(text.as_bytes());
            fs::write(self.state.blob_path(&digest), text).unwrap();
            self.blobs.insert(digest.clone());
            format!("\"digest\":\"{digest}\",\"size\":{}", text.len())
        }

        fn manifest(&mut self, bytes: String) -> Descriptor {
            let digest = Digest::from_bytes(bytes.as_bytes());
            self.state.store_manifest(&digest, bytes.as_bytes()).unwrap();
            let descriptor = parse_image(bytes.as_bytes()).unwrap().descriptor(digest, bytes.len() as u64);
            self.view.insert_manifest(descriptor.clone());
            descriptor
        }

        fn image(&mut self, name: &str, subject: Option<&Descriptor>) -> Descriptor {
            let config = self.blob(&format!("{{\"name\":\"{name}\"}}"));
            let layer = self.blob(&format!("the layer of {name}"));
            let subject = subject.map(|subject| format!(",\"subject\":{}", subject.render_json())).unwrap_or_default();
            self.manifest(format!(
                "{{\"schemaVersion\":2,\"mediaType\":\"application/vnd.oci.image.manifest.v1+json\",\"config\":{{\"mediaType\":\"application/vnd.oci.image.config.v1+json\",{config}}},\"layers\":[{{\"mediaType\":\"application/vnd.oci.image.layer.v1.tar\",{layer}}}]{subject}}}"
            ))
        }

        fn index(&mut self, images: &[&Descriptor]) -> Descriptor {
            let images: Vec<String> = images.iter().map(|image| image.render_json()).collect();
            self.manifest(format!(
                "{{\"schemaVersion\":2,\"mediaType\":\"application/vnd.oci.image.index.v1+json\",\"manifests\":[{}]}}",
                images.join(",")
            ))
        }
    }

    #[test]
    fn a_referrer_follows_its_subject_however_the_subject_comes_back() {
        let work = tempfile::tempdir().unwrap();
        let state = State::new(work.path().join("state"));
        state.init().unwrap();
        let view = RepositoryView::new(RepositoryName::parse("example/app").unwrap());
        let mut fixture = Fixture { state, view, blobs: FxHashSet::default() };
        let gone = fixture.image("gone", None);
        let shared = fixture.image("shared", None);
        let tagged = fixture.image("tagged", None);
        let broken = fixture.index(&[&gone, &shared, &tagged]);
        let whole = fixture.index(&[&shared]);
        let sbom_of_gone = fixture.image("sbom of gone", Some(&gone));
        let signature_of_sbom = fixture.image("signature of the sbom of gone", Some(&sbom_of_gone));
        let sbom_of_index = fixture.image("sbom of the broken index", Some(&broken));
        let sbom_of_shared = fixture.image("sbom of shared", Some(&shared));
        let signature_of_shared = fixture.image("signature of the sbom of shared", Some(&sbom_of_shared));
        for (tag, image) in [("broken", &broken), ("whole", &whole), ("tagged", &tagged)] {
            fixture.view.tag(Tag::parse(tag).unwrap(), image.clone());
        }
        let Fixture { state, view, blobs } = fixture;
        state.write_blobs(&blobs).unwrap();
        state.write_repository(&view).unwrap();
        state.rebuild_referrers(&view).unwrap();
        let site = work.path().join("site");
        let generation = crate::publish::publish(&state, &site, crate::publish::DEFAULT_PUBLIC_URL).unwrap().generation;

        let hold = || Held {
            manifests: vec![site.join("oci/manifests/sha256")],
            blobs: vec![site.join("blobs/sha256")],
            stored: FxHashMap::default(),
        };
        let generation_dir = site.join("generations").join(&generation);
        let all = rebuild(work.path().join("all"), &generation_dir, &hold()).unwrap();
        assert!(all.missing.is_empty());
        let again = crate::publish::publish(&all.state, &work.path().join("again"), crate::publish::DEFAULT_PUBLIC_URL).unwrap();
        assert_eq!(again.generation, generation);

        fs::remove_file(site.join("blobs/sha256").join(Digest::from_bytes(b"the layer of gone").hex())).unwrap();
        let rebuilt = rebuild(work.path().join("rebuilt"), &generation_dir, &hold()).unwrap();
        let names = |served: Vec<Served>| {
            let mut names: Vec<String> =
                served.into_iter().map(|served| served.name.strip_prefix("example/app").unwrap().to_string()).collect();
            names.sort();
            names
        };
        let expected = |tags: &[&str], digests: &[&Descriptor]| {
            let mut names: Vec<String> = tags.iter().map(|tag| format!(":{tag}")).collect();
            names.extend(digests.iter().map(|image| format!("@{}", image.digest)));
            names.sort();
            names
        };
        assert_eq!(names(rebuilt.restored), expected(&["whole", "tagged"], &[&sbom_of_shared, &signature_of_shared]));
        assert_eq!(names(rebuilt.missing), expected(&["broken"], &[&sbom_of_gone, &signature_of_sbom, &sbom_of_index]));
        crate::verify::verify_state(&rebuilt.state).unwrap();
        let held = rebuilt.state.read_repository(&view.name).unwrap().unwrap().manifests;
        assert_eq!(held.len(), 5);
        assert!(!held.contains_key(&gone.digest));
    }
}
