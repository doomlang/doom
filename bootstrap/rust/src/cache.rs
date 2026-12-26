//! Persistent cache for portable bytecode emitted from a resolved snapshot.
use std::{
    fs::{self, File},
    io::{Read, Write},
    path::Path,
};

use sha2::{Digest, Sha256};

use crate::{bytecode, ir, project, source::Sources};

const DIGEST_BYTES: usize = 32;

pub(crate) fn emit(source: &Path, directory: &Path) -> Result<Vec<u8>, String> {
    let mut sources = Sources::default();
    let snapshot =
        project::load(&mut sources, source, directory).map_err(|error| error.render(&sources))?;
    let key = snapshot.cache_key(&sources);
    let entry = directory.join(&key);
    if let Some(bytes) = read_entry(&entry, &key) {
        return Ok(bytes);
    }

    let checked = snapshot
        .check(&sources)
        .map_err(|error| error.render(&sources))?;
    let bytes = bytecode::encode(&ir::lower(&checked))?;
    // The cache is optional. Its availability must not affect compilation.
    let _ = write_entry(directory, &entry, &key, &bytes);
    Ok(bytes)
}

fn read_entry(entry: &Path, key: &str) -> Option<Vec<u8>> {
    let bytes = read_checked(entry, key, bytecode::MAX_BYTES)?;
    bytecode::decode(&bytes).ok()?;
    Some(bytes)
}

fn read_checked(entry: &Path, key: &str, max_bytes: usize) -> Option<Vec<u8>> {
    if !entry.is_file() {
        return None;
    }
    let mut contents = Vec::new();
    File::open(entry)
        .ok()?
        .take((DIGEST_BYTES + max_bytes + 1) as u64)
        .read_to_end(&mut contents)
        .ok()?;
    if !(DIGEST_BYTES..=DIGEST_BYTES + max_bytes).contains(&contents.len()) {
        return None;
    }
    let bytes = contents.split_off(DIGEST_BYTES);
    if checksum(key, &bytes)[..] != contents {
        return None;
    }
    Some(bytes)
}

fn write_entry(directory: &Path, entry: &Path, key: &str, bytes: &[u8]) -> std::io::Result<()> {
    fs::create_dir_all(directory)?;
    let mut file = tempfile::NamedTempFile::new_in(directory)?;
    file.write_all(&checksum(key, bytes))?;
    file.write_all(bytes)?;
    file.persist(entry)?;
    Ok(())
}

fn checksum(key: &str, bytes: &[u8]) -> [u8; DIGEST_BYTES] {
    let mut hash = Sha256::new();
    hash.update(key.as_bytes());
    hash.update(bytes);
    hash.finalize().into()
}

pub(crate) fn tokens(
    source: &crate::source::Source,
    directory: &Path,
) -> Result<Vec<crate::lexer::Token>, crate::source::Diagnostic> {
    use crate::lexer::lex;
    let mut hash = Sha256::new();
    hash.update(b"doom-token-cache-v1");
    hash.update(env!("DOOM_CACHE_COMPILER").as_bytes());
    hash.update(source.text().as_bytes());
    let key = format!("{:x}", hash.finalize());
    let directory = directory.join("tokens");
    let entry = directory.join(&key);
    if let Some(tokens) = read_checked(&entry, &key, (source.text().len() + 1) * 9)
        .and_then(|bytes| decode_tokens(source, &bytes))
    {
        return Ok(tokens);
    }
    let tokens = lex(source)?;
    let mut bytes = Vec::with_capacity(tokens.len() * 9);
    for token in &tokens {
        bytes.push(token.kind as u8);
        bytes.extend(token.span.start.to_le_bytes());
        bytes.extend(token.span.end.to_le_bytes());
    }
    let _ = write_entry(&directory, &entry, &key, &bytes);
    Ok(tokens)
}

fn decode_tokens(source: &crate::source::Source, bytes: &[u8]) -> Option<Vec<crate::lexer::Token>> {
    use crate::lexer::{Kind, Token};
    let (records, remainder) = bytes.as_chunks::<9>();
    if !remainder.is_empty() {
        return None;
    }
    let mut result = Vec::with_capacity(records.len());
    let mut previous_end = 0;
    for record in records {
        let kind = Kind::from_cache(record[0])?;
        let start = u32::from_le_bytes(record[1..5].try_into().ok()?) as usize;
        let end = u32::from_le_bytes(record[5..9].try_into().ok()?) as usize;
        let spelling = source.text().get(start..end)?;
        if start < previous_end
            || result
                .last()
                .is_some_and(|token: &Token| token.kind == Kind::Eof)
        {
            return None;
        }
        match kind {
            Kind::Eof if start != source.text().len() || start != end => return None,
            Kind::Eof => {}
            _ if spelling.is_empty() => return None,
            Kind::Int if spelling.parse::<u64>().is_err() => return None,
            Kind::StringLiteral
                if spelling.len() < 2 || !spelling.starts_with('"') || !spelling.ends_with('"') =>
            {
                return None;
            }
            _ => {}
        }
        result.push(Token {
            kind,
            span: source.span(start, end),
        });
        previous_end = end;
    }
    (result.last()?.kind == Kind::Eof).then_some(result)
}
