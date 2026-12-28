use std::{
    fs::{File, OpenOptions},
    io::{Read, Write},
};

use crate::source::Diagnostic;

use super::{MAX_BUFFER, RunError};

#[repr(i32)]
#[derive(Clone, Copy)]
pub(super) enum FileStatus {
    Ok = 0,
    NotFound = 1,
    AlreadyExists = 2,
    PermissionDenied = 3,
    InvalidInput = 4,
    LimitExceeded = 5,
    Io = 6,
}

impl From<std::io::Error> for FileStatus {
    fn from(error: std::io::Error) -> Self {
        use std::io::ErrorKind;
        match error.kind() {
            ErrorKind::NotFound => Self::NotFound,
            ErrorKind::AlreadyExists => Self::AlreadyExists,
            ErrorKind::PermissionDenied => Self::PermissionDenied,
            _ => Self::Io,
        }
    }
}

pub(super) fn runtime_path(bytes: &[u8]) -> Option<&str> {
    std::str::from_utf8(bytes)
        .ok()
        .filter(|path| !path.is_empty() && path.len() <= 4096 && !path.as_bytes().contains(&0))
}

pub(super) fn list_directory(path: &str, output: &mut Vec<u8>) -> Result<(), FileStatus> {
    for entry in std::fs::read_dir(path)? {
        let entry = entry?;
        let filename = entry.file_name();
        let name = filename
            .to_str()
            .ok_or(FileStatus::InvalidInput)?
            .as_bytes();
        let kind = entry.file_type()?;
        let tag = if kind.is_file() {
            1
        } else if kind.is_dir() {
            2
        } else if kind.is_symlink() {
            3
        } else {
            4
        };
        let size = 5 + name.len();
        if size > MAX_BUFFER - output.len() {
            return Err(FileStatus::LimitExceeded);
        }
        output.try_reserve(size).map_err(|_| FileStatus::Io)?;
        output.push(tag);
        output.extend((name.len() as u32).to_le_bytes());
        output.extend(name);
    }
    Ok(())
}

pub(super) fn append_canonical_path(path: &std::path::Path, output: &mut Vec<u8>) -> FileStatus {
    let Some(path) = path.to_str().filter(|path| path.len() <= 4096) else {
        return FileStatus::InvalidInput;
    };
    if path.len() > MAX_BUFFER - output.len() {
        return FileStatus::LimitExceeded;
    }
    if output.try_reserve(path.len()).is_err() {
        return FileStatus::Io;
    }
    output.extend_from_slice(path.as_bytes());
    FileStatus::Ok
}

pub(super) enum BoundedReadError {
    Status(FileStatus),
    Budget,
}

impl From<FileStatus> for BoundedReadError {
    fn from(status: FileStatus) -> Self {
        Self::Status(status)
    }
}

pub(super) fn hash_parts(mut parts: &[u8], fuel: &mut usize) -> Result<[u8; 32], BoundedReadError> {
    use sha2::{Digest, Sha256};
    let mut hash = Sha256::new();
    let mut remaining = 16 * MAX_BUFFER;
    *fuel = fuel
        .checked_sub(parts.len())
        .ok_or(BoundedReadError::Budget)?;
    while !parts.is_empty() {
        let (header, rest) = parts.split_at_checked(5).ok_or(FileStatus::InvalidInput)?;
        let len = u32::from_le_bytes(header[1..].try_into().unwrap()) as usize;
        let (value, rest) = rest.split_at_checked(len).ok_or(FileStatus::InvalidInput)?;
        parts = rest;
        match header[0] {
            1 => hash.update(value),
            tag @ (2 | 3) => {
                let path = runtime_path(value).ok_or(FileStatus::InvalidInput)?;
                if !std::fs::symlink_metadata(path)
                    .map_err(FileStatus::from)?
                    .is_file()
                {
                    return Err(FileStatus::InvalidInput.into());
                }
                let mut file = File::open(path).map_err(FileStatus::from)?;
                let metadata = file.metadata().map_err(FileStatus::from)?;
                if !metadata.is_file() {
                    return Err(FileStatus::InvalidInput.into());
                }
                let size =
                    usize::try_from(metadata.len()).map_err(|_| FileStatus::LimitExceeded)?;
                if size > remaining || (tag == 3 && size > MAX_BUFFER) {
                    return Err(FileStatus::LimitExceeded.into());
                }
                remaining -= size;
                *fuel = fuel.checked_sub(size).ok_or(BoundedReadError::Budget)?;
                if tag == 3 {
                    hash.update(metadata.len().to_le_bytes());
                }
                let mut left = size;
                let mut chunk = [0; 8192];
                while left > 0 {
                    let count = left.min(chunk.len());
                    file.read_exact(&mut chunk[..count])
                        .map_err(FileStatus::from)?;
                    hash.update(&chunk[..count]);
                    left -= count;
                }
                if file.read(&mut chunk[..1]).map_err(FileStatus::from)? != 0 {
                    return Err(FileStatus::Io.into());
                }
            }
            _ => return Err(FileStatus::InvalidInput.into()),
        }
    }
    Ok(hash.finalize().into())
}

