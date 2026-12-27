use std::{path::Path, process::Command};

#[test]
fn standard_files_and_paths_work_through_both_compilers() {
    let dir = tempfile::tempdir().unwrap();
    let work = dir.path();
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    let source = root.join("bootstrap/rust/tests/fixtures/std_path_files.dm");
    let compiler = root.join("compiler/emit.dm");
    let built = work.join("app.dvm");
    std::fs::create_dir(work.join("input")).unwrap();
    std::fs::write(work.join("input/data.txt"), "DOOM").unwrap();
    let doom = env!("CARGO_BIN_EXE_doom");
    let emitted = Command::new(doom)
        .arg("run")
        .arg(compiler)
        .args(["--fuel", "250000000", "--", "emit"])
        .arg(&source)
        .arg("-o")
        .arg(&built)
        .arg("--std-ascii")
        .arg(root.join("std/ascii.dm"))
        .output()
        .unwrap();
    assert!(emitted.status.success(), "{emitted:?}");
    for (program, name) in [(&source, "bootstrap.txt"), (&built, "self-hosted.txt")] {
        let result = Command::new(doom)
            .current_dir(work)
            .arg("run")
            .arg(program)
            .args(["--", "DOOM", "input/data.txt", name])
            .output()
            .unwrap();
        assert_eq!(result.status.code(), Some(42), "{result:?}");
        assert_eq!(std::fs::read(work.join(name)).unwrap(), b"DOOM");
    }
}
