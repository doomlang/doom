//! Local package manifests and deterministic resolution snapshots.
use std::{
    collections::{BTreeMap, HashMap},
    fs::{self, File},
    io::{Read, Write},
    path::{Path, PathBuf},
};

use semver::{Version, VersionReq};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

const MAX_METADATA: usize = 1024 * 1024;
const MAX_PACKAGES: usize = 128;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    package: Metadata,
    #[serde(default)]
    dependencies: BTreeMap<String, Dependency>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Metadata {
    name: String,
    entry: PathBuf,
    version: Option<Version>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PathDependency {
    path: PathBuf,
    version: Option<VersionReq>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct VersionDependency {
    versions: PathBuf,
    version: VersionReq,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RegistryDependency {
    registry: String,
    version: VersionReq,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum Dependency {
    Path(PathDependency),
    Versions(VersionDependency),
    Registry(RegistryDependency),
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct LockPackage {
    name: String,
    manifest_sha256: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    version: Option<Version>,
    #[serde(skip_serializing_if = "Option::is_none")]
    release_sha256: Option<String>,
    dependencies: BTreeMap<String, usize>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Lock {
    version: u32,
    package: Vec<LockPackage>,
}

struct Package {
    root: PathBuf,
    entry: PathBuf,
    locked: LockPackage,
    release_files: Option<Vec<PathBuf>>,
}

#[derive(Default)]
pub(crate) struct Graph {
    packages: Vec<Package>,
    seen: HashMap<PathBuf, Option<usize>>,
}

impl Graph {
    pub(crate) fn resolve(directory: &Path) -> Result<Self, String> {
        Self::resolve_with(directory, None)
    }

    pub(crate) fn resolve_locked(directory: &Path) -> Result<Self, String> {
        let path = directory.join("doom.lock");
        let text = read(&path).map_err(|error| format!("{error}; run 'doom pkg lock'"))?;
        let lock: Lock = toml::from_str(&text)
            .map_err(|error| at(&path, format!("{error}; run 'doom pkg lock'")))?;
        if lock.version != 1 || lock.package.is_empty() || lock.package.len() > MAX_PACKAGES {
            return Err(stale(&path));
        }
        let graph = Self::resolve_with(directory, Some(&lock))?;
        if text != graph.lock_text()? {
            return Err(stale(&path));
        }
        Ok(graph)
    }

    fn resolve_with(directory: &Path, lock: Option<&Lock>) -> Result<Self, String> {
        let mut graph = Self::default();
        graph.visit(directory, lock, None)?;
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

    fn visit(
        &mut self,
        directory: &Path,
        lock: Option<&Lock>,
        registry_name: Option<&str>,
    ) -> Result<usize, String> {
        let root = directory
            .canonicalize()
            .map_err(|error| at(directory, error))?;
        let path = root.join("doom.toml");
        match self.seen.get(&root) {
            Some(Some(id))
                if self.packages[*id].locked.release_sha256.is_some()
                    == registry_name.is_some() =>
            {
                return Ok(*id);
            }
            Some(Some(_)) => {
                return Err(at(
                    &path,
                    "package appears as both local and registry dependency",
                ));
            }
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
        let release = if let Some(name) = registry_name {
            if manifest.package.name != name
                || manifest.package.version.is_none()
                || manifest
                    .dependencies
                    .values()
                    .any(|dep| !matches!(dep, Dependency::Registry(_)))
            {
                return Err(at(
                    &path,
                    "registry release must declare its name, version and registry-only dependencies",
                ));
            }
            Some(crate::registry::Release::read(&root)?)
        } else {
            None
        };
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
        let release_sha256 = release.as_ref().map(crate::registry::Release::digest);
        let index = self.packages.len();
        let digest = format!("{:x}", Sha256::digest(text.as_bytes()));
        if let Some(lock) = lock
            && lock.package.get(index).is_none_or(|record| {
                record.manifest_sha256 != digest || record.release_sha256 != release_sha256
            })
        {
            return Err(stale(
                &self
                    .packages
                    .first()
                    .map_or(&root, |package| &package.root)
                    .join("doom.lock"),
            ));
        }
        self.packages.push(Package {
            root: root.clone(),
            entry,
            release_files: release
                .map(|release| release.files.into_iter().map(|(path, _)| path).collect()),
            locked: LockPackage {
                name: manifest.package.name,
                manifest_sha256: digest,
                version: manifest.package.version,
                release_sha256,
                dependencies: BTreeMap::new(),
            },
        });

        let mut dependencies = BTreeMap::new();
        for (alias, dependency) in manifest.dependencies {
            if !valid_name(&alias) {
                return Err(at(&path, format!("invalid dependency alias '{alias}'")));
            }
            let (mut location, requirement, indexed, registry_name) = match &dependency {
                Dependency::Path(dep) => (
                    local_path(&path, &root, &dep.path)?,
                    dep.version.as_ref(),
                    false,
                    None,
                ),
                Dependency::Versions(dep) => (
                    local_path(&path, &root, &dep.versions)?,
                    Some(&dep.version),
                    true,
                    None,
                ),
                Dependency::Registry(dep) => {
                    if !valid_name(&dep.registry) {
                        return Err(at(&path, "invalid registry package name"));
                    }
                    (
                        crate::registry::configured()?.join(&dep.registry),
                        Some(&dep.version),
                        true,
                        Some(dep.registry.as_str()),
                    )
                }
            };
            let selected = if indexed {
                let requirement = requirement.expect("indexed dependency requires a version");
                let version = if let Some(lock) = lock {
                    lock.package[index]
                        .dependencies
                        .get(&alias)
                        .and_then(|&target| lock.package.get(target))
                        .and_then(|record| record.version.as_ref())
                        .filter(|version| requirement.matches(version))
                        .cloned()
                        .ok_or_else(|| stale(&self.packages[0].root.join("doom.lock")))?
                } else {
                    select_version(&location, requirement)?
                };
                location.push(version.to_string());
                if registry_name.is_some() {
                    // Registry version and name directories are real directories.
                    for directory in [&location, location.parent().unwrap()] {
                        if !fs::symlink_metadata(directory).is_ok_and(|metadata| metadata.is_dir())
                        {
                            return Err(at(directory, "expected a registry directory"));
                        }
                    }
                }
                Some(version)
            } else {
                None
            };
            let target = self.visit(&location, lock, registry_name)?;
            let actual = self.packages[target].locked.version.as_ref();
            if let Some(selected) = selected.as_ref()
                && actual != Some(selected)
            {
                return Err(at(
                    &location.join("doom.toml"),
                    format!("package version must match directory version {selected}"),
                ));
            }
            if let Some(requirement) = requirement
                && actual.is_none_or(|version| !requirement.matches(version))
            {
                return Err(at(
                    &path,
                    format!(
                        "dependency '{alias}' has version {}, expected {requirement}",
                        actual.map_or_else(|| "unspecified".into(), Version::to_string)
                    ),
                ));
            }
            dependencies.insert(alias, target);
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

    pub(crate) fn permits_source(&self, source: &Path) -> bool {
        self.owner(source).is_some_and(|owner| {
            let package = &self.packages[owner];
            package.release_files.as_ref().is_none_or(|files| {
                let relative = source
                    .strip_prefix(&package.root)
                    .expect("source in package");
                files
                    .binary_search_by(|path| path.as_path().cmp(relative))
                    .is_ok()
            })
        })
    }

    pub(crate) fn dependency(&self, importer: &Path, alias: &str) -> Option<&Path> {
        let owner = self.owner(importer)?;
        let target = *self.packages[owner].locked.dependencies.get(alias)?;
        Some(&self.packages[target].entry)
    }

    pub(crate) fn plan(&self) -> Result<Vec<u8>, String> {
        let mut bytes = b"DPM\0".to_vec();
        bytes.extend(1u32.to_le_bytes());
        bytes.extend((self.packages.len() as u32).to_le_bytes());
        let packages = plan_space(&mut bytes, self.packages.len() * 32)?;
        for (index, package) in self.packages.iter().enumerate() {
            let root = plan_path(&mut bytes, &package.root)?;
            let entry = plan_path(&mut bytes, &package.entry)?;
            let dependencies = &package.locked.dependencies;
            let aliases = plan_space(&mut bytes, dependencies.len() * 12)?;
            for (index, (alias, target)) in dependencies.iter().enumerate() {
                let name = plan_bytes(&mut bytes, alias.as_bytes())?;
                plan_words(&mut bytes, aliases + 12 * index, &[name.0, name.1, *target]);
            }
            let mut files = (0, 0);
            if let Some(release) = &package.release_files {
                files = (plan_space(&mut bytes, release.len() * 8)?, release.len());
                for (index, file) in release.iter().enumerate() {
                    let path = plan_path(&mut bytes, &package.root.join(file))?;
                    plan_words(&mut bytes, files.0 + 8 * index, &[path.0, path.1]);
                }
            }
            plan_words(
                &mut bytes,
                packages + 32 * index,
                &[
                    root.0,
                    root.1,
                    entry.0,
                    entry.1,
                    aliases,
                    dependencies.len(),
                    files.0,
                    files.1,
                ],
            );
        }
        Ok(bytes)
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
}

pub(crate) fn release_identity(contents: &[u8]) -> Result<(String, Version), String> {
    let source = std::str::from_utf8(contents).map_err(|error| error.to_string())?;
    let manifest: Manifest = toml::from_str(source).map_err(|error| error.to_string())?;
    if !valid_name(&manifest.package.name) {
        return Err("invalid package name".into());
    }
    if manifest
        .dependencies
        .values()
        .any(|dep| !matches!(dep, Dependency::Registry(_)))
    {
        return Err("published packages require registry-only dependencies".into());
    }
    let version = manifest
        .package
        .version
        .ok_or("published packages require [package].version")?;
    Ok((manifest.package.name, version))
}

fn local_path(manifest: &Path, root: &Path, path: &Path) -> Result<PathBuf, String> {
    if path.as_os_str().is_empty() || path.is_absolute() {
        return Err(at(manifest, "local dependency path must be relative"));
    }
    Ok(root.join(path))
}

fn select_version(directory: &Path, requirement: &VersionReq) -> Result<Version, String> {
    let entries = fs::read_dir(directory).map_err(|error| at(directory, error))?;
    let mut best: Option<Version> = None;
    for (count, entry) in entries.enumerate() {
        if count >= 1024 {
            return Err(at(directory, "version directory exceeds 1024 entries"));
        }
        let entry = entry.map_err(|error| at(directory, error))?;
        let name = entry.file_name();
        let Some(version) = name.to_str().and_then(|name| Version::parse(name).ok()) else {
            continue;
        };
        if requirement.matches(&version)
            && entry.path().is_dir()
            && best.as_ref().is_none_or(|best| version > *best)
        {
            best = Some(version);
        }
    }
    best.ok_or_else(|| {
        at(
            directory,
            format!("no local package version matches {requirement}"),
        )
    })
}

fn stale(path: &Path) -> String {
    at(path, "stale or invalid lockfile; run 'doom pkg lock'")
}

fn plan_space(bytes: &mut Vec<u8>, length: usize) -> Result<usize, String> {
    let start = bytes.len();
    let end = start
        .checked_add(length)
        .filter(|&end| end <= MAX_METADATA)
        .ok_or("package plan exceeds 1 MiB")?;
    bytes.resize(end, 0);
    Ok(start)
}

fn plan_bytes(bytes: &mut Vec<u8>, value: &[u8]) -> Result<(usize, usize), String> {
    let start = plan_space(bytes, value.len())?;
    bytes[start..].copy_from_slice(value);
    Ok((start, value.len()))
}

fn plan_path(bytes: &mut Vec<u8>, path: &Path) -> Result<(usize, usize), String> {
    let text = path
        .to_str()
        .filter(|text| text.starts_with('/') && text.len() <= 4096)
        .ok_or_else(|| {
            at(
                path,
                "plan paths must be absolute POSIX UTF-8 paths up to 4096 bytes",
            )
        })?;
    plan_bytes(bytes, text.as_bytes())
}

fn plan_words(bytes: &mut [u8], start: usize, values: &[usize]) {
    for (index, &value) in values.iter().enumerate() {
        let offset = start + index * 4;
        bytes[offset..offset + 4].copy_from_slice(&(value as u32).to_le_bytes());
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
