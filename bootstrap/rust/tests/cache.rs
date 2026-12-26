use std::{
    fs,
    path::Path,
    process::Command,
    time::{Duration, UNIX_EPOCH},
};

fn emit(source: &Path, output: &Path, cache: Option<&Path>) -> std::process::Output {
    let mut command = Command::new(env!("CARGO_BIN_EXE_doom"));
    command
        .args(["emit", "--kind", "bytecode"])
        .arg(source)
        .arg("-o")
        .arg(output);
    if let Some(cache) = cache {
        command.arg("--cache-dir").arg(cache);
    }
    command.output().unwrap()
}

#[test]
fn persists_hits_invalidates_transitive_edits_and_rebuilds_corruption() {
    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path();
    let main = dir.join("main.dm");
    let helper = dir.join("helper.dm");
    let leaf = dir.join("leaf.dm");
    let cache = dir.join("cache");
    let output = dir.join("cached.dvm");
    let clean = dir.join("clean.dvm");
    fs::write(
        &main,
        r#"import { f } from "./helper"; function main(): i32 { return f(); }"#,
    )
    .unwrap();
    fs::write(
        &helper,
        r#"import { g } from "./leaf"; export function f(): i32 { return g(); }"#,
    )
    .unwrap();
    fs::write(&leaf, "export function g(): i32 { return 11; }").unwrap();

    let build = |path: &Path, directory| {
        let result = emit(&main, path, directory);
        assert!(result.status.success(), "{result:?}");
        let bytes = fs::read(path).unwrap();
        fs::remove_file(path).unwrap();
        bytes
    };

    let original = build(&output, Some(cache.as_path()));
    assert_eq!(original, build(&clean, None));
    let entry = fs::read_dir(&cache)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .find(|path| path.is_file())
        .unwrap();
    let old = UNIX_EPOCH + Duration::from_secs(3600);
    fs::File::options()
        .write(true)
        .open(&entry)
        .unwrap()
        .set_times(fs::FileTimes::new().set_modified(old))
        .unwrap();
    assert_eq!(original, build(&output, Some(cache.as_path())));
    assert_eq!(fs::metadata(&entry).unwrap().modified().unwrap(), old);

    fs::write(&entry, b"corrupt").unwrap();
    assert_eq!(original, build(&output, Some(cache.as_path())));
    assert!(fs::metadata(entry).unwrap().len() > 7);

    fs::write(&leaf, "export function g(): i32 { return 22; }").unwrap();
    let old_tokens: Vec<_> = fs::read_dir(cache.join("tokens"))
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .collect();
    assert_eq!(old_tokens.len(), 3);
    for path in &old_tokens {
        fs::File::options()
            .write(true)
            .open(path)
            .unwrap()
            .set_times(fs::FileTimes::new().set_modified(old))
            .unwrap();
    }
    let edited = build(&output, Some(cache.as_path()));
    assert_eq!(fs::read_dir(cache.join("tokens")).unwrap().count(), 4);
    for path in old_tokens {
        assert_eq!(fs::metadata(path).unwrap().modified().unwrap(), old);
    }
    assert_ne!(original, edited);
    assert_eq!(edited, build(&clean, None));
    assert_eq!(
        fs::read_dir(&cache)
            .unwrap()
            .filter(|entry| entry.as_ref().unwrap().path().is_file())
            .count(),
        2
    );

    fs::write(&leaf, "export function g(): i32 { return true; }").unwrap();
    let invalid = emit(&main, &output, Some(&cache));
    assert!(!invalid.status.success(), "{invalid:?}");
    assert!(String::from_utf8_lossy(&invalid.stderr).contains("expected i32"));
    fs::remove_file(leaf).unwrap();
    let missing = emit(&main, &output, Some(&cache));
    assert!(!missing.status.success(), "{missing:?}");
    assert!(String::from_utf8_lossy(&missing.stderr).contains("cannot import"));
    assert!(!output.exists());
}

#[cfg(unix)]
#[test]
fn invalidates_retargeted_import_with_the_same_source_set() {
    use std::os::unix::fs::symlink;

    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path();
    let main = dir.join("main.dm");
    let alias = dir.join("alias.dm");
    let cache = dir.join("cache");
    fs::write(
        &main,
        r#"import { a } from "./a";
           import { b } from "./b";
           import { answer } from "./alias";
           function main(): i32 { return a() + b() + answer(); }"#,
    )
    .unwrap();
    fs::write(
        dir.join("a.dm"),
        "export function a(): i32 { return 1; } export function answer(): i32 { return 17; }",
    )
    .unwrap();
    fs::write(
        dir.join("b.dm"),
        "export function b(): i32 { return 2; } export function answer(): i32 { return 29; }",
    )
    .unwrap();

    let mut artifacts = Vec::new();
    for target in ["a.dm", "b.dm"] {
        symlink(target, &alias).unwrap();
        let cached = dir.join(format!("{target}-cached.dvm"));
        let clean = dir.join(format!("{target}-clean.dvm"));
        for (output, cache) in [(&cached, Some(cache.as_path())), (&clean, None)] {
            let result = emit(&main, output, cache);
            assert!(result.status.success(), "{result:?}");
        }
        let bytes = fs::read(cached).unwrap();
        assert_eq!(bytes, fs::read(clean).unwrap());
        artifacts.push(bytes);
        fs::remove_file(&alias).unwrap();
    }
    assert_ne!(artifacts[0], artifacts[1]);
}