pub(super) fn read_bounded_file(
    path: &str,
    limit: usize,
    output: &mut Vec<u8>,
    fuel: &mut usize,
) -> Result<(), BoundedReadError> {
    let mut file = File::open(path).map_err(FileStatus::from)?;
    let end = output.len() + limit;
    let mut bytes = [0; 8192];
    loop {
        // Read one byte past the smaller bound to distinguish EOF from a limit.
        let request = bytes
            .len()
            .min(end - output.len() + 1)
            .min(fuel.saturating_add(1));
        let count = match file.read(&mut bytes[..request]) {
            Ok(0) => return Ok(()),
            Ok(count) => count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(FileStatus::from(error).into()),
        };
        *fuel = fuel.checked_sub(count).ok_or(BoundedReadError::Budget)?;
        if count > end - output.len() {
            return Err(FileStatus::LimitExceeded.into());
        }
        output.try_reserve(count).map_err(|_| FileStatus::Io)?;
        output.extend_from_slice(&bytes[..count]);
    }
}

pub(super) fn replace_file(path: &str, bytes: &[u8]) -> FileStatus {
    let path = std::path::Path::new(path);
    let parent = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
        .unwrap_or_else(|| std::path::Path::new("."));
    let write = || -> std::io::Result<()> {
        let mut staged = tempfile::NamedTempFile::new_in(parent)?;
        staged.write_all(bytes)?;
        staged.persist(path).map_err(|error| error.error)?;
        Ok(())
    };
    write().map_or_else(FileStatus::from, |_| FileStatus::Ok)
}

pub(super) fn write_new_file(path: &str, bytes: &[u8]) -> FileStatus {
    let result = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .and_then(|mut file| file.write_all(bytes));
    result.map_or_else(FileStatus::from, |_| FileStatus::Ok)
}

pub(super) fn read_stream(file: &mut File, output: &mut Vec<u8>, limit: usize) -> i32 {
    if output.try_reserve(limit).is_err() {
        return -(FileStatus::Io as i32);
    }
    let start = output.len();
    output.resize(start + limit, 0);
    let read = loop {
        match file.read(&mut output[start..]) {
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            result => break result,
        }
    };
    match read {
        Ok(count) => {
            output.truncate(start + count);
            count as i32
        }
        Err(error) => {
            output.truncate(start);
            -(FileStatus::from(error) as i32)
        }
    }
}

pub(super) fn write_stream(file: &mut File, bytes: &[u8]) -> i32 {
    loop {
        match file.write(bytes) {
            Ok(0) => return -(FileStatus::Io as i32),
            Ok(count) => return count as i32,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return -(FileStatus::from(error) as i32),
        }
    }
}

pub(super) fn open_host_file(path: &str, write: bool) -> std::io::Result<File> {
    if write {
        OpenOptions::new().write(true).create_new(true).open(path)
    } else {
        File::open(path)
    }
}

pub(super) fn open_file(
    path: &str,
    write: bool,
    span: crate::source::Span,
) -> Result<File, RunError> {
    open_host_file(path, write).map_err(|error| {
        RunError::Trap(Diagnostic::new(
            span,
            format!("cannot open '{path}': {error}"),
        ))
    })
}
