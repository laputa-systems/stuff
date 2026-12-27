use crate::error::{Error, Result};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write};
use std::path::{Path, PathBuf};

pub fn sync_dir(dir: &Path) -> Result<()> {
    let f = File::open(dir)?;
    f.sync_all()?;
    Ok(())
}

pub fn write_file_durable(path: &Path, bytes: &[u8]) -> Result<()> {
    let parent = path.parent().ok_or_else(|| {
        Error::Operation(format!("path has no parent: {}", path.display()))
    })?;
    let tmp = tmp_sibling(path)?;
    (|| {
        fs::create_dir_all(parent)?;
        create_durable(&tmp, |file| file.write_all(bytes))?;
        fs::rename(&tmp, path).inspect_err(|_| {
            let _ = fs::remove_file(&tmp);
        })
    })()
    .map_err(|error| could_not_write(path, &error))?;
    sync_dir(parent)?;
    Ok(())
}

/// Creates a file that is durable once this returns. One that can't be completed, as on a full disk, goes.
pub fn create_durable(path: &Path, fill: impl FnOnce(&mut File) -> io::Result<()>) -> io::Result<()> {
    let mut file = OpenOptions::new().create_new(true).write(true).open(path)?;
    fill(&mut file).and_then(|()| file.sync_all()).inspect_err(|_| {
        let _ = fs::remove_file(path);
    })
}

pub(crate) fn could_not_write(path: &Path, error: &io::Error) -> Error {
    Error::Operation(format!("could not write {}: {error}", path.display()))
}

pub fn tmp_sibling(path: &Path) -> Result<PathBuf> {
    let parent = path.parent().ok_or_else(|| {
        Error::Operation(format!("path has no parent: {}", path.display()))
    })?;
    let fname = path
        .file_name()
        .and_then(|s| s.to_str())
        .ok_or_else(|| Error::Operation(format!("bad file name: {}", path.display())))?;
    let unique = format!(
        ".tmp.{}.{}.{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0),
        fname
    );
    Ok(parent.join(unique))
}

/// Makes every file and directory under `dir` durable, each directory after its contents.
pub fn sync_tree(dir: &Path) -> Result<()> {
    visit_tree(dir, &mut |path| Ok(File::open(path)?.sync_all()?))
}

fn visit_tree(dir: &Path, sync: &mut dyn FnMut(&Path) -> Result<()>) -> Result<()> {
    for entry in fs::read_dir(dir)? {
        let entry = entry?;
        let kind = entry.file_type()?;
        if kind.is_dir() {
            visit_tree(&entry.path(), sync)?;
        } else if kind.is_file() {
            sync(&entry.path())?;
        }
    }
    sync(dir)
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn durable_write_creates_nested_parents_and_the_tree_syncs() {
        let dir = tempdir().unwrap();
        let p = dir.path().join("a/b/file.txt");
        write_file_durable(&p, b"hello").unwrap();
        assert_eq!(fs::read(&p).unwrap(), b"hello");
        sync_tree(dir.path()).unwrap();
    }

    #[test]
    fn a_write_that_fails_names_the_file_and_leaves_nothing() {
        let dir = tempdir().unwrap();
        let path = dir.path().join("taken");
        fs::create_dir_all(path.join("by a directory")).unwrap();
        let error = write_file_durable(&path, b"hello").unwrap_err().to_string();
        assert!(error.contains(&format!("could not write {}: ", path.display())), "{error}");
        let full = |file: &mut File| file.write_all(b"half").and_then(|()| Err(io::ErrorKind::StorageFull.into()));
        assert!(create_durable(&dir.path().join("half"), full).is_err());
        let left: Vec<_> = fs::read_dir(dir.path()).unwrap().map(|entry| entry.unwrap().file_name()).collect();
        assert_eq!(left, ["taken"]);
    }

    #[test]
    fn a_tree_syncs_every_file_and_each_directory_after_its_contents() {
        let dir = tempdir().unwrap();
        let root = dir.path();
        fs::create_dir_all(root.join("a/empty")).unwrap();
        fs::create_dir_all(root.join("a/b")).unwrap();
        for file in ["top", "a/one", "a/b/two", "a/b/three"] {
            fs::write(root.join(file), b"x").unwrap();
        }
        std::os::unix::fs::symlink("missing", root.join("link")).unwrap();
        let mut synced = Vec::new();

        visit_tree(root, &mut |path| {
            synced.push(path.strip_prefix(root).unwrap().to_path_buf());
            Ok(())
        })
        .unwrap();

        let position = |name: &str| synced.iter().position(|path| path == Path::new(name)).unwrap_or_else(|| panic!("{name}: {synced:?}"));
        assert_eq!(synced.len(), 8, "{synced:?}");
        for name in ["top", "a/one", "a/b/two", "a/b/three", "a/b", "a/empty", "a"] {
            let parent = Path::new(name).parent().unwrap().to_str().unwrap();
            assert!(position(name) < position(parent), "{name}: {synced:?}");
        }
    }
}
