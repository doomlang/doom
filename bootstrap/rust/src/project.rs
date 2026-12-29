//! Load and resolve local modules before semantic checking.

use std::{
    collections::HashMap,
    io,
    path::{Path, PathBuf},
};

use crate::{
    semantic::{self, Checked, ImportTarget, LinkedImport},
    source::{Diagnostic, FileId, Sources, Span},
    syntax::Tree,
};

const MAX_MODULES: usize = 256;
const MAX_DEPTH: usize = 64;
const MAX_PROJECT_BYTES: usize = 16 * 1024 * 1024;

#[derive(Debug)]
pub enum ProjectError {
    File(PathBuf, io::Error),
    Diagnostics(Vec<Diagnostic>),
}

impl ProjectError {
    pub fn render(&self, sources: &Sources) -> String {
        match self {
            Self::File(path, error) => format!("{}: error: {error}", path.display()),
            Self::Diagnostics(errors) => errors
                .iter()
                .map(|error| sources.render(error))
                .collect::<Vec<_>>()
                .join("\n"),
        }
    }
}

/// A direct import and its resolved identity in the project snapshot.
#[derive(Debug)]
pub struct Dependency {
    pub importer: PathBuf,
    pub specifier: String,
    pub target: DependencyTarget,
}

#[derive(Debug)]
pub enum DependencyTarget {
    File(PathBuf),
    Bundled,
}

pub fn dependencies(sources: &mut Sources, path: &Path) -> Result<Vec<Dependency>, ProjectError> {
    let mut loader = Loader::new(sources);
    loader.visit(path, None, 0)?;
    Ok(loader.dependencies)
}

pub fn check_path(sources: &mut Sources, path: &Path) -> Result<Checked, ProjectError> {
    check_on(sources, path, crate::lexer::Device::Cpu)
}

pub(crate) fn overlay_path(path: &Path) -> io::Result<PathBuf> {
    path.canonicalize().or_else(|error| {
        let parent = path
            .parent()
            .ok_or_else(|| io::Error::other("expected a file path"))?;
        let name = path
            .file_name()
            .ok_or_else(|| io::Error::other("expected a file name"))?;
        parent
            .canonicalize()
            .map(|directory| directory.join(name))
            .map_err(|_| error)
    })
}

pub(crate) fn check_with_overlays(
    sources: &mut Sources,
    root: &Path,
    overlays: &HashMap<PathBuf, String>,
) -> Result<Checked, ProjectError> {
    let mut loader = Loader::new(sources);
    loader.overlays = Some(overlays);
    let (root, _) = loader.visit(root, None, 0)?;
    check(root, loader.tree, &loader.imports, sources)
}

pub(crate) fn check_on(
    sources: &mut Sources,
    path: &Path,
    device: crate::lexer::Device,
) -> Result<Checked, ProjectError> {
    let mut loader = Loader::new(sources);
    loader.device = device;
    let (root, _) = loader.visit(path, None, 0)?;
    check(root, loader.tree, &loader.imports, sources)
}

pub(crate) fn check_package(
    sources: &mut Sources,
    graph: &crate::package::Graph,
    device: crate::lexer::Device,
) -> Result<Checked, ProjectError> {
    let mut loader = Loader::new(sources);
    loader.packages = Some(graph);
    loader.device = device;
    let (root, _) = loader.visit(graph.entry(), None, 0)?;
    check(root, loader.tree, &loader.imports, sources)
}

pub(crate) struct Snapshot {
    root: FileId,
    tree: Tree,
    imports: Vec<LinkedImport>,
    files: Vec<(PathBuf, FileId)>,
}

pub(crate) fn load(
    sources: &mut Sources,
    path: &Path,
    cache: &Path,
) -> Result<Snapshot, ProjectError> {
    let mut loader = Loader::new(sources);
    loader.token_cache = Some(cache);
    let (root, _) = loader.visit(path, None, 0)?;
    let mut files: Vec<_> = loader
        .files
        .into_iter()
        .map(|(path, id)| (path, id.expect("resolved module")))
        .collect();
    files.extend(
        loader
            .bundled
            .into_iter()
            .map(|(name, id)| (PathBuf::from(name), id.expect("resolved bundled module"))),
    );
    files.sort_unstable_by_key(|(_, id)| id.0);
    Ok(Snapshot {
        root,
        tree: loader.tree,
        imports: loader.imports,
        files,
    })
}

