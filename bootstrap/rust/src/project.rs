//! Load and resolve local modules before semantic checking.

use std::{
    collections::HashMap,
    io,
    path::{Path, PathBuf},
};

use crate::{
    parser::parse_into,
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
    let mut loader = Loader::new(sources);
    let (root, _) = loader.visit(path, None, 0)?;
    semantic::analyze(
        root,
        |file| loader.sources.get(file).unwrap(),
        loader.tree,
        &loader.imports,
    )
    .map_err(|error| ProjectError::Diagnostics(vec![error]))
}

struct Loader<'a> {
    sources: &'a mut Sources,
    files: HashMap<PathBuf, Option<FileId>>,
    tree: Tree,
    imports: Vec<LinkedImport>,
    bytes: usize,
    ascii: Option<FileId>,
    dependencies: Vec<Dependency>,
}

impl<'a> Loader<'a> {
    fn new(sources: &'a mut Sources) -> Self {
        Self {
            sources,
            files: HashMap::new(),
            tree: Tree::default(),
            imports: Vec::new(),
            bytes: 0,
            ascii: None,
            dependencies: Vec::new(),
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
        let canonical = path.canonicalize().map_err(file_error)?;
        if let Some(state) = self.files.get(&canonical) {
            return state
                .map(|id| (id, canonical))
                .ok_or_else(|| file_error(io::Error::other("cyclic module import")));
        }
        if depth >= MAX_DEPTH || self.files.len() + usize::from(self.ascii.is_some()) >= MAX_MODULES
        {
            return Err(file_error(io::Error::other(
                "project module or import depth limit exceeded",
            )));
        }
        if !canonical.is_file() {
            return Err(file_error(io::Error::other(
                "expected a regular source file",
            )));
        }
        self.files.insert(canonical.clone(), None);
        let source = self.sources.load(path).map_err(file_error)?;
        self.bytes += source.text().len();
        if self.bytes > MAX_PROJECT_BYTES {
            return Err(file_error(io::Error::other(
                "project sources exceed 16 MiB",
            )));
        }
        let id = source.id;
        parse_into(source, &mut self.tree).map_err(ProjectError::Diagnostics)?;
        let imports = std::mem::take(&mut self.tree.imports);
        for import in imports {
            let source = self.sources.get(id).unwrap();
            let literal = source.slice(import.path).unwrap();
            let specifier = literal[1..literal.len() - 1].to_owned();
            if specifier == "std/ascii" {
                let target = self.load_ascii(import.path)?;
                self.record_dependency(&canonical, specifier, DependencyTarget::Bundled);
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
                self.record_dependency(&canonical, specifier, DependencyTarget::Bundled);
                continue;
            }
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
            let (target, resolved) = self.visit(&dependency, Some(import.path), depth + 1)?;
            self.record_dependency(&canonical, specifier, DependencyTarget::File(resolved));
            self.imports.push(LinkedImport {
                from: id,
                target: ImportTarget::Source(target),
                names: import.names,
            });
        }
        self.files.insert(canonical.clone(), Some(id));
        Ok((id, canonical))
    }
    fn load_ascii(&mut self, origin: Span) -> Result<FileId, ProjectError> {
        if let Some(id) = self.ascii {
            return Ok(id);
        }
        let text = include_str!("../../../std/ascii.dm");
        self.bytes += text.len();
        if self.files.len() + usize::from(self.ascii.is_some()) >= MAX_MODULES
            || self.bytes > MAX_PROJECT_BYTES
        {
            return Err(at(
                origin,
                "project source or module limit exceeded while loading std/ascii",
            ));
        }
        let source = self
            .sources
            .add(Path::new("std/ascii.dm"), text.into())
            .map_err(|error| at(origin, format!("cannot load std/ascii: {error}")))?;
        let id = source.id;
        let import_count = self.tree.imports.len();
        parse_into(source, &mut self.tree).map_err(ProjectError::Diagnostics)?;
        if let Some(import) = self.tree.imports.get(import_count) {
            return Err(at(import.path, "bundled std/ascii must be self-contained"));
        }
        self.ascii = Some(id);
        Ok(id)
    }
}

fn at(span: Span, message: impl Into<String>) -> ProjectError {
    ProjectError::Diagnostics(vec![Diagnostic::new(span, message)])
}
