//! Shared-filesystem registry releases and deterministic source fingerprints.
use std::{
    fs::{self, File},
    io::Read,
    path::{Path, PathBuf},
};

use sha2::{Digest, Sha256};

const MAX_FILE: usize = 1024 * 1024;
const MAX_RELEASE: usize = 16 * MAX_FILE;
const MAX_ENTRIES: usize = 4096;

pub(crate) fn configured() -> Result<PathBuf, String> {
    let path = std::env::var_os("DOOM_REGISTRY")
        .filter(|value| !value.is_empty())
        .ok_or("DOOM_REGISTRY must name a shared filesystem registry")?;
    PathBuf::from(path)
        .canonicalize()
        .map_err(|error| format!("DOOM_REGISTRY: {error}"))
}

pub(crate) struct Release {
    pub(crate) files: Vec<(PathBuf, Vec<u8>)>,
}

impl Release {
    pub(crate) fn read(root: &Path) -> Result<Self, String> {
        let mut files = Vec::new();
        let mut entries = 0;
        let mut bytes = 0;
        let mut pending = vec![PathBuf::new()];
        while let Some(directory) = pending.pop() {
            for entry in fs::read_dir(root.join(&directory)).map_err(|error| at(root, error))? {
                entries += 1;
                if entries > MAX_ENTRIES {
                    return Err(at(root, "release exceeds the directory entry limit"));
                }
                let entry = entry.map_err(|error| at(root, error))?;
                let name = entry.file_name();
                if name.as_encoded_bytes().starts_with(b".") || name == "target" {
                    continue;
                }
                let relative = directory.join(name);
                let path = entry.path();
                let kind = entry.file_type().map_err(|error| at(&path, error))?;
                let source = relative.extension().is_some_and(|ext| ext == "dm");
                if kind.is_dir() {
                    if relative.components().count() > 64 {
                        return Err(at(&path, "release directory nesting exceeds 64"));
                    }
                    pending.push(relative);
                } else if source || relative == Path::new("doom.toml") {
                    if !kind.is_file() || relative.to_str().is_none() {
                        return Err(at(
                            &path,
                            "release inputs must be regular files with UTF-8 paths",
                        ));
                    }
                    let mut contents = Vec::new();
                    File::open(&path)
                        .and_then(|file| {
                            file.take((MAX_FILE + 1) as u64).read_to_end(&mut contents)
                        })
                        .map_err(|error| at(&path, error))?;
                    bytes += contents.len();
                    if contents.len() > MAX_FILE || bytes > MAX_RELEASE {
                        return Err(at(&path, "release exceeds the source byte limit"));
                    }
                    files.push((relative, contents));
                } else if kind.is_symlink() {
                    return Err(at(&path, "symlinks are unsupported in registry releases"));
                }
            }
        }
        files.sort_unstable_by(|(a, _), (b, _)| a.cmp(b));
        Ok(Self { files })
    }

    pub(crate) fn digest(&self) -> String {
        let mut digest = Sha256::new();
        digest.update(b"DOOM registry release v1");
        for (path, contents) in &self.files {
            for part in [path.to_str().unwrap().as_bytes(), contents] {
                digest.update((part.len() as u64).to_le_bytes());
                digest.update(part);
            }
        }
        format!("{:x}", digest.finalize())
    }
}

fn at(path: &Path, error: impl std::fmt::Display) -> String {
    format!("{}: error: {error}", path.display())
}