impl Snapshot {
    pub(crate) fn check(self, sources: &Sources) -> Result<Checked, ProjectError> {
        check(self.root, self.tree, &self.imports, sources)
    }

    pub(crate) fn cache_key(&self, sources: &Sources) -> String {
        use sha2::{Digest, Sha256};
        let mut hash = Sha256::new();
        hash.update(b"doom-portable-bytecode-cache-v1");
        hash.update(env!("DOOM_CACHE_COMPILER").as_bytes());
        hash.update(self.root.0.to_le_bytes());
        hash.update((self.files.len() as u64).to_le_bytes());
        for (path, id) in &self.files {
            hash.update(id.0.to_le_bytes());
            for bytes in [
                path.as_os_str().as_encoded_bytes(),
                sources.get(*id).unwrap().text().as_bytes(),
            ] {
                hash.update((bytes.len() as u64).to_le_bytes());
                hash.update(bytes);
            }
        }
        // Identical file sets can resolve to different edges through symlink aliases.
        for import in &self.imports {
            hash.update(import.from.0.to_le_bytes());
            match import.target {
                ImportTarget::Source(id) => {
                    hash.update([0]);
                    hash.update(id.0.to_le_bytes());
                }
                ImportTarget::Filesystem => hash.update([1]),
                ImportTarget::Bytes => hash.update([2]),
                ImportTarget::Io => hash.update([3]),
                ImportTarget::Simd => hash.update([4]),
            }
        }
        format!("{:x}", hash.finalize())
    }
}

fn check(
    root: FileId,
    tree: Tree,
    imports: &[LinkedImport],
    sources: &Sources,
) -> Result<Checked, ProjectError> {
    semantic::analyze(root, |file| sources.get(file).unwrap(), tree, imports)
        .map_err(|error| ProjectError::Diagnostics(vec![error]))
}

struct Loader<'a> {
    sources: &'a mut Sources,
    files: HashMap<PathBuf, Option<FileId>>,
    tree: Tree,
    imports: Vec<LinkedImport>,
    bytes: usize,
    bundled: HashMap<&'static str, Option<FileId>>,
    dependencies: Vec<Dependency>,
    device: crate::lexer::Device,
    packages: Option<&'a crate::package::Graph>,
    overlays: Option<&'a HashMap<PathBuf, String>>,
    token_cache: Option<&'a Path>,
}

impl<'a> Loader<'a> {
    fn new(sources: &'a mut Sources) -> Self {
        Self {
            sources,
            files: HashMap::new(),
            tree: Tree::default(),
            imports: Vec::new(),
            bytes: 0,
            bundled: HashMap::new(),
            dependencies: Vec::new(),
            device: crate::lexer::Device::Cpu,
            packages: None,
            overlays: None,
            token_cache: None,
        }
    }

    fn record_dependency(&mut self, importer: &Path, specifier: String, target: DependencyTarget) {
        self.dependencies.push(Dependency {
            importer: importer.into(),
            specifier,
            target,
        });
    }

