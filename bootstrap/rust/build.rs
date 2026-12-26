use sha2::{Digest, Sha256};
use std::{fs, path::Path};

fn hash_tree(path: &Path, hash: &mut Sha256) {
    println!("cargo:rerun-if-changed={}", path.display());
    if path.is_dir() {
        let mut files: Vec<_> = fs::read_dir(path)
            .unwrap()
            .map(|entry| entry.unwrap().path())
            .collect();
        files.sort();
        for path in files {
            hash_tree(&path, hash);
        }
    } else {
        let name = path.as_os_str().as_encoded_bytes();
        hash.update((name.len() as u64).to_le_bytes());
        hash.update(name);
        let contents = fs::read(path).unwrap();
        hash.update((contents.len() as u64).to_le_bytes());
        hash.update(contents);
    }
}

fn main() {
    let mut hash = Sha256::new();
    for path in ["src", "build.rs", "Cargo.toml", "../../Cargo.lock"] {
        hash_tree(Path::new(path), &mut hash);
    }
    hash.update(std::env::var("TARGET").unwrap());
    println!("cargo:rustc-env=DOOM_CACHE_COMPILER={:x}", hash.finalize());
}
