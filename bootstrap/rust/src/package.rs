//! Local package manifests and deterministic resolution snapshots.
use std::{
    collections::{BTreeMap, HashMap},
    fs::File,
    io::{Read, Write},
    path::{Path, PathBuf},
};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

const MAX_METADATA: usize = 1024 * 1024;
const MAX_PACKAGES: usize = 128;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    package: Metadata,
    #[serde(default)]
    dependencies: BTreeMap<String, PathDependency>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Metadata {
    name: String,
    entry: PathBuf,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PathDependency {
    path: PathBuf,
}

#[derive(Serialize)]
struct LockPackage {
    name: String,
    manifest_sha256: String,
    dependencies: BTreeMap<String, usize>,
}

struct Package {
    root: PathBuf,
    entry: PathBuf,
    locked: LockPackage,
}

#[derive(Default)]
pub(crate) struct Graph {
    packages: Vec<Package>,
    seen: HashMap<PathBuf, Option<usize>>,
}

impl Graph {
    pub(crate) fn resolve(directory: &Path) -> Result<Self, String> {
        let mut graph = Self::default();
        graph.visit(directory)?;
        for (index, package) in graph.packages.iter().enumerate() {
            if graph.owner(&package.entry) != Some(index) {
                return Err(at(
                    &package.root.join("doom.toml"),
                    "package entry lies inside another package",
                ));
            }
        }
        Ok(graph)
    }

    fn visit(&mut self, directory: &Path) -> Result<usize, String> {
        let root = directory
            .canonicalize()
            .map_err(|error| at(directory, error))?;
        let path = root.join("doom.toml");
        match self.seen.get(&root) {
            Some(Some(id)) => return Ok(*id),
            Some(None) => return Err(at(&path, "cyclic package dependency")),
            None => {}
        }
        if self.packages.len() >= MAX_PACKAGES {
            return Err(at(&path, "package graph exceeds 128 packages"));
        }
        self.seen.insert(root.clone(), None);
        let text = read(&path)?;
        let manifest: Manifest = toml::from_str(&text).map_err(|error| at(&path, error))?;
        if manifest.dependencies.len() > MAX_PACKAGES {
            return Err(at(&path, "manifest exceeds 128 dependency aliases"));
        }
        if !valid_name(&manifest.package.name) {
            return Err(at(&path, "invalid package name"));
        }
        if manifest.package.entry.is_absolute()
            || manifest
                .package
                .entry
                .extension()
                .is_none_or(|ext| ext != "dm")
        {
            return Err(at(&path, "package entry must be a relative .dm file"));
        }
        let entry = root.join(&manifest.package.entry);
        let entry = entry.canonicalize().map_err(|error| at(&entry, error))?;
        if !entry.starts_with(&root)
            || !entry.is_file()
            || entry.extension().is_none_or(|ext| ext != "dm")
        {
            return Err(at(
                &path,
                "package entry must resolve to a .dm file inside the package",
            ));
        }
        let index = self.packages.len();
        self.packages.push(Package {
            root: root.clone(),
            entry,
            locked: LockPackage {
                name: manifest.package.name,
                manifest_sha256: format!("{:x}", Sha256::digest(text.as_bytes())),
                dependencies: BTreeMap::new(),
            },
        });

        let mut dependencies = BTreeMap::new();
        for (alias, dependency) in manifest.dependencies {
            if !valid_name(&alias)
                || dependency.path.as_os_str().is_empty()
                || dependency.path.is_absolute()
            {
                return Err(at(&path, format!("invalid local dependency '{alias}'")));
            }
            dependencies.insert(alias, self.visit(&root.join(dependency.path))?);
        }
        self.packages[index].locked.dependencies = dependencies;
        self.seen.insert(root, Some(index));
        Ok(index)
    }

    pub(crate) fn entry(&self) -> &Path {
        &self.packages[0].entry
    }

    pub(crate) fn owner(&self, source: &Path) -> Option<usize> {
        self.packages
            .iter()
            .enumerate()
            .filter(|(_, package)| source.starts_with(&package.root))
            .max_by_key(|(_, package)| package.root.components().count())
            .map(|(index, _)| index)
    }

    pub(crate) fn dependency(&self, importer: &Path, alias: &str) -> Option<&Path> {
        let owner = self.owner(importer)?;
        let target = *self.packages[owner].locked.dependencies.get(alias)?;
        Some(&self.packages[target].entry)
    }

    fn lock_text(&self) -> Result<String, String> {
        // Borrow the already resolved lock records in traversal order.
        #[derive(Serialize)]
        struct Snapshot<'a> {
            version: u32,
            package: Vec<&'a LockPackage>,
        }
        let text = toml::to_string(&Snapshot {
            version: 1,
            package: self
                .packages
                .iter()
                .map(|package| &package.locked)
                .collect(),
        })
        .map_err(|error| error.to_string())?;
        if text.len() > MAX_METADATA {
            return Err(at(
                &self.packages[0].root.join("doom.lock"),
                "generated lockfile exceeds 1 MiB",
            ));
        }
        Ok(text)
    }

    pub(crate) fn write_lock(&self) -> Result<(), String> {
        let root = &self.packages[0].root;
        let path = root.join("doom.lock");
        let text = self.lock_text()?;
        let mut temp = tempfile::NamedTempFile::new_in(root).map_err(|error| at(&path, error))?;
        temp.write_all(text.as_bytes())
            .map_err(|error| at(&path, error))?;
        temp.persist(&path).map_err(|error| at(&path, error))?;
        Ok(())
    }

    pub(crate) fn require_lock(&self) -> Result<(), String> {
        let path = self.packages[0].root.join("doom.lock");
        let current = read(&path).map_err(|error| format!("{error}; run 'doom pkg lock'"))?;
        if current != self.lock_text()? {
            return Err(at(&path, "stale or invalid lockfile; run 'doom pkg lock'"));
        }
        Ok(())
    }
}

fn valid_name(name: &str) -> bool {
    let mut bytes = name.bytes();
    name.len() <= 64
        && bytes.next().is_some_and(|byte| byte.is_ascii_lowercase())
        && bytes.all(|byte| {
            byte.is_ascii_lowercase() || byte.is_ascii_digit() || matches!(byte, b'-' | b'_')
        })
}

fn read(path: &Path) -> Result<String, String> {
    if !path.is_file() {
        return Err(at(path, "expected a regular metadata file"));
    }
    let mut text = String::new();
    File::open(path)
        .and_then(|file| {
            file.take((MAX_METADATA + 1) as u64)
                .read_to_string(&mut text)
        })
        .map_err(|error| at(path, error))?;
    if text.len() > MAX_METADATA {
        return Err(at(path, "package metadata exceeds 1 MiB"));
    }
    Ok(text)
}

fn at(path: &Path, error: impl std::fmt::Display) -> String {
    format!("{}: error: {error}", path.display())
}