    fn visit(
        &mut self,
        path: &Path,
        origin: Option<Span>,
        depth: usize,
    ) -> Result<(FileId, PathBuf), ProjectError> {
        let file_error = |error: io::Error| match origin {
            Some(span) => at(span, format!("cannot import '{}': {error}", path.display())),
            None => ProjectError::File(path.into(), error),
        };

        if path.extension().is_none_or(|ext| ext != "dm") {
            return Err(file_error(io::Error::other("expected a .dm file")));
        }
        let canonical = match self.overlays {
            Some(_) => overlay_path(path),
            None => path.canonicalize(),
        }
        .map_err(file_error)?;
        let overlay = self.overlays.and_then(|overlays| overlays.get(&canonical));
        if self
            .packages
            .is_some_and(|graph| !graph.permits_source(&canonical))
        {
            return Err(file_error(io::Error::other(
                "source is outside the package snapshot",
            )));
        }
        if let Some(state) = self.files.get(&canonical) {
            return state
                .map(|id| (id, canonical))
                .ok_or_else(|| file_error(io::Error::other("cyclic module import")));
        }
        if depth >= MAX_DEPTH || self.files.len() + self.bundled.len() >= MAX_MODULES {
            return Err(file_error(io::Error::other(
                "project module or import depth limit exceeded",
            )));
        }
        if overlay.is_none() && !canonical.is_file() {
            return Err(file_error(io::Error::other(
                "expected a regular source file",
            )));
        }
        self.files.insert(canonical.clone(), None);
        let source = match overlay {
            Some(text) => self.sources.add(&canonical, text.clone()),
            None => self.sources.load(path),
        }
        .map_err(file_error)?;
        self.bytes += source.text().len();
        if self.bytes > MAX_PROJECT_BYTES {
            return Err(file_error(io::Error::other(
                "project sources exceed 16 MiB",
            )));
        }
        let id = source.id;
        parse_module(source, &mut self.tree, self.token_cache, &self.device)?;
        self.link_imports(id, &canonical, depth, false)?;
        self.files.insert(canonical.clone(), Some(id));
        Ok((id, canonical))
    }

    fn link_imports(
        &mut self,
        id: FileId,
        canonical: &Path,
        depth: usize,
        bundled: bool,
    ) -> Result<(), ProjectError> {
        let imports = std::mem::take(&mut self.tree.imports);
        for import in imports {
            let source = self.sources.get(id).unwrap();
            let literal = source.slice(import.path).unwrap();
            let specifier = literal[1..literal.len() - 1].to_owned();
            if let Some((name, text)) = bundled_source(&specifier) {
                let target = self.load_bundled(name, text, import.path, depth + 1)?;
                self.record_dependency(canonical, specifier, DependencyTarget::Bundled);
                self.imports.push(LinkedImport {
                    from: id,
                    target: ImportTarget::Source(target),
                    names: import.names,
                });
                continue;
            }
            if matches!(
                specifier.as_str(),
                "std/fs" | "std/bytes" | "std/io" | "std/simd"
            ) {
                self.imports.push(LinkedImport {
                    from: id,
                    target: match specifier.as_str() {
                        "std/fs" => ImportTarget::Filesystem,
                        "std/bytes" => ImportTarget::Bytes,
                        "std/io" => ImportTarget::Io,
                        _ => ImportTarget::Simd,
                    },
                    names: import.names,
                });
                self.record_dependency(canonical, specifier, DependencyTarget::Bundled);
                continue;
            }
            if bundled {
                return Err(at(
                    import.path,
                    "bundled std modules may only import other std modules",
                ));
            }
            let dependency = if let Some(alias) = specifier.strip_prefix("pkg/")
                && let Some(graph) = self.packages
            {
                graph
                    .dependency(canonical, alias)
                    .ok_or_else(|| {
                        at(
                            import.path,
                            format!("package dependency '{alias}' is not declared"),
                        )
                    })?
                    .to_path_buf()
            } else {
                if !(specifier.starts_with("./") || specifier.starts_with("../")) {
                    return Err(at(
                        import.path,
                        "expected a relative module path starting with './' or '../'",
                    ));
                }
                if specifier.ends_with('/') {
                    return Err(at(import.path, "module path must name a source file"));
                }
                let mut dependency = canonical.parent().unwrap().join(&specifier);
                if dependency.extension().is_none() {
                    dependency.set_extension("dm");
                }
                if let Some(graph) = self.packages {
                    // Resolve relative imports before entering the loader, so
                    // symlinks cannot cross package boundaries.
                    let resolved = dependency.canonicalize().map_err(|error| {
                        at(
                            import.path,
                            format!("cannot import '{}': {error}", dependency.display()),
                        )
                    })?;
                    if graph.owner(&resolved) != graph.owner(canonical) {
                        return Err(at(
                            import.path,
                            "relative import crosses a package boundary",
                        ));
                    }
                    dependency = resolved;
                }
                dependency
            };
            let (target, resolved) = self.visit(&dependency, Some(import.path), depth + 1)?;
            self.record_dependency(canonical, specifier, DependencyTarget::File(resolved));
            self.imports.push(LinkedImport {
                from: id,
                target: ImportTarget::Source(target),
                names: import.names,
            });
        }
        Ok(())
    }
    fn load_bundled(
        &mut self,
        name: &'static str,
        text: &str,
        origin: Span,
        depth: usize,
    ) -> Result<FileId, ProjectError> {
        if let Some(state) = self.bundled.get(name) {
            return state.ok_or_else(|| at(origin, "cyclic bundled module import"));
        }
        self.bytes += text.len();
        if depth >= MAX_DEPTH
            || self.files.len() + self.bundled.len() >= MAX_MODULES
            || self.bytes > MAX_PROJECT_BYTES
        {
            return Err(at(
                origin,
                format!("project source or module limit exceeded while loading {name}"),
            ));
        }
        self.bundled.insert(name, None);
        let path = Path::new(name);
        let source = self
            .sources
            .add(path, text.into())
            .map_err(|error| at(origin, format!("cannot load {name}: {error}")))?;
        let id = source.id;
        parse_module(source, &mut self.tree, self.token_cache, &self.device)?;
        self.link_imports(id, path, depth, true)?;
        self.bundled.insert(name, Some(id));
        Ok(id)
    }
}

