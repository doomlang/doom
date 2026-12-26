use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

pub(crate) const MAX_SOURCE_BYTES: usize = 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct FileId(pub(crate) u32);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Span {
    pub file: FileId,
    pub start: u32,
    pub end: u32,
}

impl Span {
    pub(crate) fn through(self, other: Self) -> Self {
        debug_assert_eq!(self.file, other.file);
        Self {
            end: other.end,
            ..self
        }
    }
}

pub struct Source {
    pub(crate) id: FileId,
    path: PathBuf,
    text: String,
    lines: Vec<u32>,
}

#[derive(Default)]
pub struct Sources(Vec<Source>);

impl Sources {
    pub fn get(&self, id: FileId) -> Option<&Source> {
        self.0.get(id.0 as usize)
    }

    pub fn render(&self, diagnostic: &Diagnostic) -> String {
        self.get(diagnostic.span.file).map_or_else(
            || format!("error: {}", diagnostic.message),
            |source| source.render(diagnostic),
        )
    }

    pub fn load(&mut self, path: &Path) -> io::Result<&Source> {
        let mut bytes = Vec::new();
        File::open(path)?
            .take(MAX_SOURCE_BYTES as u64 + 1)
            .read_to_end(&mut bytes)?;
        if bytes.len() > MAX_SOURCE_BYTES {
            return Err(io::Error::other("source exceeds 1 MiB"));
        }
        let text = String::from_utf8(bytes)
            .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
        self.add(path, text)
    }

    pub fn add(&mut self, path: &Path, text: String) -> io::Result<&Source> {
        if text.len() > MAX_SOURCE_BYTES {
            return Err(io::Error::other("source exceeds 1 MiB"));
        }
        let id = u32::try_from(self.0.len()).map_err(io::Error::other)?;
        let mut lines = vec![0];
        lines.extend(
            text.bytes()
                .enumerate()
                .filter(|(_, byte)| *byte == b'\n')
                .map(|(index, _)| (index + 1) as u32),
        );
        self.0.push(Source {
            id: FileId(id),
            path: path.into(),
            text,
            lines,
        });
        Ok(&self.0[id as usize])
    }
}

impl Source {
    pub fn text(&self) -> &str {
        &self.text
    }

    pub(crate) fn span(&self, start: usize, end: usize) -> Span {
        Span {
            file: self.id,
            start: start as u32,
            end: end as u32,
        }
    }

    pub fn slice(&self, span: Span) -> Option<&str> {
        if span.file != self.id {
            return None;
        }
        self.text.get(span.start as usize..span.end as usize)
    }

    pub fn render(&self, diagnostic: &Diagnostic) -> String {
        let path = self.path.display();
        let Some(_) = self.slice(diagnostic.span) else {
            return format!("{path}: error: {}", diagnostic.message);
        };
        let start = diagnostic.span.start;
        let line = self.lines.partition_point(|offset| *offset <= start) - 1;
        let column = self.text[self.lines[line] as usize..start as usize]
            .chars()
            .count()
            + 1;
        format!(
            "{path}:{}:{column}: error: {}",
            line + 1,
            diagnostic.message
        )
    }
}

#[derive(Debug, PartialEq, Eq)]
pub struct Diagnostic {
    pub span: Span,
    pub message: String,
}

impl Diagnostic {
    pub(crate) fn new(span: Span, message: impl Into<String>) -> Self {
        Self {
            span,
            message: message.into(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reports_unicode_columns_and_eof() {
        let mut sources = Sources::default();
        let source = sources.add(Path::new("test.dm"), "öx\n".into()).unwrap();
        assert_eq!(
            source.render(&Diagnostic::new(source.span(2, 3), "bad")),
            "test.dm:1:2: error: bad"
        );
        assert_eq!(
            source.render(&Diagnostic::new(source.span(4, 4), "end")),
            "test.dm:2:1: error: end"
        );
    }

    #[test]
    fn rejects_oversized_source() {
        assert!(
            Sources::default()
                .add(Path::new("large.dm"), " ".repeat(MAX_SOURCE_BYTES + 1))
                .is_err()
        );
    }
}
