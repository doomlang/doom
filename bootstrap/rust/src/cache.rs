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
    let snapshot = project::load(&mut sources, source).map_err(|error| error.render(&sources))?;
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
    if !entry.is_file() {
        return None;
    }
    let mut contents = Vec::new();
    File::open(entry)
        .ok()?
        .take((DIGEST_BYTES + bytecode::MAX_BYTES + 1) as u64)
        .read_to_end(&mut contents)
        .ok()?;
    if !(DIGEST_BYTES..=DIGEST_BYTES + bytecode::MAX_BYTES).contains(&contents.len()) {
        return None;
    }
    let bytes = contents.split_off(DIGEST_BYTES);
    if checksum(key, &bytes)[..] != contents {
        return None;
    }
    // The portable decoder verifies the register program before returning it.
    bytecode::decode(&bytes).ok()?;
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