fn bundled_source(specifier: &str) -> Option<(&'static str, &'static str)> {
    match specifier {
        "std/ascii" => Some(("std/ascii.dm", include_str!("../../../std/ascii.dm"))),
        "std/buffer" => Some(("std/buffer.dm", include_str!("../../../std/buffer.dm"))),
        "std/num" => Some(("std/num.dm", include_str!("../../../std/num.dm"))),
        "std/text" => Some(("std/text.dm", include_str!("../../../std/text.dm"))),
        "std/path" => Some(("std/path.dm", include_str!("../../../std/path.dm"))),
        "std/files" => Some(("std/files.dm", include_str!("../../../std/files.dm"))),
        "std/hex" => Some(("std/hex.dm", include_str!("../../../std/hex.dm"))),
        "std/base64" => Some(("std/base64.dm", include_str!("../../../std/base64.dm"))),
        "std/uri" => Some(("std/uri.dm", include_str!("../../../std/uri.dm"))),
        "std/checksum" => Some(("std/checksum.dm", include_str!("../../../std/checksum.dm"))),
        "std/toml" => Some(("std/toml.dm", include_str!("../../../std/toml.dm"))),
        "std/json" => Some(("std/json.dm", include_str!("../../../std/json.dm"))),
        "std/semver" => Some(("std/semver.dm", include_str!("../../../std/semver.dm"))),
        "std/binary" => Some(("std/binary.dm", include_str!("../../../std/binary.dm"))),
        "std/varint" => Some(("std/varint.dm", include_str!("../../../std/varint.dm"))),
        "std/csv" => Some(("std/csv.dm", include_str!("../../../std/csv.dm"))),
        "std/utf8" => Some(("std/utf8.dm", include_str!("../../../std/utf8.dm"))),
        "std/i32vec" => Some(("std/i32vec.dm", include_str!("../../../std/i32vec.dm"))),
        _ => None,
    }
}

fn parse_module(
    source: &crate::source::Source,
    tree: &mut Tree,
    cache: Option<&Path>,
    device: &crate::lexer::Device,
) -> Result<(), ProjectError> {
    match cache {
        Some(directory) => {
            let tokens = crate::cache::tokens(source, directory)
                .map_err(|error| ProjectError::Diagnostics(vec![error]))?;
            crate::parser::parse_tokens(source, tree, tokens)
        }
        None => {
            let tokens = device
                .lex(source)
                .map_err(|error| ProjectError::Diagnostics(vec![error]))?;
            crate::parser::parse_tokens(source, tree, tokens)
        }
    }
    .map_err(ProjectError::Diagnostics)
}

fn at(span: Span, message: impl Into<String>) -> ProjectError {
    ProjectError::Diagnostics(vec![Diagnostic::new(span, message)])
}
